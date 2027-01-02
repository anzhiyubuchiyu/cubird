import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';
import 'package:sqlite3/sqlite3.dart' show Row;

import '../database/database.dart';

/// 同步服务端档案与绑定仓储（复用 `user-settings.db` 的 `user_settings_records` 表）。
///
/// 敏感凭据（Token / Secret / 密码 / E2EE 口令）不落此处，由宿主写入 `SecureStoragePort`。
class SqliteSyncProfileRepository implements SyncProfileRepository {
  SqliteSyncProfileRepository(this._database);

  final NotemarkDatabase _database;

  static const String _serverKind = 'sync_server';
  static const String _spaceBindingKind = 'sync_binding';
  static const String _globalBindingKind = 'sync_global_binding';
  static const String _globalBindingId = 'global';

  @override
  Future<List<SyncServerProfile>> listServers() async {
    final rows = _database.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? ORDER BY ordinal ASC, sequence ASC',
      <Object?>[_serverKind],
    );
    return <SyncServerProfile>[
      for (final Row row in rows)
        SyncServerProfile.fromJson(_decodeMap(row['payload'])),
    ];
  }

  @override
  Future<void> saveServer(SyncServerProfile profile) async {
    final String payload = jsonEncode(profile.toJson());
    _upsertRecord(_serverKind, profile.id, profile.name, payload);
  }

  @override
  Future<void> deleteServer(String serverId) async {
    _database.execute(
      'DELETE FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_serverKind, serverId],
    );
  }

  @override
  Future<SyncSpaceBinding?> loadSpaceBinding(String localSpaceId) async {
    final rows = _database.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_spaceBindingKind, localSpaceId],
    );
    if (rows.isEmpty) return null;
    return SyncSpaceBinding.fromJson(_decodeMap(rows.first['payload']));
  }

  @override
  Future<List<SyncSpaceBinding>> listSpaceBindings() async {
    final rows = _database.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? ORDER BY ordinal ASC, sequence ASC',
      <Object?>[_spaceBindingKind],
    );
    return <SyncSpaceBinding>[
      for (final Row row in rows)
        SyncSpaceBinding.fromJson(_decodeMap(row['payload'])),
    ];
  }

  @override
  Future<void> saveSpaceBinding(SyncSpaceBinding binding) async {
    final String payload = jsonEncode(binding.toJson());
    _upsertRecord(
      _spaceBindingKind,
      binding.localSpaceId,
      binding.localSpaceId,
      payload,
    );
  }

  @override
  Future<void> deleteSpaceBinding(String localSpaceId) async {
    _database.execute(
      'DELETE FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_spaceBindingKind, localSpaceId],
    );
  }

  @override
  Future<SyncGlobalBinding?> loadGlobalBinding() async {
    final rows = _database.select(
      'SELECT payload FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_globalBindingKind, _globalBindingId],
    );
    if (rows.isEmpty) return null;
    return SyncGlobalBinding.fromJson(_decodeMap(rows.first['payload']));
  }

  @override
  Future<void> saveGlobalBinding(SyncGlobalBinding binding) async {
    final String payload = jsonEncode(binding.toJson());
    _upsertRecord(
      _globalBindingKind,
      _globalBindingId,
      _globalBindingId,
      payload,
    );
  }

  @override
  Future<void> deleteGlobalBinding() async {
    _database.execute(
      'DELETE FROM user_settings_records WHERE kind = ? AND id = ?',
      <Object?>[_globalBindingKind, _globalBindingId],
    );
  }

  void _upsertRecord(String kind, String id, String name, String payload) {
    _database.execute(
      'INSERT INTO user_settings_records(kind, id, ordinal, name, payload, size_bytes) '
      'VALUES (?, ?, 0, ?, ?, ?) '
      'ON CONFLICT(kind, id) DO UPDATE SET '
      'name = excluded.name, payload = excluded.payload, size_bytes = excluded.size_bytes',
      <Object?>[kind, id, name, payload, utf8.encode(payload).length],
    );
  }

  Map<String, dynamic> _decodeMap(Object? raw) {
    if (raw is! String || raw.isEmpty) return const <String, dynamic>{};
    final Object? decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic>
        ? decoded
        : const <String, dynamic>{};
  }
}
