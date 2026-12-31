import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/infrastructure/rich_clipboard_writer.dart';

/// 复制路径的回归测试。
///
/// 划词翻译等外部工具在鼠标抬起后很短的时间内读剪贴板。稳定性取决于两件事：
///
/// 1. 一次复制只清空剪贴板一次：分两次写会留出空档，工具正好读到空内容；
/// 2. 纯文本必须在这次写入里就位，不能等富文本会话提交。
///
/// 测试直接观察宿主原生通道与兜底写入各被调用多少次、带什么内容。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<MethodCall> nativeCalls = <MethodCall>[];
  final List<({String? html, String? text})> fallbackWrites =
      <({String? html, String? text})>[];
  Object? nativeError;

  RichClipboardWriter writer() => RichClipboardWriter(
    nativeWrite: ({required String? html, required String? text}) {
      fallbackWrites.add((html: html, text: text));
      return true;
    },
  );

  setUp(() {
    nativeCalls.clear();
    fallbackWrites.clear();
    nativeError = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(RichClipboardWriter.channel, (
          MethodCall call,
        ) async {
          nativeCalls.add(call);
          if (nativeError != null) {
            throw nativeError!;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(RichClipboardWriter.channel, null);
  });

  test('一次复制只走宿主原生通道，纯文本与 HTML 同时提交', () async {
    await writer().write(html: '<p>选中的文字</p>', text: '选中的文字');
    expect(
      nativeCalls,
      hasLength(1),
      reason: '必须只写一次：多次写入之间会留出剪贴板空档',
    );
    expect(nativeCalls.single.method, 'write');
    final Map<Object?, Object?> args =
        nativeCalls.single.arguments as Map<Object?, Object?>;
    expect(args['text'], '选中的文字');
    expect(args['html'], '<p>选中的文字</p>');
    expect(
      fallbackWrites,
      isEmpty,
      reason: '原生通道成功时不能再单独写一遍系统剪贴板，否则会清空两次',
    );
  });

  test('原生通道不可用时退回一次原子写入，纯文本与 HTML 同时送达', () async {
    nativeError = MissingPluginException('no native channel');
    await writer().write(html: '<p>退路</p>', text: '退路');
    expect(
      fallbackWrites,
      hasLength(1),
      reason: '兜底也必须一次写完，不能先写纯文本再补 HTML',
    );
    expect(fallbackWrites.single.text, '退路');
    expect(fallbackWrites.single.html, '<p>退路</p>');
  });

  test('剪贴板被占用（PlatformException）时不让整次复制失败', () async {
    nativeError = PlatformException(code: 'clipboard_busy');
    await expectLater(
      writer().write(html: '<p>忙</p>', text: '忙'),
      completes,
      reason: '写入失败必须被吞掉并退回兜底，不能把异常抛给调用方',
    );
    expect(fallbackWrites, hasLength(1));
    expect(fallbackWrites.single.text, '忙');
  });

  test('HTML 里的 data URI 图片随同一次写入提交 PNG 与 CF_DIB 位图', () async {
    const String pngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    await writer().write(
      html: '<p><img src="data:image/png;base64,$pngBase64" alt="图"></p>',
      text: 'C:/tmp/图.png',
    );
    expect(nativeCalls, hasLength(1), reason: '文字与位图必须在同一次写入里提交');
    final Map<Object?, Object?> args =
        nativeCalls.single.arguments as Map<Object?, Object?>;
    expect(args['text'], 'C:/tmp/图.png');
    expect(args['html'], contains('data:image/png;base64,'));
    final Map<Object?, Object?> image =
        args['image'] as Map<Object?, Object?>;
    final Uint8List png = image['png'] as Uint8List;
    final Uint8List dib = image['dib'] as Uint8List;
    expect(png.take(4), <int>[0x89, 0x50, 0x4e, 0x47]);
    expect(dib.length, 40 + 4, reason: '1×1 图：BITMAPINFOHEADER + 一行 BGRA');
    final ByteData header = ByteData.sublistView(dib);
    expect(header.getInt32(4, Endian.little), 1, reason: 'biWidth');
    expect(header.getInt32(8, Endian.little), 1, reason: 'biHeight');
    expect(header.getUint16(14, Endian.little), 32, reason: 'biBitCount');
    final Uint8List dibv5 = image['dibv5'] as Uint8List;
    expect(dibv5.length, 124 + 4, reason: '1×1 图：BITMAPV5HEADER + 一行 BGRA');
    final ByteData v5Header = ByteData.sublistView(dibv5);
    expect(v5Header.getInt32(4, Endian.little), 1, reason: 'bV5Width');
    expect(v5Header.getInt32(8, Endian.little), -1, reason: '自顶向下');
    expect(v5Header.getUint16(14, Endian.little), 32, reason: 'bV5BitCount');
    expect(fallbackWrites, isEmpty);
  });

  test('独立图片复制只提交位图格式，不写入文件路径或 HTML', () async {
    const String transparentPngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mNgAAIA'
        'AAUAAen63NgAAAAASUVORK5CYII=';
    await writer().write(
      html: '<img src="data:image/png;base64,$transparentPngBase64" alt="透明图">',
      text: 'C:/tmp/图.png',
    );
    expect(nativeCalls, hasLength(1));
    final Map<Object?, Object?> args =
        nativeCalls.single.arguments as Map<Object?, Object?>;
    expect(args['text'], isEmpty, reason: '独立图片不能写入文件路径到纯文本槽');
    expect(args['html'], isEmpty, reason: '独立图片不能用 data URI HTML 干扰位图粘贴');
    final Map<Object?, Object?> image =
        args['image'] as Map<Object?, Object?>;
    final Uint8List png = image['png'] as Uint8List;
    final Uint8List dib = image['dib'] as Uint8List;
    final Uint8List dibv5 = image['dibv5'] as Uint8List;
    expect(png.take(4), <int>[0x89, 0x50, 0x4e, 0x47]);
    // CF_DIB 对透明像素合成为白底，避免忽略 alpha 的旧版目标显示黑底。
    expect(dib.sublist(40, 44), <int>[255, 255, 255, 255]);
    // CF_DIBV5 保留透明通道。
    expect(dibv5[124 + 3], 0);
    expect(fallbackWrites, isEmpty);
  });

  test('没有 HTML 时兜底只提交纯文本', () async {
    nativeError = MissingPluginException('no native channel');
    await writer().write(html: '', text: '只有文字');
    expect(fallbackWrites.single.text, '只有文字');
    expect(fallbackWrites.single.html, isNull);
  });

  test('空内容不触发任何写入', () async {
    await writer().write(html: '', text: '');
    expect(nativeCalls, isEmpty);
    expect(fallbackWrites, isEmpty);
  });
}
