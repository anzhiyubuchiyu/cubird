import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';
import 'codebase_graph.dart';
import 'assistant_memory_graph_projection.dart';

/// 图谱节点的中文种类名。
String memoryGraphKind(String kind) => switch (kind) {
  'project' => '项目',
  'fact' => '事实',
  'preference' => '偏好',
  'decision' => '决定',
  'lesson' => '踩坑经验',
  'constraint' => '硬约束',
  'handoff' => '任务交接',
  'module' => '模块',
  'entity' => '实体',
  'code-file' => '代码资产',
  'code-symbol' => '符号',
  'object' => '认知对象',
  _ => '对象',
};

String memoryGraphIcon(String kind) => switch (kind) {
  'project' => 'list-tree',
  'fact' => 'file-text',
  'preference' => 'heart',
  'decision' => 'git-branch',
  'lesson' => 'lightbulb',
  'constraint' => 'shield',
  'handoff' => 'arrow-right-left',
  'module' => 'folder',
  'entity' => 'tag',
  'code-file' => 'code',
  'code-symbol' => 'function-square',
  'object' => 'package',
  _ => 'circle',
};

/// 选中对象的证据详情与可导航关系（发丝线分节 + 双列等宽元数据）。
class AssistantMemoryGraphInspector extends StatelessWidget {
  const AssistantMemoryGraphInspector({
    super.key,
    required this.node,
    required this.projection,
    required this.projectLabel,
    required this.modules,
    required this.onFocus,
    required this.onClose,
    required this.onAssign,
    this.onOpenConversation,
    this.conversationTitle,
    this.conversationTargetId = '',
  });

  final AssistantMemoryGraphNode node;
  final AssistantMemoryGraphProjection projection;
  final String? projectLabel;
  final List<String> modules;
  final ValueChanged<AssistantMemoryGraphNode> onFocus;
  final VoidCallback onClose;
  final ValueChanged<String> onAssign;
  final ValueChanged<String>? onOpenConversation;

  /// 记忆绑定会话的标题；`null` 表示会话已删除（记忆仍保留会话绑定）。
  final String? conversationTitle;

  /// 打开来源会话时使用的会话 id：子代理子会话映射到父会话。
  final String conversationTargetId;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color muted = scheme.onSurfaceVariant;
    final CodeEntry? entry = projection.entriesByNodeId[node.id];
    final List<AssistantMemoryGraphEdge> relations = projection.relationsOf(
      node.id,
    );
    final AssistantMemoryRecord? record = node.record;
    final int outgoing = relations.where((edge) => edge.from == node.id).length;

    return Material(
      color: context.surfaces.raised,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.only(left: AppSpacing.lg, right: 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '证据详情',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: AppTextSize.footnote,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.25,
                        color: muted,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭详情',
                    visualDensity: VisualDensity.compact,
                    onPressed: onClose,
                    icon: LucideIcon('x', size: 15, color: muted),
                  ),
                ],
              ),
            ),
          ),
          const AiHairlineRule(),
          Expanded(
            child: NotemarkScrollbar(
              child: ListView.builder(
                key: ValueKey<String>(node.id),
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.lg,
                  AppSpacing.xl,
                ),
                itemCount: 1 + relations.length,
                itemBuilder: (BuildContext context, int index) {
                  if (index > 0) {
                    final AssistantMemoryGraphEdge edge = relations[index - 1];
                    final bool isOutgoing = edge.from == node.id;
                    final AssistantMemoryGraphNode target =
                        projection.byId[isOutgoing ? edge.to : edge.from]!;
                    return InkWell(
                      onTap: () => onFocus(target),
                      borderRadius: BorderRadius.circular(AppRadius.xs),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: AppSpacing.sm,
                          children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: LucideIcon(
                                isOutgoing ? 'arrow-right' : 'arrow-left',
                                size: 13,
                                color: muted,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 1,
                                children: <Widget>[
                                  Text(
                                    target.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurface,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  Text(
                                    '${isOutgoing ? '指向' : '来自'} · ${edge.relation}',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      // 种类与状态行
                      Wrap(
                        spacing: AppSpacing.xs,
                        runSpacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.onSurface.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(AppRadius.xs),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: <Widget>[
                                LucideIcon(
                                  memoryGraphIcon(node.kind),
                                  size: 12,
                                  color: muted,
                                ),
                                Text(
                                  memoryGraphKind(node.kind),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurface,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (record != null && record.pinned)
                            _StatusChip(
                              label: '置顶',
                              color: scheme.primary,
                            ),
                          if (record != null &&
                              record.status != AssistantMemoryStatus.active)
                            _StatusChip(
                              label: record.status.label,
                              color:
                                  record.status ==
                                      AssistantMemoryStatus.conflicted
                                  ? scheme.error
                                  : muted,
                            ),
                          if (record != null && record.hasStaleRef)
                            _StatusChip(
                              label: '引用待核验',
                              color: scheme.error,
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      // 主正文
                      AppSelectableText(
                        record?.body ?? node.title,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontSize: 14.5,
                          height: 1.6,
                          color: scheme.onSurface,
                        ),
                      ),
                      if (record != null &&
                          record.summary.isNotEmpty &&
                          record.summary != record.body)
                        _EvidenceField('一句话要点', record.summary),
                      if (record != null && record.rawQuote.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.md),
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.md,
                              AppSpacing.xs,
                              0,
                              AppSpacing.xs,
                            ),
                            decoration: BoxDecoration(
                              border: Border(
                                left: BorderSide(
                                  width: 2,
                                  color: scheme.primary.withValues(alpha: 0.45),
                                ),
                              ),
                            ),
                            child: AppSelectableText(
                              record.rawQuote,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: muted,
                                height: 1.55,
                              ),
                            ),
                          ),
                        ),
                      const SizedBox(height: AppSpacing.lg),
                      const AiHairlineRule(),
                      if (entry != null) ...<Widget>[
                        _EvidenceField(
                          '对象标识',
                          entry.id,
                          mono: true,
                          copy: true,
                        ),
                        _EvidenceField('类型', entry.type),
                        _EvidenceField(
                          '源码位置',
                          entry.line > 0
                              ? '${entry.path}:${entry.line}'
                              : entry.path,
                          mono: true,
                          copy: true,
                        ),
                      ] else ...<Widget>[
                        if (record != null)
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.md),
                            child: _MetaGrid(
                              items: <({String label, String value})>[
                                (label: '来源', value: record.origin.label),
                                (
                                  label: '置信度',
                                  value: '${(record.confidence * 100).round()}%',
                                ),
                                if (projectLabel?.isNotEmpty == true)
                                  (label: '项目', value: projectLabel!),
                                if (record.createdMs > 0)
                                  (
                                    label: '保存日期',
                                    value: MaterialLocalizations.of(context)
                                        .formatShortDate(
                                          DateTime.fromMillisecondsSinceEpoch(
                                            record.createdMs,
                                          ),
                                        ),
                                  ),
                                if (record.invalidAtMs != null)
                                  (
                                    label: '失效日期',
                                    value: MaterialLocalizations.of(context)
                                        .formatShortDate(
                                          DateTime.fromMillisecondsSinceEpoch(
                                            record.invalidAtMs!,
                                          ),
                                        ),
                                  ),
                              ],
                            ),
                          ),
                        if (record != null && record.hasStaleRef)
                          _EvidenceField(
                            '引用告警',
                            record.objectRefEntries
                                .where(
                                  (r) =>
                                      r.state != AssistantMemoryRefState.valid,
                                )
                                .map((r) => '${r.refId} (${r.state.wireName})')
                                .join('、'),
                            mono: true,
                          ),
                        if (record != null && record.entities.isNotEmpty)
                          _EvidenceField('关联实体', record.entities.join('、')),
                        if (record != null && record.objectRefs.isNotEmpty)
                          _EvidenceField(
                            '代码引用',
                            record.objectRefs.join('\n'),
                            mono: true,
                            copy: true,
                          ),
                        if (record != null) ...<Widget>[
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.md),
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: 2,
                                    children: <Widget>[
                                      Text(
                                        '所属模块',
                                        style: _metaLabelStyle(theme),
                                      ),
                                      Text(
                                        node.module.isEmpty
                                            ? '未归属'
                                            : node.module,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: scheme.onSurface,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                PopupMenuButton<String>(
                                  tooltip: '手动调整记忆归属',
                                  onSelected: onAssign,
                                  itemBuilder: (BuildContext context) =>
                                      <PopupMenuEntry<String>>[
                                        CheckedPopupMenuItem<String>(
                                          value: '',
                                          checked: node.module.isEmpty,
                                          child: const Text('未归属'),
                                        ),
                                        for (final String module in modules)
                                          CheckedPopupMenuItem<String>(
                                            value: module,
                                            checked: node.module == module,
                                            child: Text(
                                              module,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                      ],
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: AppSpacing.sm,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      '调整',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: AppTextSize.footnote,
                                            color: scheme.primary,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.md),
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: 2,
                                    children: <Widget>[
                                      Text(
                                        '来源会话',
                                        style: _metaLabelStyle(theme),
                                      ),
                                      Text(
                                        node.conversationId.isEmpty
                                            ? '未绑定会话'
                                            : (conversationTitle ?? '已删除会话'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(color: scheme.onSurface),
                                      ),
                                    ],
                                  ),
                                ),
                                if (node.conversationId.isNotEmpty &&
                                    conversationTitle != null &&
                                    onOpenConversation != null)
                                  TextButton(
                                    onPressed: () => onOpenConversation!(
                                      conversationTargetId.isEmpty
                                          ? node.conversationId
                                          : conversationTargetId,
                                    ),
                                    style: TextButton.styleFrom(
                                      minimumSize: const Size(0, 28),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: AppSpacing.sm,
                                      ),
                                    ),
                                    child: const Text('打开来源会话'),
                                  ),
                              ],
                            ),
                          ),
                          _EvidenceField('记忆标识', record.id, mono: true),
                        ],
                      ],
                      const SizedBox(height: AppSpacing.lg),
                      const AiHairlineRule(),
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        children: <Widget>[
                          Text('关系', style: _metaLabelStyle(theme)),
                          const Spacer(),
                          NotemarkNumeric(
                            relations.isEmpty
                                ? '0'
                                : '入 ${relations.length - outgoing} · 出 $outgoing',
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: AppTextSize.footnote,
                              color: muted,
                            ),
                          ),
                        ],
                      ),
                      if (relations.isEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpacing.xs),
                          child: Text(
                            '此对象暂无可解析的关系。',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: muted,
                            ),
                          ),
                        )
                      else
                        const SizedBox(height: AppSpacing.xs),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

TextStyle? _metaLabelStyle(ThemeData theme) =>
    theme.textTheme.labelSmall?.copyWith(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.25,
      color: theme.colorScheme.onSurfaceVariant,
    );

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.xs),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

class _MetaGrid extends StatelessWidget {
  const _MetaGrid({required this.items});

  final List<({String label, String value})> items;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Wrap(
      spacing: AppSpacing.lg,
      runSpacing: AppSpacing.md,
      children: <Widget>[
        for (final ({String label, String value}) item in items)
          SizedBox(
            width: 112,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: <Widget>[
                Text(item.label, style: _metaLabelStyle(theme)),
                NotemarkNumeric(
                  item.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _EvidenceField extends StatelessWidget {
  const _EvidenceField(
    this.label,
    this.value, {
    this.mono = false,
    this.copy = false,
  });

  final String label;
  final String value;
  final bool mono;
  final bool copy;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (copy)
            Row(
              children: <Widget>[
                Expanded(child: Text(label, style: _metaLabelStyle(theme))),
                IconButton(
                  tooltip: '复制对象标识',
                  visualDensity: VisualDensity.compact,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: value));
                    if (!context.mounted) return;
                    NotemarkToast.show(context, '已复制对象标识');
                  },
                  icon: LucideIcon(
                    'copy',
                    size: 13,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            )
          else
            Text(label, style: _metaLabelStyle(theme)),
          const SizedBox(height: 3),
          AppSelectableText(
            value,
            style: theme.textTheme.bodySmall?.copyWith(
              height: 1.55,
              fontFamily: mono ? NotemarkTheme.monoFont : null,
              fontFamilyFallback: mono ? NotemarkTheme.monoFallback : null,
              fontSize: mono ? AppTextSize.footnote : null,
              color: mono
                  ? theme.colorScheme.onSurfaceVariant
                  : theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}
