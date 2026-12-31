import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';
import 'assistant_service.dart';

/// 审校收件箱：集中处理后台生成的合并、冲突、归档、过期引用与活文档更新提案。
class AssistantMemoryProposalsDialog extends StatefulWidget {
  const AssistantMemoryProposalsDialog({
    super.key,
    required this.service,
    required this.spaceId,
    required this.projectId,
  });

  final AssistantService service;
  final String spaceId;
  final String projectId;

  @override
  State<AssistantMemoryProposalsDialog> createState() =>
      _AssistantMemoryProposalsDialogState();
}

class _AssistantMemoryProposalsDialogState
    extends State<AssistantMemoryProposalsDialog> {
  List<AssistantMemoryProposal> _proposals = <AssistantMemoryProposal>[];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  Future<void> _load() async {
    try {
      final List<AssistantMemoryProposal> items = await widget.service
          .listMemoryProposals(widget.spaceId, projectId: widget.projectId);
      if (!mounted) return;
      setState(() {
        _proposals = items;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '读取提案失败：$error';
        });
      }
    }
  }

  Future<void> _resolve(String id, bool accept) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.service.resolveMemoryProposal(
        widget.spaceId,
        id,
        accept: accept,
      );
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = '处理提案失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return AlertDialog(
      title: Row(
        children: <Widget>[
          const Text('审校收件箱'),
          const SizedBox(width: AppSpacing.sm),
          if (!_loading && _proposals.isNotEmpty)
            NotemarkNumeric(
              '${_proposals.length}',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
            ),
        ],
      ),
      content: SizedBox(
        width: 640,
        height: 440,
        child: _loading
            ? const Center(child: NotemarkLoading())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (_error != null) ...<Widget>[
                    NotemarkBanner(tone: NotemarkTone.danger, message: _error!),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  Expanded(
                    child: _proposals.isEmpty
                        ? Center(
                            child: Text(
                              '当前没有待处理的审校提案。',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : NotemarkScrollbar(
                            child: ListView.separated(
                              padding: const EdgeInsets.only(
                                right: AppScrollbar.gap,
                              ),
                              itemCount: _proposals.length,
                              separatorBuilder: (_, _) =>
                                  const AiHairlineRule(),
                              itemBuilder: (BuildContext context, int index) {
                                final AssistantMemoryProposal item =
                                    _proposals[index];
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: AppSpacing.md,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: AppSpacing.md,
                                    children: <Widget>[
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          spacing: AppSpacing.xs,
                                          children: <Widget>[
                                            Row(
                                              spacing: AppSpacing.sm,
                                              children: <Widget>[
                                                Text(
                                                  item.kind.label,
                                                  style: theme
                                                      .textTheme
                                                      .bodyMedium
                                                      ?.copyWith(
                                                        fontWeight:
                                                            FontWeight.w600,
                                                      ),
                                                ),
                                                Tooltip(
                                                  message: item.targetIds.join(
                                                    '\n',
                                                  ),
                                                  child: NotemarkNumeric(
                                                    '${item.targetIds.length} 项',
                                                    style: theme
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                          fontSize: AppTextSize
                                                              .footnote,
                                                          color: scheme
                                                              .onSurfaceVariant,
                                                        ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (item.evidence.isNotEmpty)
                                              Text(
                                                item.evidence,
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      color: scheme
                                                          .onSurfaceVariant,
                                                      height: 1.5,
                                                    ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      Wrap(
                                        spacing: AppSpacing.xs,
                                        children: <Widget>[
                                          TextButton(
                                            onPressed: _busy
                                                ? null
                                                : () =>
                                                      _resolve(item.id, false),
                                            child: const Text('忽略'),
                                          ),
                                          FilledButton(
                                            style: FilledButton.styleFrom(
                                              minimumSize: const Size(0, 32),
                                              visualDensity:
                                                  VisualDensity.standard,
                                            ),
                                            onPressed: _busy
                                                ? null
                                                : () => _resolve(item.id, true),
                                            child: const Text('采纳'),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                  ),
                ],
              ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
