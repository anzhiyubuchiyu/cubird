import 'dart:convert';
import 'dart:math';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 记忆模块存储：模块节点写入 `learning_objects(kind='collection')`，
/// 记忆归属维护在 `memories.module_path` 与 `memories.manual_module`。
///
/// 所有操作严格按 `projectId` 隔离。
class SqliteAssistantMemoryModuleStore {
  SqliteAssistantMemoryModuleStore(this._database);

  final NotemarkDatabase _database;

  static const String _columns = 'id, payload, title, updated_ms';

  Future<List<AssistantMemoryModule>> list() async {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      'ORDER BY updated_ms DESC, id',
    );
    return <AssistantMemoryModule>[for (final Row row in rows) _decode(row)];
  }

  /// 某个项目的模块行，按模块完整路径排序；不含合成「未分类」。
  Future<List<AssistantMemoryModule>> listForProject(String projectId) async {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
      <Object?>[projectId],
    );
    final List<AssistantMemoryModule> modules = <AssistantMemoryModule>[
      for (final Row row in rows) _decode(row),
    ]..sort(_byName);
    return modules;
  }

  /// 按关键词检索指定项目下的模块（空模块同样可搜）。
  Future<List<AssistantMemoryModule>> searchForProject(
    String projectId,
    String query,
  ) async {
    final List<AssistantMemoryModule> all = await listForProject(projectId);
    final String term = query.trim().toLowerCase();
    if (term.isEmpty) return all;
    return <AssistantMemoryModule>[
      for (final AssistantMemoryModule module in all)
        if (module.name.toLowerCase().contains(term) ||
            module.summary.toLowerCase().contains(term))
          module,
    ];
  }

  Future<AssistantMemoryModule> create({
    required String name,
    required int nowMs,
    String projectId = '',
    String summary = '',
    List<String> objectRefs = const <String>[],
  }) async {
    final AssistantMemoryModule module = AssistantMemoryModule(
      id: _newId(nowMs),
      name: normalizeMemoryModulePath(name),
      updatedMs: nowMs,
      projectId: projectId.trim(),
      summary: summary.trim(),
      objectRefs: _cleanObjectRefs(objectRefs),
    );
    _insert(module);
    return module;
  }

  /// 覆盖某项目的模块行：软删该项目既有模块，再写入新的模块行。
  Future<List<AssistantMemoryModule>> replaceForProject({
    required String projectId,
    required List<({String name, String summary, List<String> objectRefs})>
    modules,
    required int nowMs,
  }) async {
    final List<AssistantMemoryModule> created = <AssistantMemoryModule>[];
    _database.transaction(() {
      _database.execute(
        'UPDATE learning_objects SET deleted=1, updated_ms=? '
        "WHERE kind='collection' AND deleted=0 "
        r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
        <Object?>[nowMs, projectId],
      );
      for (final ({String name, String summary, List<String> objectRefs}) item
          in modules) {
        final AssistantMemoryModule module = AssistantMemoryModule(
          id: _newId(nowMs),
          name: normalizeMemoryModulePath(item.name),
          updatedMs: nowMs,
          projectId: projectId,
          summary: item.summary.trim(),
          objectRefs: _cleanObjectRefs(item.objectRefs),
        );
        _insert(module);
        created.add(module);
      }
    });
    created.sort(_byName);
    return created;
  }

  Future<void> deleteForProject(String projectId, {required int nowMs}) async {
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND deleted=0 "
      r"AND COALESCE(json_extract(payload,'$.projectId'),'')=?",
      <Object?>[nowMs, projectId],
    );
  }

  Future<void> rename(
    String id,
    String oldName,
    String name, {
    required int nowMs,
  }) async {
    final String oldPath = normalizeMemoryModulePath(oldName);
    final String newPath = normalizeMemoryModulePath(name);
    final AssistantMemoryModule? module = _findById(id);
    if (module == null) return;
    final AssistantMemoryModule updated = module.copyWith(
      name: newPath,
      updatedMs: nowMs,
    );
    _database.execute(
      'UPDATE learning_objects SET payload=?, title=?, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[jsonEncode(updated.toJson()), newPath, nowMs, id],
    );
    _setModuleForRecords(oldPath, newPath, projectId: module.projectId);
  }

  Future<void> delete(String id, String name, {required int nowMs}) async {
    final AssistantMemoryModule? module = _findById(id);
    final String path = normalizeMemoryModulePath(name);
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[nowMs, id],
    );
    _clearModuleForRecords(path, projectId: module?.projectId ?? '');
  }

  Future<void> merge(
    String fromId,
    String fromName,
    String toName, {
    required int nowMs,
  }) async {
    final AssistantMemoryModule? module = _findById(fromId);
    _setModuleForRecords(
      normalizeMemoryModulePath(fromName),
      normalizeMemoryModulePath(toName),
      projectId: module?.projectId ?? '',
    );
    _database.execute(
      'UPDATE learning_objects SET deleted=1, updated_ms=? '
      "WHERE kind='collection' AND id=?",
      <Object?>[nowMs, fromId],
    );
  }

  Future<void> flatten(String name, {String? projectId}) async {
    final String path = normalizeMemoryModulePath(name);
    _clearModuleForRecords(
      path,
      projectId: projectId ?? _uniqueProjectOf(path),
    );
  }

  Future<void> assignMessage(String memoryId, String module) async {
    _database.execute(
      'UPDATE memories SET module_path=?, manual_module=1 WHERE id=?',
      <Object?>[normalizeMemoryModulePath(module), memoryId],
    );
  }

  Future<void> moveMessages(List<String> ids, String module) async {
    for (final String id in ids) {
      await assignMessage(id, module);
    }
  }

  Future<int> countMessages(String module, {String? projectId}) async {
    final String path = normalizeMemoryModulePath(module);
    final ResultSet rows = projectId == null
        ? _database.select(
            "SELECT COUNT(*) AS c FROM memories WHERE invalid_at_ms IS NULL AND status != 'archived' AND module_path=?",
            <Object?>[path],
          )
        : _database.select(
            "SELECT COUNT(*) AS c FROM memories WHERE invalid_at_ms IS NULL AND status != 'archived' AND project_id=? AND module_path=?",
            <Object?>[projectId, path],
          );
    return (rows.first['c'] as int?) ?? 0;
  }

  static int _byName(AssistantMemoryModule a, AssistantMemoryModule b) {
    final int byName = a.name.compareTo(b.name);
    return byName != 0 ? byName : a.id.compareTo(b.id);
  }

  static List<String> _cleanObjectRefs(List<String> objectRefs) {
    final List<String> cleaned = <String>[];
    for (final String raw in objectRefs) {
      final String id = raw.trim();
      if (!isValidObjectRef(id) || cleaned.contains(id)) continue;
      cleaned.add(id);
    }
    return List<String>.unmodifiable(cleaned);
  }

  void _insert(AssistantMemoryModule module) {
    _database.execute(
      'INSERT OR REPLACE INTO learning_objects('
      'kind, id, payload, content_type, title, updated_ms, deleted'
      ') VALUES (?,?,?,?,?,?,?)',
      <Object?>[
        'collection',
        module.id,
        jsonEncode(module.toJson()),
        'memory-module',
        module.name,
        module.updatedMs,
        0,
      ],
    );
  }

  String _newId(int nowMs) =>
      'module-$nowMs-${Random.secure().nextInt(1 << 32).toRadixString(16)}';

  AssistantMemoryModule? _findById(String id) {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND id=? AND deleted=0",
      <Object?>[id],
    );
    return rows.isEmpty ? null : _decode(rows.first);
  }

  String _uniqueProjectOf(String path) {
    final ResultSet rows = _database.select(
      'SELECT $_columns FROM learning_objects '
      "WHERE kind='collection' AND deleted=0 "
      r"AND json_extract(payload,'$.name')=?",
      <Object?>[path],
    );
    final Set<String> projects = <String>{
      for (final Row row in rows)
        if (_decode(row).projectId case final String projectId)
          if (projectId.isNotEmpty) projectId,
    };
    return projects.length == 1 ? projects.first : '';
  }

  void _setModuleForRecords(String from, String to, {String projectId = ''}) {
    if (projectId.isEmpty) {
      _database.execute(
        'UPDATE memories SET module_path=? WHERE module_path=?',
        <Object?>[to, from],
      );
      return;
    }
    _database.execute(
      'UPDATE memories SET module_path=? WHERE module_path=? AND project_id=?',
      <Object?>[to, from, projectId],
    );
  }

  void _clearModuleForRecords(String from, {String projectId = ''}) {
    if (projectId.isEmpty) {
      _database.execute(
        "UPDATE memories SET module_path='', manual_module=0 WHERE module_path=?",
        <Object?>[from],
      );
      return;
    }
    _database.execute(
      "UPDATE memories SET module_path='', manual_module=0 WHERE module_path=? AND project_id=?",
      <Object?>[from, projectId],
    );
  }

  AssistantMemoryModule _decode(Row row) {
    final Object? decoded = jsonDecode(row['payload'] as String);
    final Map<String, dynamic> json = decoded is Map<String, dynamic>
        ? decoded
        : <String, dynamic>{};
    return AssistantMemoryModule(
      id: (json['id'] as String?) ?? (row['id'] as String? ?? ''),
      name: normalizeMemoryModulePath(
        (json['name'] as String?) ?? (row['title'] as String? ?? ''),
      ),
      updatedMs:
          (json['updatedMs'] as num?)?.toInt() ??
          (row['updated_ms'] as int? ?? 0),
      projectId: (json['projectId'] as String?) ?? '',
      summary: (json['summary'] as String?) ?? '',
      objectRefs: _cleanObjectRefs(<String>[
        for (final Object? item
            in (json['objectRefs'] as List<dynamic>?) ?? const <dynamic>[])
          if (item is String) item,
      ]),
    );
  }
}
