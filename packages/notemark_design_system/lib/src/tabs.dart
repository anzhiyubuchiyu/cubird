import 'package:material_ui/material_ui.dart';

import 'drag_isolation.dart';
import 'icons.dart';
import 'theme.dart';
import 'tokens.dart';

/// 标签页高亮视觉令牌：工作台标签条、文件标签条与页面分区 TabBar 的统一取值。
///
/// 全应用标签统一采用纯扁平下划线风格：无背景块、无圆角盒、无投影。
/// - 聚焦活动标签：文字、图标与底部 2px 指示线同取主题色（或分组色）；
/// - 非聚焦分栏的活动标签：文字柔和提亮、图标与指示线弱化半透明，可辨识且不抢焦点；
/// - 悬停非活动标签：仅文字提亮至主前景色，图标保持次级色，避免与选中混淆；
/// - 非活动标签：文字与图标均取次级色，无底部指示线。
abstract final class AppTabStyle {
  /// 底部选中指示线厚度。
  static const double indicatorWidth = 2;

  /// 标签文字颜色。
  static Color labelColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    bool hovered = false,
    Color? accent,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    if (active && focused) return accent ?? scheme.primary;
    if (hovered) return scheme.onSurface;
    if (active) return scheme.onSurface.withValues(alpha: 0.78);
    return scheme.onSurfaceVariant;
  }

  /// 标签图标颜色：仅活动态与运行态着主题色，悬停不改变图标颜色。
  static Color iconColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    bool running = false,
    Color? accent,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color tint = accent ?? scheme.primary;
    if ((active && focused) || running) return tint;
    if (active) return tint.withValues(alpha: 0.45);
    return scheme.onSurfaceVariant;
  }

  /// 底部指示线颜色。
  static Color indicatorColor(
    BuildContext context, {
    required bool active,
    bool focused = true,
    Color? accent,
  }) {
    if (!active) return Colors.transparent;
    final Color tint = accent ?? Theme.of(context).colorScheme.primary;
    return focused ? tint : tint.withValues(alpha: 0.38);
  }

  /// 扁平标签底框装饰：仅通过底部指示线表达当前标签。
  static BoxDecoration decoration(
    BuildContext context, {
    required bool active,
    bool focused = true,
    Color? accent,
  }) {
    return BoxDecoration(
      border: active
          ? Border(
              bottom: BorderSide(
                color: indicatorColor(
                  context,
                  active: active,
                  focused: focused,
                  accent: accent,
                ),
                width: indicatorWidth,
              ),
            )
          : null,
    );
  }
}

/// 方圆形（连续圆角）标签几何与配色令牌，工作台顶部标签与页面内 [NotemarkTabBar] 共用。
///
/// 四角完全对称，无液态玻璃高光、无底部外撇或下划线，保持克制扁平的桌面层次。
abstract final class NotemarkSquircleTab {
  /// 默认连续圆角半径，在 32–34px 高度下形成四角对称的方圆形轮廓。
  static const double cornerRadius = AppRadius.workspaceTab * 2;

  /// 构造四角完全对称的方圆形边框形状。
  static OutlinedBorder shape({
    double radius = cornerRadius,
    BorderSide side = BorderSide.none,
  }) => ContinuousRectangleBorder(
    borderRadius: BorderRadius.circular(radius),
    side: side,
  );

  /// 聚焦活动标签填充色。
  static Color activeFill(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    return dark
        ? Color.alphaBlend(
            theme.colorScheme.onSurface.withValues(alpha: 0.085),
            context.surfaces.chrome,
          )
        : context.surfaces.raised;
  }

  /// 非聚焦活动标签填充色（用于未获焦分栏）。
  static Color unfocusedActiveFill(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    return Color.alphaBlend(
      theme.colorScheme.onSurface.withValues(alpha: dark ? 0.045 : 0.04),
      context.surfaces.chrome,
    );
  }

  /// 非活动标签悬停填充色。
  static Color hoverFill(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    return theme.colorScheme.onSurface.withValues(alpha: dark ? 0.05 : 0.04);
  }

  /// 活动标签描边色。
  static Color activeBorder(BuildContext context, {bool focused = true}) {
    final ThemeData theme = Theme.of(context);
    final bool dark = theme.brightness == Brightness.dark;
    final double alpha = focused ? (dark ? 0.12 : 0.09) : (dark ? 0.06 : 0.05);
    return theme.colorScheme.onSurface.withValues(alpha: alpha);
  }

  /// 构造方圆形标签的 [ShapeDecoration]。
  static ShapeDecoration decoration({
    required Color color,
    Color? borderColor,
    double borderWidth = 1.0,
    double radius = cornerRadius,
  }) => ShapeDecoration(
    color: color,
    shape: shape(
      radius: radius,
      side: borderColor == null
          ? BorderSide.none
          : BorderSide(color: borderColor, width: borderWidth),
    ),
  );
}

/// 供 Material [TabBar] 使用的方圆形活动标签装饰。
class NotemarkSquircleTabIndicator extends Decoration {
  const NotemarkSquircleTabIndicator({
    required this.fillColor,
    required this.borderColor,
    this.verticalInset = 4,
    this.horizontalInset = 2,
    this.radius = NotemarkSquircleTab.cornerRadius,
    this.strokeWidth = 1.0,
  });

  final Color fillColor;
  final Color borderColor;
  final double verticalInset;
  final double horizontalInset;
  final double radius;
  final double strokeWidth;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _NotemarkSquircleTabBoxPainter(this, onChanged);
}

class _NotemarkSquircleTabBoxPainter extends BoxPainter {
  _NotemarkSquircleTabBoxPainter(this.decoration, super.onChanged);

  final NotemarkSquircleTabIndicator decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final Size? size = configuration.size;
    if (size == null || size.isEmpty) return;
    final double h = decoration.horizontalInset;
    final double v = decoration.verticalInset;
    final Rect rect = Rect.fromLTWH(
      offset.dx + h,
      offset.dy + v,
      (size.width - h * 2).clamp(0.0, size.width),
      (size.height - v * 2).clamp(0.0, size.height),
    );
    if (rect.width <= 0 || rect.height <= 0) return;
    final OutlinedBorder border = NotemarkSquircleTab.shape(
      radius: decoration.radius,
      side: BorderSide(
        color: decoration.borderColor,
        width: decoration.strokeWidth,
      ),
    );
    canvas.drawPath(
      border.getOuterPath(rect),
      Paint()..color = decoration.fillColor,
    );
    border.paint(canvas, rect);
  }
}

/// 页面与对话框通用的方圆形标签栏，与工作台顶部标签共用 [NotemarkSquircleTab]。
class NotemarkTabBar extends StatelessWidget {
  const NotemarkTabBar({
    super.key,
    required this.tabs,
    this.controller,
    this.isScrollable = true,
    this.tabAlignment,
    this.padding,
    this.labelPadding,
    this.showDivider = true,
    this.height = 40,
  });

  /// 仅含文字标题的快捷构造。
  NotemarkTabBar.labels({
    super.key,
    required List<String> labels,
    this.controller,
    this.isScrollable = true,
    this.tabAlignment,
    this.padding,
    this.labelPadding,
    this.showDivider = true,
    this.height = 40,
  }) : tabs = <Widget>[
         for (final String label in labels) Tab(height: height, text: label),
       ];

  final List<Widget> tabs;
  final TabController? controller;
  final bool isScrollable;
  final TabAlignment? tabAlignment;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? labelPadding;
  final bool showDivider;
  final double height;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    final Color hairline = scheme.onSurface.withValues(
      alpha: dark ? 0.10 : 0.09,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.surfaces.chrome,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadius.sm),
        ),
        border: showDivider ? Border(bottom: BorderSide(color: hairline)) : null,
      ),
      child: Padding(
        padding:
            padding ?? const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: TabBar(
          controller: controller,
          isScrollable: isScrollable,
          tabAlignment:
              tabAlignment ??
              (isScrollable ? TabAlignment.start : TabAlignment.fill),
          dividerColor: Colors.transparent,
          indicatorColor: scheme.primary,
          indicatorWeight: AppTabStyle.indicatorWidth,
          indicatorSize: TabBarIndicatorSize.tab,
          indicator: NotemarkSquircleTabIndicator(
            fillColor: NotemarkSquircleTab.activeFill(context),
            borderColor: NotemarkSquircleTab.activeBorder(context),
            verticalInset: 4,
            horizontalInset: 2,
          ),
          splashBorderRadius: BorderRadius.circular(AppRadius.workspaceTab),
          labelColor: scheme.primary,
          unselectedLabelColor: scheme.onSurfaceVariant,
          labelStyle: const TextStyle(
            fontSize: AppTextSize.body,
            fontWeight: FontWeight.w600,
          ),
          unselectedLabelStyle: const TextStyle(
            fontSize: AppTextSize.body,
            fontWeight: FontWeight.w400,
          ),
          labelPadding:
              labelPadding ??
              (isScrollable
                  ? const EdgeInsets.symmetric(horizontal: AppSpacing.md + 2)
                  : null),
          tabs: tabs,
        ),
      ),
    );
  }
}

/// 扁平标签条内的单个可关闭标签项，与工作台标签共用 [AppTabStyle] 高亮规则。
class NotemarkTabStripItem extends StatefulWidget {
  const NotemarkTabStripItem({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.focused = true,
    this.dirty = false,
    this.tooltip,
    this.leading,
    this.onClose,
    this.closeTooltip = '关闭',
    this.height = AppControlHeight.tabPill,
    this.maxWidth,
  });

  final String label;
  final bool active;
  final bool focused;
  final bool dirty;
  final String? tooltip;
  final Widget? leading;
  final VoidCallback onTap;
  final VoidCallback? onClose;
  final String closeTooltip;
  final double height;
  final double? maxWidth;

  @override
  State<NotemarkTabStripItem> createState() => _NotemarkTabStripItemState();
}

class _NotemarkTabStripItemState extends State<NotemarkTabStripItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool focusedActive = widget.active && widget.focused;
    final bool highlighted = focusedActive || _hovered;
    final Color labelColor = AppTabStyle.labelColor(
      context,
      active: widget.active,
      focused: widget.focused,
      hovered: _hovered,
    );
    final Color iconColor = AppTabStyle.iconColor(
      context,
      active: widget.active,
      focused: widget.focused,
    );
    final Duration colorMotion = AppMotion.of(context, AppDuration.fast);

    Widget labelWidget = AnimatedDefaultTextStyle(
      duration: colorMotion,
      curve: AppDuration.easeStandard,
      style: theme.textTheme.bodySmall!.copyWith(
        fontSize: AppTextSize.callout,
        color: labelColor,
      ),
      child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    if (widget.tooltip != null) {
      labelWidget = Tooltip(message: widget.tooltip!, child: labelWidget);
    }

    Widget content = Container(
      height: widget.height,
      constraints: widget.maxWidth == null
          ? null
          : BoxConstraints(maxWidth: widget.maxWidth!),
      decoration: AppTabStyle.decoration(
        context,
        active: widget.active,
        focused: widget.focused,
      ),
      padding: EdgeInsets.only(
        left: AppSpacing.md - 2,
        right: widget.onClose == null ? AppSpacing.md - 2 : AppSpacing.xs,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (widget.leading != null) ...<Widget>[
            IconTheme(
              data: IconThemeData(size: 13, color: iconColor),
              child: widget.leading!,
            ),
            const SizedBox(width: 6),
          ],
          if (widget.dirty) ...<Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: scheme.onSurface.withValues(alpha: 0.72),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(child: labelWidget),
          if (widget.onClose != null) ...<Widget>[
            const SizedBox(width: 4),
            Tooltip(
              message: widget.closeTooltip,
              child: InkWell(
                onTap: widget.onClose,
                borderRadius: BorderRadius.circular(AppRadius.xs),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 5,
                  ),
                  child: LucideIcon(
                    'x',
                    size: 12,
                    color: highlighted
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return NotemarkHoverRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onTertiaryTapUp: widget.onClose == null
            ? null
            : (_) => widget.onClose!(),
        child: content,
      ),
    );
  }
}
