import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

class _StubVectorProvider implements MemoryVectorProvider {
  @override
  String get modelId => 'stub';
  @override
  int get dimensions => 2;
  @override
  bool get enabled => true;
  @override
  Future<List<List<double>>> embed(List<String> texts) async =>
      const <List<double>>[<double>[1.0, 0.0]];
}

class _StubVectorStore implements MemoryVectorStore {
  _StubVectorStore(this.targetId);
  final String targetId;
  @override
  Future<void> delete(String memoryId) async {}
  @override
  Future<List<({String memoryId, double score})>> search({
    required List<double> queryVector,
    required String projectId,
    required int limit,
    Set<String>? allowIds,
  }) async => <({String memoryId, double score})>[
    if (allowIds == null || allowIds.contains(targetId))
      (memoryId: targetId, score: 0.99),
  ];
  @override
  Future<void> upsert({
    required String memoryId,
    required String modelId,
    required List<double> vector,
    required String contentHash,
  }) async {}
}

AssistantMemoryRecord _make({
  required String id,
  required String body,
  String projectId = 'p1',
  String conversationId = 'c1',
  String module = '',
  AssistantMemoryKind kind = AssistantMemoryKind.decision,
  List<String> entities = const <String>[],
  List<String> refs = const <String>[],
  int createdMs = 1000,
  bool pinned = false,
}) => AssistantMemoryRecord(
  id: id,
  projectId: projectId,
  conversationId: conversationId,
  module: module,
  kind: kind,
  title: deriveMemoryTitle(body),
  summary: deriveMemorySummary(body),
  body: body,
  createdMs: createdMs,
  pinned: pinned,
  entities: entities,
  objectRefs: refs,
);

void main() {
  late Directory root;
  late NotemarkDatabase db;
  late SqliteAssistantMemoryStore store;

  setUp(() {
    root = createTempDataRoot();
    db = NotemarkDatabase.openAiSpace(p.join(root.path, 'ai.db'));
    store = SqliteAssistantMemoryStore(db);
  });

  tearDown(() {
    db.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('FTS5、中文 trigram、实体与对象引用联合检索及索引重建', () async {
    await store.write(
      _make(
        id: 'm1',
        body: '本地桌面端持久化采用 SQLite WAL 模式',
        entities: const <String>['WALMode', '持久化'],
        refs: const <String>['code:packages/data/db.dart'],
      ),
    );
    await store.write(
      _make(
        id: 'm2',
        body: 'UI 组件优先复用设计系统',
        entities: const <String>['DesignSystem'],
      ),
    );

    final byEntity = await store.searchMatches(query: 'WALMode', projectId: 'p1');
    expect(byEntity.map((m) => m.record.id), contains('m1'));

    final byCjk = await store.searchMatches(query: '桌面端持久化', projectId: 'p1');
    expect(byCjk.map((m) => m.record.id), contains('m1'));

    final byShortCjk = await store.searchMatches(query: '复用', projectId: 'p1');
    expect(byShortCjk.map((m) => m.record.id), contains('m2'));

    await store.rebuildIndexes();
    final afterRebuild = await store.searchMatches(query: 'SQLite', projectId: 'p1');
    expect(afterRebuild.map((m) => m.record.id), contains('m1'));
  });

  test('双时态 supersede 链与 asOfMs 时间点回查', () async {
    await store.write(_make(id: 'old', body: '后端接口使用 REST v1', createdMs: 1000));
    final outcome = await store.saveWithResolution(
      _make(id: 'new', body: '后端接口迁移到 gRPC v2', createdMs: 2000),
      supersedesId: 'old',
      nowMs: 2000,
    );
    expect(outcome.supersededId, 'old');

    final activeNow = await store.searchMatches(query: '后端接口', projectId: 'p1');
    expect(activeNow.map((m) => m.record.id), equals(<String>['new']));

    final past = await store.searchMatches(
      query: '后端接口',
      projectId: 'p1',
      asOfMs: 1500,
    );
    expect(past.map((m) => m.record.id), equals(<String>['old']));

    final chain = await store.timeline(id: 'new');
    expect(chain.map((r) => r.id), containsAll(<String>['old', 'new']));
  });

  test('精确去重增强 proofCount，相似矛盾生成提案并建边', () async {
    await store.saveWithResolution(
      _make(
        id: 'd1',
        body: '认证模块继续使用 JWT 签名方案',
        entities: const <String>['认证模块'],
        createdMs: 1000,
      ),
      nowMs: 1000,
    );
    final dup = await store.saveWithResolution(
      _make(
        id: 'd2',
        body: '认证模块继续使用 JWT 签名方案。',
        entities: const <String>['认证模块'],
        createdMs: 2000,
      ),
      nowMs: 2000,
    );
    expect(dup.deduplicated, isTrue);
    expect(dup.record.proofCount, 2);

    final conflict = await store.saveWithResolution(
      _make(
        id: 'd3',
        body: '认证模块不再使用 JWT，改为 Session Cookie 方案',
        entities: const <String>['认证模块'],
        createdMs: 3000,
      ),
      nowMs: 3000,
    );
    expect(conflict.conflictIds, contains('d1'));
    expect(conflict.proposalId, isNotNull);
    final proposals = await SqliteAssistantMemoryProposalStore(db)
        .listPending(projectId: 'p1');
    expect(proposals.any((p) => p.kind == AssistantMemoryProposalKind.resolveConflict), isTrue);
  });

  test('按文件路径反查（含直接父目录）命中约束与决定', () async {
    await store.write(
      _make(
        id: 'dir-rule',
        kind: AssistantMemoryKind.constraint,
        body: '数据库层禁止使用 GBK 编码',
        refs: const <String>['code:packages/notemark_data/lib'],
        pinned: true,
      ),
    );
    final hits = await store.findByFileRef(
      'code:packages/notemark_data/lib/db.dart',
      projectId: 'p1',
    );
    expect(hits.map((r) => r.id), contains('dir-rule'));
  });

  test('预留向量槽位可无缝参与 RRF 混合融合', () async {
    await store.write(_make(id: 'v1', body: '完全不同的词面内容'));
    final hybridStore = SqliteAssistantMemoryStore(
      db,
      vectorProvider: _StubVectorProvider(),
      vectorStore: _StubVectorStore('v1'),
    );
    final hits = await hybridStore.searchMatches(query: '毫不相干查询', projectId: 'p1');
    expect(hits.single.record.id, 'v1');
    expect(hits.single.matchedChannels, contains('vector'));
  });

  test('空模块在指定项目下可被搜索', () async {
    final modStore = SqliteAssistantMemoryModuleStore(db);
    await modStore.create(
      name: '架构/存储引擎',
      projectId: 'p1',
      summary: 'SQLite 与索引',
      nowMs: 100,
    );
    final found = await modStore.searchForProject('p1', '存储');
    expect(found.single.name, '架构/存储引擎');
    final other = await modStore.searchForProject('p2', '存储');
    expect(other, isEmpty);
  });

  test('级联删除主会话与子代理会话的记忆、蒸馏水位和悬空边', () async {
    await store.write(_make(id: 'main', body: '主会话记录', conversationId: 'conv-1', entities: const <String>['E']));
    await store.write(_make(id: 'sub', body: '子代理记录', conversationId: 'conv-1--sub--a1'));
    await store.write(_make(id: 'keep', body: '其他会话记录', conversationId: 'conv-2'));
    await SqliteAssistantMemoryDistillStore(db).markDone(
      conversationId: 'conv-1',
      position: 5,
      reason: 'idle',
      nowMs: 100,
    );

    final deleted = await store.deleteConversationsMemory(<String>['conv-1']);
    expect(deleted, 2);
    expect(await store.read('main'), isNull);
    expect(await store.read('sub'), isNull);
    expect(await store.read('keep'), isNotNull);
    final state = await SqliteAssistantMemoryDistillStore(db).read('conv-1');
    expect(state.lastDistilledPosition, -1);
    final edges = await store.listGraphEdges(projectId: 'p1');
    expect(edges.any((e) => e.to == 'memory:main'), isFalse);
  });
}
