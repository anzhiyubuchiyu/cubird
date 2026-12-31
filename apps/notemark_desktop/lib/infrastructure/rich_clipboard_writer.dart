import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:nativeapi/nativeapi.dart' as na show Clipboard, ClipboardData;

/// 把复制内容写入系统剪贴板：按内容形态写入纯文本、HTML 与图片位图。
///
/// HTML 让外部应用（Word、浏览器、聊天框等）粘贴时保留标题、列表、粗体等格式；
/// 纯文本给不支持 HTML 的目标兜底，也便于再粘回本应用时至少保留文字。
///
/// HTML 仅包含单个 data URI 图片时，按纯图片复制到剪贴板，只提交 `PNG`、
/// `image/png`、`CF_DIB` 与 `CF_DIBV5`，不写入作为兜底文本的文件路径，也不写
/// 容易被目标程序优先解析却丢弃 data URI 的 `CF_HTML`。混合图文仍同时写入
/// 纯文本、HTML 与位图。
///
/// Windows 上走宿主提供的原生通道 [channel]：它在同一个
/// `OpenClipboard` / `EmptyClipboard` / `SetClipboardData` 序列里一次写入所需
/// 格式。不直接只依赖库的两点原因：
///
/// 1. 分两次写（先纯文本、再补 HTML）会在两次 `EmptyClipboard` 之间留一个空档，
///    外部应用正好在空档读就是「没内容」，表现为复制时灵时不灵；
/// 2. 宿主通道由本仓库的 runner 维护，写入时机与内容完全可控。
///
/// 原生通道不可用（非 Windows 宿主、通道未注册）时退回 [nativeWrite]，它同样
/// 在一次写入里提交纯文本与 HTML，不会先清空再补写。
class RichClipboardWriter {
  const RichClipboardWriter({this.nativeWrite = _writeThroughLibrary});

  /// 兜底写入；测试里替换成可断言实现。
  final bool Function({required String? html, required String? text})
  nativeWrite;

  /// 宿主原生剪贴板通道；见 `windows/runner/clipboard_writer.cpp`。
  static const MethodChannel channel = MethodChannel('notemark/clipboard');

  static final RegExp _dataUriImage = RegExp(
    r'''<img\b[^>]*?\bsrc\s*=\s*["']data:image/[^;"']+;base64,([^"']+)["']''',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _standaloneDataUriImage = RegExp(
    r'''^\s*<img\b[^>]*?\bsrc\s*=\s*["']data:image/[^;"']+;base64,[^"']+["'][^>]*>\s*$''',
    caseSensitive: false,
    dotAll: true,
  );

  Future<void> write({required String html, required String text}) async {
    if (text.isEmpty && html.isEmpty) {
      return;
    }
    final _ClipboardImage? image = html.isEmpty
        ? null
        : await _imageFromHtml(html);
    final bool standaloneImage =
        image != null && _standaloneDataUriImage.hasMatch(html);
    if (await _writeNative(
      html: standaloneImage ? '' : html,
      text: standaloneImage ? '' : text,
      image: image,
    )) {
      return;
    }
    nativeWrite(
      html: html.isEmpty ? null : html,
      text: text.isEmpty ? null : text,
    );
  }

  /// 从 HTML 里的第一张 data URI 图片解出 PNG、CF_DIB 与 CF_DIBV5 字节。
  ///
  /// 解码失败（图片损坏或测试环境没有图片解码器）时返回 null：文字与 HTML
  /// 仍照常写入，不让整次复制失败。
  static Future<_ClipboardImage?> _imageFromHtml(String html) async {
    final RegExpMatch? match = _dataUriImage.firstMatch(html);
    if (match == null) return null;
    try {
      final Uint8List bytes = base64Decode(match.group(1)!);
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ui.Image image = frame.image;
      try {
        final ByteData? pngData = await image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        final ByteData? rgbaData = await image.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        if (pngData == null || rgbaData == null) return null;
        final Uint8List png = pngData.buffer.asUint8List(
          pngData.offsetInBytes,
          pngData.lengthInBytes,
        );
        final Uint8List rgba = rgbaData.buffer.asUint8List(
          rgbaData.offsetInBytes,
          rgbaData.lengthInBytes,
        );
        return _ClipboardImage(
          png: png,
          dib: _buildDib(rgba, image.width, image.height),
          dibv5: _buildDibV5(rgba, image.width, image.height),
        );
      } finally {
        image.dispose();
        codec.dispose();
      }
    } on Object {
      return null;
    }
  }

  /// 把直通 RGBA 像素组装成 32bpp 的 `BITMAPINFOHEADER` + 自底向上 BGRA 数据。
  ///
  /// 透明像素合成为白底，避免忽略 alpha 通道的旧版 GDI 目标（画图、Word 等）
  /// 把透明背景渲染成纯黑。
  static Uint8List _buildDib(Uint8List rgba, int width, int height) {
    const int headerSize = 40;
    final int rowBytes = width * 4;
    final int pixelBytes = rowBytes * height;
    final Uint8List dib = Uint8List(headerSize + pixelBytes);
    final ByteData header = ByteData.sublistView(dib, 0, headerSize);
    header.setUint32(0, headerSize, Endian.little); // biSize
    header.setInt32(4, width, Endian.little); // biWidth
    header.setInt32(8, height, Endian.little); // biHeight（正数 = 自底向上）
    header.setUint16(12, 1, Endian.little); // biPlanes
    header.setUint16(14, 32, Endian.little); // biBitCount
    header.setUint32(16, 0, Endian.little); // BI_RGB
    header.setUint32(20, pixelBytes, Endian.little); // biSizeImage
    for (int y = 0; y < height; y++) {
      final int srcRow = (height - 1 - y) * rowBytes;
      final int dstRow = headerSize + y * rowBytes;
      for (int x = 0; x < width; x++) {
        final int s = srcRow + x * 4;
        final int d = dstRow + x * 4;
        final int a = rgba[s + 3];
        if (a == 255) {
          dib[d] = rgba[s + 2];
          dib[d + 1] = rgba[s + 1];
          dib[d + 2] = rgba[s];
        } else {
          final int inv = 255 - a;
          dib[d] = (rgba[s + 2] * a + 255 * inv + 127) ~/ 255;
          dib[d + 1] = (rgba[s + 1] * a + 255 * inv + 127) ~/ 255;
          dib[d + 2] = (rgba[s] * a + 255 * inv + 127) ~/ 255;
        }
        dib[d + 3] = 255;
      }
    }
    return dib;
  }

  /// 把直通 RGBA 像素组装成 32bpp 的 `BITMAPV5HEADER` + 自顶向下 BGRA 数据，
  /// 保留完整 alpha 通道与 sRGB 色彩空间标记。
  static Uint8List _buildDibV5(Uint8List rgba, int width, int height) {
    const int headerSize = 124;
    final int rowBytes = width * 4;
    final int pixelBytes = rowBytes * height;
    final Uint8List dib = Uint8List(headerSize + pixelBytes);
    final ByteData header = ByteData.sublistView(dib, 0, headerSize);
    header.setUint32(0, headerSize, Endian.little); // bV5Size
    header.setInt32(4, width, Endian.little); // bV5Width
    header.setInt32(8, -height, Endian.little); // bV5Height（负数 = 自顶向下）
    header.setUint16(12, 1, Endian.little); // bV5Planes
    header.setUint16(14, 32, Endian.little); // bV5BitCount
    header.setUint32(16, 3, Endian.little); // BI_BITFIELDS
    header.setUint32(20, pixelBytes, Endian.little); // bV5SizeImage
    header.setUint32(40, 0x00FF0000, Endian.little); // bV5RedMask
    header.setUint32(44, 0x0000FF00, Endian.little); // bV5GreenMask
    header.setUint32(48, 0x000000FF, Endian.little); // bV5BlueMask
    header.setUint32(52, 0xFF000000, Endian.little); // bV5AlphaMask
    header.setUint32(56, 0x73524742, Endian.little); // LCS_sRGB
    header.setUint32(108, 4, Endian.little); // LCS_GM_IMAGES
    for (int y = 0; y < height; y++) {
      final int srcRow = y * rowBytes;
      final int dstRow = headerSize + y * rowBytes;
      for (int x = 0; x < width; x++) {
        final int s = srcRow + x * 4;
        final int d = dstRow + x * 4;
        dib[d] = rgba[s + 2];
        dib[d + 1] = rgba[s + 1];
        dib[d + 2] = rgba[s];
        dib[d + 3] = rgba[s + 3];
      }
    }
    return dib;
  }

  /// 尝试走原生原子写入；成功返回 true。
  ///
  /// 通道未注册时抛 [MissingPluginException]，剪贴板被占用时抛
  /// [PlatformException]，两种都退回兜底实现而不是让整次复制失败。
  Future<bool> _writeNative({
    required String html,
    required String text,
    _ClipboardImage? image,
  }) async {
    try {
      await channel.invokeMethod<void>('write', <String, Object>{
        'text': text,
        'html': html,
        if (image != null)
          'image': <String, Object>{
            'png': image.png,
            'dib': image.dib,
            'dibv5': image.dibv5,
          },
      });
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static bool _writeThroughLibrary({
    required String? html,
    required String? text,
  }) {
    try {
      return na.Clipboard.instance.write(
        na.ClipboardData(text: text, html: html),
      );
    } catch (_) {
      // 剪贴板不可用（无原生库、被其它程序占住）：不影响业务流程。
      return false;
    }
  }
}

class _ClipboardImage {
  const _ClipboardImage({
    required this.png,
    required this.dib,
    required this.dibv5,
  });

  final Uint8List png;
  final Uint8List dib;
  final Uint8List dibv5;
}
