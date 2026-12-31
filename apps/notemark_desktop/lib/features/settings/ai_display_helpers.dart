import 'package:material_ui/material_ui.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

/// 面向表格与摘要展示的紧凑 Token 数格式，保证同列统一使用 K / M 尺度。
///
/// - 整百万或 ≥ 1,000,000：输出 `1M`、`1.5M` 等；
/// - 1024 整数倍且非 1000 整数倍（如 16384、131072）：按 1024 换算（`16K`、`128K`）；
/// - 其余 ≥ 1,000（如 800000、128000、20000、258624）：按 1000 换算并四舍五入（`800K`、`128K`、`20K`、`259K`）。
String formatTokenDisplay(int value) {
  if (value <= 0) return '0';
  if (value >= 1000000) {
    if (value == 1048576 || value % 1000000 == 0) {
      return '${value == 1048576 ? 1 : value ~/ 1000000}M';
    }
    final double m = value / 1000000;
    final String fixed = m.toStringAsFixed(m >= 10 ? 0 : 1);
    return '${fixed.endsWith('.0') ? fixed.substring(0, fixed.length - 2) : fixed}M';
  }
  if (value >= 1000) {
    if (value % 1024 == 0 && value % 1000 != 0) {
      return '${value ~/ 1024}K';
    }
    return '${(value / 1000).round()}K';
  }
  return '$value';
}

/// 精确的千分位整数（用于 tooltip 与核对）。
String formatExactTokens(int value) {
  final String digits = value.abs().toString();
  final StringBuffer out = StringBuffer();
  if (value < 0) out.write('-');
  for (int i = 0; i < digits.length; i++) {
    final int remaining = digits.length - i;
    if (i > 0 && remaining % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return out.toString();
}

/// 桌面端紧凑开关：避免默认 Material 开关在暗色发丝线布局中过度抢眼。
class AiCompactSwitch extends StatelessWidget {
  const AiCompactSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 28,
      child: FittedBox(
        fit: BoxFit.contain,
        alignment: Alignment.centerRight,
        child: Transform.scale(
          scale: 0.86,
          alignment: Alignment.centerRight,
          child: Switch.adaptive(value: value, onChanged: onChanged),
        ),
      ),
    );
  }
}

/// 极克制的等宽协议标签：默认/继承态用中性灰，显式覆盖供应商协议时以单一主色微弱强调。
class AiProtocolTag extends StatelessWidget {
  const AiProtocolTag({
    super.key,
    required this.api,
    this.overridden = false,
    this.baseUrlOverridden = false,
    this.baseUrlTooltip,
    this.compact = false,
  });

  final String api;
  final bool overridden;
  final bool baseUrlOverridden;
  final String? baseUrlTooltip;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final String trimmed = api.trim();
    if (trimmed.isEmpty) return const SizedBox.shrink();
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final String short = piApiShortLabel(trimmed);
    final String tooltip = <String>[
      trimmed,
      if (overridden) '模型级协议',
      if (baseUrlOverridden)
        (baseUrlTooltip?.trim().isNotEmpty == true
            ? '独立地址：${baseUrlTooltip!.trim()}'
            : '独立服务地址'),
    ].join('\n');

    final Color bg = overridden
        ? scheme.primary.withValues(alpha: 0.12)
        : scheme.onSurface.withValues(alpha: 0.05);
    final Color fg = overridden ? scheme.primary : scheme.onSurfaceVariant;

    return Tooltip(
      message: tooltip,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 8,
          vertical: compact ? 2 : 3,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.xs),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(
                short,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontSize: compact ? 11 : AppTextSize.footnote,
                  fontWeight: overridden ? FontWeight.w600 : FontWeight.w500,
                  height: 1.25,
                  color: fg,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ),
            if (baseUrlOverridden) ...<Widget>[
              const SizedBox(width: 4),
              LucideIcon('arrow-up-right', size: 11, color: fg),
            ],
          ],
        ),
      ),
    );
  }
}

/// 统一的 1px 瑞士发丝分割线。
class AiHairlineRule extends StatelessWidget {
  const AiHairlineRule({super.key, this.strong = false});

  final bool strong;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool isLight = theme.brightness == Brightness.light;
    return Container(
      height: 1,
      color: theme.colorScheme.onSurface.withValues(
        alpha: strong ? 0.14 : (isLight ? 0.07 : 0.07),
      ),
    );
  }
}

/// 行内二选一分段控件：仅用于设置项值本身（如「排队发送 / 插话发送」），不作为二级导航栏使用。
class AiSegmentedSwitch<T> extends StatelessWidget {
  const AiSegmentedSwitch({
    super.key,
    required this.items,
    required this.value,
    required this.onChanged,
  });

  final List<({T value, String label, Key? key, bool enabled})> items;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final NotemarkSurfaces surfaces = context.surfaces;
    return Container(
      height: AppControlHeight.regular,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: surfaces.sunken,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final item in items)
            _SegmentItem(
              key: item.key,
              label: item.label,
              selected: item.value == value,
              enabled: item.enabled,
              onTap: item.enabled ? () => onChanged(item.value) : null,
              scheme: scheme,
              surfaces: surfaces,
              theme: theme,
            ),
        ],
      ),
    );
  }
}

class _SegmentItem extends StatelessWidget {
  const _SegmentItem({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
    required this.scheme,
    required this.surfaces,
    required this.theme,
  });

  final String label;
  final bool selected;
  final bool enabled;
  final VoidCallback? onTap;
  final ColorScheme scheme;
  final NotemarkSurfaces surfaces;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.of(context, AppDuration.fast),
        curve: AppDuration.easeStandard,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? surfaces.raised : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.xs),
          border: selected
              ? Border.all(
                  color: scheme.onSurface.withValues(
                    alpha: theme.brightness == Brightness.light ? 0.08 : 0.06,
                  ),
                )
              : null,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: AppTextSize.callout,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: !enabled
                ? scheme.onSurface.withValues(alpha: 0.34)
                : selected
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
