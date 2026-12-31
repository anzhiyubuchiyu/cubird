import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  testWidgets('次级按键拦截层只吞右键，左键点击照常传下去', (WidgetTester tester) async {
    final List<String> events = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NotemarkSecondaryTapInterceptor(
            behavior: HitTestBehavior.opaque,
            onSecondaryTap: (Offset position) => events.add('secondary'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => events.add('primary'),
              child: const SizedBox(
                key: ValueKey<String>('surface'),
                width: 300,
                height: 120,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey<String>('surface'))),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(events, <String>['primary'], reason: '左键不能被拦截层吃掉');

    await tester.tapAt(
      tester.getCenter(find.byKey(const ValueKey<String>('surface'))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(events, <String>['primary', 'secondary'], reason: '右键只报给拦截层');
  });

  testWidgets('选区右键菜单给复制与全选，复制取的是拖选内容', (WidgetTester tester) async {
    String? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: SelectionArea(
              onSelectionChanged: (SelectedContent? content) =>
                  selected = content?.plainText,
              child: NotemarkSelectionCopyMenu(
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('第一段文本内容'),
                    SizedBox(height: 24),
                    Text('第二段文本内容'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final Offset first = tester.getTopLeft(find.text('第一段文本内容'));
    final TestGesture gesture = await tester.startGesture(
      first + const Offset(2, 6),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(first + const Offset(80, 6));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, isNotEmpty);

    final Offset second = tester.getTopLeft(find.text('第二段文本内容'));
    await tester.tapAt(
      second + const Offset(40, 6),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(selected, '第一段文本内', reason: '右键不得折叠已有选区');
  });

  testWidgets('没有选区时右键菜单不提供复制', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 600,
            child: SelectionArea(
              child: NotemarkSelectionCopyMenu(
                child: const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('一段没有选中的文本'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tapAt(
      tester.getCenter(find.text('一段没有选中的文本')),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsNothing, reason: '没有选中内容就没有复制操作');
    expect(find.text('全选'), findsOneWidget);
  });

  testWidgets('文本域失去焦点时右键仍保留已有选区', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController(
      text: '第一行文本内容\n第二行文本内容',
    );
    final FocusNode focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 300,
            child: NotemarkTextArea(
              controller: controller,
              focusNode: focusNode,
              expands: true,
              maxLines: null,
              minLines: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 输入框没有焦点但控制器上仍有选区：屏幕上仍显示着选中文字。
    // 这时右键不得把选区折叠成光标。
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 6);
    await tester.pumpAndSettle();
    expect(focusNode.hasFocus, isFalse);

    final Rect rect = tester.getRect(find.byType(TextField));
    await tester.tapAt(
      rect.topLeft + const Offset(50, 10),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(focusNode.hasFocus, isTrue, reason: '右键把焦点交回输入框以显示菜单');
    expect(
      controller.selection,
      const TextSelection(baseOffset: 0, extentOffset: 6),
      reason: '右键只负责弹菜单，不折叠已有选区',
    );
  });

  testWidgets('文本域拖选后右键：选区保留并弹出编辑菜单', (WidgetTester tester) async {
    final TextEditingController controller = TextEditingController(
      text: '第一行文本内容\n第二行文本内容',
    );
    final FocusNode focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 500,
            height: 300,
            child: NotemarkTextArea(
              controller: controller,
              focusNode: focusNode,
              expands: true,
              maxLines: null,
              minLines: null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 真实路径：在输入框里拖出一段选区（输入框同时拿到焦点）。
    final Rect rect = tester.getRect(find.byType(TextField));
    final TestGesture drag = await tester.startGesture(
      rect.topLeft + const Offset(6, 10),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(rect.topLeft + const Offset(96, 10));
    await tester.pump();
    await drag.up();
    await tester.pumpAndSettle();
    final TextSelection selected = controller.selection;
    expect(selected.isCollapsed, isFalse, reason: '拖选应得到一段非折叠选区');
    expect(focusNode.hasFocus, isTrue);

    // 在选区上右键：菜单出现，选区原样保留，不折叠成光标。
    await tester.tapAt(
      rect.topLeft + const Offset(50, 10),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();

    expect(
      controller.selection,
      selected,
      reason: '右键只负责弹出菜单，选中态必须还在',
    );
    expect(
      find.byType(AdaptiveTextSelectionToolbar),
      findsOneWidget,
      reason: '右键应弹出可复制/剪切的文本编辑菜单',
    );
  });
}
