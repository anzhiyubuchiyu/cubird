import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'pointer_signal.dart';

/// 把次级按键（鼠标右键）从「点击」里摘出来的拦截层。
///
/// Flutter 的文本框与只读选区容器都会把右键当成一次点击：文本框会把光标移到
/// 落点并抢走焦点，只读选区容器会把已有选区折叠成光标。这里用一个只接受次级
/// 按键的 [EagerGestureRecognizer]，在按下瞬间就赢下手势竞技场，内层的点击
/// 识别器随之被拒绝，于是既不会移动光标、也不会折叠选区。
///
/// 右键落点由本层自己的 [Listener] 记录，在抬起时交给 [onSecondaryTap]，由调用
/// 方决定弹什么菜单；左键点击、拖选与滚轮都不受影响。
class NotemarkSecondaryTapInterceptor extends StatefulWidget {
  const NotemarkSecondaryTapInterceptor({
    super.key,
    required this.onSecondaryTap,
    required this.child,
    this.enabled = true,
    this.claimWhen,
    this.behavior = HitTestBehavior.deferToChild,
  });

  /// 右键抬起时回调，参数是按下时的全局坐标。
  final ValueChanged<Offset> onSecondaryTap;

  /// 为 false 时完全不拦截，事件按原样交给子树。
  final bool enabled;

  /// 按下时是否由本层接管这次右键；为空时始终接管。
  ///
  /// 文本框只有在已有非折叠选区时才需要这一层：没有选区时右键仍应走
  /// 框架自己的落点与光标处理。
  final bool Function()? claimWhen;

  final HitTestBehavior behavior;

  final Widget child;

  @override
  State<NotemarkSecondaryTapInterceptor> createState() =>
      _NotemarkSecondaryTapInterceptorState();
}

class _NotemarkSecondaryTapInterceptorState
    extends State<NotemarkSecondaryTapInterceptor> {
  /// 本次按下是否为次级按键；是则记下位置，抬起时回调。
  Offset? _secondaryDownPosition;

  static bool _isSecondary(PointerEvent event) =>
      event.buttons & kSecondaryButton != 0;

  bool get _claimsSecondaryTap =>
      widget.enabled && (widget.claimWhen?.call() ?? true);

  void _handlePointerDown(PointerDownEvent event) {
    _secondaryDownPosition = _isSecondary(event) && _claimsSecondaryTap
        ? event.position
        : null;
  }

  void _handlePointerUp(PointerUpEvent event) {
    final Offset? position = _secondaryDownPosition;
    _secondaryDownPosition = null;
    if (position != null) {
      widget.onSecondaryTap(position);
    }
  }

  @override
  Widget build(BuildContext context) {
    final Widget child = Listener(
      onPointerDown: _handlePointerDown,
      onPointerUp: _handlePointerUp,
      onPointerCancel: (PointerCancelEvent _) => _secondaryDownPosition = null,
      child: widget.child,
    );
    if (!widget.enabled) {
      return child;
    }
    return RawGestureDetector(
      behavior: widget.behavior,
      gestures: <Type, GestureRecognizerFactory>{
        _ConditionalEagerGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<_ConditionalEagerGestureRecognizer>(
              () => _ConditionalEagerGestureRecognizer(
                claimWhen: () => _claimsSecondaryTap,
                // 只接管右键：左键点击、拖选、中键与滚轮照原样下传。
                allowedButtonsFilter: (int buttons) =>
                    buttons & kSecondaryButton != 0,
              ),
              (_ConditionalEagerGestureRecognizer instance) {},
            ),
      },
      child: child,
    );
  }
}

/// 只在条件满足时抢先接管指针的 [EagerGestureRecognizer]。
///
/// [EagerGestureRecognizer] 没有公开的「这次是否参与」入口；子类在
/// [isPointerAllowed] 里先问条件，条件不满足就把指针还给子树。
class _ConditionalEagerGestureRecognizer extends EagerGestureRecognizer {
  _ConditionalEagerGestureRecognizer({
    this.claimWhen,
    super.allowedButtonsFilter,
  });

  final bool Function()? claimWhen;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (claimWhen != null && !claimWhen!()) return false;
    return super.isPointerAllowed(event);
  }
}

/// 选区右键菜单的展开状态。
///
/// 菜单的点击层铺满整屏，收起它的那一次点击被它吃掉；但应用根仍会把这次按下
/// 广播给各选区单元。菜单展开期间这些单元必须让开：否则点「复制」的那一下会被
/// 当成「点到别处」，先收起选区再执行动作，复制只能拿到空内容。菜单收起后由
/// [NotemarkPointerSignal.dispatchSelectionDismiss] 显式通知各单元收起选区，
/// 选中态不会停留在屏幕上。
class NotemarkSelectionMenuGuard {
  NotemarkSelectionMenuGuard._();

  static int _depth = 0;

  /// 当前是否有选区右键菜单展开。
  static bool get isOpen => _depth > 0;

  static void enter() => _depth++;

  static void exit() {
    if (_depth > 0) _depth--;
  }
}

/// 在 [globalPosition] 处弹出统一的选区右键菜单：有选区时给「复制 / 全选」，
/// 没有选区时只给「全选」。
///
/// 菜单样式与收起口径全应用共用：点菜单外部收起时只关菜单还不够，调用方需要
/// 通过 [onDismissed] 把选区一并收掉；按 Esc 只关菜单、保留选区。菜单展开期间
/// [NotemarkSelectionMenuGuard] 会挡住各选区单元对外部按下的收起判断，避免点
/// 菜单项的那一下先把选区清掉。
Future<void> showNotemarkSelectionMenu(
  BuildContext context, {
  required Offset globalPosition,
  required bool hasSelection,
  required VoidCallback onCopy,
  required VoidCallback onSelectAll,
  VoidCallback? onDismissed,
}) async {
  final OverlayState? overlay = Overlay.maybeOf(context);
  final RenderBox? overlayBox =
      overlay?.context.findRenderObject() as RenderBox?;
  if (overlay == null || overlayBox == null) {
    return;
  }
  final Offset anchor = overlayBox.globalToLocal(globalPosition);
  // 收起菜单的是 Esc 还是点到别处：前者只关菜单，后者连选区一起收。
  bool dismissedByKey = false;
  bool handleKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      dismissedByKey = true;
    }
    return false;
  }

  HardwareKeyboard.instance.addHandler(handleKey);
  // 展开期间让各选区单元停止按指针收起选区：点菜单项的那一下属于菜单。
  NotemarkSelectionMenuGuard.enter();
  String? action;
  try {
    action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        anchor.dx,
        anchor.dy,
        overlayBox.size.width - anchor.dx,
        overlayBox.size.height - anchor.dy,
      ),
      items: <PopupMenuEntry<String>>[
        if (hasSelection)
          const PopupMenuItem<String>(
            value: 'copy',
            height: 34,
            child: Text('复制'),
          ),
        const PopupMenuItem<String>(
          value: 'selectAll',
          height: 34,
          child: Text('全选'),
        ),
      ],
    );
  } finally {
    HardwareKeyboard.instance.removeHandler(handleKey);
    NotemarkSelectionMenuGuard.exit();
  }
  if (!context.mounted) {
    return;
  }
  if (action == null) {
    // 点菜单外部收起：菜单没了，选区也要跟着消失。Esc 只是关菜单，保留选区。
    if (!dismissedByKey) {
      onDismissed?.call();
    }
    return;
  }
  switch (action) {
    case 'copy':
      onCopy();
    case 'selectAll':
      onSelectAll();
    case _:
      break;
  }
}

/// 选区容器内的右键菜单：只给「复制」与「全选」，不改选区也不移动光标。
///
/// 必须放在选区容器（SelectableRegion / SelectionArea）内部：复制与全选都是
/// 经 [Actions] 找到选区容器的动作执行的，本组件只提供入口，不自己读选中文本。
class NotemarkSelectionCopyMenu extends StatelessWidget {
  const NotemarkSelectionCopyMenu({super.key, required this.child});

  final Widget child;

  Future<void> _showMenu(BuildContext context, Offset globalPosition) async {
    // 右键菜单按「此刻有没有选中文字」区分：没有选区时不存在可复制的内容，
    // 只保留「全选」。选区由外层 SelectionArea 维护，菜单自己不去猜。
    final SelectableRegionState? region = context
        .findAncestorStateOfType<SelectionAreaState>()
        ?.selectableRegion;
    final bool hasSelection =
        region?.contextMenuButtonItems.any(
          (ContextMenuButtonItem item) =>
              item.type == ContextMenuButtonType.copy,
        ) ??
        false;
    await showNotemarkSelectionMenu(
      context,
      globalPosition: globalPosition,
      hasSelection: hasSelection,
      onCopy: () {
        Actions.maybeInvoke<CopySelectionTextIntent>(
          context,
          CopySelectionTextIntent.copy,
        );
      },
      onSelectAll: () {
        Actions.maybeInvoke<SelectAllTextIntent>(
          context,
          const SelectAllTextIntent(SelectionChangedCause.keyboard),
        );
      },
      onDismissed: () {
        region?.clearSelection();
        NotemarkPointerSignal.instance.dispatchSelectionDismiss();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return NotemarkSecondaryTapInterceptor(
      onSecondaryTap: (Offset globalPosition) =>
          unawaited(_showMenu(context, globalPosition)),
      child: child,
    );
  }
}
