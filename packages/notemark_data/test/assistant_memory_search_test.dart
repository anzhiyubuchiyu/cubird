import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

void main() {
  late Directory root;
  late NotemarkDatabase database;
  late SqliteAssistantMemoryStore store;
  late SqliteAssistantMemoryModuleStore modules;
  setUp(() {
    root = createTempDataRoot();
    database = NotemarkDatabase.openSpace(p.join(root.path, 'space.db'));
    store = SqliteAssistantMemoryStore(database);
    modules = SqliteAssistantMemoryModuleStore(database);
  });
  tearDown(() {
    database.close();
    root.deleteSync(recursive: true);
  });
  Future<void> save(
    String id, {
    String text = 'Alpha 快照',
    String module = '项目/编辑器',
    String conversation = 'c1',
    String project = 'p1',
    String turn = 't1',
    AssistantMemoryKind kind = AssistantMemoryKind.fact,
    int created = 1,
  }) => store.write(
    AssistantMemoryRecord(
      id: id,
      conversationId: conversation,
      kind: kind,
      module: module,
      title: deriveMemoryTitle(text),
      summary: deriveMemorySummary(text),
      body: text,
      createdMs: created,
      projectId: project,
      turnId: turn,
    ),
  );

  test('记忆检索摘要按Unicode字符截取且保留命中位置', () async {
    await save(
      'emoji',
      text:
          '${List<String>.filled(100, '😀').join()}${List<String>.filled(59, 'a').join()}目标${List<String>.filled(200, '😀').join()}',
    );
    final AssistantMemorySearchMatch hit = (await store.searchMatches(
      query: '目标',
    )).single;
    expect(
      hit.snippet.runes.any((int rune) => rune >= 0xd800 && rune <= 0xdfff),
      isFalse,
    );
    expect(hit.snippet.runes.length, lessThanOrEqualTo(205));
  });

  test('跨字段大小写不敏感匹配并返回命中字段与索引 JSON', () async {
    await save('both');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: 'ALPHA 快照 编辑器',
    );
    expect(
      hits.map((AssistantMemorySearchMatch match) => match.record.id),
      <String>['both'],
    );
    expect(hits.single.matchedFields, containsAll(<String>['body', 'module']));
    expect(hits.single.toIndexJson().containsKey('body'), isFalse);
  });

  test('模块包含后代但不误匹配同名前缀，并应用项目和轮次排除', () async {
    await save('child');
    await save('prefix', module: '项目甲/编辑器');
    await save('project', project: 'p2');
    await save('running', turn: 'running');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: '',
      module: '项目',
      projectId: 'p1',
      excludeTurnId: 'running',
    );
    expect(hits.map((m) => m.record.id), <String>['child']);
    expect(
      await store.searchMatches(
        query: '',
        module: '项目',
        projectId: 'p1',
        excludeRecordIds: <String>{'child', 'running'},
      ),
      isEmpty,
    );
  });

  test('会话范围只返回本会话消息，不混入模块目录', () async {
    await modules.create(name: '项目', projectId: 'p1', nowMs: 10);
    await modules.create(name: '未引用模块', projectId: 'p1', nowMs: 20);
    await save('first');
    await save('other', conversation: 'c2');
    expect(
      (await store.searchMatches(
        query: '',
        conversationId: 'c1',
      )).map((m) => m.record.id),
      <String>['first'],
    );
    expect(
      await store.searchMatches(
        query: '',
        conversationId: 'c1',
        kinds: <AssistantMemoryKind>{AssistantMemoryKind.module},
      ),
      isEmpty,
    );
  });

  test('按最近时间排序与分页正常工作', () async {
    for (var i = 0; i < 60; i++) {
      await save(
        'r$i',
        created: i,
        module: i == 0 ? 'Alpha/编辑器' : '项目',
        text: 'Alpha',
      );
    }
    expect(
      (await store.searchMatches(query: 'alpha', order: 'recent', limit: 1))
          .single
          .record
          .id,
      'r59',
    );
    expect(
      (await store.searchMatches(
        query: 'alpha',
        order: 'recent',
        offset: 55,
        limit: 10,
      )).map((m) => m.record.id),
      <String>['r4', 'r3', 'r2', 'r1', 'r0'],
    );
    expect(await store.searchMatches(query: '', limit: 0), isEmpty);
  });

  test('类型过滤与直接读取保留归属元数据', () async {
    await save('request', kind: AssistantMemoryKind.preference);
    await save(
      'tool',
      kind: AssistantMemoryKind.decision,
      text:
          '${List<String>.filled(300, '字').join()}needle${List<String>.filled(300, '后').join()}',
    );
    final AssistantMemoryRecord original = (await store.read('tool'))!;
    await store.write(
      original.copyWith(module: '手动/目录', manualModule: true),
    );
    final AssistantMemoryRecord loaded = (await store.read('tool'))!;
    expect(loaded.manualModule, isTrue);
    expect(loaded.turnId, 't1');
    expect(loaded.projectId, 'p1');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: 'needle',
      kinds: <AssistantMemoryKind>{AssistantMemoryKind.decision},
    );
    expect(hits.single.record.id, 'tool');
    expect(await store.read('missing'), isNull);
  });

  test('中文子串 trigram 与短词匹配正常', () async {
    await save('theme', text: '用户偏好使用深色主题阅读', module: '', project: 'p1');
    final List<AssistantMemorySearchMatch> hits = await store.searchMatches(
      query: '深色主题',
      projectId: 'p1',
    );
    expect(hits.map((hit) => hit.record.id), contains('theme'));
  });

  test('限制记忆类型时不混入模块目录记录', () async {
    await save('m1');
    await modules.create(name: '笔记', projectId: 'p1', nowMs: 10);
    final List<AssistantMemorySearchMatch> matches = await store.searchMatches(
      query: '',
      kinds: AssistantMemoryKind.recordKinds,
    );
    expect(matches.map((m) => m.record.id), contains('m1'));
    expect(
      matches.where((m) => m.record.kind == AssistantMemoryKind.module),
      isEmpty,
    );
  });
}
