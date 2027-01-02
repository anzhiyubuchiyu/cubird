import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'sync_crypto.dart';

/// 逻辑附件占位前缀：跨设备同步时替换本机绝对路径，入站时还原。
const String syncFilePlaceholderPrefix = 'notemark-sync://file/';

/// 一条已解密的变更操作载荷（空间级与全局级通用）。
class SyncDecodedOp {
  const SyncDecodedOp({
    required this.clientOpId,
    required this.deviceId,
    required this.hlc,
    required this.tableName,
    required this.rowKey,
    required this.op,
    this.row,
    this.rowHash = '',
    this.blobRefs = const <String>[],
    this.serverSeq,
  });

  final String clientOpId;
  final String deviceId;
  final String hlc;
  final String tableName;
  final String rowKey;

  /// `'upsert'` 或 `'delete'`。
  final String op;

  /// 归一化后的数据行（`'delete'` 时为 null）。
  final Map<String, Object?>? row;

  /// 规范化 JSON 的 SHA-256 哈希。
  final String rowHash;

  /// 该记录引用的附件/文件 SHA-256 列表。
  final List<String> blobRefs;

  final int? serverSeq;

  bool get isDelete => op == 'delete';

  Map<String, Object?> toJson() => <String, Object?>{
    'v': 1,
    'table': tableName,
    'rowKey': rowKey,
    'op': op,
    'row': row,
    'rowHash': rowHash,
    if (blobRefs.isNotEmpty) 'blobRefs': blobRefs,
  };

  static SyncDecodedOp fromDecodedJson(
    Map<String, dynamic> json, {
    required String clientOpId,
    required String deviceId,
    required String hlc,
    int? serverSeq,
  }) {
    final Object? rawRow = json['row'];
    final Map<String, Object?>? row = rawRow is Map
        ? rawRow.map(
            (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
          )
        : null;
    final Object? refsRaw = json['blobRefs'];
    return SyncDecodedOp(
      clientOpId: clientOpId,
      deviceId: deviceId,
      hlc: hlc,
      tableName: '${json['table'] ?? ''}',
      rowKey: '${json['rowKey'] ?? ''}',
      op: json['op'] == 'delete' ? 'delete' : 'upsert',
      row: row,
      rowHash: '${json['rowHash'] ?? ''}',
      blobRefs: refsRaw is List
          ? refsRaw.map((Object? e) => '$e').toList()
          : const <String>[],
      serverSeq: serverSeq,
    );
  }
}

/// 同步编解码器：规范化 JSON、哈希计算、Gzip 压缩与跨机路径重写。
abstract final class SyncCodec {
  /// 递归按字典序排序键的 JSON 编码，保证不同设备生成的哈希一致。
  static String canonicalJson(Object? value) {
    final Object? normalized = _canonicalize(value);
    return jsonEncode(normalized);
  }

  static Object? _canonicalize(Object? value) {
    if (value is Map) {
      final List<String> keys = value.keys.map((Object? k) => '$k').toList()
        ..sort();
      return <String, Object?>{
        for (final String key in keys) key: _canonicalize(value[key]),
      };
    }
    if (value is List) {
      return <Object?>[for (final Object? item in value) _canonicalize(item)];
    }
    return value;
  }

  static String hashRow(String tableName, Map<String, Object?>? normalizedRow) {
    if (normalizedRow == null) return '';
    return SyncCrypto.sha256Hex(
      utf8.encode('$tableName|${canonicalJson(normalizedRow)}'),
    );
  }

  /// 将单条 op 编码并 gzip 压缩。
  static List<int> encodeOpBytes(SyncDecodedOp op) {
    final List<int> jsonBytes = utf8.encode(jsonEncode(op.toJson()));
    return gzip.encode(jsonBytes);
  }

  /// 解压并反序列化单条 op。
  static SyncDecodedOp decodeOpBytes(
    List<int> compressedBytes, {
    required String clientOpId,
    required String deviceId,
    required String hlc,
    int? serverSeq,
  }) {
    final List<int> plain = gzip.decode(compressedBytes);
    final Object? decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) {
      throw const FormatException('同步操作载荷不是 JSON 对象');
    }
    return SyncDecodedOp.fromDecodedJson(
      Map<String, dynamic>.from(decoded),
      clientOpId: clientOpId,
      deviceId: deviceId,
      hlc: hlc,
      serverSeq: serverSeq,
    );
  }

  /// 出站归一化：脱敏 `file_objects.local_path` 并将正文中的本机附件路径重写为占位 URI。
  static Map<String, Object?> normalizeRowForOutbound({
    required String tableName,
    required Map<String, Object?> row,
    required Map<String, String> pathToFileId,
  }) {
    final Map<String, Object?> out = <String, Object?>{...row};
    if (tableName == 'file_objects') {
      final String? localPath = out['local_path'] as String?;
      if (localPath != null && localPath.isNotEmpty) {
        final Map<String, dynamic> payload = _decodeJsonMap(out['payload']);
        payload.putIfAbsent('syncFileName', () => p.basename(localPath));
        out['payload'] = jsonEncode(payload);
      }
      out['local_path'] = null;
      return out;
    }
    if (tableName == 'content_body_rows' && pathToFileId.isNotEmpty) {
      final Object? body = out['body'];
      if (body is String && body.isNotEmpty) {
        out['body'] = _replaceLocalPaths(body, pathToFileId);
      }
    }
    if (tableName == 'content_rows' && pathToFileId.isNotEmpty) {
      final Object? meta = out['metadata_json'];
      if (meta is String && meta.isNotEmpty) {
        out['metadata_json'] = _replaceLocalPaths(meta, pathToFileId);
      }
    }
    return out;
  }

  /// 入站还原：把 `notemark-sync://file/<file_id>` 改写回目标机实际附件路径。
  static Map<String, Object?> restoreRowForInbound({
    required String tableName,
    required Map<String, Object?> row,
    required Map<String, String> fileIdToLocalPath,
  }) {
    final Map<String, Object?> out = <String, Object?>{...row};
    if (tableName == 'file_objects') {
      final String id = '${out['id'] ?? ''}';
      if (fileIdToLocalPath.containsKey(id)) {
        out['local_path'] = fileIdToLocalPath[id];
      }
      return out;
    }
    if (tableName == 'content_body_rows' && fileIdToLocalPath.isNotEmpty) {
      final Object? body = out['body'];
      if (body is String && body.contains(syncFilePlaceholderPrefix)) {
        out['body'] = _restorePlaceholders(
          body,
          fileIdToLocalPath,
          jsonEscaped: _isJsonString(body),
        );
      }
    }
    if (tableName == 'content_rows' && fileIdToLocalPath.isNotEmpty) {
      final Object? meta = out['metadata_json'];
      if (meta is String && meta.contains(syncFilePlaceholderPrefix)) {
        out['metadata_json'] = _restorePlaceholders(
          meta,
          fileIdToLocalPath,
          jsonEscaped: true,
        );
      }
    }
    return out;
  }

  static bool _isJsonString(String text) {
    final String trimmed = text.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return false;
    try {
      jsonDecode(text);
      return true;
    } on FormatException {
      return false;
    }
  }

  static String _replaceLocalPaths(
    String text,
    Map<String, String> pathToFileId,
  ) {
    // 优先替换较长路径，避免前缀误命中。
    final List<MapEntry<String, String>> entries = pathToFileId.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    String result = text;
    for (final MapEntry<String, String> entry in entries) {
      final String placeholder = '$syncFilePlaceholderPrefix${entry.value}';
      final String raw = entry.key;
      final String posix = raw.replaceAll('\\', '/');
      final String fileUri = Uri.file(raw).toString();
      final String escaped = jsonEncode(raw);
      final String escapedInner = escaped.substring(1, escaped.length - 1);
      result = result
          .replaceAll(fileUri, placeholder)
          .replaceAll(escapedInner, placeholder)
          .replaceAll(raw, placeholder)
          .replaceAll(posix, placeholder);
    }
    return result;
  }

  static String _restorePlaceholders(
    String text,
    Map<String, String> fileIdToLocalPath, {
    required bool jsonEscaped,
  }) {
    String result = text;
    for (final MapEntry<String, String> entry in fileIdToLocalPath.entries) {
      final String placeholder = '$syncFilePlaceholderPrefix${entry.key}';
      final String replacement;
      if (jsonEscaped) {
        final String encoded = jsonEncode(entry.value);
        replacement = encoded.substring(1, encoded.length - 1);
      } else {
        replacement = entry.value.replaceAll('\\', '/');
      }
      result = result.replaceAll(placeholder, replacement);
    }
    return result;
  }

  static Map<String, dynamic> _decodeJsonMap(Object? raw) {
    if (raw is! String || raw.isEmpty) return <String, dynamic>{};
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } on FormatException {
      // 忽略损坏的扩展字段，按空对象兜底。
    }
    return <String, dynamic>{};
  }
}
