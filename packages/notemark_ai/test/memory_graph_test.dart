import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

AssistantMemoryRecord _record(
  String id,
  String body, {
  String projectId = 'p1',
  String module = '',
  AssistantMemoryKind kind = AssistantMemoryKind.decision,
  AssistantMemoryStatus status = AssistantMemoryStatus.active,
  List<String> entities = const <String>[],
  List<String> refs = const <String>[],
}) => AssistantMemoryRecord(
  id: id,
  projectId: projectId,
  module: module,
  kind: kind,
  title: deriveMemoryTitle(body),
  body: body,
  status: status,
  createdMs: 1000,
  entities: entities,
  objectRefs: refs,
);

void main() {
  test('无模块树时按代码顶级目录自动聚簇，并生成共现与演化边', () {
    final snapshot = AssistantMemoryGraphSnapshot.fromRecords(
      modules: const <AssistantMemoryModule>[],
      records: <AssistantMemoryRecord>[
        _record(
          'a',
          '使用 SQLite WAL',
          entities: const <String>['SQLite', 'WAL'],
          refs: const <String>['code:packages/data/db.dart'],
        ),
        _record(
          'b',
          '改用新索引策略',
          status: AssistantMemoryStatus.superseded,
        ),
      ],
      extraEdges: const <AssistantMemoryGraphEdge>[
        AssistantMemoryGraphEdge(
          'memory:a',
          'memory:b',
          MemoryEdgeRelations.supersedes,
        ),
      ],
    );
    expect(
      snapshot.nodes.any((n) => n.kind == 'module' && n.title == 'packages'),
      isTrue,
    );
    expect(snapshot.edges.any((e) => e.relation == '共现'), isTrue);
    expect(snapshot.edges.any((e) => e.relation == '取代'), isTrue);

    final activeOnly = snapshot.scope(projectId: 'p1');
    expect(activeOnly.nodes.any((n) => n.id == 'memory:b'), isFalse);
    expect(activeOnly.nodes.any((n) => n.id == 'project:p1'), isTrue);

    final withHistory = snapshot.scope(projectId: 'p1', includeSuperseded: true);
    expect(withHistory.nodes.any((n) => n.id == 'memory:b'), isTrue);
  });
}
