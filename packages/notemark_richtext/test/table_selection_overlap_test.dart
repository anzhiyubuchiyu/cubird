import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

const String _mdTable =
    '| A列 | B列 |\n|---|---|\n| abcd | efgh |\n| ijkl | mnop |';

TableModel _table() => TableModel(
  rows: <List<TableCell>>[
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'abcd')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'efgh')]),
    ],
    <TableCell>[
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'ijkl')]),
      TableCell(inlines: <InlineNode>[const InlineNode(text: 'mnop')]),
    ],
  ],
);

void main() {
  testWidgets('预览跨格整格选中时只留整格底色，不再叠一层字形选区', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: NotemarkMarkdownView(markdown: _mdTable),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    bool cellBg(String text) {
      final BuildContext context = tester.element(find.text(text));
      for (final Container c in tester.widgetList<Container>(
        find.ancestor(of: find.text(text), matching: find.byType(Container)),
      )) {
        final BoxDecoration? d = c.decoration as BoxDecoration?;
        if (d?.color?.toARGB32() ==
            AppSelectionStyle.cellBackground(context).toARGB32()) {
          return true;
        }
      }
      return false;
    }

    bool glyphBackdrop(String text) {
      NotemarkSelectionBackdrop? found;
      tester.element(find.text(text)).visitAncestorElements((Element e) {
        if (e.widget is NotemarkSelectionBackdrop) {
          found = e.widget as NotemarkSelectionBackdrop;
          return false;
        }
        return true;
      });
      expect(found, isNotNull);
      return found!.enabled;
    }

    final Rect from = tester.getRect(find.text('abcd'));
    final Rect to = tester.getRect(find.text('efgh'));
    final Offset a = from.centerLeft + const Offset(8, 0);
    final Offset b = to.center + const Offset(10, 0);
    final gesture = await tester.startGesture(a, kind: PointerDeviceKind.mouse);
    await tester.pump();

    // 进入第二格：两格都按整格铺底色，字形选区层必须同步停画。
    await gesture.moveTo(Offset.lerp(a, b, 0.9)!);
    await tester.pump();
    expect(cellBg('abcd'), isTrue);
    expect(cellBg('efgh'), isTrue);
    expect(glyphBackdrop('abcd'), isFalse, reason: '整格底色已铺，不再叠字形选区');
    expect(glyphBackdrop('efgh'), isFalse);

    // 拖回起点格：退回格内字符选区，整格底色撤销、字形选区层恢复。
    await gesture.moveTo(a + const Offset(10, 0));
    await tester.pump();
    expect(cellBg('abcd'), isFalse);
    expect(cellBg('efgh'), isFalse);
    expect(glyphBackdrop('abcd'), isTrue);
    expect(glyphBackdrop('efgh'), isTrue);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('编辑态跨格拖选不叠字形选区，拖回起点格不残留整格全选高亮', (
    WidgetTester tester,
  ) async {
    final controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        TableBlockNode(id: 'tb', table: _table()),
      ]),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: NotemarkTheme.light(),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 720,
              height: 420,
              child: NotemarkRichTextEditor(
                controller: controller,
                showToolbar: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Finder cell(int r, int c) =>
        find.byKey(ValueKey<String>('table-cell-tb-$r-$c'));
    Finder field(int r, int c) => find.byKey(
      ValueKey<String>('table-cell-field-$r-$c-tb'),
    );
    TextSelection selection(int r, int c) => tester
        .widget<TextField>(field(r, c))
        .controller!
        .selection;
    bool bg(int r, int c) {
      final Container container = tester.widget<Container>(cell(r, c));
      final Color? color = (container.decoration! as BoxDecoration).color;
      final Color highlight = AppSelectionStyle.cellBackground(
        tester.element(cell(r, c)),
      );
      return color?.toARGB32() == highlight.toARGB32();
    }

    Color? selectionColor(int r, int c) {
      final Finder theme = find.ancestor(
        of: field(r, c),
        matching: find.byType(TextSelectionTheme),
      );
      return tester.widget<TextSelectionTheme>(theme.first).data.selectionColor;
    }

    final Rect from = tester.getRect(cell(0, 0));
    final Rect to = tester.getRect(cell(0, 1));
    final Offset a = Offset(from.left + 20, from.center.dy);
    final Offset b = Offset(to.right - 16, to.center.dy);
    final gesture = await tester.startGesture(a, kind: PointerDeviceKind.mouse);
    await tester.pump();

    await gesture.moveTo(Offset.lerp(a, b, 0.95)!);
    await tester.pump();
    expect(bg(0, 0), isTrue);
    expect(bg(0, 1), isTrue);
    expect(
      selectionColor(0, 0),
      Colors.transparent,
      reason: '整格底色已经铺满，输入框原生选区高亮必须停掉避免重合闪烁',
    );
    expect(selectionColor(0, 1), Colors.transparent);

    // 拖回起点格内：整格范围撤销，格内选区按按下起点重新计算，
    // 不能残留跨格时的整格全选高亮。
    await gesture.moveTo(a + const Offset(80, 0));
    await tester.pump();
    expect(bg(0, 0), isFalse);
    expect(bg(0, 1), isFalse);
    expect(selection(0, 1).isCollapsed, isTrue);
    expect(
      selection(0, 0),
      isNot(const TextSelection(baseOffset: 0, extentOffset: 4)),
      reason: '回到起点格后应恢复字符级选区，不能残留整格全选',
    );
    expect(selection(0, 0).isCollapsed, isFalse);
    expect(selectionColor(0, 0), isNot(Colors.transparent));
    await gesture.up();
    await tester.pumpAndSettle();
  });
}
