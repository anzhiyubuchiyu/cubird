import 'package:notemark_core/notemark_core.dart';

/// 空间级同步表的元数据定义。
class SyncTableSpec {
  const SyncTableSpec({
    required this.table,
    required this.domain,
    required this.primaryKeys,
    this.uniqueKeyGroups = const <List<String>>[],
    this.selfRefColumns = const <String>[],
  });

  final String table;
  final SyncDomain domain;
  final List<String> primaryKeys;

  /// 非主键唯一约束列组，合并时用于归并重映射。
  final List<List<String>> uniqueKeyGroups;

  /// 自引用外键列，合入时需两阶段写入。
  final List<String> selfRefColumns;

  String rowKeyFromRow(Map<String, Object?> row) {
    if (primaryKeys.length == 1) {
      return '${row[primaryKeys.single] ?? ''}';
    }
    final List<String> parts = <String>[
      for (final String key in primaryKeys) _encodeKeyPart(row[key]),
    ];
    return '[${parts.join(',')}]';
  }

  String sqlKeyExpr(String prefix) {
    if (primaryKeys.length == 1) {
      return '$prefix.${primaryKeys.single}';
    }
    final String args = primaryKeys.map((String k) => '$prefix.$k').join(',');
    return 'json_array($args)';
  }

  static String _encodeKeyPart(Object? value) {
    if (value == null) return 'null';
    if (value is num) return '$value';
    final String escaped = value
        .toString()
        .replaceAll('\\', '\\\\')
        .replaceAll('"', '\\"');
    return '"$escaped"';
  }
}

/// 家族 A 同步表（按外键插入拓扑序排列）。
const List<SyncTableSpec> spaceContentSyncTables = <SyncTableSpec>[
  SyncTableSpec(
    table: 'content_rows',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['id'],
  ),
  SyncTableSpec(
    table: 'document_rows',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['id'],
  ),
  SyncTableSpec(
    table: 'content_body_rows',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['content_id'],
  ),
  SyncTableSpec(
    table: 'todo_rows',
    domain: SyncDomain.todos,
    primaryKeys: <String>['id'],
  ),
  SyncTableSpec(
    table: 'tags',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['id'],
    uniqueKeyGroups: <List<String>>[
      <String>['name'],
    ],
  ),
  SyncTableSpec(
    table: 'entity_tags',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['entity_id', 'tag_id'],
  ),
  SyncTableSpec(
    table: 'links',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['source_id', 'target_id', 'kind'],
  ),
  SyncTableSpec(
    table: 'link_sets',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['id'],
  ),
  SyncTableSpec(
    table: 'link_set_members',
    domain: SyncDomain.knowledge,
    primaryKeys: <String>['set_id', 'content_id'],
  ),
  SyncTableSpec(
    table: 'file_objects',
    domain: SyncDomain.attachments,
    primaryKeys: <String>['id'],
  ),
  SyncTableSpec(
    table: 'task_node_notes',
    domain: SyncDomain.todos,
    primaryKeys: <String>['task_node_id', 'note_id'],
  ),
  SyncTableSpec(
    table: 'task_node_links',
    domain: SyncDomain.todos,
    primaryKeys: <String>['task_node_id', 'link_id'],
  ),
  SyncTableSpec(
    table: 'task_node_files',
    domain: SyncDomain.todos,
    primaryKeys: <String>['task_node_id', 'file_id'],
  ),
  SyncTableSpec(
    table: 'task_node_issues',
    domain: SyncDomain.todos,
    primaryKeys: <String>['id'],
  ),
];

/// 家族 B 中纳入空间同步的表（排除 AI 会话与项目/团队协作）。
const List<SyncTableSpec> spaceServiceSyncTables = <SyncTableSpec>[
  SyncTableSpec(
    table: 'learning_objects',
    domain: SyncDomain.learning,
    primaryKeys: <String>['kind', 'id'],
  ),
  SyncTableSpec(
    table: 'memories',
    domain: SyncDomain.memories,
    primaryKeys: <String>['id'],
    selfRefColumns: <String>['supersedes_id', 'superseded_by_id'],
  ),
  SyncTableSpec(
    table: 'memory_entities',
    domain: SyncDomain.memories,
    primaryKeys: <String>['id'],
    uniqueKeyGroups: <List<String>>[
      <String>['project_id', 'canonical_key'],
    ],
  ),
  SyncTableSpec(
    table: 'memory_entity_links',
    domain: SyncDomain.memories,
    primaryKeys: <String>['memory_id', 'entity_id'],
  ),
  SyncTableSpec(
    table: 'memory_object_refs',
    domain: SyncDomain.memories,
    primaryKeys: <String>['memory_id', 'ref_id'],
  ),
  SyncTableSpec(
    table: 'memory_edges',
    domain: SyncDomain.memories,
    primaryKeys: <String>['from_id', 'to_id', 'relation'],
  ),
  SyncTableSpec(
    table: 'memory_pages',
    domain: SyncDomain.memories,
    primaryKeys: <String>['id'],
    uniqueKeyGroups: <List<String>>[
      <String>['project_id', 'slug'],
    ],
  ),
  SyncTableSpec(
    table: 'memory_proposals',
    domain: SyncDomain.memories,
    primaryKeys: <String>['id'],
  ),
];

/// 空间级同步全部 22 张表（按拓扑序）。
const List<SyncTableSpec> allSpaceSyncTables = <SyncTableSpec>[
  ...spaceContentSyncTables,
  ...spaceServiceSyncTables,
];

SyncTableSpec? syncTableSpecOf(String tableName) {
  for (final SyncTableSpec spec in allSpaceSyncTables) {
    if (spec.table == tableName) return spec;
  }
  return null;
}

/// 同步元数据表（空间库与全局同步状态库共用）。
const List<String> syncMetadataSchema = <String>[
  '''
CREATE TABLE IF NOT EXISTS sync_apply_guard (
  id INTEGER PRIMARY KEY CHECK(id = 1),
  active INTEGER NOT NULL DEFAULT 0 CHECK(active IN (0, 1)),
  capture_enabled INTEGER NOT NULL DEFAULT 0 CHECK(capture_enabled IN (0, 1))
)''',
  'INSERT OR IGNORE INTO sync_apply_guard(id, active, capture_enabled) VALUES (1, 0, 0)',
  '''
CREATE TABLE IF NOT EXISTS sync_meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS sync_outbox (
  table_name TEXT NOT NULL,
  row_key TEXT NOT NULL,
  op TEXT NOT NULL CHECK(op IN ('upsert', 'delete')),
  hlc TEXT NOT NULL,
  client_op_id TEXT NOT NULL,
  local_seq INTEGER NOT NULL,
  PRIMARY KEY (table_name, row_key)
)''',
  '''
CREATE INDEX IF NOT EXISTS sync_outbox_seq_idx
  ON sync_outbox(local_seq)''',
  '''
CREATE TABLE IF NOT EXISTS sync_row_versions (
  table_name TEXT NOT NULL,
  row_key TEXT NOT NULL,
  hlc TEXT NOT NULL,
  row_hash TEXT NOT NULL,
  deleted INTEGER NOT NULL DEFAULT 0 CHECK(deleted IN (0, 1)),
  PRIMARY KEY (table_name, row_key)
)''',
  '''
CREATE TABLE IF NOT EXISTS sync_conflicts (
  id TEXT PRIMARY KEY,
  table_name TEXT NOT NULL,
  row_key TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('update_update', 'delete_update', 'update_delete', 'unique_key', 'dirty_editor')),
  local_hlc TEXT NOT NULL,
  remote_hlc TEXT NOT NULL,
  local_payload TEXT,
  remote_payload TEXT,
  created_ms INTEGER NOT NULL,
  resolved_ms INTEGER
)''',
  '''
CREATE INDEX IF NOT EXISTS sync_conflicts_open_idx
  ON sync_conflicts(resolved_ms, created_ms DESC)''',
  '''
CREATE TABLE IF NOT EXISTS sync_blob_queue (
  sha256 TEXT PRIMARY KEY,
  file_id TEXT NOT NULL,
  direction TEXT NOT NULL CHECK(direction IN ('upload', 'download')),
  state TEXT NOT NULL CHECK(state IN ('pending', 'in_progress', 'done', 'failed')),
  retry_count INTEGER NOT NULL DEFAULT 0,
  last_error TEXT,
  updated_ms INTEGER NOT NULL
)''',
];

List<String> _triggersFor(SyncTableSpec spec) {
  final String table = spec.table;
  final String newKey = spec.sqlKeyExpr('NEW');
  final String oldKey = spec.sqlKeyExpr('OLD');
  const String guard =
      'WHEN (SELECT active = 0 AND capture_enabled = 1 FROM sync_apply_guard WHERE id = 1)';

  String body(String keyExpr, String op) =>
      '''
BEGIN
  INSERT INTO sync_outbox(table_name, row_key, op, hlc, client_op_id, local_seq)
  VALUES (
    '$table',
    $keyExpr,
    '$op',
    '',
    lower(hex(randomblob(16))),
    COALESCE((SELECT MAX(local_seq) FROM sync_outbox), 0) + 1
  )
  ON CONFLICT(table_name, row_key) DO UPDATE SET
    op = '$op',
    hlc = '',
    client_op_id = excluded.client_op_id,
    local_seq = excluded.local_seq;
END''';

  return <String>[
    'CREATE TRIGGER IF NOT EXISTS sync_${table}_ai AFTER INSERT ON $table $guard ${body(newKey, 'upsert')}',
    'CREATE TRIGGER IF NOT EXISTS sync_${table}_au AFTER UPDATE ON $table $guard ${body(newKey, 'upsert')}',
    'CREATE TRIGGER IF NOT EXISTS sync_${table}_ad AFTER DELETE ON $table $guard ${body(oldKey, 'delete')}',
  ];
}

/// 家族 A 表的同步触发器 DDL。
final List<String> spaceContentSyncTriggers = <String>[
  for (final SyncTableSpec spec in spaceContentSyncTables)
    ..._triggersFor(spec),
];

/// 家族 B 同步表的触发器 DDL。
final List<String> spaceServiceSyncTriggers = <String>[
  for (final SyncTableSpec spec in spaceServiceSyncTables)
    ..._triggersFor(spec),
];
