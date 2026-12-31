import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

import 'package:notemark_desktop/features/assistant/memory_consolidator.dart';
import 'package:notemark_desktop/features/assistant/memory_distiller.dart';
import 'package:notemark_desktop/features/assistant/memory_markdown_exporter.dart';

void main() {
  late Directory tempDir;
  late NotemarkDatabase db;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cubird-mem-v2-');
    db = NotemarkDatabase.openAiSpace(p.join(tempDir.path, 'ai.db'));
  });

  tearDown(() {
    db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('MemoryDistiller 抽取记忆、丢弃敏感项、封顶置信度并推进水位', () async {
    db.execute(
      'INSERT INTO conversations(id, position, payload) VALUES (?,?,?)',
      <Object?>['c1', 0, '{}'],
    );
    for (int i = 0; i < 4; i++) {
      db.execute(
        'INSERT INTO messages(conversation_id, position, payload) VALUES (?,?,?)',
        <Object?>[
          'c1',
          i,
          jsonEncode(<String, dynamic>{
            'role': i.isEven ? 'user' : 'assistant',
            'content': '消息内容 $i',
          }),
        ],
      );
    }

    final distiller = MemoryDistiller(
      caller: ({
        required AiProviderConfig config,
        required String systemPrompt,
        required String userContent,
      }) async => jsonEncode(<String, dynamic>{
        'items': <Map<String, dynamic>>[
          <String, dynamic>{
            'kind': 'decision',
            'title': '采用 FTS5',
            'body': '记忆检索采用 FTS5 和 trigram 混合方案',
            'confidence': 0.99,
          },
          <String, dynamic>{
            'kind': 'fact',
            'title': '泄露凭据',
            'body': '使用密钥 ghp_1234567890abcdefghijklmnopqrstuv',
          },
        ],
      }),
      clock: () => DateTime.fromMillisecondsSinceEpoch(5000),
    );

    final config = const AiProviderConfig(
      providerId: 'custom',
      protocol: AiProtocol.chatCompletions,
      baseUrl: 'http://localhost',
      model: 'mock',
    );
    final first = await distiller.distill(
      aiDatabase: db,
      conversationId: 'c1',
      projectId: 'p1',
      config: config,
      reason: 'pre_compact',
      force: true,
    );
    expect(first.saved, 1);
    expect(first.droppedSensitive, 1);

    final saved = await SqliteAssistantMemoryStore(db).listAll(projectId: 'p1');
    expect(saved.single.origin, AssistantMemoryOrigin.distilled);
    expect(saved.single.confidence, lessThanOrEqualTo(0.85));

    // 水位推进后再次调用直接跳过。
    final second = await distiller.distill(
      aiDatabase: db,
      conversationId: 'c1',
      projectId: 'p1',
      config: config,
      reason: 'idle',
      force: true,
    );
    expect(second.skipped, isTrue);
  });

  test('MemoryConsolidator 检测引用变更与缺失，保护人工锁定活文档并导出 Markdown', () async {
    final Directory repo = Directory(p.join(tempDir.path, 'repo'))
      ..createSync(recursive: true);
    final File target = File(p.join(repo.path, 'a.dart'))
      ..writeAsStringSync('const a = 1;');

    final store = SqliteAssistantMemoryStore(db);
    await store.write(
      const AssistantMemoryRecord(
        id: 'm1',
        projectId: 'p1',
        kind: AssistantMemoryKind.decision,
        title: '核心决策',
        summary: '保持简洁接口',
        body: '保持简洁接口',
        createdMs: 1000,
        objectRefs: <String>['code:a.dart'],
        objectRefEntries: <AssistantMemoryObjectRef>[
          AssistantMemoryObjectRef(
            refId: 'code:a.dart',
            kind: AssistantMemoryRefKind.code,
            contentHash: 'outdated-hash',
          ),
        ],
      ),
    );
    await SqliteAssistantMemoryPageStore(db).upsert(
      projectId: 'p1',
      slug: 'overview',
      title: '项目概览',
      summary: '人工摘要',
      bodyMd: '人工编辑正文',
      userEdited: true,
      nowMs: 1000,
    );

    final outcome = await MemoryConsolidator(
      clock: () => DateTime.fromMillisecondsSinceEpoch(2000),
    ).consolidate(
      aiDatabase: db,
      projectId: 'p1',
      projectRoot: repo.path,
    );
    expect(outcome.checkedRefs, 1);
    expect(outcome.staleRefs, 1);
    expect(outcome.updatedPages, 1); // decisions 页面自动生成
    expect(outcome.createdProposals, greaterThanOrEqualTo(2)); // stale_ref + update_page

    // 删除文件再次整理应标记 missing。
    target.deleteSync();
    final afterDelete = await MemoryConsolidator(
      clock: () => DateTime.fromMillisecondsSinceEpoch(3000),
    ).consolidate(
      aiDatabase: db,
      projectId: 'p1',
      projectRoot: repo.path,
    );
    expect(afterDelete.missingRefs, 1);
    final pendingPageUpdates = (await SqliteAssistantMemoryProposalStore(db)
            .listPending(projectId: 'p1'))
        .where((prop) => prop.kind == AssistantMemoryProposalKind.updatePage)
        .toList();
    expect(
      pendingPageUpdates.length,
      1,
      reason: '重复整理不应为同一人工锁定活文档生成多条待审 updatePage 提案',
    );

    final exported = await const MemoryMarkdownExporter().exportProject(
      aiDatabase: db,
      projectId: 'p1',
      projectName: '演示项目',
      outputDirectory: p.join(tempDir.path, 'export'),
    );
    expect(exported.memories, 1);
    expect(exported.pages, 2);
    expect(File(p.join(exported.directory.path, 'MEMORY.md')).existsSync(), isTrue);
  });

  test('MemoryConsolidator 拒绝项目目录外的越界引用', () async {
    final Directory repo = Directory(p.join(tempDir.path, 'repo2'))
      ..createSync(recursive: true);
    File(p.join(tempDir.path, 'secret.txt')).writeAsStringSync('outside');
    final store = SqliteAssistantMemoryStore(db);
    await store.write(
      const AssistantMemoryRecord(
        id: 'm-escape',
        projectId: 'p2',
        kind: AssistantMemoryKind.fact,
        title: '越界引用测试',
        summary: '验证路径穿越防护',
        body: '验证路径穿越防护',
        createdMs: 1000,
      ),
    );
    // 模拟数据库内已存在的脏引用，验证整理器自身拒绝越界读取。
    db.execute(
      'INSERT INTO memory_object_refs(memory_id, ref_id, ref_kind, ref_state, content_hash, checked_ms) '
      'VALUES (?,?,?,?,?,?)',
      <Object?>['m-escape', 'code:../secret.txt', 'code', 'valid', '', 0],
    );
    final outcome = await MemoryConsolidator(
      clock: () => DateTime.fromMillisecondsSinceEpoch(2000),
    ).consolidate(aiDatabase: db, projectId: 'p2', projectRoot: repo.path);
    expect(outcome.checkedRefs, 1);
    expect(outcome.missingRefs, 1);
    expect(outcome.staleRefs, 0);
  });
}
