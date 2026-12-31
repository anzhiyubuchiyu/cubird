import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../settings/ai_display_helpers.dart';
import 'assistant_capability_settings_dialog.dart';
import 'tools/assistant_tool_catalog.dart';

/// 应用权限面板：集中编辑工作区三档、四域读写矩阵与远程许可。
///
/// 每次变更立即落盘，关闭面板不会回滚已保存配置；切换「全部权限」沿用
/// [confirmAssistantFullAccess] 二次确认。未配置 AI 模型时面板照常打开并展示说明。
/// 保存后立即收回被撤销的权限并刷新工具与提示词；新增权限从下一轮对话生效。
class AssistantPermissionPanel extends StatefulWidget {
  const AssistantPermissionPanel({
    super.key,
    required this.config,
    required this.onSave,
    this.onSaved,
    this.showPreferencesButton = true,
  });

  /// 当前配置；为空表示尚未配置 AI 模型，面板只显示说明。
  final AiProviderConfig? config;

  /// 保存配置；调用方注入 global 或会话级保存逻辑。
  final Future<void> Function(AiProviderConfig config) onSave;

  /// 保存成功后回调，供打开面板的一方同步本地状态。
  final ValueChanged<AiProviderConfig>? onSaved;

  /// 是否显示左下角「偏好设置」入口。在设置页内打开时应设为 false。
  final bool showPreferencesButton;

  @override
  State<AssistantPermissionPanel> createState() =>
      _AssistantPermissionPanelState();
}

typedef _WorkspaceMode = ({
  AssistantPermissionMode mode,
  bool allowWrites,
  String title,
  String hint,
  String icon,
});

class _AssistantPermissionPanelState extends State<AssistantPermissionPanel> {
  AiProviderConfig? _config;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _config = widget.config;
  }

  static const List<_WorkspaceMode> _workspaceModes = <_WorkspaceMode>[
    (
      mode: AssistantPermissionMode.readonly,
      allowWrites: false,
      title: '只读',
      hint: '仅开放文件读取与检索，禁止修改文档或执行命令。',
      icon: 'eye',
    ),
    (
      mode: AssistantPermissionMode.acceptEdits,
      allowWrites: true,
      title: '编辑',
      hint: '允许文件编辑，后台任务和终端操作逐次确认。',
      icon: 'pen-line',
    ),
    (
      mode: AssistantPermissionMode.fullAccess,
      allowWrites: true,
      title: '全部权限',
      hint: '开放命令执行，应用数据仍按下方矩阵授权。',
      icon: 'shield',
    ),
  ];

  Future<void> _save(AiProviderConfig next) async {
    if (_saving) return;
    final AiProviderConfig? previous = _config;
    setState(() {
      _saving = true;
      _config = next;
      _error = null;
    });
    try {
      await widget.onSave(next);
      widget.onSaved?.call(next);
    } catch (error) {
      if (mounted) {
        setState(() {
          _config = previous;
          _error = '保存失败：$error';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _selectMode(_WorkspaceMode workspace) async {
    final AiProviderConfig? config = _config;
    if (config == null ||
        (config.mode == workspace.mode &&
            config.allowWrites == workspace.allowWrites)) {
      return;
    }
    if (workspace.mode == AssistantPermissionMode.fullAccess &&
        !await confirmAssistantFullAccess(context)) {
      return;
    }
    if (!mounted) return;
    await _save(
      config.copyWith(mode: workspace.mode, allowWrites: workspace.allowWrites),
    );
  }

  Future<void> _toggleData(AssistantDataAccess access) async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantDataPermissions next = config.dataPermissions.withAccess(
      access,
      !config.dataPermissions.canAccess(access),
    );
    await _save(config.copyWith(dataPermissions: next));
  }

  Future<void> _toggleRemote() async {
    final AiProviderConfig? config = _config;
    if (config == null) return;
    final AssistantDataPermissions next = config.dataPermissions.copyWith(
      remote: !config.dataPermissions.remote,
    );
    await _save(config.copyWith(dataPermissions: next));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final AiProviderConfig? config = _config;
    final Size screen = MediaQuery.sizeOf(context);
    final double maxHeight = math.max(320, screen.height - 96);
    final double width = math.min(540, math.max(280, screen.width - 48));

    return Dialog(
      backgroundColor: colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.xl),
        side: BorderSide(
          color: colors.onSurface.withValues(
            alpha: theme.brightness == Brightness.light ? 0.07 : 0.08,
          ),
        ),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SizedBox(
          key: const ValueKey<String>('assistant-permission-panel'),
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(theme, colors),
              const AiHairlineRule(),
              Flexible(
                child: NotemarkScrollbar(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      AppSpacing.lg,
                      AppSpacing.xl + AppScrollbar.gap,
                      AppSpacing.lg,
                    ),
                    child: config == null
                        ? _missingConfigHint(theme, colors)
                        : _permissions(theme, colors, config),
                  ),
                ),
              ),
              if (config != null) ...<Widget>[
                const AiHairlineRule(),
                _footer(theme, colors),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 顶栏：单行标题 + 右侧等宽可用计数 + 关闭按钮。
  Widget _header(ThemeData theme, ColorScheme colors) {
    final AiProviderConfig? config = _config;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Text(
            '应用权限',
            style: theme.textTheme.titleMedium?.copyWith(
              fontFamily: NotemarkTheme.displayFont,
              fontFamilyFallback: NotemarkTheme.displayFallback,
              fontSize: AppTextSize.pageHeader,
              fontWeight: FontWeight.w600,
              height: 1.2,
              letterSpacing: -0.3,
              color: colors.onSurface,
            ),
          ),
          const Spacer(),
          if (config != null) ...<Widget>[
            Flexible(
              child: NotemarkNumeric(
                '内置函数 ${availableDesktopTools(config).length} / ${desktopToolSpecs.length} 可用',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _monoStyle(theme, colors),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
          ],
          IconButton(
            key: const ValueKey<String>('assistant-permission-close'),
            tooltip: '关闭',
            visualDensity: VisualDensity.compact,
            icon: const LucideIcon('x', size: 15),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }

  Widget _permissions(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
  ) {
    final List<String> piTools = PiWorkerGateway.builtinToolsFor(config);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _sectionTitle(theme, colors, '工作区权限'),
        const SizedBox(height: AppSpacing.sm),
        for (int i = 0; i < _workspaceModes.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: AppSpacing.xs),
          _WorkspaceModeRow(
            key: ValueKey<String>(
              'assistant-permission-mode-${_workspaceModes[i].mode.wireName}',
            ),
            title: _workspaceModes[i].title,
            hint: _workspaceModes[i].hint,
            icon: _workspaceModes[i].icon,
            selected: config.mode == _workspaceModes[i].mode,
            enabled: !_saving,
            activeToolsText: config.mode == _workspaceModes[i].mode
                ? 'Pi · ${piTools.join('、')}'
                : null,
            onTap: () => unawaited(_selectMode(_workspaceModes[i])),
          ),
        ],
        const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: AiHairlineRule(),
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: <Widget>[
            _sectionTitle(theme, colors, '应用数据权限'),
            const Spacer(),
            Text(
              '读写独立授权',
              style: _hintStyle(
                theme,
                colors,
              ).copyWith(color: colors.onSurfaceVariant.withValues(alpha: 0.78)),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        _dataMatrix(theme, colors, config),
        const SizedBox(height: AppSpacing.sm),
        _memoryScopeHint(theme, colors),
        const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
          child: AiHairlineRule(),
        ),
        _RemotePermissionRow(
          granted: config.dataPermissions.remote,
          enabled: !_saving,
          onToggle: () => unawaited(_toggleRemote()),
        ),
        NotemarkAnimatedExpand(
          expanded: _error != null,
          duration: AppDuration.fast,
          child: Padding(
            padding: const EdgeInsets.only(
              top: AppSpacing.md,
              left: AppSpacing.xs,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: LucideIcon(
                    'circle-alert',
                    size: 13,
                    color: colors.error,
                  ),
                ),
                const SizedBox(width: AppSpacing.xs + 2),
                Expanded(
                  child: Text(
                    _error ?? '',
                    style: _hintStyle(theme, colors).copyWith(
                      color: colors.error,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _sectionTitle(ThemeData theme, ColorScheme colors, String title) =>
      Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          fontSize: AppTextSize.cardTitle,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.1,
          color: colors.onSurface,
        ),
      );

  /// 四域读写矩阵：域名称仅出现一次，读取与写入严格按等宽列对齐。
  Widget _dataMatrix(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
  ) {
    final bool isLight = theme.brightness == Brightness.light;
    final TextStyle columnHeaderStyle = _hintStyle(theme, colors).copyWith(
      fontWeight: FontWeight.w500,
      color: colors.onSurfaceVariant.withValues(alpha: 0.78),
    );
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.xs,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: Row(
            children: <Widget>[
              Expanded(flex: 3, child: Text('数据域', style: columnHeaderStyle)),
              Expanded(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.sm),
                  child: Text('读取', style: columnHeaderStyle),
                ),
              ),
              Expanded(
                flex: 2,
                child: Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.sm),
                  child: Text('写入', style: columnHeaderStyle),
                ),
              ),
            ],
          ),
        ),
        const AiHairlineRule(),
        for (
          int index = 0;
          index < AssistantDataDomain.values.length;
          index++
        ) ...<Widget>[
          if (index > 0)
            Divider(
              height: 1,
              color: colors.onSurface.withValues(alpha: isLight ? 0.06 : 0.05),
            ),
          _dataRow(theme, colors, config, AssistantDataDomain.values[index]),
        ],
      ],
    );
  }

  Widget _dataRow(
    ThemeData theme,
    ColorScheme colors,
    AiProviderConfig config,
    AssistantDataDomain domain,
  ) {
    final AssistantDataAccess readAccess = AssistantDataAccess(domain);
    final AssistantDataAccess writeAccess = AssistantDataAccess(
      domain,
      write: true,
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Expanded(
          flex: 3,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.sm,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: <Widget>[
                LucideIcon(
                  _domainIcon(domain),
                  size: 14,
                  color: colors.onSurfaceVariant.withValues(alpha: 0.85),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    domain.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: AppTextSize.callout,
                      fontWeight: FontWeight.w500,
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(flex: 2, child: _dataCell(config, readAccess)),
        Expanded(flex: 2, child: _dataCell(config, writeAccess)),
      ],
    );
  }

  Widget _dataCell(AiProviderConfig config, AssistantDataAccess access) {
    final bool granted = config.dataPermissions.canAccess(access);
    final specs = desktopToolSpecs
        .where((spec) => spec.dataAccess == access)
        .toList();
    final int active = specs
        .where((spec) => spec.unavailableReason(config) == null)
        .length;
    return _DataMatrixCell(
      key: ValueKey<String>(
        'assistant-permission-data-${access.domain.wireName}-'
        '${access.write ? 'write' : 'read'}',
      ),
      semanticsLabel: access.label,
      granted: granted,
      active: active,
      total: specs.length,
      enabled: !_saving,
      onTap: () => unawaited(_toggleData(access)),
    );
  }

  String _domainIcon(AssistantDataDomain domain) => switch (domain) {
    AssistantDataDomain.notes => 'book-open',
    AssistantDataDomain.knowledge => 'library',
    AssistantDataDomain.todos => 'list-checks',
    AssistantDataDomain.memory => 'brain',
  };

  Widget _missingConfigHint(ThemeData theme, ColorScheme colors) => Container(
    padding: const EdgeInsets.all(AppSpacing.md),
    decoration: BoxDecoration(
      color: context.surfaces.subtle,
      borderRadius: BorderRadius.circular(AppRadius.md),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: LucideIcon('info', size: 14, color: colors.onSurfaceVariant),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            '尚未配置 AI 模型。先在设置的 AI 供应商里选择供应商与模型，再调整工作区权限与应用数据权限。',
            style: _hintStyle(theme, colors),
          ),
        ),
      ],
    ),
  );

  Widget _memoryScopeHint(ThemeData theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: LucideIcon(
            'info',
            size: 12,
            color: colors.onSurfaceVariant.withValues(alpha: 0.72),
          ),
        ),
        const SizedBox(width: AppSpacing.xs + 2),
        Expanded(
          child: Text(
            '记忆库包含记忆与记忆模块；项目认知不在此范围。',
            style: _hintStyle(
              theme,
              colors,
            ).copyWith(color: colors.onSurfaceVariant.withValues(alpha: 0.82)),
          ),
        ),
      ],
    ),
  );

  Widget _footer(ThemeData theme, ColorScheme colors) {
    final String statusText = _saving ? '正在刷新工具与提示词…' : '撤权即时生效，新增授权从下轮生效';
    final TextStyle statusStyle = _hintStyle(
      theme,
      colors,
    ).copyWith(color: colors.onSurfaceVariant.withValues(alpha: 0.78));

    if (!widget.showPreferencesButton) {
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xl,
          vertical: AppSpacing.md,
        ),
        child: Text(statusText, style: statusStyle),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.xs,
        AppSpacing.xl,
        AppSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          TextButton.icon(
            key: const ValueKey<String>('assistant-permission-preferences'),
            onPressed: () => Navigator.of(context).pop(true),
            icon: const LucideIcon('sliders-horizontal', size: 14),
            label: const Text('偏好设置'),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              statusText,
              textAlign: TextAlign.right,
              style: statusStyle,
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 控件
// ═══════════════════════════════════════════════════════════════════════════

/// 工作区权限档位行：以轻盈面色与右侧单选勾标识当前项，不使用重色竖条。
class _WorkspaceModeRow extends StatefulWidget {
  const _WorkspaceModeRow({
    super.key,
    required this.title,
    required this.hint,
    required this.icon,
    required this.selected,
    required this.enabled,
    this.activeToolsText,
    required this.onTap,
  });

  final String title;
  final String hint;
  final String icon;
  final bool selected;
  final bool enabled;
  final String? activeToolsText;
  final VoidCallback onTap;

  @override
  State<_WorkspaceModeRow> createState() => _WorkspaceModeRowState();
}

class _WorkspaceModeRowState extends State<_WorkspaceModeRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    final bool selected = widget.selected;
    final Color background = selected
        ? colors.primary.withValues(alpha: isDark ? 0.11 : 0.07)
        : (_hovering
              ? AppSelectionStyle.hoverBackground(context)
              : Colors.transparent);

    return Semantics(
      button: true,
      selected: selected,
      label: '${widget.title}。${widget.hint}',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            onTap: widget.enabled ? widget.onTap : null,
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            focusColor: notemarkHoverColor(
              colors.primary.withValues(alpha: 0.08),
            ),
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm + 2,
              ),
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: LucideIcon(
                      widget.icon,
                      size: 15,
                      color: selected
                          ? colors.primary
                          : colors.onSurfaceVariant.withValues(alpha: 0.8),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm + 2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          widget.title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: AppTextSize.cardTitle,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.hint,
                          style: _hintStyle(theme, colors),
                        ),
                        if (widget.activeToolsText != null) ...<Widget>[
                          const SizedBox(height: AppSpacing.xs + 2),
                          Text(
                            widget.activeToolsText!,
                            key: const ValueKey<String>(
                              'assistant-permission-pi-tools',
                            ),
                            style: _monoStyle(theme, colors).copyWith(
                              color: colors.onSurfaceVariant.withValues(
                                alpha: 0.82,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: _RadioCheck(selected: selected),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 圆形单选指示：未选中为发丝空心圈，选中为品牌色实心圆内嵌白勾。
class _RadioCheck extends StatelessWidget {
  const _RadioCheck({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? colors.primary : Colors.transparent,
        border: Border.all(
          color: selected
              ? colors.primary
              : colors.onSurfaceVariant.withValues(alpha: isDark ? 0.3 : 0.26),
        ),
      ),
      child: selected
          ? Center(child: LucideIcon('check', size: 11, color: colors.onPrimary))
          : null,
    );
  }
}

/// 数据矩阵的单个读写热区：方形复选框 + 等宽可用计数，整格可点击。
class _DataMatrixCell extends StatefulWidget {
  const _DataMatrixCell({
    super.key,
    required this.semanticsLabel,
    required this.granted,
    required this.active,
    required this.total,
    required this.enabled,
    required this.onTap,
  });

  final String semanticsLabel;
  final bool granted;
  final int active;
  final int total;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_DataMatrixCell> createState() => _DataMatrixCellState();
}

class _DataMatrixCellState extends State<_DataMatrixCell> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool granted = widget.granted;
    return Semantics(
      button: true,
      checked: granted,
      label:
          '${widget.semanticsLabel}，可用函数 ${widget.active}/${widget.total}，'
          '${granted ? '已授权' : '未授权'}',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: widget.enabled ? widget.onTap : null,
            borderRadius: BorderRadius.circular(AppRadius.xs),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            focusColor: notemarkHoverColor(
              colors.primary.withValues(alpha: 0.08),
            ),
            highlightColor: notemarkHoverColor(
              colors.onSurface.withValues(alpha: 0.05),
            ),
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              constraints: const BoxConstraints(minHeight: 40),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs + 2,
              ),
              decoration: BoxDecoration(
                color: _hovering
                    ? AppSelectionStyle.hoverBackground(context)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.xs),
              ),
              child: Row(
                children: <Widget>[
                  _MatrixCheck(on: granted),
                  const SizedBox(width: AppSpacing.sm),
                  Flexible(
                    child: NotemarkNumeric(
                      '${widget.active}/${widget.total}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _monoStyle(theme, colors).copyWith(
                        color: granted
                            ? colors.onSurface.withValues(alpha: 0.88)
                            : colors.onSurfaceVariant.withValues(alpha: 0.52),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 16px 方形复选框，与上方工作区圆形单选区分语义。
class _MatrixCheck extends StatelessWidget {
  const _MatrixCheck({required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool isDark = theme.brightness == Brightness.dark;
    return AnimatedContainer(
      duration: AppMotion.of(context, AppDuration.fast),
      curve: AppDuration.easeStandard,
      width: 16,
      height: 16,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.xs),
        color: on ? colors.primary : Colors.transparent,
        border: Border.all(
          color: on
              ? colors.primary
              : colors.onSurfaceVariant.withValues(alpha: isDark ? 0.3 : 0.26),
        ),
      ),
      child: on
          ? Center(child: LucideIcon('check', size: 11, color: colors.onPrimary))
          : null,
    );
  }
}

/// 远程权限行：合并原重复标题与说明，右侧采用统一的 [AiCompactSwitch]。
class _RemotePermissionRow extends StatefulWidget {
  const _RemotePermissionRow({
    required this.granted,
    required this.enabled,
    required this.onToggle,
  });

  final bool granted;
  final bool enabled;
  final VoidCallback onToggle;

  @override
  State<_RemotePermissionRow> createState() => _RemotePermissionRowState();
}

class _RemotePermissionRowState extends State<_RemotePermissionRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool granted = widget.granted;
    return Semantics(
      container: true,
      label: granted ? '远程权限已允许' : '远程权限已关闭',
      child: NotemarkHoverRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: InkWell(
            onTap: widget.enabled ? widget.onToggle : null,
            borderRadius: BorderRadius.circular(AppRadius.md),
            hoverColor: Colors.transparent,
            splashColor: Colors.transparent,
            focusColor: notemarkHoverColor(
              colors.primary.withValues(alpha: 0.08),
            ),
            highlightColor: Colors.transparent,
            child: AnimatedContainer(
              duration: AppMotion.of(context, AppDuration.fast),
              curve: AppDuration.easeStandard,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: _hovering
                    ? AppSelectionStyle.hoverBackground(context)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  LucideIcon(
                    'network',
                    size: 15,
                    color: granted
                        ? colors.onSurfaceVariant
                        : colors.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                  const SizedBox(width: AppSpacing.sm + 2),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '远程权限',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: AppTextSize.cardTitle,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: colors.onSurface,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          granted
                              ? '允许查看已授权 SSH 主机、操作终端与浏览远程文件；上传与下载还需工作区写入权限。'
                              : '已关闭，AI 无法查看主机或使用 SSH 终端与 SFTP。',
                          style: _hintStyle(theme, colors),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  AiCompactSwitch(
                    key: const ValueKey<String>('assistant-permission-remote'),
                    value: granted,
                    onChanged: widget.enabled ? (_) => widget.onToggle() : null,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// 文本样式
// ═══════════════════════════════════════════════════════════════════════════

TextStyle _hintStyle(ThemeData theme, ColorScheme colors) =>
    (theme.textTheme.bodySmall ?? theme.textTheme.bodyMedium!).copyWith(
      fontSize: AppTextSize.footnote,
      height: 1.48,
      color: colors.onSurfaceVariant,
    );

TextStyle _monoStyle(ThemeData theme, ColorScheme colors) =>
    (theme.textTheme.labelSmall ?? theme.textTheme.bodySmall!).copyWith(
      fontFamily: NotemarkTheme.monoFont,
      fontFamilyFallback: NotemarkTheme.monoFallback,
      fontSize: AppTextSize.footnote,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      height: 1.4,
      color: colors.onSurfaceVariant,
    );
