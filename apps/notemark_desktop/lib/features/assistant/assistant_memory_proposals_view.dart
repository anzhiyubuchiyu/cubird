import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// 审校收件箱（Review Stack）：集中处理后台生成的合并、冲突、归档、过期引用提案。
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

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  Future<void> _load() async {
    final List<AssistantMemoryProposal> items = await widget.service
        .listMemoryProposals(widget.spaceId, projectId: widget.projectId);
    if (!mounted) return;
    setState(() {
      _proposals = items;
      _loading = false;
    });
  }

  Future<void> _resolve(String id, bool accept) async {
    await widget.service.resolveMemoryProposal(
      widget.spaceId,
      id,
      accept: accept,
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: const Text('记忆审校收件箱'),
      content: SizedBox(
        width: 620,
        height: 440,
        child: _loading
            ? const Center(child: NotemarkLoading())
            : _proposals.isEmpty
            ? const Center(child: Text('当前没有待处理的审校提案。'))
            : NotemarkScrollbar(
                child: ListView.separated(
                  itemCount: _proposals.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (BuildContext context, int index) {
                    final AssistantMemoryProposal item = _proposals[index];
                    return ListTile(
                      title: Text(item.kind.label),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (item.evidence.isNotEmpty) Text(item.evidence),
                          Text(
                            '目标：${item.targetIds.join(', ')}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      trailing: Wrap(
                        spacing: AppSpacing.xs,
                        children: <Widget>[
                          TextButton(
                            onPressed: () => _resolve(item.id, false),
                            child: const Text('忽略'),
                          ),
                          FilledButton(
                            onPressed: () => _resolve(item.id, true),
                            child: const Text('采纳'),
                          ),
                        ],
                      ),
                    );
                  },
                ),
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
