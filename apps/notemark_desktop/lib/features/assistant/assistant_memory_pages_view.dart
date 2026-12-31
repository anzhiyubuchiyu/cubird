import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'assistant_service.dart';

/// 项目活文档（Pages / Mental Models）浏览与编辑对话框。
class AssistantMemoryPagesDialog extends StatefulWidget {
  const AssistantMemoryPagesDialog({
    super.key,
    required this.service,
    required this.spaceId,
    required this.projectId,
  });

  final AssistantService service;
  final String spaceId;
  final String projectId;

  @override
  State<AssistantMemoryPagesDialog> createState() =>
      _AssistantMemoryPagesDialogState();
}

class _AssistantMemoryPagesDialogState
    extends State<AssistantMemoryPagesDialog> {
  List<AssistantMemoryPage> _pages = <AssistantMemoryPage>[];
  String _selectedSlug = AssistantMemoryPage.standardSlugs.first;
  final TextEditingController _summary = TextEditingController();
  final TextEditingController _body = TextEditingController();
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  @override
  void dispose() {
    _summary.dispose();
    _body.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final List<AssistantMemoryPage> pages = await widget.service
        .loadMemoryPages(widget.spaceId, widget.projectId);
    if (!mounted) return;
    setState(() {
      _pages = pages;
      _loading = false;
      _syncEditors();
    });
  }

  void _syncEditors() {
    final AssistantMemoryPage? current = _pages
        .where((p) => p.slug == _selectedSlug)
        .firstOrNull;
    _summary.text = current?.summary ?? '';
    _body.text = current?.bodyMd ?? '';
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.service.saveMemoryPage(
        widget.spaceId,
        projectId: widget.projectId,
        slug: _selectedSlug,
        title: AssistantMemoryPage.titleForSlug(_selectedSlug),
        summary: _summary.text.trim(),
        bodyMd: _body.text.trim(),
        userEdited: true,
      );
      await _load();
      if (mounted) NotemarkToast.show(context, '已保存并锁定为人工编辑');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _refresh() async {
    setState(() => _saving = true);
    try {
      await widget.service.refreshMemoryPage(
        widget.spaceId,
        projectId: widget.projectId,
        slug: _selectedSlug,
      );
      await _load();
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AssistantMemoryPage? current = _pages
        .where((p) => p.slug == _selectedSlug)
        .firstOrNull;
    return AlertDialog(
      title: const Text('项目活文档'),
      content: SizedBox(
        width: 720,
        height: 480,
        child: _loading
            ? const Center(child: NotemarkLoading())
            : Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  SizedBox(
                    width: 160,
                    child: ListView(
                      children: <Widget>[
                        for (final String slug
                            in AssistantMemoryPage.standardSlugs)
                          ListTile(
                            dense: true,
                            selected: slug == _selectedSlug,
                            title: Text(AssistantMemoryPage.titleForSlug(slug)),
                            subtitle: _pages.any((p) => p.slug == slug && p.userEdited)
                                ? const Text('人工锁定')
                                : null,
                            onTap: () => setState(() {
                              _selectedSlug = slug;
                              _syncEditors();
                            }),
                          ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(left: AppSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          TextField(
                            controller: _summary,
                            decoration: const InputDecoration(
                              labelText: 'L0 摘要（会话启动注入）',
                              isDense: true,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.sm),
                          Expanded(
                            child: TextField(
                              controller: _body,
                              maxLines: null,
                              expands: true,
                              textAlignVertical: TextAlignVertical.top,
                              decoration: const InputDecoration(
                                labelText: 'Markdown 正文',
                                alignLabelWithHint: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          if (current != null)
                            Text(
                              'v${current.version} · 来源记忆 ${current.sourceMemoryIds.length} 条'
                              '${current.userEdited ? ' · 已人工编辑锁定' : ''}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : _refresh,
          child: const Text('从记忆刷新'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
