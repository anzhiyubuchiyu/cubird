import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart' hide TableCell;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_richtext/notemark_richtext.dart';

const String _pngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGMAAQAABQAB'
    'DQottAAAAABJRU5ErkJggg==';

Widget _editor(NotemarkRichTextController controller) {
  return MaterialApp(
    theme: NotemarkTheme.light(),
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 600,
          height: 500,
          child: NotemarkRichTextEditor(
            controller: controller,
            showToolbar: false,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('只有一张图片时，聚焦末尾空行回车能继续换行', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_img_');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 图片仍被解码线程占用时交给系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}pic.png');
    file.writeAsBytesSync(base64Decode(_pngBase64));

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'img', source: file.path, width: 200),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 2, reason: '图片后应补一个末尾空段落');
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    final TextField field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode!.hasFocus, isTrue);
    expect(controller.selection.caret.blockIndex, 1);
    field.controller!.selection = const TextSelection.collapsed(offset: 0);
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '\n');
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 3);
    expect(controller.selection.caret.blockIndex, 2);
    expect(
      tester.widget<TextField>(find.byType(TextField).last).focusNode!.hasFocus,
      isTrue,
    );
  });

  testWidgets('只有一张图片时，点击图片回车能在图片后插入新段落', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_img_');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 图片仍被解码线程占用时交给系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}pic.png');
    file.writeAsBytesSync(base64Decode(_pngBase64));

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'img', source: file.path, width: 200),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey<String>('image-block-img')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 3);
    expect(controller.selection.caret.blockIndex, 1);
  });

  testWidgets('只有一张图片时，末尾空行连续回车均能新增行并跟随焦点', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_img_');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 图片仍被解码线程占用时交给系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}pic.png');
    file.writeAsBytesSync(base64Decode(_pngBase64));

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'img', source: file.path, width: 200),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '\n');
    await tester.pumpAndSettle();
    expect(controller.document.blocks.length, 3);
    expect(controller.selection.caret.blockIndex, 2);

    await tester.enterText(find.byType(TextField).last, '\n');
    await tester.pumpAndSettle();
    expect(controller.document.blocks.length, 4);
    expect(controller.selection.caret.blockIndex, 3);
    expect(
      tester.widget<TextField>(find.byType(TextField).last).focusNode!.hasFocus,
      isTrue,
    );
  });

  testWidgets('只有一张图片时，先聚焦末尾空行再点击图片回车仍可在图片后换行', (WidgetTester tester) async {
    final Directory root = Directory.systemTemp.createTempSync('notemark_img_');
    addTearDown(() {
      try {
        if (root.existsSync()) root.deleteSync(recursive: true);
      } on FileSystemException {
        // 图片仍被解码线程占用时交给系统清理。
      }
    });
    final File file = File('${root.path}${Platform.pathSeparator}pic.png');
    file.writeAsBytesSync(base64Decode(_pngBase64));

    final NotemarkRichTextController controller = NotemarkRichTextController(
      document: RichTextDocument.of(<BlockNode>[
        ImageBlockNode(id: 'img', source: file.path, width: 200),
      ]),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(_editor(controller));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);

    await tester.tap(find.byKey(const ValueKey<String>('image-block-img')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(controller.document.blocks.length, 3);
    expect(controller.selection.caret.blockIndex, 1);
    expect(
      tester.widget<TextField>(find.byType(TextField).first).focusNode!.hasFocus,
      isTrue,
    );
  });
}
