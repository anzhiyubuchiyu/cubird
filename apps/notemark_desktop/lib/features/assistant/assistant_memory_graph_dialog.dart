import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';
import 'assistant_service.dart';

/// 记忆模块管理弹窗：聚焦增删改、合并与扁平化（移除冗余的弹窗内嵌 3D 图）。
class AssistantMemoryGraphDialog extends StatefulWidget {
  const AssistantMemoryGraphDialog({
    super.key,
    required this.service,
    required this.spaceId,
    this.projectId = '',
  });

  final AssistantService service;
  final String spaceId;
  final String projectId;

  @override
  State<AssistantMemoryGraphDialog> createState() =>
      AssistantMemoryGraphDialogState();
}

class AssistantMemoryGraphDialogState
    extends State<AssistantMemoryGraphDialog> {
  final TextEditingController _newName = TextEditingController();
  List<AssistantMemoryModule> _modules = <AssistantMemoryModule>[];
  Map<String, int> _counts = <String, int>{};
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  @override
  void dispose() {
    _newName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final List<AssistantMemoryModule> modules = widget.projectId.isEmpty
          ? await widget.service.loadMemoryModules(widget.spaceId)
          : await widget.service.loadProjectModules(
              widget.spaceId,
              widget.projectId,
            );
      final Map<String, int> counts = await widget.service.memoryModuleCounts(
        widget.spaceId,
        <String>[
          for (final AssistantMemoryModule module in modules) module.name,
        ],
        projectId: widget.projectId.isEmpty ? null : widget.projectId,
      );
      if (!mounted) return;
      setState(() {
        _modules = modules;
        _counts = counts;
        _loading = false;
        _error = null;
      });
    } on Object catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _loading = false;
        });
      }
    }
  }

  Future<void> _mutate(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load();
    } on Object catch (error) {
      if (mounted) setState(() => _error = '操作失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    final String name = _newName.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '模块名称不能为空。');
      return;
    }
    await _mutate(() async {
      await widget.service.createMemoryModule(
        widget.spaceId,
        name,
        projectId: widget.projectId,
      );
      _newName.clear();
    });
  }

  Future<void> _rename(AssistantMemoryModule module) async {
    final TextEditingController controller = TextEditingController(
      text: module.name,
    );
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('重命名模块'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '模块名称'),
          onSubmitted: (String value) =>
              Navigator.of(context).pop(value.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty || name == module.name) return;
    await _mutate(
      () => widget.service.renameMemoryModule(
        widget.spaceId,
        module.id,
        module.name,
        name,
      ),
    );
  }

  Future<void> _delete(AssistantMemoryModule module) async {
    final int count = _counts[module.name] ?? 0;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('删除记忆模块？'),
        content: Text(
          count > 0
              ? '将移除模块「${module.name}」，其中 $count 条记忆会变为未归属（记忆本身不会删除）。'
              : '确定移除空模块「${module.name}」吗？',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _mutate(
      () => widget.service.deleteMemoryModule(
        widget.spaceId,
        module.id,
        module.name,
      ),
    );
  }

  Future<void> _flatten(AssistantMemoryModule module) => _mutate(
    () => widget.service.flattenMemoryModule(widget.spaceId, module.name),
  );

  Future<void> _merge(AssistantMemoryModule source) async {
    final List<AssistantMemoryModule> others = _modules
        .where((AssistantMemoryModule module) => module.id != source.id)
        .toList();
    if (others.isEmpty) {
      setState(() => _error = '没有可合并的目标模块。');
      return;
    }
    final AssistantMemoryModule? target =
        await showNotemarkDialog<AssistantMemoryModule>(
          context: context,
          builder: (BuildContext context) => SimpleDialog(
            title: Text('将「${source.name}」合并到'),
            children: <Widget>[
              for (final AssistantMemoryModule module in others)
                SimpleDialogOption(
                  onPressed: () => Navigator.of(context).pop(module),
                  child: Text(module.name),
                ),
            ],
          ),
        );
    if (target == null) return;
    await _mutate(
      () => widget.service.mergeMemoryModules(
        widget.spaceId,
        source.id,
        source.name,
        target.name,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return AlertDialog(
      title: Row(
        children: <Widget>[
          const Text('管理记忆模块'),
          const SizedBox(width: AppSpacing.sm),
          if (!_loading)
            NotemarkNumeric(
              '${_modules.length}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
      content: SizedBox(
        width: 520,
        height: 440,
        child: _loading
            ? const Center(child: NotemarkLoading())
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    spacing: AppSpacing.sm,
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _newName,
                          decoration: InputDecoration(
                            hintText: '输入新模块名称（如 auth / 路由）',
                            isDense: true,
                            filled: true,
                            fillColor: context.surfaces.subtle,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: AppSpacing.md,
                              vertical: 10,
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(AppRadius.sm),
                              borderSide: BorderSide(
                                color: scheme.onSurface.withValues(alpha: 0.08),
                              ),
                            ),
                          ),
                          onSubmitted: (_) => _create(),
                        ),
                      ),
                      FilledButton(
                        onPressed: _busy ? null : _create,
                        child: const Text('创建'),
                      ),
                    ],
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: AppSpacing.sm),
                    NotemarkBanner(tone: NotemarkTone.danger, message: _error!),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  const AiHairlineRule(),
                  Expanded(
                    child: _modules.isEmpty
                        ? Center(
                            child: Text(
                              '暂无记忆模块',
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
                              itemCount: _modules.length,
                              separatorBuilder: (_, _) =>
                                  const AiHairlineRule(),
                              itemBuilder: (BuildContext context, int index) {
                                final AssistantMemoryModule module =
                                    _modules[index];
                                final int count = _counts[module.name] ?? 0;
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: AppSpacing.sm,
                                  ),
                                  child: Row(
                                    children: <Widget>[
                                      LucideIcon(
                                        'folder',
                                        size: 15,
                                        color: scheme.onSurfaceVariant,
                                      ),
                                      const SizedBox(width: AppSpacing.md),
                                      Expanded(
                                        child: Text(
                                          module.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                      ),
                                      NotemarkNumeric(
                                        '$count 条记忆',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              fontSize: AppTextSize.footnote,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                      ),
                                      const SizedBox(width: AppSpacing.xs),
                                      PopupMenuButton<String>(
                                        tooltip: '模块操作',
                                        enabled: !_busy,
                                        onSelected: (String action) {
                                          switch (action) {
                                            case 'rename':
                                              _rename(module);
                                            case 'merge':
                                              _merge(module);
                                            case 'flatten':
                                              _flatten(module);
                                            case 'delete':
                                              _delete(module);
                                          }
                                        },
                                        itemBuilder: (BuildContext context) =>
                                            const <PopupMenuEntry<String>>[
                                              PopupMenuItem<String>(
                                                value: 'rename',
                                                child: Text('重命名'),
                                              ),
                                              PopupMenuItem<String>(
                                                value: 'merge',
                                                child: Text('合并到…'),
                                              ),
                                              PopupMenuItem<String>(
                                                value: 'flatten',
                                                child: Text('扁平化'),
                                              ),
                                              PopupMenuDivider(),
                                              PopupMenuItem<String>(
                                                value: 'delete',
                                                child: Text('删除'),
                                              ),
                                            ],
                                        icon: LucideIcon(
                                          'ellipsis',
                                          size: 16,
                                          color: scheme.onSurfaceVariant,
                                        ),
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
