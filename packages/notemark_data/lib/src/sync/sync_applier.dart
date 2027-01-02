import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Row;

import '../database/database.dart';
import '../database/schema_space_content.dart';
import '../database/schema_sync.dart';
import '../knowledge/attachment_inventory.dart';
import 'sync_codec.dart';
import 'sync_state_store.dart';

/// 事务级变更应用结果。
class SyncApplyReport {
  const SyncApplyReport({
    required this.appliedCount,
    required this.affectedTables,
    required this.changedContentIds,
    required this.changedTodoIds,
    required this.changedMemoryIds,
    required this.backupPath,
  });

  final int appliedCount;
  final Set<String> affectedTables;
  final Set<String> changedContentIds;
  final Set<String> changedTodoIds;
  final Set<String> changedMemoryIds;
  final String? backupPath;
}

/// 将远端变更安全地写入本地空间库：
/// - `sync_apply_guard.active = 1` 抑制同步触发器回环；
/// - 临时删建待办活动触发器，防止远端合并产生假活动流水；
/// - `memories` 自引用外键两阶段回填；
/// - `tags.name`、`memory_entities`、`memory_pages` 唯一键归并重映射；
/// - 孤儿 `parent_id` 修复；
/// - 合入后局部重建 `file_usages` 与 `memory_fts*`。
class SyncApplier {
  SyncApplier({
    required this.database,
    required this.stateStore,
    required this.attachmentsDir,
    this.backupDir,
    this.maxBackups = 3,
  });

  final NotemarkDatabase database;
  final SyncStateStore stateStore;
  final String attachmentsDir;
  final String? backupDir;
  final int maxBackups;

  /// 在写入前创建滚动回滚点快照。
  Future<String?> createBackupSnapshot({required int nowMs}) async {
    final String? dirPath = backupDir;
    if (dirPath == null || dirPath.isEmpty) return null;
    final Directory dir = Directory(dirPath);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final String target = p.join(dir.path, 'pre-sync-$nowMs.sqlite');
    if (File(target).existsSync()) {
      File(target).deleteSync();
    }
    database.execute('VACUUM INTO ?', <Object?>[target]);
    await _pruneOldBackups(dir);
    return target;
  }

  /// 从回滚快照恢复关键表（仅限手动回滚，先保护现有库）。
  void restoreTablesFromBackup(String backupPath) {
    final File backupFile = File(backupPath);
    if (!backupFile.existsSync()) {
      throw SyncFailure('sync_backup_missing', '找不到回滚快照：$backupPath');
    }
    final NotemarkDatabase backupDb = NotemarkDatabase.open(backupPath);
    try {
      database.transaction(() {
        stateStore.setApplyGuardActive(true);
        _dropTodoActivityTriggers();
        try {
          for (final SyncTableSpec spec in allSpaceSyncTables.reversed) {
            if (!_tableExists(database, spec.table)) continue;
            database.execute('DELETE FROM ${spec.table}');
          }
          for (final SyncTableSpec spec in allSpaceSyncTables) {
            if (!_tableExists(database, spec.table) ||
                !_tableExists(backupDb, spec.table)) {
              continue;
            }
            final List<Map<String, Object?>> rows = _readAllRows(
              backupDb,
              spec.table,
            );
            for (final Map<String, Object?> row in rows) {
              final Map<String, Object?> sanitized = spec.selfRefColumns.isEmpty
                  ? row
                  : <String, Object?>{
                      ...row,
                      for (final String col in spec.selfRefColumns) col: null,
                    };
              _insertOrReplaceRow(spec.table, sanitized);
            }
            if (spec.selfRefColumns.isNotEmpty) {
              _restoreSelfRefs(spec, rows);
            }
          }
        } finally {
          _recreateTodoActivityTriggers();
          stateStore.setApplyGuardActive(false);
        }
      });
      _rebuildDerivedIndexes(
        affectedTables: allSpaceSyncTables.map((SyncTableSpec s) => s.table).toSet(),
      );
    } finally {
      backupDb.close();
    }
  }

  /// 批量应用已通过合并决策的远端操作。
  Future<SyncApplyReport> applyOps(
    List<SyncDecodedOp> ops, {
    required Map<String, String> fileIdToLocalPath,
    bool createBackup = false,
    required int nowMs,
  }) async {
    if (ops.isEmpty) {
      return const SyncApplyReport(
        appliedCount: 0,
        affectedTables: <String>{},
        changedContentIds: <String>{},
        changedTodoIds: <String>{},
        changedMemoryIds: <String>{},
        backupPath: null,
      );
    }
    final String? backupPath = createBackup
        ? await createBackupSnapshot(nowMs: nowMs)
        : null;

    final Map<String, int> tableOrder = <String, int>{
      for (int i = 0; i < allSpaceSyncTables.length; i++)
        allSpaceSyncTables[i].table: i,
    };

    final List<SyncDecodedOp> upserts =
        ops.where((SyncDecodedOp o) => !o.isDelete).toList()
          ..sort(
            (a, b) => (tableOrder[a.tableName] ?? 999).compareTo(
              tableOrder[b.tableName] ?? 999,
            ),
          );
    final List<SyncDecodedOp> deletes =
        ops.where((SyncDecodedOp o) => o.isDelete).toList()
          ..sort(
            (a, b) => (tableOrder[b.tableName] ?? 999).compareTo(
              tableOrder[a.tableName] ?? 999,
            ),
          );

    final Set<String> affectedTables = <String>{};
    final Set<String> changedContentIds = <String>{};
    final Set<String> changedTodoIds = <String>{};
    final Set<String> changedMemoryIds = <String>{};

    final Map<String, String> tagIdRemap = <String, String>{};
    final Map<String, String> memoryEntityRemap = <String, String>{};
    final List<({SyncTableSpec spec, Map<String, Object?> row})> deferredSelfRefs =
        <({SyncTableSpec spec, Map<String, Object?> row})>[];

    int applied = 0;
    database.transaction(() {
      stateStore.setApplyGuardActive(true);
      _dropTodoActivityTriggers();
      try {
        for (final SyncDecodedOp op in upserts) {
          final SyncTableSpec? spec = syncTableSpecOf(op.tableName);
          if (spec == null || op.row == null || !_tableExists(database, spec.table)) {
            continue;
          }
          final Map<String, Object?> restored = SyncCodec.restoreRowForInbound(
            tableName: spec.table,
            row: _applyIdRemap(
              spec.table,
              op.row!,
              tagIdRemap: tagIdRemap,
              memoryEntityRemap: memoryEntityRemap,
            ),
            fileIdToLocalPath: fileIdToLocalPath,
          );

          // 非主键唯一约束冲突归并。
          final String? existingUniqueId = _findUniqueConflictId(spec, restored);
          if (existingUniqueId != null &&
              existingUniqueId != '${restored[spec.primaryKeys.first] ?? ''}') {
            final String incomingId = '${restored[spec.primaryKeys.first] ?? ''}';
            if (spec.table == 'tags') {
              tagIdRemap[incomingId] = existingUniqueId;
              stateStore.saveVersion(
                SyncRowVersion(
                  tableName: op.tableName,
                  rowKey: op.rowKey,
                  hlc: op.hlc,
                  rowHash: op.rowHash,
                  deleted: false,
                ),
              );
              affectedTables.add(spec.table);
              applied++;
              continue;
            }
            if (spec.table == 'memory_entities') {
              memoryEntityRemap[incomingId] = existingUniqueId;
              stateStore.saveVersion(
                SyncRowVersion(
                  tableName: op.tableName,
                  rowKey: op.rowKey,
                  hlc: op.hlc,
                  rowHash: op.rowHash,
                  deleted: false,
                ),
              );
              affectedTables.add(spec.table);
              applied++;
              continue;
            }
            if (spec.table == 'memory_pages') {
              restored['id'] = existingUniqueId;
            }
          }

          final Map<String, Object?> filtered = _filterKnownColumns(
            spec.table,
            restored,
          );
          if (spec.selfRefColumns.isNotEmpty) {
            deferredSelfRefs.add((spec: spec, row: filtered));
            final Map<String, Object?> stageOne = <String, Object?>{
              ...filtered,
              for (final String col in spec.selfRefColumns) col: null,
            };
            _insertOrReplaceRow(spec.table, stageOne);
          } else {
            _insertOrReplaceRow(spec.table, filtered);
          }

          stateStore.saveVersion(
            SyncRowVersion(
              tableName: op.tableName,
              rowKey: op.rowKey,
              hlc: op.hlc,
              rowHash: op.rowHash,
              deleted: false,
            ),
          );
          affectedTables.add(spec.table);
          _recordChangedEntity(
            spec.table,
            filtered,
            changedContentIds: changedContentIds,
            changedTodoIds: changedTodoIds,
            changedMemoryIds: changedMemoryIds,
          );
          applied++;
        }

        // 第二阶段：回填 memories 自引用指针。
        for (final ({SyncTableSpec spec, Map<String, Object?> row}) item
            in deferredSelfRefs) {
          _restoreSelfRefs(item.spec, <Map<String, Object?>>[item.row]);
        }

        for (final SyncDecodedOp op in deletes) {
          final SyncTableSpec? spec = syncTableSpecOf(op.tableName);
          if (spec == null || !_tableExists(database, spec.table)) continue;
          _deleteByRowKey(spec, op.rowKey);
          stateStore.saveVersion(
            SyncRowVersion(
              tableName: op.tableName,
              rowKey: op.rowKey,
              hlc: op.hlc,
              rowHash: '',
              deleted: true,
            ),
          );
          affectedTables.add(spec.table);
          if (spec.table == 'content_rows' || spec.table == 'content_body_rows') {
            changedContentIds.add(op.rowKey);
          } else if (spec.table == 'todo_rows') {
            changedTodoIds.add(op.rowKey);
          } else if (spec.table == 'memories') {
            changedMemoryIds.add(op.rowKey);
          }
          applied++;
        }

        // 修补孤儿父级（父文件夹/父待办被另一端硬删或软删时提至根级）。
        if (affectedTables.contains('content_rows')) {
          _repairOrphanParents('content_rows');
        }
        if (affectedTables.contains('todo_rows')) {
          _repairOrphanParents('todo_rows');
        }
      } finally {
        _recreateTodoActivityTriggers();
        stateStore.setApplyGuardActive(false);
      }
    });

    _rebuildDerivedIndexes(affectedTables: affectedTables);

    return SyncApplyReport(
      appliedCount: applied,
      affectedTables: affectedTables,
      changedContentIds: changedContentIds,
      changedTodoIds: changedTodoIds,
      changedMemoryIds: changedMemoryIds,
      backupPath: backupPath,
    );
  }

  /// 创建正文冲突副本（保留本地正文，将远端正文保存为独立新条目）。
  String createContentConflictCopy({
    required String originalContentId,
    required Map<String, Object?> remoteBodyRow,
    required Map<String, String> fileIdToLocalPath,
    required String copyId,
    required String suffixLabel,
    required int nowMs,
  }) {
    final rows = database.select(
      'SELECT * FROM content_rows WHERE id = ?',
      <Object?>[originalContentId],
    );
    final String baseTitle =
        rows.isEmpty ? '冲突内容' : '${rows.first['title'] ?? '冲突内容'}';
    final String kind =
        rows.isEmpty ? 'note' : '${rows.first['kind'] ?? 'note'}';
    final String? parentId =
        rows.isEmpty ? null : rows.first['parent_id'] as String?;

    final Map<String, Object?> restoredBody = SyncCodec.restoreRowForInbound(
      tableName: 'content_body_rows',
      row: remoteBodyRow,
      fileIdToLocalPath: fileIdToLocalPath,
    );
    database.transaction(() {
      database.execute(
        'INSERT INTO content_rows(id, kind, title, parent_id, order_index, created_ms, updated_ms, metadata_json) '
        'VALUES (?, ?, ?, ?, 0, ?, ?, ?)',
        <Object?>[
          copyId,
          kind == 'folder' ? 'note' : kind,
          '$baseTitle（$suffixLabel）',
          parentId,
          nowMs,
          nowMs,
          '{}',
        ],
      );
      if (kind == 'document') {
        database.execute(
          'INSERT OR IGNORE INTO document_rows(id) VALUES (?)',
          <Object?>[copyId],
        );
      }
      database.execute(
        'INSERT INTO content_body_rows(content_id, body, format, updated_ms) '
        'VALUES (?, ?, ?, ?)',
        <Object?>[
          copyId,
          restoredBody['body'] ?? '',
          restoredBody['format'] ?? 'markdown',
          nowMs,
        ],
      );
    });
    return copyId;
  }

  /// 读取本地某行并转为规范化键值映射。
  Map<String, Object?>? readLocalRow(String tableName, String rowKey) {
    final SyncTableSpec? spec = syncTableSpecOf(tableName);
    if (spec == null || !_tableExists(database, tableName)) return null;
    final List<Object?> keyValues = _decodeRowKey(spec, rowKey);
    if (keyValues.length != spec.primaryKeys.length) return null;
    final String where = spec.primaryKeys.map((String k) => '"$k" = ?').join(' AND ');
    final rows = database.select(
      'SELECT * FROM $tableName WHERE $where',
      keyValues,
    );
    if (rows.isEmpty) return null;
    final Row row = rows.first;
    return <String, Object?>{for (final String col in row.keys) col: row[col]};
  }

  Map<String, Object?> _applyIdRemap(
    String tableName,
    Map<String, Object?> row, {
    required Map<String, String> tagIdRemap,
    required Map<String, String> memoryEntityRemap,
  }) {
    if (tableName == 'entity_tags') {
      final String? tagId = row['tag_id'] as String?;
      if (tagId != null && tagIdRemap.containsKey(tagId)) {
        return <String, Object?>{...row, 'tag_id': tagIdRemap[tagId]};
      }
    }
    if (tableName == 'memory_entity_links') {
      final String? entityId = row['entity_id'] as String?;
      if (entityId != null && memoryEntityRemap.containsKey(entityId)) {
        return <String, Object?>{...row, 'entity_id': memoryEntityRemap[entityId]};
      }
    }
    return row;
  }

  String? _findUniqueConflictId(
    SyncTableSpec spec,
    Map<String, Object?> row,
  ) {
    for (final List<String> group in spec.uniqueKeyGroups) {
      if (!group.every((String col) => row.containsKey(col))) continue;
      final String where = group.map((String col) => '"$col" = ?').join(' AND ');
      final List<Object?> params = <Object?>[
        for (final String col in group) row[col],
      ];
      final rows = database.select(
        'SELECT ${spec.primaryKeys.first} FROM ${spec.table} WHERE $where',
        params,
      );
      if (rows.isNotEmpty) {
        return '${rows.first.columnAt(0)}';
      }
    }
    return null;
  }

  void _restoreSelfRefs(
    SyncTableSpec spec,
    List<Map<String, Object?>> rows,
  ) {
    final String pk = spec.primaryKeys.first;
    for (final Map<String, Object?> row in rows) {
      final Object? id = row[pk];
      if (id == null) continue;
      for (final String col in spec.selfRefColumns) {
        final Object? target = row[col];
        if (target == null) continue;
        final bool exists = database
            .select('SELECT 1 FROM ${spec.table} WHERE "$pk" = ?', <Object?>[target])
            .isNotEmpty;
        if (exists) {
          database.execute(
            'UPDATE ${spec.table} SET "$col" = ? WHERE "$pk" = ?',
            <Object?>[target, id],
          );
        }
      }
    }
  }

  void _deleteByRowKey(SyncTableSpec spec, String rowKey) {
    final List<Object?> values = _decodeRowKey(spec, rowKey);
    if (values.length != spec.primaryKeys.length) return;
    final String where =
        spec.primaryKeys.map((String col) => '"$col" = ?').join(' AND ');
    database.execute('DELETE FROM ${spec.table} WHERE $where', values);
  }

  List<Object?> _decodeRowKey(SyncTableSpec spec, String rowKey) {
    if (spec.primaryKeys.length == 1) {
      return <Object?>[rowKey];
    }
    try {
      final Object? decoded = jsonDecode(rowKey);
      if (decoded is List) return decoded.cast<Object?>();
    } on FormatException {
      // 无效复合键直接忽略。
    }
    return const <Object?>[];
  }

  void _repairOrphanParents(String tableName) {
    database.execute(
      'UPDATE $tableName SET parent_id = NULL '
      'WHERE deleted_at IS NULL AND parent_id IS NOT NULL AND NOT EXISTS ('
      '  SELECT 1 FROM $tableName p WHERE p.id = $tableName.parent_id AND p.deleted_at IS NULL'
      ')',
    );
  }

  void _insertOrReplaceRow(String tableName, Map<String, Object?> row) {
    if (row.isEmpty) return;
    final List<String> cols = row.keys.toList();
    final String colList = cols.map((String c) => '"$c"').join(',');
    final String placeholders = List<String>.filled(cols.length, '?').join(',');
    database.execute(
      'INSERT OR REPLACE INTO $tableName($colList) VALUES ($placeholders)',
      <Object?>[for (final String col in cols) row[col]],
    );
  }

  Map<String, Object?> _filterKnownColumns(
    String tableName,
    Map<String, Object?> row,
  ) {
    final Set<String> cols = database
        .select('PRAGMA table_info($tableName)')
        .map((Row r) => r['name'] as String)
        .toSet();
    return <String, Object?>{
      for (final MapEntry<String, Object?> e in row.entries)
        if (cols.contains(e.key)) e.key: e.value,
    };
  }

  bool _tableExists(NotemarkDatabase db, String tableName) => db
      .select(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        <Object?>[tableName],
      )
      .isNotEmpty;

  List<Map<String, Object?>> _readAllRows(NotemarkDatabase db, String table) {
    final rows = db.select('SELECT * FROM $table');
    return <Map<String, Object?>>[
      for (final Row row in rows)
        <String, Object?>{for (final String k in row.keys) k: row[k]},
    ];
  }

  void _dropTodoActivityTriggers() {
    database.execute('DROP TRIGGER IF EXISTS todo_created_activity');
    database.execute('DROP TRIGGER IF EXISTS todo_updated_activity');
  }

  void _recreateTodoActivityTriggers() {
    if (!_tableExists(database, 'todo_rows')) return;
    for (final String statement in spaceContentSchema) {
      if (statement.contains('todo_created_activity') ||
          statement.contains('todo_updated_activity')) {
        database.execute(statement);
      }
    }
  }

  void _rebuildDerivedIndexes({required Set<String> affectedTables}) {
    final bool needsAttachmentScan = affectedTables.any(
      (String t) =>
          t == 'file_objects' ||
          t == 'content_rows' ||
          t == 'content_body_rows' ||
          t == 'document_rows' ||
          t == 'task_node_files',
    );
    if (needsAttachmentScan && _tableExists(database, 'file_objects')) {
      AttachmentInventory(database).scan(repairIndex: true);
    }

    final bool needsMemoryFts = affectedTables.any(
      (String t) =>
          t == 'memories' ||
          t == 'memory_entities' ||
          t == 'memory_entity_links' ||
          t == 'memory_object_refs',
    );
    if (needsMemoryFts && _tableExists(database, 'memory_fts')) {
      database.execute('DELETE FROM memory_fts');
      database.execute('DELETE FROM memory_fts_trigram');
      database.execute(
        'INSERT INTO memory_fts(rowid, title, summary, body, module_path, entities_text, refs_text) '
        'SELECT id, title, summary, body, module_path, entities_text, refs_text FROM memory_fts_src',
      );
      database.execute(
        'INSERT INTO memory_fts_trigram(rowid, title, summary, body, module_path, entities_text, refs_text) '
        'SELECT id, title, summary, body, module_path, entities_text, refs_text FROM memory_fts_src',
      );
    }
  }

  void _recordChangedEntity(
    String tableName,
    Map<String, Object?> row, {
    required Set<String> changedContentIds,
    required Set<String> changedTodoIds,
    required Set<String> changedMemoryIds,
  }) {
    switch (tableName) {
      case 'content_rows':
      case 'document_rows':
        final Object? id = row['id'];
        if (id is String) changedContentIds.add(id);
      case 'content_body_rows':
        final Object? id = row['content_id'];
        if (id is String) changedContentIds.add(id);
      case 'todo_rows':
        final Object? id = row['id'];
        if (id is String) changedTodoIds.add(id);
      case 'memories':
        final Object? id = row['id'];
        if (id is String) changedMemoryIds.add(id);
    }
  }

  Future<void> _pruneOldBackups(Directory dir) async {
    final List<File> backups = dir
        .listSync()
        .whereType<File>()
        .where((File f) => p.basename(f.path).startsWith('pre-sync-'))
        .toList()
      ..sort((File a, File b) => b.path.compareTo(a.path));
    for (int i = maxBackups; i < backups.length; i++) {
      try {
        await backups[i].delete();
      } on FileSystemException {
        // 清理失败不影响同步结果。
      }
    }
  }
}
