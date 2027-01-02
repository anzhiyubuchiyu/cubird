import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';
import 'package:sqlite3/sqlite3.dart' show Row;

import '../database/database.dart';

/// 待推送变更队列条目。
class SyncOutboxEntry {
  const SyncOutboxEntry({
    required this.tableName,
    required this.rowKey,
    required this.op,
    required this.hlc,
    required this.clientOpId,
    required this.localSeq,
  });

  final String tableName;
  final String rowKey;
  final String op;
  final String hlc;
  final String clientOpId;
  final int localSeq;

  bool get isDelete => op == 'delete';
}

/// 基线行版本记录。
class SyncRowVersion {
  const SyncRowVersion({
    required this.tableName,
    required this.rowKey,
    required this.hlc,
    required this.rowHash,
    required this.deleted,
  });

  final String tableName;
  final String rowKey;
  final String hlc;
  final String rowHash;
  final bool deleted;
}

/// 同步元数据与队列读写（空间库与全局同步状态库共用）。
class SyncStateStore {
  SyncStateStore(this.database);

  final NotemarkDatabase database;

  static const String metaDeviceId = 'device_id';
  static const String metaScopeId = 'scope_id';
  static const String metaCursor = 'cursor_json';
  static const String metaLastHlc = 'last_hlc';
  static const String metaLastSyncMs = 'last_sync_ms';
  static const String metaSeeded = 'seeded';

  String? readMeta(String key) {
    final rows = database.select(
      'SELECT value FROM sync_meta WHERE key = ?',
      <Object?>[key],
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  void writeMeta(String key, String value) {
    database.execute(
      'INSERT INTO sync_meta(key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      <Object?>[key, value],
    );
  }

  String ensureDeviceId(String Function() newId) {
    final String? existing = readMeta(metaDeviceId);
    if (existing != null && existing.isNotEmpty) return existing;
    final String created = newId();
    writeMeta(metaDeviceId, created);
    return created;
  }

  SyncCursor readCursor() {
    final String? raw = readMeta(metaCursor);
    if (raw == null || raw.isEmpty) return SyncCursor.initial;
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return SyncCursor.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on FormatException {
      // 游标损坏时从头补拉（幂等合并）。
    }
    return SyncCursor.initial;
  }

  void writeCursor(SyncCursor cursor) {
    writeMeta(metaCursor, jsonEncode(cursor.toJson()));
  }

  bool get isCaptureEnabled {
    final rows = database.select(
      'SELECT capture_enabled FROM sync_apply_guard WHERE id = 1',
    );
    if (rows.isEmpty) return false;
    return (rows.first['capture_enabled'] as int? ?? 0) == 1;
  }

  void setCaptureEnabled(bool enabled) {
    database.execute(
      'UPDATE sync_apply_guard SET capture_enabled = ? WHERE id = 1',
      <Object?>[enabled ? 1 : 0],
    );
  }

  void setApplyGuardActive(bool active) {
    database.execute(
      'UPDATE sync_apply_guard SET active = ? WHERE id = 1',
      <Object?>[active ? 1 : 0],
    );
  }

  List<SyncOutboxEntry> listOutbox({int limit = 500}) {
    final rows = database.select(
      'SELECT table_name, row_key, op, hlc, client_op_id, local_seq '
      'FROM sync_outbox ORDER BY local_seq ASC LIMIT ?',
      <Object?>[limit],
    );
    return <SyncOutboxEntry>[
      for (final Row row in rows)
        SyncOutboxEntry(
          tableName: row['table_name'] as String,
          rowKey: row['row_key'] as String,
          op: row['op'] as String,
          hlc: row['hlc'] as String,
          clientOpId: row['client_op_id'] as String,
          localSeq: row['local_seq'] as int,
        ),
    ];
  }

  int countOutbox() {
    final rows = database.select('SELECT COUNT(*) FROM sync_outbox');
    return rows.isEmpty ? 0 : (rows.first.columnAt(0) as int? ?? 0);
  }

  SyncOutboxEntry? findOutbox(String tableName, String rowKey) {
    final rows = database.select(
      'SELECT table_name, row_key, op, hlc, client_op_id, local_seq '
      'FROM sync_outbox WHERE table_name = ? AND row_key = ?',
      <Object?>[tableName, rowKey],
    );
    if (rows.isEmpty) return null;
    final Row row = rows.first;
    return SyncOutboxEntry(
      tableName: row['table_name'] as String,
      rowKey: row['row_key'] as String,
      op: row['op'] as String,
      hlc: row['hlc'] as String,
      clientOpId: row['client_op_id'] as String,
      localSeq: row['local_seq'] as int,
    );
  }

  void upsertOutbox(SyncOutboxEntry entry) {
    database.execute(
      'INSERT INTO sync_outbox(table_name, row_key, op, hlc, client_op_id, local_seq) '
      'VALUES (?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(table_name, row_key) DO UPDATE SET '
      'op = excluded.op, hlc = excluded.hlc, client_op_id = excluded.client_op_id, local_seq = excluded.local_seq',
      <Object?>[
        entry.tableName,
        entry.rowKey,
        entry.op,
        entry.hlc,
        entry.clientOpId,
        entry.localSeq,
      ],
    );
  }

  void stampOutboxHlc(
    String tableName,
    String rowKey,
    String hlc,
    String clientOpId,
  ) {
    database.execute(
      'UPDATE sync_outbox SET hlc = ?, client_op_id = ? '
      'WHERE table_name = ? AND row_key = ?',
      <Object?>[hlc, clientOpId, tableName, rowKey],
    );
  }

  /// 仅当 `client_op_id` 仍匹配时移除 outbox 项，避免误删推送期间产生的新编辑。
  void removeOutboxIfMatches(String tableName, String rowKey, String clientOpId) {
    database.execute(
      'DELETE FROM sync_outbox WHERE table_name = ? AND row_key = ? AND client_op_id = ?',
      <Object?>[tableName, rowKey, clientOpId],
    );
  }

  int nextLocalSeq() {
    final rows = database.select('SELECT COALESCE(MAX(local_seq), 0) FROM sync_outbox');
    return (rows.first.columnAt(0) as int? ?? 0) + 1;
  }

  SyncRowVersion? findVersion(String tableName, String rowKey) {
    final rows = database.select(
      'SELECT table_name, row_key, hlc, row_hash, deleted '
      'FROM sync_row_versions WHERE table_name = ? AND row_key = ?',
      <Object?>[tableName, rowKey],
    );
    if (rows.isEmpty) return null;
    final Row row = rows.first;
    return SyncRowVersion(
      tableName: row['table_name'] as String,
      rowKey: row['row_key'] as String,
      hlc: row['hlc'] as String,
      rowHash: row['row_hash'] as String,
      deleted: (row['deleted'] as int? ?? 0) == 1,
    );
  }

  void saveVersion(SyncRowVersion version) {
    database.execute(
      'INSERT INTO sync_row_versions(table_name, row_key, hlc, row_hash, deleted) '
      'VALUES (?, ?, ?, ?, ?) '
      'ON CONFLICT(table_name, row_key) DO UPDATE SET '
      'hlc = excluded.hlc, row_hash = excluded.row_hash, deleted = excluded.deleted',
      <Object?>[
        version.tableName,
        version.rowKey,
        version.hlc,
        version.rowHash,
        version.deleted ? 1 : 0,
      ],
    );
  }

  void recordConflict(SyncConflictRecord conflict) {
    database.execute(
      'INSERT INTO sync_conflicts(id, table_name, row_key, kind, local_hlc, remote_hlc, '
      'local_payload, remote_payload, created_ms, resolved_ms) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'local_hlc = excluded.local_hlc, remote_hlc = excluded.remote_hlc, '
      'local_payload = excluded.local_payload, remote_payload = excluded.remote_payload, '
      'resolved_ms = excluded.resolved_ms',
      <Object?>[
        conflict.id,
        conflict.tableName,
        conflict.rowKey,
        conflict.kind.wireName,
        conflict.localHlc,
        conflict.remoteHlc,
        conflict.localPayload,
        conflict.remotePayload,
        conflict.createdMs,
        conflict.resolvedMs,
      ],
    );
  }

  List<SyncConflictRecord> listOpenConflicts() {
    final rows = database.select(
      'SELECT * FROM sync_conflicts WHERE resolved_ms IS NULL ORDER BY created_ms DESC',
    );
    return <SyncConflictRecord>[
      for (final Row row in rows) _conflictFromRow(row),
    ];
  }

  SyncConflictRecord? findConflict(String id) {
    final rows = database.select(
      'SELECT * FROM sync_conflicts WHERE id = ?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _conflictFromRow(rows.first);
  }

  void markConflictResolved(String id, int resolvedMs) {
    database.execute(
      'UPDATE sync_conflicts SET resolved_ms = ? WHERE id = ?',
      <Object?>[resolvedMs, id],
    );
  }

  int countOpenConflicts() {
    final rows = database.select(
      'SELECT COUNT(*) FROM sync_conflicts WHERE resolved_ms IS NULL',
    );
    return rows.isEmpty ? 0 : (rows.first.columnAt(0) as int? ?? 0);
  }

  void enqueueBlob({
    required String sha256,
    required String fileId,
    required String direction,
    required int nowMs,
    String state = 'pending',
    String? lastError,
  }) {
    database.execute(
      'INSERT INTO sync_blob_queue(sha256, file_id, direction, state, retry_count, last_error, updated_ms) '
      'VALUES (?, ?, ?, ?, 0, ?, ?) '
      'ON CONFLICT(sha256) DO UPDATE SET '
      'file_id = excluded.file_id, direction = excluded.direction, state = excluded.state, '
      'last_error = excluded.last_error, updated_ms = excluded.updated_ms',
      <Object?>[sha256, fileId, direction, state, lastError, nowMs],
    );
  }

  void markBlobState(
    String sha256, {
    required String state,
    required int nowMs,
    String? error,
    bool bumpRetry = false,
  }) {
    database.execute(
      'UPDATE sync_blob_queue SET state = ?, last_error = ?, '
      'retry_count = retry_count + ?, updated_ms = ? WHERE sha256 = ?',
      <Object?>[state, error, bumpRetry ? 1 : 0, nowMs, sha256],
    );
  }

  List<Map<String, Object?>> listPendingBlobs({String? direction}) {
    final rows = direction == null
        ? database.select(
            "SELECT * FROM sync_blob_queue WHERE state IN ('pending', 'failed') ORDER BY updated_ms ASC",
          )
        : database.select(
            "SELECT * FROM sync_blob_queue WHERE direction = ? AND state IN ('pending', 'failed') ORDER BY updated_ms ASC",
            <Object?>[direction],
          );
    return <Map<String, Object?>>[
      for (final Row row in rows)
        <String, Object?>{for (final String k in row.keys) k: row[k]},
    ];
  }

  SyncConflictRecord _conflictFromRow(Row row) => SyncConflictRecord(
    id: row['id'] as String,
    tableName: row['table_name'] as String,
    rowKey: row['row_key'] as String,
    kind: SyncConflictKind.fromWire(row['kind'] as String?),
    localHlc: row['local_hlc'] as String,
    remoteHlc: row['remote_hlc'] as String,
    localPayload: row['local_payload'] as String?,
    remotePayload: row['remote_payload'] as String?,
    createdMs: row['created_ms'] as int,
    resolvedMs: row['resolved_ms'] as int?,
  );
}
