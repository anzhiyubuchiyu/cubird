import 'memory.dart';

/// 记忆图谱中的跨来源关系名称。
const String assistantMemoryModuleObjectRelation = '模块归类';
const String assistantMemoryObjectReferenceRelation = '对象引用';

/// 图谱中的节点：项目、模块、记忆、实体与项目认知对象。
class AssistantMemoryGraphNode {
  const AssistantMemoryGraphNode({
    required this.id,
    required this.title,
    required this.kind,
    this.module = '',
    this.conversationId = '',
    this.projectId = '',
    this.executing = false,
    this.record,
  });

  final String id;
  final String title;
  final String kind;
  final String module;
  final String conversationId;
  final String projectId;
  final bool executing;
  final AssistantMemoryRecord? record;
}

class AssistantMemoryGraphEdge {
  const AssistantMemoryGraphEdge(this.from, this.to, this.relation);
  final String from;
  final String to;
  final String relation;
}

class AssistantActiveTurn {
  const AssistantActiveTurn({
    required this.id,
    required this.conversationId,
    required this.projectId,
    required this.module,
  });
  final String id;
  final String conversationId;
  final String projectId;
  final String module;
}

/// 全局/未关联项目记忆在图谱视图下的合成项目根 id。
const String unattributedMemoryProjectId = 'default';

String _projectNodeId(String projectId) => 'project:$projectId';

String _moduleNodeId(String projectId, String modulePath) =>
    projectId.isEmpty ? 'module:$modulePath' : 'module:$projectId/$modulePath';

const String _unclassifiedModuleName = '未分类';

String _unclassifiedModuleNodeId(String projectId) =>
    _moduleNodeId(projectId, _unclassifiedModuleName);

String _unattributedNodeId(String id) {
  const String prefix = 'module:';
  if (!id.startsWith(prefix)) return id;
  final String rest = id.substring(prefix.length);
  if (rest.startsWith('$unattributedMemoryProjectId/')) return id;
  return '$prefix$unattributedMemoryProjectId/$rest';
}

String _objectNodeId(String objectId) => 'object:$objectId';

String _projectTitle(Map<String, String> projectNames, String projectId) {
  final String name = (projectNames[projectId] ?? '').trim();
  return name.isEmpty ? projectId : name;
}

AssistantMemoryGraphNode _projectNode(
  String projectId,
  Map<String, String> projectNames,
) => AssistantMemoryGraphNode(
  id: _projectNodeId(projectId),
  title: _projectTitle(projectNames, projectId),
  kind: 'project',
  projectId: projectId,
);

AssistantMemoryGraphNode _unclassifiedNode(String projectId) =>
    AssistantMemoryGraphNode(
      id: _unclassifiedModuleNodeId(projectId),
      title: _unclassifiedModuleName,
      kind: 'module',
      projectId: projectId,
    );

bool _turnCoversModule(
  List<AssistantActiveTurn> turns,
  String projectId,
  String modulePath,
) => turns.any((AssistantActiveTurn turn) {
  if (turn.projectId != projectId) return false;
  final String module = normalizeMemoryModulePath(turn.module);
  return module == modulePath || module.startsWith('$modulePath/');
});

/// 从 `code:` 路径推导冷启动自动聚簇名（仅在记忆未归入模块且未初始化模块树时使用）。
String _autoGroupName(AssistantMemoryRecord record) {
  for (final String ref in record.objectRefs) {
    if (!ref.startsWith('code:')) continue;
    final String path = ref.substring(5);
    final List<String> parts = path.split('/');
    if (parts.length > 1) return parts.first;
    if (parts.isNotEmpty && parts.first.isNotEmpty) return parts.first;
  }
  return record.kind.label;
}

/// 记忆关系图谱快照：项目—模块—记忆—实体—认知对象，以及取代/矛盾/佐证/共现关系。
class AssistantMemoryGraphSnapshot {
  const AssistantMemoryGraphSnapshot({
    this.nodes = const <AssistantMemoryGraphNode>[],
    this.edges = const <AssistantMemoryGraphEdge>[],
    this.projects = const <String>{},
    this.projectNames = const <String, String>{},
    this._activeTurns = const <AssistantActiveTurn>[],
  });

  final List<AssistantMemoryGraphNode> nodes;
  final List<AssistantMemoryGraphEdge> edges;
  final Set<String> projects;
  final Map<String, String> projectNames;
  final List<AssistantActiveTurn> _activeTurns;

  AssistantMemoryGraphSnapshot withProjectNames(Map<String, String> names) {
    if (names.isEmpty) return this;
    final Map<String, String> merged = <String, String>{
      ...projectNames,
      ...names,
    };
    return AssistantMemoryGraphSnapshot(
      nodes: <AssistantMemoryGraphNode>[
        for (final AssistantMemoryGraphNode node in nodes)
          if (node.kind == 'project')
            AssistantMemoryGraphNode(
              id: node.id,
              title: _projectTitle(merged, node.projectId),
              kind: node.kind,
              projectId: node.projectId,
              executing: node.executing,
            )
          else
            node,
      ],
      edges: edges,
      projects: projects,
      projectNames: Map<String, String>.unmodifiable(merged),
      activeTurns: _activeTurns,
    );
  }

  /// 按会话、项目与历史状态筛选。
  AssistantMemoryGraphSnapshot scope({
    String? conversationId,
    String? projectId,
    bool includeSuperseded = false,
  }) {
    final bool unattributed = projectId == unattributedMemoryProjectId;
    bool isUnattributed(String id) =>
        id.isEmpty || id == unattributedMemoryProjectId;
    final List<AssistantActiveTurn> turns = <AssistantActiveTurn>[
      for (final AssistantActiveTurn turn in _activeTurns)
        if ((conversationId == null || turn.conversationId == conversationId) &&
            (projectId == null ||
                (unattributed
                    ? isUnattributed(turn.projectId)
                    : turn.projectId == projectId)))
          turn,
    ];
    bool keepsRecord(AssistantMemoryRecord record) {
      if (!includeSuperseded &&
          (record.status == AssistantMemoryStatus.superseded ||
              record.status == AssistantMemoryStatus.archived)) {
        return false;
      }
      if (conversationId != null && record.conversationId != conversationId) {
        return false;
      }
      if (projectId == null) return true;
      return unattributed
          ? isUnattributed(record.projectId)
          : record.projectId == projectId;
    }

    final Set<String> memoryIds = <String>{
      for (final AssistantMemoryGraphNode node in nodes)
        if (node.record case final AssistantMemoryRecord record)
          if (keepsRecord(record)) node.id,
    };
    final Set<String> projectIds = <String>{
      if (projectId != null && projectId.isNotEmpty) projectId,
      if (!unattributed)
        for (final AssistantMemoryGraphNode node in nodes)
          if (node.record case final AssistantMemoryRecord record)
            if (keepsRecord(record) && record.projectId.isNotEmpty)
              record.projectId,
      if (!unattributed)
        for (final AssistantActiveTurn turn in turns)
          if (turn.projectId.isNotEmpty) turn.projectId,
    };
    final Set<String> entityIds = <String>{
      for (final AssistantMemoryGraphEdge edge in edges)
        if (edge.relation == '提及' &&
            memoryIds.contains(edge.to) &&
            edge.from.startsWith('entity:'))
          edge.from,
    };
    final Map<String, AssistantMemoryGraphNode> kept =
        <String, AssistantMemoryGraphNode>{};
    for (final AssistantMemoryGraphNode node in nodes) {
      final bool keep = switch (node.kind) {
        'memory' ||
        'fact' ||
        'preference' ||
        'decision' ||
        'lesson' ||
        'constraint' ||
        'handoff' => memoryIds.contains(node.id),
        'entity' => entityIds.contains(node.id),
        'project' => projectIds.contains(node.projectId),
        _ =>
          unattributed
              ? isUnattributed(node.projectId)
              : projectId == null || projectId.isEmpty
              ? node.projectId.isEmpty || projectIds.contains(node.projectId)
              : projectIds.contains(node.projectId),
      };
      if (!keep) continue;
      final String id = unattributed ? _unattributedNodeId(node.id) : node.id;
      final String nodeProject = unattributed && node.projectId.isEmpty
          ? unattributedMemoryProjectId
          : node.projectId;
      kept[id] = node.kind == 'module' && node.module.isNotEmpty
          ? AssistantMemoryGraphNode(
              id: id,
              title: node.title,
              kind: node.kind,
              module: node.module,
              conversationId: node.conversationId,
              projectId: nodeProject,
              executing: _turnCoversModule(turns, nodeProject, node.module),
            )
          : nodeProject == node.projectId && id == node.id
          ? node
          : AssistantMemoryGraphNode(
              id: id,
              title: node.title,
              kind: node.kind,
              module: node.module,
              conversationId: node.conversationId,
              projectId: nodeProject,
              executing: node.executing,
              record: node.record,
            );
    }
    final Map<String, AssistantMemoryGraphEdge> scopedEdges =
        <String, AssistantMemoryGraphEdge>{};
    void keepEdge(AssistantMemoryGraphEdge edge) {
      scopedEdges.putIfAbsent(
        '${edge.from}|${edge.to}|${edge.relation}',
        () => edge,
      );
    }

    for (final AssistantMemoryGraphEdge edge in edges) {
      final String from = unattributed
          ? _unattributedNodeId(edge.from)
          : edge.from;
      final String to = unattributed ? _unattributedNodeId(edge.to) : edge.to;
      if (kept.containsKey(from) && kept.containsKey(to)) {
        keepEdge(
          from == edge.from && to == edge.to
              ? edge
              : AssistantMemoryGraphEdge(from, to, edge.relation),
        );
      }
    }
    for (final String id in projectIds) {
      final String projectKey = _projectNodeId(id);
      kept.putIfAbsent(projectKey, () => _projectNode(id, projectNames));
      final String unclassifiedId = _unclassifiedModuleNodeId(id);
      final bool hasUnclassified = scopedEdges.values.any(
        (AssistantMemoryGraphEdge e) => e.from == unclassifiedId,
      );
      if (hasUnclassified || kept.containsKey(unclassifiedId)) {
        kept.putIfAbsent(unclassifiedId, () => _unclassifiedNode(id));
        keepEdge(AssistantMemoryGraphEdge(projectKey, unclassifiedId, '项目归属'));
      }
    }
    if (unattributed) {
      final String unclassifiedId = _unclassifiedModuleNodeId(
        unattributedMemoryProjectId,
      );
      final Set<String> owned = <String>{
        for (final AssistantMemoryGraphEdge edge in scopedEdges.values)
          if (edge.relation == '记忆归属' || edge.relation == '手动归属') edge.to,
      };
      for (final AssistantMemoryGraphNode node in kept.values.toList()) {
        final AssistantMemoryRecord? record = node.record;
        if (record == null || owned.contains(node.id)) continue;
        final String moduleId = record.module.isEmpty
            ? unclassifiedId
            : _unattributedNodeId(_moduleNodeId('', record.module));
        final String owner = kept.containsKey(moduleId)
            ? moduleId
            : unclassifiedId;
        if (owner == unclassifiedId && !kept.containsKey(unclassifiedId)) {
          kept[unclassifiedId] = _unclassifiedNode(unattributedMemoryProjectId);
          keepEdge(
            AssistantMemoryGraphEdge(
              _projectNodeId(unattributedMemoryProjectId),
              unclassifiedId,
              '项目归属',
            ),
          );
        }
        keepEdge(
          AssistantMemoryGraphEdge(
            owner,
            node.id,
            record.manualModule ? '手动归属' : '记忆归属',
          ),
        );
      }
    }
    return AssistantMemoryGraphSnapshot(
      nodes: kept.values.toList(),
      edges: scopedEdges.values.toList(),
      projects: projects,
      projectNames: projectNames,
      activeTurns: turns,
    );
  }

  /// 仅保留当前有活跃回合覆盖的节点与对应边。
  AssistantMemoryGraphSnapshot executingOnly() {
    final Set<String> ids = <String>{
      for (final AssistantMemoryGraphNode node in nodes)
        if (node.executing) node.id,
    };
    return AssistantMemoryGraphSnapshot(
      nodes: nodes
          .where((AssistantMemoryGraphNode node) => ids.contains(node.id))
          .toList(),
      edges: edges
          .where(
            (AssistantMemoryGraphEdge edge) =>
                ids.contains(edge.from) && ids.contains(edge.to),
          )
          .toList(),
      projects: projects,
      projectNames: projectNames,
      activeTurns: _activeTurns,
    );
  }

  /// 由模块目录、记忆记录、显式关系边与活跃回合构建完整图谱快照。
  factory AssistantMemoryGraphSnapshot.fromRecords({
    required List<AssistantMemoryModule> modules,
    required List<AssistantMemoryRecord> records,
    List<AssistantMemoryGraphEdge> extraEdges =
        const <AssistantMemoryGraphEdge>[],
    List<AssistantActiveTurn> activeTurns = const <AssistantActiveTurn>[],
    bool includeEmptyModules = true,
    Map<String, String> projectNames = const <String, String>{},
  }) {
    final Map<String, AssistantMemoryGraphNode> nodes =
        <String, AssistantMemoryGraphNode>{};
    final Map<String, AssistantMemoryGraphEdge> edges =
        <String, AssistantMemoryGraphEdge>{};
    final Set<String> projects = <String>{
      for (final AssistantMemoryRecord record in records)
        if (record.projectId.isNotEmpty) record.projectId,
      for (final AssistantActiveTurn turn in activeTurns)
        if (turn.projectId.isNotEmpty) turn.projectId,
      for (final AssistantMemoryModule module in modules)
        if (includeEmptyModules && module.projectId.isNotEmpty)
          module.projectId,
    };
    final List<String> orderedProjects = projects.toList()..sort();

    void edge(String from, String to, String relation) {
      edges['$from|$to|$relation'] = AssistantMemoryGraphEdge(
        from,
        to,
        relation,
      );
    }

    for (final String projectId in orderedProjects) {
      final AssistantMemoryGraphNode project = _projectNode(
        projectId,
        projectNames,
      );
      nodes[project.id] = project;
    }

    final Map<String, Set<String>> treePaths = <String, Set<String>>{};
    void addModule(String projectId, String path) {
      final String normalized = normalizeMemoryModulePath(path);
      if (normalized.isEmpty) return;
      final Set<String> known = treePaths[projectId] ??= <String>{};
      final List<String> parts = normalized.split('/');
      var parent = '';
      for (final String part in parts) {
        final String full = parent.isEmpty ? part : '$parent/$part';
        final String id = _moduleNodeId(projectId, full);
        known.add(full);
        nodes.putIfAbsent(
          id,
          () => AssistantMemoryGraphNode(
            id: id,
            title: part,
            kind: 'module',
            module: full,
            projectId: projectId,
            executing: _turnCoversModule(activeTurns, projectId, full),
          ),
        );
        if (parent.isEmpty) {
          if (projectId.isNotEmpty) {
            edge(_projectNodeId(projectId), id, '项目归属');
          }
        } else {
          edge(_moduleNodeId(projectId, parent), id, '模块层级');
        }
        parent = full;
      }
    }

    if (includeEmptyModules) {
      for (final AssistantMemoryModule module in modules) {
        if (module.projectId.isEmpty) {
          if (orderedProjects.isEmpty) addModule('', module.name);
          continue;
        }
        addModule(module.projectId, module.name);
      }
    }
    for (final AssistantActiveTurn turn in activeTurns) {
      if (turn.projectId.isNotEmpty) {
        addModule(turn.projectId, turn.module);
      } else if (orderedProjects.isEmpty) {
        addModule('', turn.module);
      }
    }

    for (final AssistantMemoryModule module in modules) {
      if (module.projectId.isEmpty || module.name.isEmpty) continue;
      final String moduleId = _moduleNodeId(module.projectId, module.name);
      if (!nodes.containsKey(moduleId)) continue;
      for (final String raw in module.objectRefs) {
        final String objectId = raw.trim();
        if (!isProjectFileRef(objectId)) continue;
        final String target = _objectNodeId(objectId);
        nodes.putIfAbsent(
          target,
          () => AssistantMemoryGraphNode(
            id: target,
            title: objectId,
            kind: 'object',
            projectId: module.projectId,
          ),
        );
        edge(moduleId, target, assistantMemoryModuleObjectRelation);
      }
    }

    final Map<String, String> entityTitles = <String, String>{};
    final Map<String, Set<String>> memoryEntities = <String, Set<String>>{};
    for (final AssistantMemoryRecord record in records) {
      if (record.kind == AssistantMemoryKind.module) continue;
      final String module = normalizeMemoryModulePath(record.module);
      final String id = 'memory:${record.id}';
      nodes[id] = AssistantMemoryGraphNode(
        id: id,
        title: truncateMemoryRunes(record.title, 50),
        kind: record.kind.wireName,
        module: module,
        conversationId: record.conversationId,
        projectId: record.projectId,
        record: record,
      );
      if (record.projectId.isNotEmpty) {
        final Set<String> known =
            treePaths[record.projectId] ?? const <String>{};
        final String owner;
        if (module.isNotEmpty && known.contains(module)) {
          owner = _moduleNodeId(record.projectId, module);
        } else if (known.isEmpty) {
          // 冷启动无模块清单时，按顶级目录或记忆类型自动聚簇。
          final String autoGroup = _autoGroupName(record);
          final String autoId = _moduleNodeId(record.projectId, autoGroup);
          nodes.putIfAbsent(
            autoId,
            () => AssistantMemoryGraphNode(
              id: autoId,
              title: autoGroup,
              kind: 'module',
              module: autoGroup,
              projectId: record.projectId,
            ),
          );
          edge(_projectNodeId(record.projectId), autoId, '项目归属');
          owner = autoId;
        } else {
          final String unclassifiedId = _unclassifiedModuleNodeId(
            record.projectId,
          );
          nodes.putIfAbsent(
            unclassifiedId,
            () => _unclassifiedNode(record.projectId),
          );
          edge(_projectNodeId(record.projectId), unclassifiedId, '项目归属');
          owner = unclassifiedId;
        }
        edge(owner, id, record.manualModule ? '手动归属' : '记忆归属');
        for (final String raw in record.objectRefs) {
          final String objectId = raw.trim();
          if (!isValidObjectRef(objectId)) continue;
          final String target = _objectNodeId(objectId);
          nodes.putIfAbsent(
            target,
            () => AssistantMemoryGraphNode(
              id: target,
              title: objectId,
              kind: 'object',
              projectId: record.projectId,
            ),
          );
          edge(id, target, assistantMemoryObjectReferenceRelation);
        }
      }
      final Set<String> entityKeys = <String>{};
      for (final String raw in record.entities) {
        final String name = raw.trim();
        if (name.isEmpty) continue;
        final String key = name.toLowerCase();
        entityTitles.putIfAbsent(key, () => name);
        entityKeys.add(key);
      }
      memoryEntities[id] = entityKeys;
    }

    for (final MapEntry<String, String> entry in entityTitles.entries) {
      nodes['entity:${entry.key}'] = AssistantMemoryGraphNode(
        id: 'entity:${entry.key}',
        title: entry.value,
        kind: 'entity',
      );
    }
    for (final MapEntry<String, Set<String>> entry in memoryEntities.entries) {
      final List<String> keys = entry.value.toList()..sort();
      for (final String key in keys) {
        edge('entity:$key', entry.key, '提及');
      }
      for (var left = 0; left < keys.length; left++) {
        for (var right = left + 1; right < keys.length; right++) {
          edge('entity:${keys[left]}', 'entity:${keys[right]}', '共现');
        }
      }
    }

    // 显式演化/冲突/佐证边（如 supersedes / contradicts / supports / relates_to）。
    for (final AssistantMemoryGraphEdge extra in extraEdges) {
      if (!nodes.containsKey(extra.from) || !nodes.containsKey(extra.to)) {
        continue;
      }
      final String label = switch (extra.relation) {
        MemoryEdgeRelations.supersedes => '取代',
        MemoryEdgeRelations.contradicts => '矛盾',
        MemoryEdgeRelations.supports => '佐证',
        MemoryEdgeRelations.derivedFrom => '源自',
        MemoryEdgeRelations.relatesTo => '关联',
        MemoryEdgeRelations.coOccurs => '共现',
        MemoryEdgeRelations.mentions => '提及',
        MemoryEdgeRelations.aboutObject => assistantMemoryObjectReferenceRelation,
        _ => extra.relation,
      };
      edge(extra.from, extra.to, label);
    }

    return AssistantMemoryGraphSnapshot(
      nodes: nodes.values.toList(),
      edges: edges.values.toList(),
      projects: projects,
      projectNames: Map<String, String>.unmodifiable(projectNames),
      activeTurns: List<AssistantActiveTurn>.unmodifiable(activeTurns),
    );
  }
}
