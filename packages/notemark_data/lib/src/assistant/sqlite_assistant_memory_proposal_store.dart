import 'dart:convert';
import 'dart:math';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';

/// 审校收件箱提案（`memory_proposals`）存储。
class SqliteAssistantMemoryProposalStore {
  SqliteAssistantMemoryProposalStore(this._database);

  final NotemarkDatabase _database;

  Future<AssistantMemoryProposal> create({
    required String projectId,
    required AssistantMemoryProposalKind kind,
    required List<String> targetIds,
    required Map<String, dynamic> proposedPayload,
    String evidence = '',
    required int nowMs,
  }) async {
    final String id =
        'prop-$nowMs-${Random.secure().nextInt(1 << 32).toRadixString(16)}';
    final AssistantMemoryProposal proposal = AssistantMemoryProposal(
      id: id,
      projectId: projectId,
      kind: kind,
      targetIds: List<String>.unmodifiable(targetIds),
      proposedPayload: Map<String, dynamic>.unmodifiable(proposedPayload),
      evidence: evidence,
      status: AssistantMemoryProposalStatus.pending,
      createdMs: nowMs,
    );
    _database.execute(
      'INSERT INTO memory_proposals('
      'id, project_id, kind, target_ids_json, proposed_payload, evidence, status, created_ms, resolved_ms'
      ') VALUES (?,?,?,?,?,?,?,?,NULL)',
      <Object?>[
        proposal.id,
        proposal.projectId,
        proposal.kind.wireName,
        jsonEncode(proposal.targetIds),
        jsonEncode(proposal.proposedPayload),
        proposal.evidence,
        proposal.status.wireName,
        proposal.createdMs,
      ],
    );
    return proposal;
  }

  Future<AssistantMemoryProposal?> read(String id) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memory_proposals WHERE id=?',
      <Object?>[id],
    );
    return rows.isEmpty ? null : _decode(rows.first);
  }

  Future<List<AssistantMemoryProposal>> listPending({
    String? projectId,
    int limit = 100,
  }) async {
    final ResultSet rows = projectId == null
        ? _database.select(
            "SELECT * FROM memory_proposals WHERE status='pending' "
            'ORDER BY created_ms DESC LIMIT ?',
            <Object?>[limit],
          )
        : _database.select(
            "SELECT * FROM memory_proposals WHERE project_id=? AND status='pending' "
            'ORDER BY created_ms DESC LIMIT ?',
            <Object?>[projectId, limit],
          );
    return <AssistantMemoryProposal>[for (final Row row in rows) _decode(row)];
  }

  Future<int> countPending({String? projectId}) async {
    final ResultSet rows = projectId == null
        ? _database.select(
            "SELECT COUNT(*) AS c FROM memory_proposals WHERE status='pending'",
          )
        : _database.select(
            "SELECT COUNT(*) AS c FROM memory_proposals WHERE project_id=? AND status='pending'",
            <Object?>[projectId],
          );
    return (rows.first['c'] as int?) ?? 0;
  }

  Future<void> markResolved(
    String id,
    AssistantMemoryProposalStatus status, {
    required int nowMs,
  }) async {
    _database.execute(
      'UPDATE memory_proposals SET status=?, resolved_ms=? WHERE id=?',
      <Object?>[status.wireName, nowMs, id],
    );
  }

  static AssistantMemoryProposal _decode(Row row) {
    final Object? targets = jsonDecode(
      (row['target_ids_json'] as String?) ?? '[]',
    );
    final Object? payload = jsonDecode(
      (row['proposed_payload'] as String?) ?? '{}',
    );
    return AssistantMemoryProposal(
      id: row['id'] as String,
      projectId: (row['project_id'] as String?) ?? '',
      kind: AssistantMemoryProposalKind.fromWire(row['kind'] as String?),
      targetIds: <String>[
        for (final Object? item in targets is List ? targets : const <Object?>[])
          if (item is String) item,
      ],
      proposedPayload: payload is Map<String, dynamic>
          ? payload
          : const <String, dynamic>{},
      evidence: (row['evidence'] as String?) ?? '',
      status: AssistantMemoryProposalStatus.fromWire(row['status'] as String?),
      createdMs: (row['created_ms'] as int?) ?? 0,
      resolvedMs: row['resolved_ms'] as int?,
    );
  }
}
