import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

/// Sleep-time 整理结果。
class MemoryConsolidateOutcome {
  const MemoryConsolidateOutcome({
    this.checkedRefs = 0,
    this.staleRefs = 0,
    this.missingRefs = 0,
    this.updatedPages = 0,
    this.createdProposals = 0,
  });

  final int checkedRefs;
  final int staleRefs;
  final int missingRefs;
  final int updatedPages;
  final int createdProposals;
}

/// 空闲/手动整理器：核验文件引用过期状态、重建未手工锁定的项目活文档、生成冷记忆归档提案。
///
/// 不静默删除或覆盖人工编辑的活文档，所有破坏性变更仅写入 `memory_proposals`。
class MemoryConsolidator {
  MemoryConsolidator({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  static const int coldDaysThreshold = 180;

  Future<MemoryConsolidateOutcome> consolidate({
    required NotemarkDatabase aiDatabase,
    required String projectId,
    String? projectRoot,
  }) async {
    final int nowMs = _clock().millisecondsSinceEpoch;
    final SqliteAssistantMemoryStore memoryStore = SqliteAssistantMemoryStore(
      aiDatabase,
    );
    final SqliteAssistantMemoryPageStore pageStore =
        SqliteAssistantMemoryPageStore(aiDatabase);
    final SqliteAssistantMemoryProposalStore proposalStore =
        SqliteAssistantMemoryProposalStore(aiDatabase);

    final List<AssistantMemoryRecord> active = await memoryStore.listAll(
      projectId: projectId,
      includeSuperseded: false,
    );

    int checkedRefs = 0;
    int staleRefs = 0;
    int missingRefs = 0;
    int createdProposals = 0;

    // 1. 核验 code: 引用是否存在或内容已变更。
    final String root = (projectRoot ?? '').trim();
    if (root.isNotEmpty && p.isAbsolute(root)) {
      String? resolvedRoot;
      try {
        resolvedRoot = await Directory(root).resolveSymbolicLinks();
      } on FileSystemException {
        resolvedRoot = null;
      }
      if (resolvedRoot != null) {
        final List<AssistantMemoryProposal> pendingAll = await proposalStore
            .listPending(projectId: projectId);
        final Set<String> existingStaleProposals = <String>{
          for (final AssistantMemoryProposal prop in pendingAll)
            if (prop.kind == AssistantMemoryProposalKind.staleRef)
              for (final String target in prop.targetIds)
                '$target|${prop.proposedPayload['refId'] ?? ''}',
        };
        for (final AssistantMemoryRecord record in active) {
          for (final AssistantMemoryObjectRef ref in record.objectRefEntries) {
            if (ref.kind != AssistantMemoryRefKind.code) continue;
            checkedRefs++;
            final String normalizedTarget = p.normalize(
              p.join(resolvedRoot, ref.path),
            );
            final bool lexicallyContained =
                !p.isAbsolute(ref.path) &&
                p.isWithin(resolvedRoot, normalizedTarget);
            AssistantMemoryRefState nextState = AssistantMemoryRefState.valid;
            String hash = ref.contentHash;
            if (!lexicallyContained) {
              nextState = AssistantMemoryRefState.missing;
              missingRefs++;
            } else {
              final File file = File(normalizedTarget);
              try {
                if (!await file.exists()) {
                  nextState = AssistantMemoryRefState.missing;
                  missingRefs++;
                } else {
                  final String realPath = await file.resolveSymbolicLinks();
                  if (!p.isWithin(resolvedRoot, realPath)) {
                    nextState = AssistantMemoryRefState.missing;
                    missingRefs++;
                  } else {
                    final String currentHash = sha256
                        .convert(await file.readAsBytes())
                        .toString()
                        .substring(0, 16);
                    if (ref.contentHash.isNotEmpty &&
                        ref.contentHash != currentHash) {
                      nextState = AssistantMemoryRefState.stale;
                      staleRefs++;
                    }
                    hash = currentHash;
                  }
                }
              } on FileSystemException {
                nextState = AssistantMemoryRefState.missing;
                missingRefs++;
              }
            }
            await memoryStore.updateRefState(
              memoryId: record.id,
              refId: ref.refId,
              state: nextState,
              contentHash: hash,
              checkedMs: nowMs,
            );
            final String dedupKey = '${record.id}|${ref.refId}';
            if (nextState != AssistantMemoryRefState.valid &&
                existingStaleProposals.add(dedupKey)) {
              await proposalStore.create(
                projectId: projectId,
                kind: AssistantMemoryProposalKind.staleRef,
                targetIds: <String>[record.id],
                proposedPayload: <String, dynamic>{
                  'refId': ref.refId,
                  'state': nextState.wireName,
                },
                evidence:
                    '记忆「${record.title}」引用的 ${ref.refId} 状态为 ${nextState.wireName}。',
                nowMs: nowMs,
              );
              createdProposals++;
            }
          }
        }
      }
    }

    // 2. 重建未手工锁定的标准项目活文档（对已锁定页面生成的更新提案去重）。
    int updatedPages = 0;
    final Set<String> existingPageUpdates = <String>{
      for (final AssistantMemoryProposal prop
          in await proposalStore.listPending(projectId: projectId))
        if (prop.kind == AssistantMemoryProposalKind.updatePage)
          ...prop.targetIds,
    };
    final Map<String, ({String summary, String body, List<String> ids})>
    drafts = _buildStandardPages(active);
    for (final String slug in AssistantMemoryPage.standardSlugs) {
      final draft = drafts[slug]!;
      if (draft.ids.isEmpty) continue;
      final AssistantMemoryPage? existing = await pageStore.read(
        projectId,
        slug,
      );
      if (existing != null && existing.bodyMd == draft.body) continue;
      if (existing != null && existing.userEdited) {
        if (existingPageUpdates.add(existing.id)) {
          await proposalStore.create(
            projectId: projectId,
            kind: AssistantMemoryProposalKind.updatePage,
            targetIds: <String>[existing.id],
            proposedPayload: <String, dynamic>{
              'slug': slug,
              'summary': draft.summary,
              'bodyMd': draft.body,
              'sourceMemoryIds': draft.ids,
            },
            evidence: '检测到新记忆可更新手工编辑过的活文档「${existing.title}」。',
            nowMs: nowMs,
          );
          createdProposals++;
        }
        continue;
      }
      await pageStore.upsert(
        projectId: projectId,
        slug: slug,
        title: AssistantMemoryPage.titleForSlug(slug),
        summary: draft.summary,
        bodyMd: draft.body,
        sourceMemoryIds: draft.ids,
        userEdited: false,
        nowMs: nowMs,
      );
      updatedPages++;
    }

    // 3. 为长期未访问的冷非置顶记忆生成归档提案。
    final Set<String> existingArchiveTargets = <String>{
      for (final AssistantMemoryProposal prop
          in await proposalStore.listPending(projectId: projectId))
        if (prop.kind == AssistantMemoryProposalKind.archive) ...prop.targetIds,
    };
    final int cutoffMs = nowMs - coldDaysThreshold * 86400000;
    for (final AssistantMemoryRecord record in active) {
      if (record.pinned ||
          record.kind == AssistantMemoryKind.constraint ||
          existingArchiveTargets.contains(record.id)) {
        continue;
      }
      final int lastTouch = record.lastAccessedMs ?? record.updatedMs;
      if (lastTouch < cutoffMs) {
        await proposalStore.create(
          projectId: projectId,
          kind: AssistantMemoryProposalKind.archive,
          targetIds: <String>[record.id],
          proposedPayload: <String, dynamic>{'id': record.id},
          evidence: '超过 $coldDaysThreshold 天未访问，建议归档以降低检索噪声。',
          nowMs: nowMs,
        );
        createdProposals++;
      }
    }

    return MemoryConsolidateOutcome(
      checkedRefs: checkedRefs,
      staleRefs: staleRefs,
      missingRefs: missingRefs,
      updatedPages: updatedPages,
      createdProposals: createdProposals,
    );
  }

  /// 直接重建单个活文档（供 `memory_pages(action='refresh')` 调用）。
  Future<AssistantMemoryPage?> refreshPage({
    required NotemarkDatabase aiDatabase,
    required String projectId,
    required String slug,
  }) async {
    final SqliteAssistantMemoryStore memoryStore = SqliteAssistantMemoryStore(
      aiDatabase,
    );
    final SqliteAssistantMemoryPageStore pageStore =
        SqliteAssistantMemoryPageStore(aiDatabase);
    final List<AssistantMemoryRecord> active = await memoryStore.listAll(
      projectId: projectId,
      includeSuperseded: false,
    );
    final draft = _buildStandardPages(active)[slug];
    if (draft == null) return null;
    final AssistantMemoryPage? existing = await pageStore.read(projectId, slug);
    if (existing != null && existing.userEdited) return existing;
    return pageStore.upsert(
      projectId: projectId,
      slug: slug,
      title: AssistantMemoryPage.titleForSlug(slug),
      summary: draft.summary,
      bodyMd: draft.body,
      sourceMemoryIds: draft.ids,
      userEdited: false,
      nowMs: _clock().millisecondsSinceEpoch,
    );
  }

  static Map<String, ({String summary, String body, List<String> ids})>
  _buildStandardPages(List<AssistantMemoryRecord> active) {
    List<AssistantMemoryRecord> filter(Set<AssistantMemoryKind> kinds) => active
        .where((AssistantMemoryRecord r) => kinds.contains(r.kind))
        .toList();

    ({String summary, String body, List<String> ids}) format(
      List<AssistantMemoryRecord> items,
    ) {
      if (items.isEmpty) {
        return (summary: '', body: '', ids: const <String>[]);
      }
      final StringBuffer body = StringBuffer();
      final List<String> ids = <String>[];
      for (final AssistantMemoryRecord r in items.take(30)) {
        ids.add(r.id);
        final String refs = r.objectRefs.isEmpty
            ? ''
            : '（${r.objectRefs.take(3).join(', ')}）';
        body.writeln('- **${r.title}**$refs：${r.displaySummary}');
      }
      final String summary = truncateMemoryRunes(
        items.take(3).map((AssistantMemoryRecord r) => r.title).join('；'),
        180,
      );
      return (summary: summary, body: body.toString().trimRight(), ids: ids);
    }

    return <String, ({String summary, String body, List<String> ids})>{
      'overview': format(
        filter(<AssistantMemoryKind>{
          AssistantMemoryKind.fact,
          AssistantMemoryKind.decision,
        }),
      ),
      'conventions': format(
        filter(<AssistantMemoryKind>{
          AssistantMemoryKind.constraint,
          AssistantMemoryKind.lesson,
        }),
      ),
      'decisions': format(
        filter(<AssistantMemoryKind>{AssistantMemoryKind.decision}),
      ),
      'preferences': format(
        filter(<AssistantMemoryKind>{AssistantMemoryKind.preference}),
      ),
    };
  }
}
