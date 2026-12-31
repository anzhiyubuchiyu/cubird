import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 会话自动蒸馏水位（`memory_distill_state`）存储。
class SqliteAssistantMemoryDistillStore {
  SqliteAssistantMemoryDistillStore(this._database);

  final NotemarkDatabase _database;

  Future<AssistantMemoryDistillState> read(String conversationId) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memory_distill_state WHERE conversation_id=?',
      <Object?>[conversationId],
    );
    if (rows.isEmpty) {
      return AssistantMemoryDistillState(conversationId: conversationId);
    }
    final Row row = rows.first;
    return AssistantMemoryDistillState(
      conversationId: row['conversation_id'] as String,
      lastDistilledPosition: (row['last_distilled_position'] as int?) ?? -1,
      lastDistilledMs: (row['last_distilled_ms'] as int?) ?? 0,
      lastReason: (row['last_reason'] as String?) ?? '',
      status: (row['status'] as String?) ?? 'idle',
      lastError: (row['last_error'] as String?) ?? '',
    );
  }

  Future<void> markRunning(String conversationId, {required String reason}) async {
    _database.execute(
      'INSERT INTO memory_distill_state('
      'conversation_id, last_distilled_position, last_distilled_ms, last_reason, status, last_error'
      ') VALUES (?,?,?,?,?,?) '
      'ON CONFLICT(conversation_id) DO UPDATE SET last_reason=excluded.last_reason, status=excluded.status, last_error=\'\'',
      <Object?>[conversationId, -1, 0, reason, 'running', ''],
    );
  }

  Future<void> markDone({
    required String conversationId,
    required int position,
    required String reason,
    required int nowMs,
  }) async {
    _database.execute(
      'INSERT OR REPLACE INTO memory_distill_state('
      'conversation_id, last_distilled_position, last_distilled_ms, last_reason, status, last_error'
      ') VALUES (?,?,?,?,?,?)',
      <Object?>[conversationId, position, nowMs, reason, 'idle', ''],
    );
  }

  Future<void> markFailed({
    required String conversationId,
    required String reason,
    required String error,
  }) async {
    _database.execute(
      'INSERT INTO memory_distill_state('
      'conversation_id, last_distilled_position, last_distilled_ms, last_reason, status, last_error'
      ') VALUES (?,?,?,?,?,?) '
      'ON CONFLICT(conversation_id) DO UPDATE SET last_reason=excluded.last_reason, status=excluded.status, last_error=excluded.last_error',
      <Object?>[conversationId, -1, 0, reason, 'failed', error],
    );
  }
}
