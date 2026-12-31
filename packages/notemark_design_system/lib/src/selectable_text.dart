import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'pointer_signal.dart';
import 'secondary_tap.dart';
import 'selection_geometry.dart';

/// 只读可选文本的统一入口：与正文、编辑器共用同一取框口径。
///
/// [SelectableText] 内部是一个只读的 [EditableText]，它的选区取框口径跟随
/// 平台默认值（原生默认 `includeLineSpacingMiddle`，首末行与中间行高度不同），
/// 与只读正文（按行盒绘制）和编辑器（显式指定行盒）都不一致，同一界面里
/// 选中后会出现几种行高。这里把 [selectionHeightStyle] / [selectionWidthStyle]
/// 固定成 [AppSelectionGeometry] 的取值，任何使用本组件的文本选中后行高都相同。
///
/// 右键菜单也统一成选区容器那一套「复制 / 全选」竖排菜单：框架默认会弹系统
/// 宽条工具栏，且会把右键当点击、对已有选区做折叠或移动光标。这里用
/// [NotemarkSecondaryTapInterceptor] 接管右键，不改选区、不移动光标，菜单样式
/// 与收起口径与 [NotemarkSelectionArea] 完全一致。
///
/// 只暴露常用参数：可选中文本都是展示用途，不需要控制器、滚动物理与自定义
/// 选区控件；需要更复杂的配置时直接用 [SelectableText] 并显式传这两个参数。
class AppSelectableText extends StatefulWidget {
  const AppSelectableText(
    this.data, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.textDirection,
  });

  /// 纯文本内容。
  final String data;

  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextDirection? textDirection;

  @override
  State<AppSelectableText> createState() => _AppSelectableTextState();
}

class _AppSelectableTextState extends State<AppSelectableText> {
  /// 在自身子树里找到 [SelectableText] 内部的 [EditableTextState]。
  EditableTextState? _findEditableState() {
    EditableTextState? found;
    void visit(Element element) {
      if (found != null) return;
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren(visit);
    }

    context.visitChildElements(visit);
    return found;
  }

  Future<void> _showSelectionMenu(Offset globalPosition) async {
    final EditableTextState? editable = _findEditableState();
    if (editable == null) return;
    final TextSelection selection = editable.textEditingValue.selection;
    final bool hasSelection = selection.isValid && !selection.isCollapsed;
    await showNotemarkSelectionMenu(
      context,
      globalPosition: globalPosition,
      hasSelection: hasSelection,
      onCopy: () {
        if (!editable.mounted) return;
        final TextSelection before = editable.textEditingValue.selection;
        editable.copySelection(SelectionChangedCause.toolbar);
        // 移动端平台的工具栏复制默认会把选区折叠到末尾；这里的菜单是桌面
        // 选区容器口径，复制后选区要保持原样，跨平台统一补回。
        if (editable.mounted && before.isValid && !before.isCollapsed) {
          final TextEditingValue current = editable.textEditingValue;
          if (current.selection != before) {
            editable.userUpdateTextEditingValue(
              current.copyWith(selection: before),
              SelectionChangedCause.toolbar,
            );
          }
        }
      },
      onSelectAll: () {
        if (editable.mounted) {
          editable.selectAll(SelectionChangedCause.toolbar);
        }
      },
      onDismissed: () {
        if (editable.mounted) {
          final TextEditingValue value = editable.textEditingValue;
          final TextSelection current = value.selection;
          if (!current.isCollapsed) {
            editable.userUpdateTextEditingValue(
              value.copyWith(
                selection: TextSelection.collapsed(offset: current.extentOffset),
              ),
              SelectionChangedCause.toolbar,
            );
          }
          editable.hideToolbar();
        }
        NotemarkPointerSignal.instance.dispatchSelectionDismiss();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return NotemarkSecondaryTapInterceptor(
      onSecondaryTap: (Offset globalPosition) =>
          unawaited(_showSelectionMenu(globalPosition)),
      child: SelectableText(
        widget.data,
        style: widget.style,
        textAlign: widget.textAlign,
        maxLines: widget.maxLines,
        textDirection: widget.textDirection,
        selectionHeightStyle: AppSelectionGeometry.heightStyle,
        selectionWidthStyle: AppSelectionGeometry.widthStyle,
      ),
    );
  }
}
