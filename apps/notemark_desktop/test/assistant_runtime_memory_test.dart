import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:notemark_desktop/features/assistant/assistant_tools.dart';

class _StubStorage implements SecureStoragePort {
  final Map<String, String> _data = <String, String>{};
  @override
  Future<void> delete(String key) async => _data.remove(key);
  @override
  Future<String?> read(String key) async => _data[key];
  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

void main() {
  late Directory root;
  late NotemarkV2PathsImpl paths;

  setUp(() {
    root = Directory.systemTemp.createTempSync('notemark_runtime_mem_');
    paths = NotemarkV2PathsImpl(root.path);
    NotemarkDatabase.openSpace(paths.databaseFile('s1')).close();
  });

  tearDown(() {
    try {
      if (root.existsSync()) root.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放偶有滞后。
    }
  });

  Future<Map<String, dynamic>> callTool(
    DesktopToolExecutor tools, {
    required String name,
    required Map<String, dynamic> args,
    String callId = 'call-1',
  }) async {
    final String raw = await tools.execute(
      AssistantToolCall(
        id: callId,
        name: name,
        argumentsJson: jsonEncode(args),
      ),
    );
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  DesktopToolExecutor executor({
    bool allowRuntimeMemory = false,
    bool allowWrites = false,
    String? memoryConversationId,
    AssistantPermissionMode mode = AssistantPermissionMode.readonly,
    Set<String> disabledToolNames = const <String>{},
    void Function()? onMemoryChanged,
  }) => DesktopToolExecutor(
    paths: paths,
    spaceId: 's1',
    conversationId: 'c1',
    memoryConversationId: memoryConversationId,
    turnId: 'turn-1',
    projectId: 'p1',
    allowWrites: allowWrites,
    allowRuntimeMemory: allowRuntimeMemory,
    mode: mode,
    disabledToolNames: disabledToolNames,
    onMemoryChanged: onMemoryChanged,
    clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
  );

  Future<List<AssistantMemoryRecord>> allMemories() async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      return await SqliteAssistantMemoryStore(
        database,
      ).listAll(includeSuperseded: true);
    } finally {
      database.close();
    }
  }

  Future<AssistantMemoryRecord?> readMemory(String id) async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    try {
      return await SqliteAssistantMemoryStore(database).read(id);
    } finally {
      database.close();
    }
  }

  test('工具元数据：memory_save / memory_revise 为变更类', () {
    expect(desktopToolSpecsByName['memory_save']!.mutating, isTrue);
    expect(desktopToolSpecsByName['memory_revise']!.mutating, isTrue);
  });

  test('主模型主动保存：写入 SQLite、可回查、出现在图谱', () async {
    var changed = 0;
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      onMemoryChanged: () => changed++,
    );
    final Map<String, dynamic> result = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{
        'kind': 'preference',
        'body': '用户偏好使用中文交流',
        'entities': <String>['中文'],
      },
    );
    expect(result['kind'], 'preference');
    expect(result['body'], '用户偏好使用中文交流');
    expect(result['projectId'], 'p1');
    expect(result['turnId'], 'turn-1');
    expect(result['conversationId'], 'c1');
    expect(changed, 1);

    final AssistantMemoryRecord? saved = await readMemory(
      result['id'] as String,
    );
    expect(saved, isNotNull);
    expect(saved!.entities, <String>['中文']);

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final List<AssistantMemorySearchMatch> matches =
        await SqliteAssistantMemoryStore(
          database,
        ).searchMatches(query: '中文', projectId: 'p1');
    database.close();
    expect(
      matches.map((AssistantMemorySearchMatch m) => m.record.id),
      contains(saved.id),
    );
  });

  test('同 call 重试不重复写入，也不覆盖已有的人工归属', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> first = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '第一次写入'},
      callId: 'call/retry:1',
    );
    final Map<String, dynamic> retry = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'decision', 'body': '重试覆盖内容'},
      callId: 'call/retry:1',
    );
    expect(retry['id'], first['id']);
    expect(retry['body'], '第一次写入');

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryStore(database).write(
      AssistantMemoryRecord(
        id: first['id'] as String,
        conversationId: 'c1',
        kind: AssistantMemoryKind.fact,
        module: '人工/目录',
        title: '第一次写入',
        body: '第一次写入',
        createdMs: 1000,
        manualModule: true,
        projectId: 'p1',
        turnId: 'turn-1',
      ),
    );
    database.close();
    await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '再次重试'},
      callId: 'call/retry:1',
    );
    final AssistantMemoryRecord? after = await readMemory(
      first['id'] as String,
    );
    expect(after!.module, '人工/目录');
    expect(after.manualModule, isTrue);
  });

  test('子代理写入绑定自己的子会话，修订模块不改写绑定', () async {
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      allowWrites: true,
      mode: AssistantPermissionMode.acceptEdits,
      memoryConversationId: 'c1--sub--sub-1',
    );
    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '子代理写入的记忆'},
      callId: 'sub-write',
    );
    expect(saved['conversationId'], 'c1--sub--sub-1');

    final Map<String, dynamic> moved = await callTool(
      tools,
      name: 'memory_revise',
      args: <String, dynamic>{
        'action': 'correct',
        'id': saved['id'],
        'module': '研发/新模块',
      },
    );
    expect(moved['module'], '研发/新模块');
    expect(moved['conversationId'], 'c1--sub--sub-1');

    final AssistantMemoryRecord? persisted = await readMemory(
      saved['id'] as String,
    );
    expect(persisted!.module, '研发/新模块');
    expect(persisted.conversationId, 'c1--sub--sub-1');
  });

  test('会话所属模块在未传 module 时沿用，且必须存在于本项目模块', () async {
    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    await SqliteAssistantMemoryModuleStore(
      database,
    ).create(name: '研发', nowMs: 1, projectId: 'p1');
    database.close();

    final DesktopToolExecutor withSessionModule = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-1',
      projectId: 'p1',
      memoryModule: '研发',
      allowRuntimeMemory: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final Map<String, dynamic> inherited = await callTool(
      withSessionModule,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '没有显式 module'},
    );
    expect(inherited['module'], '研发');
    expect(inherited['moduleNote'], contains('会话所属模块'));

    final DesktopToolExecutor withStaleModule = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-2',
      projectId: 'p1',
      memoryModule: '研发/不存在',
      allowRuntimeMemory: true,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final Map<String, dynamic> stale = await callTool(
      withStaleModule,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '会话模块已失效'},
      callId: 'call-2',
    );
    expect(stale['module'], '');
    expect(stale['moduleNote'], contains('不在本项目模块清单中'));
  });

  test('关闭或禁用时拒绝写入', () async {
    final DesktopToolExecutor off = executor(allowRuntimeMemory: false);
    final String denied = await off.execute(
      const AssistantToolCall(
        id: 'c1',
        name: 'memory_save',
        argumentsJson: '{"kind":"fact","body":"不应写入"}',
      ),
    );
    expect(denied, contains('未授权'));

    final DesktopToolExecutor disabled = executor(
      allowRuntimeMemory: true,
      disabledToolNames: <String>{'memory_save'},
    );
    final String disabledResult = await disabled.execute(
      const AssistantToolCall(
        id: 'c2',
        name: 'memory_save',
        argumentsJson: '{"kind":"fact","body":"不应写入"}',
      ),
    );
    expect(disabledResult, contains('禁用'));
    expect(await allMemories(), isEmpty);
  });

  test('文档写权限只读时仍可保存运行时记忆，但文档写入仍被拒绝', () async {
    final DesktopToolExecutor tools = executor(
      allowRuntimeMemory: true,
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final Map<String, dynamic> memory = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '只读模式下的运行时记忆'},
    );
    expect(memory['body'], '只读模式下的运行时记忆');

    final String docWrite = await tools.execute(
      const AssistantToolCall(
        id: 'doc',
        name: 'create_note',
        argumentsJson: '{"title":"不应创建","body":"x"}',
      ),
    );
    expect(docWrite, contains('未授权'));
  });

  test('只读子代理执行器拒绝运行时记忆写入', () async {
    final DesktopToolExecutor subAgentExecutor = DesktopToolExecutor(
      paths: paths,
      spaceId: 's1',
      conversationId: 'c1',
      turnId: 'turn-1',
      projectId: 'p1',
      allowWrites: false,
      mode: AssistantPermissionMode.readonly,
    );
    final String denied = await subAgentExecutor.execute(
      const AssistantToolCall(
        id: 'sub',
        name: 'memory_save',
        argumentsJson: '{"kind":"fact","body":"子代理不应写入"}',
      ),
    );
    expect(denied, contains('未授权'));
    expect(await allMemories(), isEmpty);
  });

  test('写入的记忆出现在 AssistantService 图谱快照', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{
        'kind': 'decision',
        'body': '决定使用本地 SQLite 作为记忆存储',
        'entities': <String>['SQLite'],
      },
      callId: 'graph-visible',
    );
    final AssistantService service = AssistantService(
      paths: paths,
      secureStorage: _StubStorage(),
    );
    final AssistantMemoryGraphSnapshot graph = await service
        .memoryGraphSnapshot('s1', conversationId: 'c1', projectId: 'p1');
    expect(
      graph.nodes
          .where((AssistantMemoryGraphNode node) => node.record != null)
          .map((AssistantMemoryGraphNode node) => node.id),
      contains('memory:${saved['id']}'),
    );
  });

  test('本轮新记忆不作为历史证据重新注入，且按项目隔离', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final Map<String, dynamic> mine = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{'kind': 'fact', 'body': '本轮新写入的部署偏好'},
      callId: 'current-turn',
    );
    expect(mine['turnId'], 'turn-1');

    final NotemarkDatabase database = NotemarkDatabase.openSpace(
      paths.databaseFile('s1'),
    );
    final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
      database,
    );
    final List<AssistantMemorySearchMatch> injected = await store.searchMatches(
      query: '部署偏好',
      excludeTurnId: 'turn-1',
      projectId: 'p1',
    );
    expect(injected, isEmpty);
    final List<AssistantMemorySearchMatch> sameProject = await store
        .searchMatches(query: '部署偏好', projectId: 'p1');
    expect(
      sameProject.map((AssistantMemorySearchMatch m) => m.record.id),
      contains(mine['id']),
    );
    final List<AssistantMemorySearchMatch> otherProject = await store
        .searchMatches(query: '部署偏好', projectId: 'p2');
    expect(otherProject, isEmpty);
    database.close();
  });

  test('输入校验：kind/body 非法与超长实体被拒绝或裁剪', () async {
    final DesktopToolExecutor tools = executor(allowRuntimeMemory: true);
    final String badKind = await tools.execute(
      const AssistantToolCall(
        id: 'bad-kind',
        name: 'memory_save',
        argumentsJson: '{"kind":"module","body":"x"}',
      ),
    );
    expect(badKind, contains('kind'));
    final String emptyBody = await tools.execute(
      const AssistantToolCall(
        id: 'empty',
        name: 'memory_save',
        argumentsJson: '{"kind":"fact","body":"  "}',
      ),
    );
    expect(emptyBody, contains('body'));

    final Map<String, dynamic> saved = await callTool(
      tools,
      name: 'memory_save',
      args: <String, dynamic>{
        'kind': 'fact',
        'body': '合法文本',
        'entities': <String>['a' * 100, 'b' * 3],
      },
      callId: 'long-entity',
    );
    final AssistantMemoryRecord? record = await readMemory(
      saved['id'] as String,
    );
    expect(record!.entities.length, 2);
    expect(record.entities.first.runes.length, 64);
  });
}
