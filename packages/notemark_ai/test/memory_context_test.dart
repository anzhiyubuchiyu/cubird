import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AssistantMemoryRecord _rec(
  String id,
  String body, {
  AssistantMemoryKind kind = AssistantMemoryKind.decision,
  bool pinned = false,
  AssistantMemoryStatus status = AssistantMemoryStatus.active,
  List<String> refs = const <String>[],
  List<AssistantMemoryObjectRef> refEntries = const <AssistantMemoryObjectRef>[],
}) => AssistantMemoryRecord(
  id: id,
  kind: kind,
  title: deriveMemoryTitle(body),
  summary: deriveMemorySummary(body),
  body: body,
  createdMs: DateTime(2026, 12, 20).millisecondsSinceEpoch,
  pinned: pinned,
  status: status,
  objectRefs: refs,
  objectRefEntries: refEntries,
);

void main() {
  test('buildSessionPrefix 包含置顶约束、活文档概览与全局偏好', () {
    final result = AssistantMemoryContext.buildSessionPrefix(
      pinnedRecords: <AssistantMemoryRecord>[
        _rec('m1', '禁止修改旧 auth 接口', kind: AssistantMemoryKind.constraint, pinned: true),
      ],
      projectPages: const <AssistantMemoryPage>[
        AssistantMemoryPage(
          id: 'p1',
          projectId: 'proj',
          slug: 'overview',
          title: '项目概览',
          summary: '本地桌面知识库，使用 SQLite WAL。',
          updatedMs: 1,
        ),
      ],
      globalPreferences: <AssistantMemoryRecord>[
        _rec('g1', '回答默认使用中文', kind: AssistantMemoryKind.preference),
      ],
    );
    expect(result.text, contains('[Pinned Project Constraints | Data]'));
    expect(result.text, contains('[Project Memory Overview | Call memory_pages for full text]'));
    expect(result.text, contains('[Cross-Project Preferences | Data]'));
    expect(result.ids, containsAll(<String>['m1', 'g1']));
  });

  test('buildTurnIndex 输出 L0 紧凑索引并遵守预算上限', () {
    final matches = <AssistantMemorySearchMatch>[
      AssistantMemorySearchMatch(
        record: _rec(
          'mem_01',
          '会话存储坚持单 SQLite 文件 WAL 模式',
          refs: const <String>['code:lib/persist/session.dart'],
        ),
        score: 0.9,
      ),
      AssistantMemorySearchMatch(
        record: _rec(
          'mem_02',
          '冲突记录',
          kind: AssistantMemoryKind.constraint,
          status: AssistantMemoryStatus.conflicted,
        ),
        score: 0.8,
        conflictIds: const <String>['mem_01'],
      ),
    ];
    final built = AssistantMemoryContext.buildTurnIndex(
      matches,
      maxRecords: 8,
      maxCharacters: 900,
    );
    expect(built.text, contains('[Relevant Historical Memories | L0 Index | Call memory_get for details]'));
    expect(built.text, contains('refs:lib/persist/session.dart'));
    expect(built.text, contains('conflicted!'));
    expect(built.ids, equals(<String>['mem_01', 'mem_02']));
  });

  test('buildFileAwareHint 标注 stale 状态', () {
    final built = AssistantMemoryContext.buildFileAwareHint(
      'code:lib/a.dart',
      <AssistantMemoryRecord>[
        _rec(
          'm3',
          '保留兼容参数',
          refEntries: const <AssistantMemoryObjectRef>[
            AssistantMemoryObjectRef(
              refId: 'code:lib/a.dart',
              kind: AssistantMemoryRefKind.code,
              state: AssistantMemoryRefState.stale,
            ),
          ],
        ),
      ],
    );
    expect(built.text, contains('stale!'));
    expect(built.text, contains('code:lib/a.dart'));
  });
}
