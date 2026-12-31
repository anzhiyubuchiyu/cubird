import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 项目活文档（`memory_pages`）存储。
class SqliteAssistantMemoryPageStore {
  SqliteAssistantMemoryPageStore(this._database);

  final NotemarkDatabase _database;

  Future<List<AssistantMemoryPage>> listForProject(String projectId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memory_pages WHERE project_id=? ORDER BY slug',
      <Object?>[projectId],
    );
    return <AssistantMemoryPage>[for (final Row row in rows) _decode(row)];
  }

  Future<AssistantMemoryPage?> read(String projectId, String slug) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memory_pages WHERE project_id=? AND slug=?',
      <Object?>[projectId, slug],
    );
    return rows.isEmpty ? null : _decode(rows.first);
  }

  Future<AssistantMemoryPage> upsert({
    required String projectId,
    required String slug,
    required String title,
    required String summary,
    required String bodyMd,
    List<String> sourceMemoryIds = const <String>[],
    bool userEdited = false,
    required int nowMs,
  }) async {
    final AssistantMemoryPage? existing = await read(projectId, slug);
    final int version = (existing?.version ?? 0) + 1;
    final String id = existing?.id ?? 'page:$projectId:$slug';
    final AssistantMemoryPage page = AssistantMemoryPage(
      id: id,
      projectId: projectId,
      slug: slug,
      title: title,
      summary: summary,
      bodyMd: bodyMd,
      sourceMemoryIds: List<String>.unmodifiable(sourceMemoryIds),
      userEdited: userEdited,
      version: version,
      updatedMs: nowMs,
    );
    _database.execute(
      'INSERT OR REPLACE INTO memory_pages('
      'id, project_id, slug, title, summary, body_md, source_memory_ids, user_edited, version, updated_ms'
      ') VALUES (?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        page.id,
        page.projectId,
        page.slug,
        page.title,
        page.summary,
        page.bodyMd,
        jsonEncode(page.sourceMemoryIds),
        page.userEdited ? 1 : 0,
        page.version,
        page.updatedMs,
      ],
    );
    return page;
  }

  Future<void> delete(String projectId, String slug) async {
    _database.execute(
      'DELETE FROM memory_pages WHERE project_id=? AND slug=?',
      <Object?>[projectId, slug],
    );
  }

  static AssistantMemoryPage _decode(Row row) {
    final Object? decoded = jsonDecode(
      (row['source_memory_ids'] as String?) ?? '[]',
    );
    return AssistantMemoryPage(
      id: row['id'] as String,
      projectId: row['project_id'] as String,
      slug: row['slug'] as String,
      title: row['title'] as String,
      summary: (row['summary'] as String?) ?? '',
      bodyMd: (row['body_md'] as String?) ?? '',
      sourceMemoryIds: <String>[
        for (final Object? item in decoded is List ? decoded : const <Object?>[])
          if (item is String) item,
      ],
      userEdited: ((row['user_edited'] as int?) ?? 0) != 0,
      version: (row['version'] as int?) ?? 1,
      updatedMs: (row['updated_ms'] as int?) ?? 0,
    );
  }
}
