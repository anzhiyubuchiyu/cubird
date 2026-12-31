import 'dart:convert';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';

/// 蒸馏调用模型的函数签名：接收系统指令与精简会话片段，返回纯文本 JSON。
typedef MemoryDistillCaller = Future<String> Function({
  required AiProviderConfig config,
  required String systemPrompt,
  required String userContent,
});

/// 会话边界自动蒸馏结果。
class MemoryDistillOutcome {
  const MemoryDistillOutcome({
    this.skipped = false,
    this.saved = 0,
    this.deduplicated = 0,
    this.droppedSensitive = 0,
    this.proposals = 0,
    this.error,
  });

  final bool skipped;
  final int saved;
  final int deduplicated;
  final int droppedSensitive;
  final int proposals;
  final String? error;
}

/// 借用宿主模型在压缩前（PreCompact）或会话空闲时增量蒸馏长期记忆。
///
/// 蒸馏产物统一标记 `origin = distilled`、置信度封顶 `0.85`，
/// 敏感信息直接整条丢弃，且绝不覆盖用户明确确认的置顶约束。
class MemoryDistiller {
  MemoryDistiller({
    MemoryDistillCaller? caller,
    DateTime Function()? clock,
  }) : _caller = caller ?? _defaultCaller,
       _clock = clock ?? DateTime.now;

  final MemoryDistillCaller _caller;
  final DateTime Function() _clock;

  static const int maxItemsPerBatch = 5;
  static const int minNewMessagesForIdle = 4;
  static const double maxDistilledConfidence = 0.85;

  static const String _systemPrompt = '''
You are a long-term memory distiller. Extract only durable, reusable project facts, user preferences, architectural decisions, lessons learned, hard constraints, or task handoff states from the new conversation messages.
Strict rules:
1. Do not store raw transcripts, small talk, transient debug output, full source files, sensitive credentials, or unsupported speculation.
2. Prioritize explicit user decisions, conventions, and corrections.
3. Write title, summary, body, and rawQuote in the same language as the conversation.
4. If nothing is worth keeping long-term, return {"items":[]}.
5. Output at most 5 items as a strict JSON object with no Markdown code fences:
{
  "items": [
    {
      "kind": "fact|preference|decision|lesson|constraint|handoff",
      "title": "Short title (max 60 characters)",
      "summary": "One-sentence summary (max 160 characters)",
      "body": "Concise complete body",
      "rawQuote": "Key verbatim quote (optional)",
      "entities": ["entity1"],
      "objectRefs": ["code:<repo-relative-path>"],
      "confidence": 0.7
    }
  ]
}
''';

  Future<MemoryDistillOutcome> distill({
    required NotemarkDatabase aiDatabase,
    required String conversationId,
    required String projectId,
    required AiProviderConfig config,
    required String reason,
    bool force = false,
  }) async {
    if (!config.runtimeMemoryEnabled || !config.autoDistillEnabled) {
      return const MemoryDistillOutcome(skipped: true);
    }
    if (!config.dataPermissions.canWrite(AssistantDataDomain.memory)) {
      return const MemoryDistillOutcome(skipped: true);
    }
    final SqliteAssistantMemoryDistillStore stateStore =
        SqliteAssistantMemoryDistillStore(aiDatabase);
    final AssistantMemoryDistillState state = await stateStore.read(
      conversationId,
    );
    if (state.status == 'running') {
      return const MemoryDistillOutcome(skipped: true);
    }

    final rows = aiDatabase.select(
      'SELECT position, payload FROM messages '
      'WHERE conversation_id=? AND position > ? '
      'ORDER BY position ASC LIMIT 80',
      <Object?>[conversationId, state.lastDistilledPosition],
    );
    if (rows.isEmpty) return const MemoryDistillOutcome(skipped: true);

    final List<({int pos, String role, String text})> messages =
        <({int pos, String role, String text})>[];
    int maxPosition = state.lastDistilledPosition;
    for (final row in rows) {
      final int pos = row['position'] as int;
      if (pos > maxPosition) maxPosition = pos;
      final String rawPayload = row['payload'] as String;
      final Object? decoded = jsonDecode(rawPayload);
      if (decoded is! Map<String, dynamic>) continue;
      final String role = (decoded['role'] as String?) ?? '';
      if (role != 'user' && role != 'assistant') continue;
      final String content = ((decoded['content'] as String?) ?? '').trim();
      if (content.isEmpty) continue;
      messages.add((pos: pos, role: role, text: truncateMemoryRunes(content, 500)));
    }
    if (messages.isEmpty) {
      await stateStore.markDone(
        conversationId: conversationId,
        position: maxPosition,
        reason: reason,
        nowMs: _clock().millisecondsSinceEpoch,
      );
      return const MemoryDistillOutcome(skipped: true);
    }
    if (!force &&
        reason == 'idle' &&
        messages.length < minNewMessagesForIdle) {
      return const MemoryDistillOutcome(skipped: true);
    }

    await stateStore.markRunning(conversationId, reason: reason);
    try {
      final String transcript = messages
          .map((m) => '[#${m.pos} ${m.role}] ${m.text}')
          .join('\n');
      final String rawResponse = await _caller(
        config: config,
        systemPrompt: _systemPrompt,
        userContent: transcript,
      ).timeout(const Duration(seconds: 25));

      final List<Map<String, dynamic>> items = _parseItems(rawResponse);
      final SqliteAssistantMemoryStore store = SqliteAssistantMemoryStore(
        aiDatabase,
      );
      final int nowMs = _clock().millisecondsSinceEpoch;
      final int startPos = messages.first.pos;
      final int endPos = messages.last.pos;
      int saved = 0;
      int deduplicated = 0;
      int droppedSensitive = 0;
      int proposals = 0;

      for (final Map<String, dynamic> item in items.take(maxItemsPerBatch)) {
        final AssistantMemoryKind? kind = AssistantMemoryKind.tryFromWire(
          item['kind'] as String?,
        );
        if (kind == null || kind == AssistantMemoryKind.module) continue;
        final String rawBody = ((item['body'] as String?) ?? '').trim();
        if (rawBody.isEmpty) continue;

        final MemoryDefenseResult bodyDefense = MemoryDefense.sanitize(
          rawBody,
          blockOnSensitive: true,
        );
        if (bodyDefense.blocked || bodyDefense.text.isEmpty) {
          droppedSensitive++;
          continue;
        }
        final String rawTitle = ((item['title'] as String?) ?? '').trim();
        final MemoryDefenseResult titleDefense = MemoryDefense.sanitize(
          rawTitle.isEmpty ? deriveMemoryTitle(bodyDefense.text) : rawTitle,
          blockOnSensitive: true,
        );
        if (titleDefense.blocked) {
          droppedSensitive++;
          continue;
        }
        final String rawSummary = ((item['summary'] as String?) ?? '').trim();
        final String safeSummary = rawSummary.isEmpty
            ? deriveMemorySummary(bodyDefense.text)
            : MemoryDefense.sanitize(
                rawSummary,
                blockOnSensitive: true,
              ).text;
        final String rawQuote = ((item['rawQuote'] as String?) ?? '').trim();
        final String safeQuote = rawQuote.isEmpty
            ? ''
            : MemoryDefense.sanitize(rawQuote, blockOnSensitive: true).text;

        final List<String> entities = <String>{
          for (final Object? e
              in (item['entities'] as List?) ?? const <Object?>[])
            if (e is String && e.trim().isNotEmpty)
              truncateMemoryRunes(e.trim(), 64),
        }.take(8).toList();
        final List<String> objectRefs = <String>{
          for (final Object? r
              in (item['objectRefs'] as List?) ?? const <Object?>[])
            if (r is String && isValidObjectRef(r.trim())) r.trim(),
        }.take(8).toList();

        final double rawConf =
            (item['confidence'] as num?)?.toDouble() ?? 0.65;
        final double confidence = rawConf.clamp(0.1, maxDistilledConfidence);
        final String dedupHash = computeMemoryDedupHash(kind, bodyDefense.text);
        final AssistantMemoryRecord record = AssistantMemoryRecord(
          id: 'mem-distill-$nowMs-$dedupHash',
          scope: projectId.isEmpty
              ? AssistantMemoryScope.global
              : AssistantMemoryScope.project,
          projectId: projectId,
          conversationId: conversationId,
          sourceMsgStart: startPos,
          sourceMsgEnd: endPos,
          kind: kind,
          title: truncateMemoryRunes(titleDefense.text, 80),
          summary: truncateMemoryRunes(safeSummary, 200),
          body: truncateMemoryRunes(bodyDefense.text, 1200),
          rawQuote: truncateMemoryRunes(safeQuote, 600),
          origin: AssistantMemoryOrigin.distilled,
          confidence: confidence,
          dedupHash: dedupHash,
          createdMs: nowMs,
          updatedMs: nowMs,
          entities: entities,
          objectRefs: objectRefs,
        );
        final MemorySaveOutcome outcome = await store.saveWithResolution(
          record,
          nowMs: nowMs,
          autoDistilled: true,
        );
        if (outcome.deduplicated) {
          deduplicated++;
        } else {
          saved++;
        }
        if (outcome.proposalId != null) proposals++;
      }

      await stateStore.markDone(
        conversationId: conversationId,
        position: maxPosition,
        reason: reason,
        nowMs: nowMs,
      );
      return MemoryDistillOutcome(
        saved: saved,
        deduplicated: deduplicated,
        droppedSensitive: droppedSensitive,
        proposals: proposals,
      );
    } catch (error) {
      await stateStore.markFailed(
        conversationId: conversationId,
        reason: reason,
        error: '$error',
      );
      return MemoryDistillOutcome(error: '$error');
    }
  }

  static List<Map<String, dynamic>> _parseItems(String raw) {
    final String cleaned = raw
        .trim()
        .replaceAll(RegExp(r'^```(?:json)?\s*'), '')
        .replaceAll(RegExp(r'\s*```$'), '')
        .trim();
    final int start = cleaned.indexOf('{');
    final int end = cleaned.lastIndexOf('}');
    if (start < 0 || end <= start) return const <Map<String, dynamic>>[];
    final Object? decoded = jsonDecode(cleaned.substring(start, end + 1));
    if (decoded is! Map<String, dynamic>) return const <Map<String, dynamic>>[];
    final Object? list = decoded['items'];
    if (list is! List) return const <Map<String, dynamic>>[];
    return <Map<String, dynamic>>[
      for (final Object? entry in list)
        if (entry is Map<String, dynamic>) entry,
    ];
  }

  static Future<String> _defaultCaller({
    required AiProviderConfig config,
    required String systemPrompt,
    required String userContent,
  }) async {
    final AssistantChatGateway gateway = AssistantGatewayFactory.create(config);
    try {
      final StringBuffer buffer = StringBuffer();
      await for (final ChatChunk chunk in gateway.stream(
        ChatRequest(
          model: config.model,
          systemPrompt: systemPrompt,
          maxTokens: 1024,
          messages: <AssistantMessage>[
            AssistantMessage(
              role: AssistantRole.user,
              content: userContent,
              createdMs: DateTime.now().millisecondsSinceEpoch,
            ),
          ],
        ),
      )) {
        if (chunk.textReplacement != null) {
          buffer
            ..clear()
            ..write(chunk.textReplacement);
        } else if (chunk.text.isNotEmpty) {
          buffer.write(chunk.text);
        }
        if (chunk.error != null) throw AssistantChatException(chunk.error!);
      }
      return buffer.toString();
    } finally {
      await gateway.close();
    }
  }
}
