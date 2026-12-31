import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

void main() {
  const String text = '用户消息气泡里的正文内容';

  Future<void> pumpText(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: Padding(
              padding: EdgeInsets.all(24),
              child: AppSelectableText(text),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> rightClick(WidgetTester tester) async {
    final Rect rect = tester.getRect(find.text(text));
    await tester.tapAt(
      rect.center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
  }

  TextSelection selectionOf(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).controller.selection;

  testWidgets('AppSelectableText 右键弹统一竖排菜单，无选区只给全选', (
    WidgetTester tester,
  ) async {
    await pumpText(tester);
    await rightClick(tester);

    expect(find.text('全选'), findsOneWidget);
    expect(find.text('复制'), findsNothing);
    expect(
      find.byType(AdaptiveTextSelectionToolbar),
      findsNothing,
      reason: '不再弹系统宽条工具栏，与正文选区菜单统一',
    );

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(
      selectionOf(tester),
      const TextSelection(baseOffset: 0, extentOffset: text.length),
    );
    expect(find.text('全选'), findsNothing);
  });

  testWidgets('AppSelectableText 已有选区时右键保留选区并提供复制', (
    WidgetTester tester,
  ) async {
    String? clipboard;
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (
      MethodCall call,
    ) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map<Object?, Object?>)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpText(tester);
    await rightClick(tester);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    final TextSelection all = selectionOf(tester);

    await rightClick(tester);
    expect(find.text('复制'), findsOneWidget);
    expect(find.text('全选'), findsOneWidget);
    expect(
      selectionOf(tester),
      all,
      reason: '右键只弹菜单，不能折叠已有选区',
    );

    await tester.tap(find.text('复制'));
    await tester.pumpAndSettle();
    expect(clipboard, text);
    expect(selectionOf(tester), all, reason: '复制后选区保留');
  });

  testWidgets('AppSelectableText 右键菜单点外部收起时连选区一起收掉', (
    WidgetTester tester,
  ) async {
    await pumpText(tester);
    await rightClick(tester);
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(selectionOf(tester).isCollapsed, isFalse);

    await rightClick(tester);
    expect(find.text('复制'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    expect(find.text('复制'), findsNothing);
    expect(
      selectionOf(tester).isCollapsed,
      isTrue,
      reason: '菜单点外部消失后选中态也要消失',
    );
  });
}
