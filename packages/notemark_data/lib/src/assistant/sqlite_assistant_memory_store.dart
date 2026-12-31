import 'dart:convert';
import 'dart:math' as math;

import 'package:notemark_ai/notemark_ai.dart';
import 'package:sqlite3/sqlite3.dart' show ResultSet, Row;

import '../database/database.dart';
import 'sqlite_assistant_memory_proposal_store.dart';

/// 写入并消解的结果。
class MemorySaveOutcome {
  const MemorySaveOutcome({
    required this.record,
    this.deduplicated = false,
    this.supersededId,
    this.conflictIds = const <String>[],
    this.proposalId,
  });

  final AssistantMemoryRecord record;
  final bool deduplicated;
  final String? supersededId;
  final List<String> conflictIds;
  final String? proposalId;
}

/// 记忆系统核心 SQLite 仓储：结构化表 + 双轨 FTS5 + 预留向量槽位 + 双时态版本链。
class SqliteAssistantMemoryStore {
  SqliteAssistantMemoryStore(
    this._database, {
    this.vectorProvider = const NoopMemoryVectorProvider(),
    this.vectorStore = const NoopMemoryVectorStore(),
  });

  final NotemarkDatabase _database;
  final MemoryVectorProvider vectorProvider;
  final MemoryVectorStore vectorStore;

  static final RegExp _cjkPattern = RegExp(
    r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]',
  );

  /// 覆盖写入单条记忆及其归一化实体、对象引用、关系边与 FTS 索引。
  Future<void> write(AssistantMemoryRecord record) async {
    _database.transaction(() {
      _upsertCore(record, ignoreIfExists: false);
      _syncRelationsAndFts(record);
    });
  }

  /// 幂等写入：同 id 已存在时不覆盖，返回库内记录。
  Future<AssistantMemoryRecord> writeOnce(AssistantMemoryRecord record) async {
    final bool inserted = _database.transaction(() {
      final bool added = _upsertCore(record, ignoreIfExists: true);
      if (added) _syncRelationsAndFts(record);
      return added;
    });
    if (!inserted) {
      return (await read(record.id)) ?? record;
    }
    return record;
  }

  /// 带精确去重、近似重复处理、`supersede` 取代链与矛盾检测的写入入口。
  Future<MemorySaveOutcome> saveWithResolution(
    AssistantMemoryRecord record, {
    String? supersedesId,
    required int nowMs,
    bool autoDistilled = false,
  }) async {
    final AssistantMemoryRecord? existingById = await read(record.id);
    if (existingById != null) {
      return MemorySaveOutcome(record: existingById, deduplicated: true);
    }

    final String dedupHash = record.dedupHash.isNotEmpty
        ? record.dedupHash
        : computeMemoryDedupHash(record.kind, record.body);
    final AssistantMemoryRecord prepared = record.copyWith(
      dedupHash: dedupHash,
      updatedMs: nowMs,
    );

    // 1. 精确去重（仅当未指定 supersedesId 时合并）。
    if (supersedesId == null || supersedesId.isEmpty) {
      final ResultSet dupRows = _database.select(
        'SELECT id, proof_count FROM memories '
        'WHERE project_id=? AND dedup_hash=? AND invalid_at_ms IS NULL '
        "AND status IN ('active','conflicted') LIMIT 1",
        <Object?>[prepared.projectId, dedupHash],
      );
      if (dupRows.isNotEmpty) {
        final String dupId = dupRows.first['id'] as String;
        final int proof = ((dupRows.first['proof_count'] as int?) ?? 1) + 1;
        _database.execute(
          'UPDATE memories SET proof_count=?, last_accessed_ms=?, updated_ms=? WHERE id=?',
          <Object?>[proof, nowMs, nowMs, dupId],
        );
        final AssistantMemoryRecord merged = (await read(dupId))!;
        return MemorySaveOutcome(record: merged, deduplicated: true);
      }
    }

    // 2. 检索相似活跃记录，检测近似重复与潜在矛盾。
    final List<AssistantMemorySearchMatch> similar = await searchMatches(
      query: '${prepared.title} ${prepared.entities.join(' ')}',
      projectId: prepared.projectId,
      limit: 5,
      includeSuperseded: false,
      nowMs: nowMs,
    );

    final List<String> conflictIds = <String>[];
    String? proposalId;
    final proposalStore = SqliteAssistantMemoryProposalStore(_database);

    if (supersedesId == null || supersedesId.isEmpty) {
      for (final AssistantMemorySearchMatch candidate in similar) {
        final AssistantMemoryRecord old = candidate.record;
        if (old.id == prepared.id || old.kind != prepared.kind) continue;
        final double overlap = _tokenOverlap(prepared.body, old.body);
        final bool sharesAnchor =
            _sharesAny(prepared.entities, old.entities) ||
            _sharesAny(prepared.objectRefs, old.objectRefs);
        if (overlap >= 0.72) {
          if (autoDistilled) {
            final proposal = await proposalStore.create(
              projectId: prepared.projectId,
              kind: AssistantMemoryProposalKind.merge,
              targetIds: <String>[old.id],
              proposedPayload: prepared.toJson(),
              evidence: '自动蒸馏发现与「${old.title}」高度相似的记忆。',
              nowMs: nowMs,
            );
            return MemorySaveOutcome(
              record: old,
              deduplicated: true,
              proposalId: proposal.id,
            );
          }
          // 显式写入且高度重合：增强佐证计数并保留更完整正文。
          final updated = old.copyWith(
            proofCount: old.proofCount + 1,
            updatedMs: nowMs,
            lastAccessedMs: nowMs,
            body: prepared.body.length > old.body.length
                ? prepared.body
                : old.body,
          );
          await write(updated);
          return MemorySaveOutcome(record: updated, deduplicated: true);
        }
        if (sharesAnchor &&
            overlap >= 0.12 &&
            (old.kind == AssistantMemoryKind.decision ||
                old.kind == AssistantMemoryKind.constraint ||
                old.kind == AssistantMemoryKind.preference)) {
          conflictIds.add(old.id);
        }
      }
    }

    final bool hasConflict = conflictIds.isNotEmpty;
    final AssistantMemoryRecord toWrite = prepared.copyWith(
      supersedesId: (supersedesId != null && supersedesId.isNotEmpty)
          ? supersedesId
          : null,
      status: hasConflict
          ? AssistantMemoryStatus.conflicted
          : AssistantMemoryStatus.active,
    );

    _database.transaction(() {
      _upsertCore(toWrite, ignoreIfExists: false);
      _syncRelationsAndFts(toWrite);

      if (supersedesId != null && supersedesId.isNotEmpty) {
        _database.execute(
          'UPDATE memories SET invalid_at_ms=?, superseded_by_id=?, '
          "status='superseded', updated_ms=? WHERE id=?",
          <Object?>[nowMs, toWrite.id, nowMs, supersedesId],
        );
        _upsertEdge(
          'memory:${toWrite.id}',
          'memory:$supersedesId',
          MemoryEdgeRelations.supersedes,
          toWrite.projectId,
          nowMs,
        );
        _syncFtsForId(supersedesId);
      }

      for (final String conflictId in conflictIds) {
        _database.execute(
          "UPDATE memories SET status='conflicted', updated_ms=? WHERE id=? AND status='active'",
          <Object?>[nowMs, conflictId],
        );
        _upsertEdge(
          'memory:${toWrite.id}',
          'memory:$conflictId',
          MemoryEdgeRelations.contradicts,
          toWrite.projectId,
          nowMs,
        );
      }
    });

    if (hasConflict) {
      final proposal = await proposalStore.create(
        projectId: toWrite.projectId,
        kind: AssistantMemoryProposalKind.resolveConflict,
        targetIds: <String>[...conflictIds, toWrite.id],
        proposedPayload: <String, dynamic>{
          'newestId': toWrite.id,
          'existingIds': conflictIds,
        },
        evidence: '新记忆「${toWrite.title}」与现有活跃记忆共享锚点且内容可能冲突。',
        nowMs: nowMs,
      );
      proposalId = proposal.id;
    }

    return MemorySaveOutcome(
      record: toWrite,
      supersededId: supersedesId,
      conflictIds: conflictIds,
      proposalId: proposalId,
    );
  }

  /// 读取单条记忆详情（含实体与引用状态）。
  Future<AssistantMemoryRecord?> read(String id) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memories WHERE id=?',
      <Object?>[id],
    );
    if (rows.isEmpty) return null;
    return _hydrateRecords(rows).first;
  }

  /// 批量读取记忆详情，保持输入顺序。
  Future<List<AssistantMemoryRecord>> readMany(
    Iterable<String> ids, {
    bool recordAccessHit = false,
    int? nowMs,
  }) async {
    final List<String> unique = <String>{
      for (final String id in ids)
        if (id.trim().isNotEmpty) id.trim(),
    }.toList();
    if (unique.isEmpty) return const <AssistantMemoryRecord>[];
    final String placeholders = List<String>.filled(unique.length, '?').join(',');
    final ResultSet rows = _database.select(
      'SELECT * FROM memories WHERE id IN ($placeholders)',
      unique,
    );
    final Map<String, AssistantMemoryRecord> byId =
        <String, AssistantMemoryRecord>{
          for (final AssistantMemoryRecord record in _hydrateRecords(rows))
            record.id: record,
        };
    final List<AssistantMemoryRecord> ordered = <AssistantMemoryRecord>[
      for (final String id in unique)
        if (byId[id] case final AssistantMemoryRecord r) r,
    ];
    if (recordAccessHit && ordered.isNotEmpty) {
      await recordAccess(
        ordered.map((AssistantMemoryRecord r) => r.id),
        nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
      );
    }
    return ordered;
  }

  /// 修订记忆状态/字段（不改变原始 id 与创建时间）。
  Future<AssistantMemoryRecord?> revise({
    required String id,
    String? title,
    String? summary,
    String? body,
    String? rawQuote,
    String? module,
    bool? manualModule,
    bool? pinned,
    AssistantMemoryStatus? status,
    int? invalidAtMs,
    bool clearInvalidAt = false,
    List<String>? entities,
    List<String>? objectRefs,
    required int nowMs,
  }) async {
    final AssistantMemoryRecord? current = await read(id);
    if (current == null) return null;
    final String nextBody = body ?? current.body;
    final AssistantMemoryRecord updated = current.copyWith(
      title: title ?? (body != null ? deriveMemoryTitle(nextBody) : null),
      summary:
          summary ?? (body != null ? deriveMemorySummary(nextBody) : null),
      body: nextBody,
      rawQuote: rawQuote,
      module: module,
      manualModule: manualModule,
      pinned: pinned,
      status: status,
      invalidAtMs: invalidAtMs,
      clearInvalidAt: clearInvalidAt,
      entities: entities,
      objectRefs: objectRefs,
      dedupHash: body != null
          ? computeMemoryDedupHash(current.kind, nextBody)
          : current.dedupHash,
      updatedMs: nowMs,
    );
    await write(updated);
    return updated;
  }

  /// 更新引用核验状态。
  Future<void> updateRefState({
    required String memoryId,
    required String refId,
    required AssistantMemoryRefState state,
    String? contentHash,
    required int checkedMs,
  }) async {
    _database.execute(
      'UPDATE memory_object_refs SET ref_state=?, content_hash=COALESCE(?, content_hash), checked_ms=? '
      'WHERE memory_id=? AND ref_id=?',
      <Object?>[state.wireName, contentHash, checkedMs, memoryId, refId],
    );
  }

  /// 记录访问强化（降低衰减速度）。
  Future<void> recordAccess(Iterable<String> ids, {required int nowMs}) async {
    final List<String> list = ids.toSet().toList();
    if (list.isEmpty) return;
    _database.transaction(() {
      for (final String id in list) {
        _database.execute(
          'UPDATE memories SET access_count = access_count + 1, last_accessed_ms = ? WHERE id=?',
          <Object?>[nowMs, id],
        );
      }
    });
  }

  /// 查询某个项目常驻置顶的硬约束与核心记忆。
  Future<List<AssistantMemoryRecord>> listPinned({
    required String projectId,
    int limit = 10,
  }) async {
    final ResultSet rows = _database.select(
      'SELECT * FROM memories WHERE project_id=? AND pinned=1 '
      "AND invalid_at_ms IS NULL AND status IN ('active','conflicted') "
      'ORDER BY updated_ms DESC, id LIMIT ?',
      <Object?>[projectId, limit],
    );
    return _hydrateRecords(rows);
  }

  /// 查询全局偏好（scope = 'global' 或无项目归属的 preference）。
  Future<List<AssistantMemoryRecord>> listGlobalPreferences({
    int limit = 6,
  }) async {
    final ResultSet rows = _database.select(
      "SELECT * FROM memories WHERE (scope='global' OR project_id='') "
      "AND kind='preference' AND invalid_at_ms IS NULL "
      "AND status IN ('active','conflicted') "
      'ORDER BY pinned DESC, access_count DESC, updated_ms DESC LIMIT ?',
      <Object?>[limit],
    );
    return _hydrateRecords(rows);
  }

  /// 列出全量或按条件过滤的记忆记录（用于图谱构建与管理界面）。
  Future<List<AssistantMemoryRecord>> listAll({
    String? projectId,
    String? conversationId,
    bool includeSuperseded = false,
    int limit = -1,
  }) async {
    final List<String> clauses = <String>[];
    final List<Object?> params = <Object?>[];
    if (!includeSuperseded) {
      clauses.add("invalid_at_ms IS NULL AND status IN ('active','conflicted')");
    }
    if (projectId != null) {
      clauses.add('project_id=?');
      params.add(projectId);
    }
    if (conversationId != null && conversationId.isNotEmpty) {
      final String pattern =
          '${_escapeLike(conversationId)}$assistantSubAgentSessionSeparator%';
      clauses.add(
        r"(conversation_id = ? OR conversation_id LIKE ? ESCAPE '\')",
      );
      params
        ..add(conversationId)
        ..add(pattern);
    }
    final String where = clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}';
    final String limitSql = limit < 0 ? '' : 'LIMIT $limit';
    final ResultSet rows = _database.select(
      'SELECT * FROM memories $where ORDER BY updated_ms DESC, id $limitSql',
      params,
    );
    return _hydrateRecords(rows);
  }

  /// 读取显式关系边，供图谱构建使用。
  Future<List<AssistantMemoryGraphEdge>> listGraphEdges({
    String? projectId,
  }) async {
    final ResultSet rows = projectId == null
        ? _database.select(
            'SELECT from_id, to_id, relation FROM memory_edges',
          )
        : _database.select(
            'SELECT from_id, to_id, relation FROM memory_edges WHERE project_id=?',
            <Object?>[projectId],
          );
    return <AssistantMemoryGraphEdge>[
      for (final Row row in rows)
        AssistantMemoryGraphEdge(
          row['from_id'] as String,
          row['to_id'] as String,
          row['relation'] as String,
        ),
    ];
  }

  /// 按 `code:` 文件引用精确反查关联的活跃约束、决定与踩坑经验（含直接父目录）。
  Future<List<AssistantMemoryRecord>> findByFileRef(
    String fileRef, {
    required String projectId,
    int limit = 3,
    Set<String> excludeIds = const <String>{},
  }) async {
    final String normalized = fileRef.trim();
    if (!normalized.startsWith('code:')) return const <AssistantMemoryRecord>[];
    final String rel = normalized.substring(5);
    final List<String> candidates = <String>[normalized];
    final int slash = rel.lastIndexOf('/');
    if (slash > 0) {
      candidates.add('code:${rel.substring(0, slash)}');
    }
    final String placeholders = List<String>.filled(
      candidates.length,
      '?',
    ).join(',');
    final ResultSet rows = _database.select(
      'SELECT DISTINCT m.* FROM memories m '
      'JOIN memory_object_refs r ON r.memory_id = m.id '
      'WHERE m.project_id=? AND m.invalid_at_ms IS NULL '
      "AND m.status IN ('active','conflicted') "
      "AND m.kind IN ('constraint','decision','lesson') "
      'AND r.ref_id IN ($placeholders) '
      'ORDER BY m.pinned DESC, (CASE m.kind WHEN \'constraint\' THEN 0 WHEN \'decision\' THEN 1 ELSE 2 END), m.updated_ms DESC '
      'LIMIT ?',
      <Object?>[projectId, ...candidates, limit + excludeIds.length],
    );
    return _hydrateRecords(rows)
        .where((AssistantMemoryRecord r) => !excludeIds.contains(r.id))
        .take(limit)
        .toList();
  }

  /// 时间线查询：围绕某记忆或时间区间查看演进序列与取代链。
  Future<List<AssistantMemoryRecord>> timeline({
    String? id,
    String? projectId,
    int? afterMs,
    int? beforeMs,
    int window = 5,
  }) async {
    final List<String> chainIds = <String>[];
    int? centerMs;
    String? resolvedProject = projectId;
    if (id != null && id.isNotEmpty) {
      final AssistantMemoryRecord? anchor = await read(id);
      if (anchor == null) return const <AssistantMemoryRecord>[];
      centerMs = anchor.validFromMs;
      resolvedProject ??= anchor.projectId;
      // 向前/向后追溯取代链。
      var prev = anchor.supersedesId;
      final Set<String> seen = <String>{anchor.id};
      while (prev != null && seen.add(prev) && chainIds.length < 10) {
        chainIds.add(prev);
        prev = (await read(prev))?.supersedesId;
      }
      var next = anchor.supersededById;
      while (next != null && seen.add(next) && chainIds.length < 20) {
        chainIds.add(next);
        next = (await read(next))?.supersededById;
      }
    }
    final List<String> clauses = <String>[];
    final List<Object?> params = <Object?>[];
    if (resolvedProject != null) {
      clauses.add('project_id=?');
      params.add(resolvedProject);
    }
    if (centerMs != null) {
      final ResultSet before = _database.select(
        'SELECT * FROM memories ${clauses.isEmpty ? 'WHERE' : 'WHERE ${clauses.join(' AND ')} AND'} valid_from_ms <= ? ORDER BY valid_from_ms DESC, id DESC LIMIT ?',
        <Object?>[...params, centerMs, window + 1],
      );
      final ResultSet after = _database.select(
        'SELECT * FROM memories ${clauses.isEmpty ? 'WHERE' : 'WHERE ${clauses.join(' AND ')} AND'} valid_from_ms > ? ORDER BY valid_from_ms ASC, id ASC LIMIT ?',
        <Object?>[...params, centerMs, window],
      );
      final Map<String, AssistantMemoryRecord> merged =
          <String, AssistantMemoryRecord>{
            for (final AssistantMemoryRecord r in _hydrateRecords(before))
              r.id: r,
            for (final AssistantMemoryRecord r in _hydrateRecords(after))
              r.id: r,
          };
      for (final String cid in chainIds) {
        if (!merged.containsKey(cid)) {
          final AssistantMemoryRecord? r = await read(cid);
          if (r != null) merged[r.id] = r;
        }
      }
      final List<AssistantMemoryRecord> result = merged.values.toList()
        ..sort((a, b) => a.validFromMs.compareTo(b.validFromMs));
      return result;
    }
    if (afterMs != null) {
      clauses.add('valid_from_ms >= ?');
      params.add(afterMs);
    }
    if (beforeMs != null) {
      clauses.add('valid_from_ms <= ?');
      params.add(beforeMs);
    }
    final String where = clauses.isEmpty ? '' : 'WHERE ${clauses.join(' AND ')}';
    final ResultSet rows = _database.select(
      'SELECT * FROM memories $where ORDER BY valid_from_ms ASC, id ASC LIMIT ?',
      <Object?>[...params, (window * 2).clamp(1, 100)],
    );
    return _hydrateRecords(rows);
  }

  /// 四路混合检索 + RRF 融合 + 访问加权衰减 + `as_of` 双时态过滤。
  Future<List<AssistantMemorySearchMatch>> searchMatches({
    required String query,
    Set<AssistantMemoryKind>? kinds,
    String? projectId,
    String? scope,
    String? conversationId,
    String? module,
    String? fileRef,
    String? excludeTurnId,
    Set<String> excludeRecordIds = const <String>{},
    int? asOfMs,
    bool includeSuperseded = false,
    String order = 'score',
    int limit = 20,
    int offset = 0,
    int? nowMs,
  }) async {
    if (limit <= 0) return const <AssistantMemorySearchMatch>[];
    final int currentMs = nowMs ?? DateTime.now().millisecondsSinceEpoch;

    // 1. 构造作用域过滤集合（allowIds）。
    final List<String> clauses = <String>["status != 'archived'"];
    final List<Object?> params = <Object?>[];
    if (asOfMs != null) {
      clauses.add(
        'valid_from_ms <= ? AND (invalid_at_ms IS NULL OR invalid_at_ms > ?)',
      );
      params
        ..add(asOfMs)
        ..add(asOfMs);
    } else if (!includeSuperseded) {
      clauses.add("invalid_at_ms IS NULL AND status IN ('active','conflicted')");
    }
    if (scope == 'global') {
      clauses.add("(scope='global' OR project_id='')");
    } else if (projectId != null && scope != 'all') {
      clauses.add('project_id=?');
      params.add(projectId);
    }
    if (conversationId != null && conversationId.isNotEmpty) {
      final String pattern =
          '${_escapeLike(conversationId)}$assistantSubAgentSessionSeparator%';
      clauses.add(
        r"(conversation_id = ? OR conversation_id LIKE ? ESCAPE '\')",
      );
      params
        ..add(conversationId)
        ..add(pattern);
    }
    if (kinds != null && kinds.isNotEmpty) {
      final List<String> wireKinds = kinds
          .where((AssistantMemoryKind k) => k != AssistantMemoryKind.module)
          .map((AssistantMemoryKind k) => k.wireName)
          .toList();
      if (wireKinds.isEmpty) return const <AssistantMemorySearchMatch>[];
      final String ph = List<String>.filled(wireKinds.length, '?').join(',');
      clauses.add('kind IN ($ph)');
      params.addAll(wireKinds);
    }
    if (module != null) {
      if (module.isEmpty) {
        clauses.add("module_path = ''");
      } else {
        final String norm = normalizeMemoryModulePath(module);
        clauses.add(
          r"(module_path = ? OR module_path LIKE ? ESCAPE '\')",
        );
        params
          ..add(norm)
          ..add('${_escapeLike(norm)}/%');
      }
    }
    if (fileRef != null && fileRef.trim().isNotEmpty) {
      clauses.add(
        'EXISTS (SELECT 1 FROM memory_object_refs r WHERE r.memory_id = memories.id AND r.ref_id = ?)',
      );
      params.add(fileRef.trim());
    }
    if (excludeTurnId != null && excludeTurnId.isNotEmpty) {
      clauses.add('turn_id != ?');
      params.add(excludeTurnId);
    }
    final ResultSet scopedRows = _database.select(
      'SELECT * FROM memories WHERE ${clauses.join(' AND ')} ORDER BY updated_ms DESC',
      params,
    );
    final List<AssistantMemoryRecord> candidates = _hydrateRecords(scopedRows)
        .where((AssistantMemoryRecord r) => !excludeRecordIds.contains(r.id))
        .toList();
    if (candidates.isEmpty) return const <AssistantMemorySearchMatch>[];

    final Map<String, AssistantMemoryRecord> byId =
        <String, AssistantMemoryRecord>{
          for (final AssistantMemoryRecord r in candidates) r.id: r,
        };
    final String trimmed = query.trim();
    final Map<String, List<String>> conflicts = _loadConflictIds(byId.keys);

    // 无查询词时按时间或重要度浏览。
    if (trimmed.isEmpty) {
      final List<AssistantMemoryRecord> sorted = candidates.toList()
        ..sort((a, b) {
          if (order == 'recent') {
            final int t = b.updatedMs.compareTo(a.updatedMs);
            return t != 0 ? t : a.id.compareTo(b.id);
          }
          final int p = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
          if (p != 0) return p;
          final int t = b.updatedMs.compareTo(a.updatedMs);
          return t != 0 ? t : a.id.compareTo(b.id);
        });
      return sorted
          .skip(offset < 0 ? 0 : offset)
          .take(limit)
          .map(
            (AssistantMemoryRecord r) => AssistantMemorySearchMatch(
              record: r,
              score: 1.0,
              snippet: r.displaySummary,
              conflictIds: conflicts[r.id] ?? const <String>[],
            ),
          )
          .toList();
    }

    // 2. 四路召回（RRF 融合）。
    final List<String> terms = _extractTerms(trimmed);
    const double rrfK = 60.0;
    final Map<String, double> rrfScores = <String, double>{};
    final Map<String, Set<String>> channels = <String, Set<String>>{};

    void addRankList(String channel, double weight, List<String> rankedIds) {
      for (int i = 0; i < rankedIds.length; i++) {
        final String id = rankedIds[i];
        if (!byId.containsKey(id)) continue;
        rrfScores[id] = (rrfScores[id] ?? 0.0) + weight / (rrfK + i + 1);
        (channels[id] ??= <String>{}).add(channel);
      }
    }

    final int recallLimit = order == 'recent'
        ? math.max(candidates.length, 200)
        : math.max((offset + limit) * 4, 40);

    // (a) FTS5 unicode61
    final List<String> lexIds = _runFtsQuery('memory_fts', terms, recallLimit);
    addRankList('fts', 1.0, lexIds);

    // (b) FTS5 trigram 或中文短词回退
    final List<String> trigramTerms = terms
        .where((String t) => t.runes.length >= 3)
        .toList();
    final List<String> subIds = <String>[];
    if (trigramTerms.isNotEmpty) {
      subIds.addAll(
        _runFtsQuery('memory_fts_trigram', trigramTerms, recallLimit),
      );
    }
    if (subIds.isEmpty || terms.any((String t) => _cjkPattern.hasMatch(t) && t.runes.length < 3)) {
      subIds.addAll(_runSubstringFallback(candidates, terms));
    }
    addRankList('trigram', 0.85, subIds.toSet().toList());

    // (c) 预留 Vector 路（默认 Noop，自动跳过）
    if (vectorProvider.enabled) {
      final List<List<double>> vectors = await vectorProvider.embed(
        <String>[trimmed],
      );
      if (vectors.isNotEmpty) {
        final hits = await vectorStore.search(
          queryVector: vectors.first,
          projectId: projectId ?? '',
          limit: limit * 4,
          allowIds: byId.keys.toSet(),
        );
        addRankList(
          'vector',
          1.1,
          hits.map((h) => h.memoryId).toList(),
        );
      }
    }

    // (d) 图谱 1 跳扩展（从前两路命中向外扩展实体/对象/冲突/取代邻居）
    final Set<String> seedIds = rrfScores.keys.take(8).toSet();
    if (seedIds.isNotEmpty) {
      final List<String> graphIds = _expandGraphNeighbors(
        seedIds,
        byId.keys.toSet(),
      );
      addRankList('graph', 0.6, graphIds);
    }

    if (rrfScores.isEmpty) return const <AssistantMemorySearchMatch>[];

    // 3. 访问加权时间衰减 + 来源/状态重排。
    final List<AssistantMemorySearchMatch> results =
        <AssistantMemorySearchMatch>[];
    for (final MapEntry<String, double> entry in rrfScores.entries) {
      final AssistantMemoryRecord record = byId[entry.key]!;
      final double decay = _decayFactor(record, currentMs);
      final double originFactor = switch (record.origin) {
        AssistantMemoryOrigin.userExplicit => 1.15,
        AssistantMemoryOrigin.manualUi => 1.1,
        AssistantMemoryOrigin.consolidated => 1.0,
        AssistantMemoryOrigin.distilled => 0.95 * record.confidence,
      };
      final double staleFactor = record.hasStaleRef ? 0.7 : 1.0;
      final double finalScore = entry.value * decay * originFactor * staleFactor;
      final List<String> matchedFields = _matchedFields(record, terms);
      results.add(
        AssistantMemorySearchMatch(
          record: record,
          score: finalScore,
          matchedChannels: (channels[record.id] ?? const <String>{}).toList()
            ..sort(),
          matchedFields: matchedFields,
          matchedTerms: terms,
          snippet: truncateMemoryRunes(record.displaySummary, 180),
          conflictIds: conflicts[record.id] ?? const <String>[],
        ),
      );
    }

    results.sort((a, b) {
      if (order == 'recent') {
        final int t = b.record.updatedMs.compareTo(a.record.updatedMs);
        return t != 0 ? t : a.record.id.compareTo(b.record.id);
      }
      final int s = b.score.compareTo(a.score);
      if (s != 0) return s;
      final int t = b.record.updatedMs.compareTo(a.record.updatedMs);
      return t != 0 ? t : a.record.id.compareTo(b.record.id);
    });

    return results.skip(offset < 0 ? 0 : offset).take(limit).toList();
  }

  /// 全量重建 `memory_fts` 与 `memory_fts_trigram` 索引。
  Future<void> rebuildIndexes() async {
    _database.transaction(() {
      _database.execute('DELETE FROM memory_fts');
      _database.execute('DELETE FROM memory_fts_trigram');
      _database.execute(
        'INSERT INTO memory_fts(rowid, title, summary, body, module_path, entities_text, refs_text) '
        'SELECT id, title, summary, body, module_path, entities_text, refs_text FROM memory_fts_src',
      );
      _database.execute(
        'INSERT INTO memory_fts_trigram(rowid, title, summary, body, module_path, entities_text, refs_text) '
        'SELECT id, title, summary, body, module_path, entities_text, refs_text FROM memory_fts_src',
      );
    });
  }

  /// 物理级联删除多个会话（含 `--sub--` 子代理子会话）的记忆、索引、水位与悬空边。
  Future<int> deleteConversationsMemory(
    Iterable<String> conversationIds,
  ) async {
    final List<String> sessions = <String>{
      for (final String id in conversationIds)
        if (id.trim().isNotEmpty) id,
    }.toList();
    if (sessions.isEmpty) return 0;
    return _database.transaction(() {
      var deleted = 0;
      for (final String session in sessions) {
        final String pattern =
            '${_escapeLike(session)}$assistantSubAgentSessionSeparator%';
        final ResultSet rows = _database.select(
          r'SELECT rowid, id FROM memories '
          r"WHERE conversation_id = ? OR conversation_id LIKE ? ESCAPE '\'",
          <Object?>[session, pattern],
        );
        for (final Row row in rows) {
          final int rowid = row['rowid'] as int;
          final String id = row['id'] as String;
          _database.execute(
            'DELETE FROM memory_fts WHERE rowid=?',
            <Object?>[rowid],
          );
          _database.execute(
            'DELETE FROM memory_fts_trigram WHERE rowid=?',
            <Object?>[rowid],
          );
          _database.execute(
            'DELETE FROM memory_edges WHERE from_id=? OR to_id=?',
            <Object?>['memory:$id', 'memory:$id'],
          );
          deleted++;
        }
        _database.execute(
          r'DELETE FROM memories '
          r"WHERE conversation_id = ? OR conversation_id LIKE ? ESCAPE '\'",
          <Object?>[session, pattern],
        );
        _database.execute(
          r'DELETE FROM memory_distill_state '
          r"WHERE conversation_id = ? OR conversation_id LIKE ? ESCAPE '\'",
          <Object?>[session, pattern],
        );
        _database.execute(
          r"DELETE FROM turn_previews WHERE module='memory' "
          r"AND (conversation_id = ? OR conversation_id LIKE ? ESCAPE '\')",
          <Object?>[session, pattern],
        );
      }
      return deleted;
    });
  }

  /// 将本轮记忆快照挂到 `turn_previews.memory_payload`。
  Future<void> attachTurnMemory({
    required String conversationId,
    required String turnId,
    required String module,
    required Map<String, dynamic> payload,
  }) async {
    _database.execute(
      'INSERT OR REPLACE INTO turn_previews('
      'id, conversation_id, message_id, source_position, created_at, module, '
      'accepted, failed, top_level, search_text, payload, memory_payload, recent_payload'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        turnId,
        conversationId,
        turnId,
        0,
        DateTime.now().millisecondsSinceEpoch,
        'memory',
        0,
        0,
        1,
        module,
        '{}',
        jsonEncode(payload),
        '{}',
      ],
    );
  }

  // ── 内部方法 ──────────────────────────────────────────────────────────────

  bool _upsertCore(
    AssistantMemoryRecord record, {
    required bool ignoreIfExists,
  }) {
    final String verb = ignoreIfExists ? 'INSERT OR IGNORE' : 'INSERT OR REPLACE';
    _database.execute(
      '$verb INTO memories('
      'id, scope, project_id, module_path, conversation_id, turn_id, '
      'source_msg_start, source_msg_end, kind, title, summary, body, raw_quote, '
      'valid_from_ms, invalid_at_ms, supersedes_id, superseded_by_id, status, '
      'origin, confidence, proof_count, pinned, manual_module, '
      'access_count, last_accessed_ms, dedup_hash, created_ms, updated_ms'
      ') VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      <Object?>[
        record.id,
        record.scope.wireName,
        record.projectId,
        normalizeMemoryModulePath(record.module),
        record.conversationId,
        record.turnId,
        record.sourceMsgStart,
        record.sourceMsgEnd,
        record.kind.wireName,
        record.title,
        record.summary,
        record.body,
        record.rawQuote,
        record.validFromMs,
        record.invalidAtMs,
        record.supersedesId,
        record.supersededById,
        record.status.wireName,
        record.origin.wireName,
        record.confidence.clamp(0.0, 1.0),
        record.proofCount,
        record.pinned ? 1 : 0,
        record.manualModule ? 1 : 0,
        record.accessCount,
        record.lastAccessedMs,
        record.dedupHash.isNotEmpty
            ? record.dedupHash
            : computeMemoryDedupHash(record.kind, record.body),
        record.createdMs,
        record.updatedMs,
      ],
    );
    return ignoreIfExists ? _database.raw.updatedRows > 0 : true;
  }

  void _syncRelationsAndFts(AssistantMemoryRecord record) {
    // 清理旧实体与引用关联。
    _database.execute(
      'DELETE FROM memory_entity_links WHERE memory_id=?',
      <Object?>[record.id],
    );
    _database.execute(
      'DELETE FROM memory_object_refs WHERE memory_id=?',
      <Object?>[record.id],
    );
    _database.execute(
      'DELETE FROM memory_edges WHERE (to_id=? AND relation=?) OR (from_id=? AND relation=?)',
      <Object?>[
        'memory:${record.id}',
        MemoryEdgeRelations.mentions,
        'memory:${record.id}',
        MemoryEdgeRelations.aboutObject,
      ],
    );

    // 写入归一化实体与提及/共现边。
    final List<String> entityKeys = <String>[];
    final Set<String> seenKeys = <String>{};
    for (final String raw in record.entities) {
      final String name = raw.trim();
      if (name.isEmpty) continue;
      final String key = name.toLowerCase();
      if (!seenKeys.add(key)) continue;
      final String entityId = record.projectId.isEmpty
          ? 'entity:$key'
          : 'entity:${record.projectId}:$key';
      _database.execute(
        'INSERT OR IGNORE INTO memory_entities('
        'id, project_id, canonical_key, name, aliases_json, entity_type, created_ms, updated_ms'
        ') VALUES (?,?,?,?,?,?,?,?)',
        <Object?>[
          entityId,
          record.projectId,
          key,
          name,
          '[]',
          'concept',
          record.createdMs,
          record.updatedMs,
        ],
      );
      _database.execute(
        'INSERT OR IGNORE INTO memory_entity_links(memory_id, entity_id) VALUES (?,?)',
        <Object?>[record.id, entityId],
      );
      _upsertEdge(
        'entity:$key',
        'memory:${record.id}',
        MemoryEdgeRelations.mentions,
        record.projectId,
        record.updatedMs,
      );
      entityKeys.add(key);
    }
    entityKeys.sort();
    for (int i = 0; i < entityKeys.length; i++) {
      for (int j = i + 1; j < entityKeys.length; j++) {
        _upsertEdge(
          'entity:${entityKeys[i]}',
          'entity:${entityKeys[j]}',
          MemoryEdgeRelations.coOccurs,
          record.projectId,
          record.updatedMs,
        );
      }
    }

    // 写入对象引用与 about_object 边。
    final Map<String, AssistantMemoryObjectRef> existingMeta =
        <String, AssistantMemoryObjectRef>{
          for (final AssistantMemoryObjectRef e in record.objectRefEntries)
            e.refId: e,
        };
    final Set<String> seenRefs = <String>{};
    for (final String raw in record.objectRefs) {
      final String refId = raw.trim();
      final parsed = parseObjectRef(refId);
      if (parsed == null || !seenRefs.add(refId)) continue;
      final AssistantMemoryObjectRef? meta = existingMeta[refId];
      _database.execute(
        'INSERT OR REPLACE INTO memory_object_refs('
        'memory_id, ref_id, ref_kind, ref_state, content_hash, checked_ms'
        ') VALUES (?,?,?,?,?,?)',
        <Object?>[
          record.id,
          refId,
          parsed.kind.wireName,
          (meta?.state ?? AssistantMemoryRefState.valid).wireName,
          meta?.contentHash ?? '',
          meta?.checkedMs ?? 0,
        ],
      );
      _upsertEdge(
        'memory:${record.id}',
        'object:$refId',
        MemoryEdgeRelations.aboutObject,
        record.projectId,
        record.updatedMs,
      );
    }

    _syncFtsForId(record.id);
  }

  void _syncFtsForId(String memoryId) {
    final ResultSet rows = _database.select(
      'SELECT rowid, status FROM memories WHERE id=?',
      <Object?>[memoryId],
    );
    if (rows.isEmpty) return;
    final int rowid = rows.first['rowid'] as int;
    _database.execute('DELETE FROM memory_fts WHERE rowid=?', <Object?>[rowid]);
    _database.execute(
      'DELETE FROM memory_fts_trigram WHERE rowid=?',
      <Object?>[rowid],
    );
    if ((rows.first['status'] as String?) == 'archived') return;
    final ResultSet src = _database.select(
      'SELECT title, summary, body, module_path, entities_text, refs_text '
      'FROM memory_fts_src WHERE id=?',
      <Object?>[rowid],
    );
    if (src.isEmpty) return;
    final Row row = src.first;
    final List<Object?> values = <Object?>[
      rowid,
      row['title'] ?? '',
      row['summary'] ?? '',
      row['body'] ?? '',
      row['module_path'] ?? '',
      row['entities_text'] ?? '',
      row['refs_text'] ?? '',
    ];
    _database.execute(
      'INSERT INTO memory_fts(rowid, title, summary, body, module_path, entities_text, refs_text) '
      'VALUES (?,?,?,?,?,?,?)',
      values,
    );
    _database.execute(
      'INSERT INTO memory_fts_trigram(rowid, title, summary, body, module_path, entities_text, refs_text) '
      'VALUES (?,?,?,?,?,?,?)',
      values,
    );
  }

  void _upsertEdge(
    String fromId,
    String toId,
    String relation,
    String projectId,
    int createdMs,
  ) {
    _database.execute(
      'INSERT OR IGNORE INTO memory_edges(from_id, to_id, relation, project_id, weight, created_ms) '
      'VALUES (?,?,?,?,1.0,?)',
      <Object?>[fromId, toId, relation, projectId, createdMs],
    );
  }

  List<AssistantMemoryRecord> _hydrateRecords(ResultSet rows) {
    if (rows.isEmpty) return const <AssistantMemoryRecord>[];
    final List<String> ids = <String>[
      for (final Row row in rows) row['id'] as String,
    ];
    final String ph = List<String>.filled(ids.length, '?').join(',');

    final Map<String, List<String>> entitiesById = <String, List<String>>{};
    for (final Row row in _database.select(
      'SELECT l.memory_id, e.name FROM memory_entity_links l '
      'JOIN memory_entities e ON e.id = l.entity_id '
      'WHERE l.memory_id IN ($ph) ORDER BY e.name',
      ids,
    )) {
      (entitiesById[row['memory_id'] as String] ??= <String>[]).add(
        row['name'] as String,
      );
    }

    final Map<String, List<AssistantMemoryObjectRef>> refsById =
        <String, List<AssistantMemoryObjectRef>>{};
    for (final Row row in _database.select(
      'SELECT memory_id, ref_id, ref_kind, ref_state, content_hash, checked_ms '
      'FROM memory_object_refs WHERE memory_id IN ($ph) ORDER BY ref_id',
      ids,
    )) {
      final AssistantMemoryRefKind? kind = AssistantMemoryRefKind.tryFromWire(
        row['ref_kind'] as String?,
      );
      if (kind == null) continue;
      (refsById[row['memory_id'] as String] ??= <AssistantMemoryObjectRef>[])
          .add(
            AssistantMemoryObjectRef(
              refId: row['ref_id'] as String,
              kind: kind,
              state: AssistantMemoryRefState.fromWire(
                row['ref_state'] as String?,
              ),
              contentHash: (row['content_hash'] as String?) ?? '',
              checkedMs: (row['checked_ms'] as int?) ?? 0,
            ),
          );
    }

    return <AssistantMemoryRecord>[
      for (final Row row in rows)
        () {
          final String id = row['id'] as String;
          final List<AssistantMemoryObjectRef> refEntries =
              refsById[id] ?? const <AssistantMemoryObjectRef>[];
          return AssistantMemoryRecord(
            id: id,
            scope: AssistantMemoryScope.fromWire(row['scope'] as String?),
            projectId: (row['project_id'] as String?) ?? '',
            module: (row['module_path'] as String?) ?? '',
            conversationId: (row['conversation_id'] as String?) ?? '',
            turnId: (row['turn_id'] as String?) ?? '',
            sourceMsgStart: row['source_msg_start'] as int?,
            sourceMsgEnd: row['source_msg_end'] as int?,
            kind: AssistantMemoryKind.fromWire(row['kind'] as String?),
            title: (row['title'] as String?) ?? '',
            summary: (row['summary'] as String?) ?? '',
            body: (row['body'] as String?) ?? '',
            rawQuote: (row['raw_quote'] as String?) ?? '',
            validFromMs: (row['valid_from_ms'] as int?) ?? 0,
            invalidAtMs: row['invalid_at_ms'] as int?,
            supersedesId: row['supersedes_id'] as String?,
            supersededById: row['superseded_by_id'] as String?,
            status: AssistantMemoryStatus.fromWire(row['status'] as String?),
            origin: AssistantMemoryOrigin.fromWire(row['origin'] as String?),
            confidence: (row['confidence'] as num?)?.toDouble() ?? 1.0,
            proofCount: (row['proof_count'] as int?) ?? 1,
            pinned: ((row['pinned'] as int?) ?? 0) != 0,
            manualModule: ((row['manual_module'] as int?) ?? 0) != 0,
            accessCount: (row['access_count'] as int?) ?? 0,
            lastAccessedMs: row['last_accessed_ms'] as int?,
            dedupHash: (row['dedup_hash'] as String?) ?? '',
            createdMs: (row['created_ms'] as int?) ?? 0,
            updatedMs: (row['updated_ms'] as int?) ?? 0,
            entities: entitiesById[id] ?? const <String>[],
            objectRefs: refEntries
                .map((AssistantMemoryObjectRef e) => e.refId)
                .toList(growable: false),
            objectRefEntries: refEntries,
          );
        }(),
    ];
  }

  List<String> _runFtsQuery(String table, List<String> terms, int limit) {
    if (terms.isEmpty) return const <String>[];
    final String ftsExpr = terms
        .map((String term) => '"${term.replaceAll('"', '""')}"')
        .join(' OR ');
    try {
      final ResultSet rows = _database.select(
        'SELECT m.id FROM $table f '
        'JOIN memories m ON m.rowid = f.rowid '
        'WHERE $table MATCH ? '
        'ORDER BY bm25($table) LIMIT ?',
        <Object?>[ftsExpr, limit],
      );
      return <String>[for (final Row row in rows) row['id'] as String];
    } on Exception {
      return const <String>[];
    }
  }

  List<String> _runSubstringFallback(
    List<AssistantMemoryRecord> candidates,
    List<String> terms,
  ) {
    if (terms.isEmpty) return const <String>[];
    final List<({String id, int hits})> scored = <({String id, int hits})>[];
    for (final AssistantMemoryRecord r in candidates) {
      final String haystack = <String>[
        r.title,
        r.summary,
        r.body,
        r.module,
        ...r.entities,
        ...r.objectRefs,
      ].join(' ').toLowerCase();
      int hits = 0;
      for (final String term in terms) {
        if (haystack.contains(term)) hits++;
      }
      if (hits > 0) scored.add((id: r.id, hits: hits));
    }
    scored.sort((a, b) => b.hits.compareTo(a.hits));
    return scored.map((e) => e.id).toList();
  }

  List<String> _expandGraphNeighbors(
    Set<String> seedIds,
    Set<String> allowIds,
  ) {
    final Set<String> out = <String>{};
    final List<String> anchors = <String>[];
    for (final String id in seedIds) {
      final ResultSet entityRows = _database.select(
        'SELECT entity_id FROM memory_entity_links WHERE memory_id=?',
        <Object?>[id],
      );
      for (final Row row in entityRows) {
        final String eid = row['entity_id'] as String;
        final ResultSet linked = _database.select(
          'SELECT memory_id FROM memory_entity_links WHERE entity_id=? LIMIT 10',
          <Object?>[eid],
        );
        for (final Row lr in linked) {
          final String mid = lr['memory_id'] as String;
          if (!seedIds.contains(mid) && allowIds.contains(mid)) out.add(mid);
        }
      }
      final ResultSet refRows = _database.select(
        'SELECT ref_id FROM memory_object_refs WHERE memory_id=?',
        <Object?>[id],
      );
      for (final Row row in refRows) {
        anchors.add(row['ref_id'] as String);
      }
      final ResultSet edgeRows = _database.select(
        'SELECT from_id, to_id FROM memory_edges '
        'WHERE (from_id=? OR to_id=?) '
        "AND relation IN ('supersedes','contradicts','supports','relates_to')",
        <Object?>['memory:$id', 'memory:$id'],
      );
      for (final Row row in edgeRows) {
        for (final String end in <String>[
          row['from_id'] as String,
          row['to_id'] as String,
        ]) {
          if (end.startsWith('memory:')) {
            final String mid = end.substring(7);
            if (!seedIds.contains(mid) && allowIds.contains(mid)) out.add(mid);
          }
        }
      }
    }
    if (anchors.isNotEmpty) {
      final String ph = List<String>.filled(anchors.length, '?').join(',');
      final ResultSet refLinked = _database.select(
        'SELECT memory_id FROM memory_object_refs WHERE ref_id IN ($ph) LIMIT 20',
        anchors,
      );
      for (final Row row in refLinked) {
        final String mid = row['memory_id'] as String;
        if (!seedIds.contains(mid) && allowIds.contains(mid)) out.add(mid);
      }
    }
    return out.toList();
  }

  Map<String, List<String>> _loadConflictIds(Iterable<String> ids) {
    final List<String> list = ids.toList();
    if (list.isEmpty) return const <String, List<String>>{};
    final Set<String> idSet = list.toSet();
    final Map<String, Set<String>> out = <String, Set<String>>{};
    for (final Row row in _database.select(
      "SELECT from_id, to_id FROM memory_edges WHERE relation='contradicts'",
    )) {
      final String from = row['from_id'] as String;
      final String to = row['to_id'] as String;
      if (!from.startsWith('memory:') || !to.startsWith('memory:')) continue;
      final String a = from.substring(7);
      final String b = to.substring(7);
      if (idSet.contains(a)) (out[a] ??= <String>{}).add(b);
      if (idSet.contains(b)) (out[b] ??= <String>{}).add(a);
    }
    return <String, List<String>>{
      for (final MapEntry<String, Set<String>> e in out.entries)
        e.key: e.value.toList()..sort(),
    };
  }

  static double _decayFactor(AssistantMemoryRecord record, int nowMs) {
    if (record.pinned) return 1.0;
    final int? halfLifeDays = record.kind.halfLifeDays;
    if (halfLifeDays == null) return 1.0;
    final int referenceMs = math.max(
      record.validFromMs,
      record.lastAccessedMs ?? record.updatedMs,
    );
    final double ageDays = math.max(0.0, (nowMs - referenceMs) / 86400000.0);
    // 访问强化：每被阅读一次延长有效半衰期。
    final double effectiveHalfLife =
        halfLifeDays * (1.0 + math.log(1 + record.accessCount) * 0.5);
    return math.pow(0.5, ageDays / effectiveHalfLife).toDouble().clamp(0.2, 1.0);
  }

  static final RegExp _queryRunPattern = RegExp(
    r'[\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF]+|[^\u3400-\u4DBF\u4E00-\u9FFF\uF900-\uFAFF\s,，。！？、；：()（）[\]{}]+',
  );

  static List<String> _extractTerms(String query) {
    const int maxTerms = 24;
    final Set<String> out = <String>{};
    for (final RegExpMatch match in _queryRunPattern.allMatches(
      query.toLowerCase(),
    )) {
      if (out.length >= maxTerms) break;
      final String token = (match.group(0) ?? '').trim();
      if (token.isEmpty) continue;
      if (!_cjkPattern.hasMatch(token)) {
        out.add(token);
        continue;
      }
      final List<int> runes = token.runes.toList();
      if (runes.length <= 3) {
        out.add(token);
        continue;
      }
      for (int i = 0; i + 3 <= runes.length && out.length < maxTerms; i++) {
        out.add(String.fromCharCodes(runes.sublist(i, i + 3)));
      }
    }
    return out.toList();
  }

  static List<String> _matchedFields(
    AssistantMemoryRecord record,
    List<String> terms,
  ) {
    final Map<String, String> fields = <String, String>{
      'title': record.title,
      'summary': record.summary,
      'body': record.body,
      'module': record.module,
      'entities': record.entities.join(' '),
      'objectRefs': record.objectRefs.join(' '),
    };
    return <String>[
      for (final MapEntry<String, String> entry in fields.entries)
        if (terms.any((String t) => entry.value.toLowerCase().contains(t)))
          entry.key,
    ];
  }

  static double _tokenOverlap(String a, String b) {
    final Set<String> ta = _ngrams(a);
    final Set<String> tb = _ngrams(b);
    if (ta.isEmpty || tb.isEmpty) return 0;
    final int inter = ta.intersection(tb).length;
    return inter / ta.union(tb).length;
  }

  static Set<String> _ngrams(String text) {
    final String clean = text
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll(RegExp(r'[，。！？、；：,.!?;:()（）「」『』"\x27`]+'), '');
    final List<int> runes = clean.runes.toList();
    if (runes.length <= 2) return clean.isEmpty ? <String>{} : <String>{clean};
    final Set<String> grams = <String>{};
    for (int i = 0; i + 1 < runes.length; i++) {
      grams.add(String.fromCharCodes(runes.sublist(i, i + 2)));
    }
    return grams;
  }

  static bool _sharesAny(List<String> a, List<String> b) {
    if (a.isEmpty || b.isEmpty) return false;
    final Set<String> sb = b.map((String s) => s.toLowerCase()).toSet();
    return a.any((String s) => sb.contains(s.toLowerCase()));
  }

  static String _escapeLike(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');
}
