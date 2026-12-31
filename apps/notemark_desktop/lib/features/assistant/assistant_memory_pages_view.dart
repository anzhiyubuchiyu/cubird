import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';
import 'assistant_service.dart';

/// 项目活文档浏览与编辑对话框（双栏发丝线布局）。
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
  String? _error;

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
    try {
      final List<AssistantMemoryPage> pages = await widget.service
          .loadMemoryPages(widget.spaceId, widget.projectId);
      if (!mounted) return;
      setState(() {
        _pages = pages;
        _loading = false;
        _error = null;
        _syncEditors();
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '读取活文档失败：$error';
        });
      }
    }
  }

  void _syncEditors() {
    final AssistantMemoryPage? current = _pages
        .where((AssistantMemoryPage p) => p.slug == _selectedSlug)
        .firstOrNull;
    _summary.text = current?.summary ?? '';
    _body.text = current?.bodyMd ?? '';
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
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
    } on Object catch (error) {
      if (mounted) setState(() => _error = '保存失败：$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _refresh() async {
    final AssistantMemoryPage? current = _pages
        .where((AssistantMemoryPage p) => p.slug == _selectedSlug)
        .firstOrNull;
    if (current?.userEdited == true) {
      setState(() => _error = '该文档已人工编辑锁定，后台刷新不会覆盖；如需更新请在审校收件箱采纳提案或手动编辑。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.service.refreshMemoryPage(
        widget.spaceId,
        projectId: widget.projectId,
        slug: _selectedSlug,
      );
      await _load();
      if (mounted) NotemarkToast.show(context, '已从记忆刷新');
    } on Object catch (error) {
      if (mounted) setState(() => _error = '刷新失败：$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final AssistantMemoryPage? current = _pages
        .where((AssistantMemoryPage p) => p.slug == _selectedSlug)
        .firstOrNull;
    return AlertDialog(
      title: const Text('项目活文档'),
      content: SizedBox(
        width: 780,
        height: 500,
        child: _loading
            ? const Center(child: NotemarkLoading())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (_error != null) ...<Widget>[
                    NotemarkBanner(tone: NotemarkTone.warning, message: _error!),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  const AiHairlineRule(),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        SizedBox(
                          width: 176,
                          child: ListView(
                            padding: const EdgeInsets.symmetric(
                              vertical: AppSpacing.sm,
                            ),
                            children: <Widget>[
                              for (final String slug
                                  in AssistantMemoryPage.standardSlugs)
                                _SlugItem(
                                  title: AssistantMemoryPage.titleForSlug(slug),
                                  locked: _pages.any(
                                    (p) => p.slug == slug && p.userEdited,
                                  ),
                                  selected: slug == _selectedSlug,
                                  onTap: () => setState(() {
                                    _selectedSlug = slug;
                                    _error = null;
                                    _syncEditors();
                                  }),
                                ),
                            ],
                          ),
                        ),
                        Container(
                          width: 1,
                          color: scheme.onSurface.withValues(alpha: 0.08),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.lg,
                              AppSpacing.md,
                              0,
                              0,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: AppSpacing.md,
                              children: <Widget>[
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  spacing: AppSpacing.xs,
                                  children: <Widget>[
                                    Text(
                                      '摘要（会话启动注入）',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: AppTextSize.footnote,
                                            fontWeight: FontWeight.w600,
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                    TextField(
                                      controller: _summary,
                                      decoration: InputDecoration(
                                        hintText: '一句话概括本页重点',
                                        isDense: true,
                                        filled: true,
                                        fillColor: context.surfaces.subtle,
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: AppSpacing.md,
                                              vertical: 10,
                                            ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            AppRadius.sm,
                                          ),
                                          borderSide: BorderSide(
                                            color: scheme.onSurface.withValues(
                                              alpha: 0.07,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    spacing: AppSpacing.xs,
                                    children: <Widget>[
                                      Text(
                                        '正文（Markdown）',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontSize: AppTextSize.footnote,
                                              fontWeight: FontWeight.w600,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                      Expanded(
                                        child: TextField(
                                          controller: _body,
                                          maxLines: null,
                                          expands: true,
                                          textAlignVertical:
                                              TextAlignVertical.top,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                height: 1.6,
                                                fontFamily:
                                                    NotemarkTheme.monoFont,
                                                fontFamilyFallback:
                                                    NotemarkTheme.monoFallback,
                                              ),
                                          decoration: InputDecoration(
                                            hintText: '尚无内容，可手动编写或点「从记忆刷新」',
                                            filled: true,
                                            fillColor: context.surfaces.subtle,
                                            contentPadding:
                                                const EdgeInsets.all(
                                                  AppSpacing.md,
                                                ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppRadius.sm,
                                                  ),
                                              borderSide: BorderSide(
                                                color: scheme.onSurface
                                                    .withValues(alpha: 0.07),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (current != null)
                                  NotemarkNumeric(
                                    'v${current.version} · 来源 ${current.sourceMemoryIds.length} 条'
                                    '${current.userEdited ? ' · 人工锁定' : ''}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontSize: AppTextSize.footnote,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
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

class _SlugItem extends StatelessWidget {
  const _SlugItem({
    required this.title,
    required this.locked,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final bool locked;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.xs),
      child: Container(
        margin: const EdgeInsets.only(right: AppSpacing.sm, bottom: 2),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: selected
              ? scheme.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected ? scheme.primary : scheme.onSurface,
                ),
              ),
            ),
            if (locked)
              Tooltip(
                message: '已人工编辑锁定',
                child: LucideIcon(
                  'lock',
                  size: 12,
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
