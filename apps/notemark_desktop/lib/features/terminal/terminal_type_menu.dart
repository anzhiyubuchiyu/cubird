import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import 'terminal_kind.dart';

/// 「选择终端类型」菜单。
///
/// 菜单顶部是不可选标题，分隔线之下按固定顺序列出六种终端；
/// 文案里的「（需安装）」直接标出本机缺失的类型，点击会给出原因。
Future<TerminalKind?> showTerminalTypeMenu(
  BuildContext context, {
  RelativeRect? position,
}) {
  final ThemeData theme = Theme.of(context);
  final ColorScheme scheme = theme.colorScheme;
  final bool dark = theme.brightness == Brightness.dark;
  final RelativeRect anchor = position ?? _centerOf(context);
  final List<TerminalKind> localKinds = <TerminalKind>[
    for (final TerminalKind kind in TerminalKind.values)
      if (kind != TerminalKind.ssh) kind,
  ];
  PopupMenuItem<TerminalKind> buildItem(TerminalKind kind) {
    final bool isSsh = kind == TerminalKind.ssh;
    return PopupMenuItem<TerminalKind>(
      value: kind,
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md + 2),
      child: Row(
        children: <Widget>[
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: scheme.onSurface.withValues(alpha: dark ? 0.055 : 0.04),
              borderRadius: BorderRadius.circular(AppRadius.xs),
            ),
            alignment: Alignment.center,
            child: LucideIcon(
              kind.icon,
              size: 14,
              color: isSsh ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              kind.menuLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (isSsh) ...<Widget>[
            const SizedBox(width: AppSpacing.sm),
            LucideIcon(
              'chevron-right',
              size: 13,
              color: scheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }

  return showMenu<TerminalKind>(
    context: context,
    position: anchor,
    color: context.surfaces.raised,
    elevation: 2,
    shadowColor: dark ? const Color(0x52000000) : const Color(0x28000000),
    surfaceTintColor: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.md + 2),
      side: BorderSide(
        color: scheme.onSurface.withValues(alpha: dark ? 0.1 : 0.08),
      ),
    ),
    constraints: const BoxConstraints(minWidth: 332, maxWidth: 332),
    items: <PopupMenuEntry<TerminalKind>>[
      PopupMenuItem<TerminalKind>(
        enabled: false,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md + 2),
        child: Text(
          '选择终端类型',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      const PopupMenuDivider(height: 1),
      for (final TerminalKind kind in localKinds) buildItem(kind),
      const PopupMenuDivider(height: 1),
      buildItem(TerminalKind.ssh),
    ],
  );
}

/// 以触发按钮为锚点的菜单位置：左缘对齐、下缘贴在按钮下方。
RelativeRect terminalMenuPosition(BuildContext anchorContext) {
  final RenderBox button = anchorContext.findRenderObject()! as RenderBox;
  final RenderBox overlay =
      Navigator.of(anchorContext).overlay!.context.findRenderObject()!
          as RenderBox;
  final Offset topLeft = button.localToGlobal(Offset.zero, ancestor: overlay);
  // showMenu 把菜单左上角对准锚点矩形的左上角，因此锚点矩形落在按钮下缘之外。
  final Rect rect = Rect.fromLTWH(
    topLeft.dx,
    topLeft.dy + button.size.height + 4,
    1,
    1,
  );
  return RelativeRect.fromRect(rect, Offset.zero & overlay.size);
}

RelativeRect _centerOf(BuildContext context) {
  final RenderBox overlay =
      Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
  final Size size = overlay.size;
  final Rect rect = Rect.fromCenter(
    center: Offset(size.width / 2, size.height / 3),
    width: 44,
    height: 36,
  );
  return RelativeRect.fromRect(rect, Offset.zero & size);
}
