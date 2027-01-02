import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_core/notemark_core.dart';

import 'object_store_sync_transport.dart';

/// A 类 S3 兼容对象存储适配器（AWS SigV4）。
///
/// 覆盖 Cloudflare R2、七牛云 Kodo、Backblaze B2、Garage、RustFS、SeaweedFS。
class S3ObjectStoreAdapter implements RemoteObjectStoreAdapter {
  S3ObjectStoreAdapter({
    required this.profile,
    required this.accessKey,
    required this.secretKey,
  });

  final SyncServerProfile profile;
  final String accessKey;
  final String secretKey;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);

  String get _bucket => '${profile.options['bucket'] ?? ''}'.trim();
  String get _region => '${profile.options['region'] ?? 'auto'}'.trim();
  bool get _pathStyle => profile.options['pathStyle'] != false;

  @override
  SyncServerCapabilities get capabilities => profile.capabilities;

  /// 计算对象访问 URI（按 [profile.options['pathStyle']] 生成路径风格或虚拟主机风格地址）。
  Uri objectUriFor(String key) {
    final String base = profile.endpoint.trim().replaceAll(RegExp(r'/+$'), '');
    final Uri parsed = Uri.parse(base);
    final String basePath = parsed.path.replaceAll(RegExp(r'/+$'), '');
    final String cleanKey = key.replaceAll(RegExp(r'^/+'), '');
    if (_pathStyle) {
      return parsed.replace(path: '$basePath/$_bucket/$cleanKey');
    }
    final String host = parsed.host.toLowerCase().startsWith('${_bucket.toLowerCase()}.')
        ? parsed.host
        : '$_bucket.${parsed.host}';
    return parsed.replace(
      host: host,
      path: '$basePath/$cleanKey',
    );
  }

  @override
  Future<void> ping() async {
    final Uri uri = objectUriFor('cubird-sync/.ping');
    final HttpClientResponse res = await _sendSigned('HEAD', uri);
    await res.drain<void>();
    if (res.statusCode == 403 || res.statusCode == 401) {
      throw const SyncAuthFailure('S3 密钥或权限验证失败');
    }
    if (res.statusCode != 200 && res.statusCode != 404) {
      throw SyncFailure('s3_ping_failed', 'S3 连通性检查失败（HTTP ${res.statusCode}）');
    }
  }

  @override
  Future<({List<int> bytes, String? etag})?> getObject(String key) async {
    final HttpClientResponse res = await _sendSigned('GET', objectUriFor(key));
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const SyncAuthFailure('S3 读取鉴权失败');
    }
    if (res.statusCode != 200) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('s3_get_failed', 'S3 读取失败（HTTP ${res.statusCode}）：$body');
    }
    final List<int> bytes = <int>[];
    await for (final List<int> chunk in res) {
      bytes.addAll(chunk);
    }
    return (bytes: bytes, etag: res.headers.value(HttpHeaders.etagHeader));
  }

  @override
  Future<String?> putObject(
    String key,
    List<int> bytes, {
    String? ifMatchEtag,
    bool exclusive = false,
  }) async {
    final Map<String, String> extra = <String, String>{
      if (ifMatchEtag != null && ifMatchEtag.isNotEmpty) 'if-match': ifMatchEtag,
      if (exclusive) 'if-none-match': '*',
    };
    final HttpClientResponse res = await _sendSigned(
      'PUT',
      objectUriFor(key),
      body: bytes,
      extraHeaders: extra,
    );
    if (res.statusCode == 412) {
      await res.drain<void>();
      throw SyncVersionConflict(
        expected: ifMatchEtag ?? (exclusive ? 'none' : ''),
        actual: 'modified',
      );
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const SyncAuthFailure('S3 写入鉴权失败');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('s3_put_failed', 'S3 写入失败（HTTP ${res.statusCode}）：$body');
    }
    await res.drain<void>();
    return res.headers.value(HttpHeaders.etagHeader);
  }

  @override
  Future<bool> exists(String key) async {
    final HttpClientResponse res = await _sendSigned('HEAD', objectUriFor(key));
    await res.drain<void>();
    if (res.statusCode == 404) return false;
    if (res.statusCode == 200) return true;
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw const SyncAuthFailure('S3 鉴权失败');
    }
    return false;
  }

  Future<HttpClientResponse> _sendSigned(
    String method,
    Uri uri, {
    List<int> body = const <int>[],
    Map<String, String> extraHeaders = const <String, String>{},
  }) async {
    final DateTime now = DateTime.now().toUtc();
    final String amzDate = _formatAmzDate(now);
    final String dateStamp = amzDate.substring(0, 8);
    final String payloadHash = sha256.convert(body).toString();
    final String host =
        uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;

    final Map<String, String> canonicalMap = <String, String>{
      'host': host,
      'x-amz-content-sha256': payloadHash,
      'x-amz-date': amzDate,
      for (final MapEntry<String, String> e in extraHeaders.entries)
        e.key.toLowerCase(): e.value.trim(),
    };
    final List<String> sortedKeys = canonicalMap.keys.toList()..sort();
    final String canonicalHeaders = sortedKeys
        .map((String k) => '$k:${canonicalMap[k]}\n')
        .join();
    final String signedHeaders = sortedKeys.join(';');
    final String canonicalUri = uri.path.isEmpty ? '/' : uri.path;
    final String canonicalRequest = <String>[
      method,
      canonicalUri,
      '',
      canonicalHeaders,
      signedHeaders,
      payloadHash,
    ].join('\n');

    final String scope = '$dateStamp/$_region/s3/aws4_request';
    final String stringToSign = <String>[
      'AWS4-HMAC-SHA256',
      amzDate,
      scope,
      sha256.convert(utf8.encode(canonicalRequest)).toString(),
    ].join('\n');

    final List<int> kDate = _hmac(utf8.encode('AWS4$secretKey'), dateStamp);
    final List<int> kRegion = _hmac(kDate, _region);
    final List<int> kService = _hmac(kRegion, 's3');
    final List<int> kSigning = _hmac(kService, 'aws4_request');
    final String signature = Hmac(sha256, kSigning)
        .convert(utf8.encode(stringToSign))
        .toString();

    final String authHeader =
        'AWS4-HMAC-SHA256 Credential=$accessKey/$scope, SignedHeaders=$signedHeaders, Signature=$signature';

    final HttpClientRequest req = await _http.openUrl(method, uri);
    canonicalMap.forEach((String k, String v) {
      if (k != 'host') req.headers.set(k, v);
    });
    req.headers.set(HttpHeaders.authorizationHeader, authHeader);
    if (body.isNotEmpty) {
      req.headers.contentType = ContentType.binary;
      req.contentLength = body.length;
      req.add(body);
    }
    return req.close();
  }

  List<int> _hmac(List<int> key, String message) =>
      Hmac(sha256, key).convert(utf8.encode(message)).bytes;

  String _formatAmzDate(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}T'
        '${two(dt.hour)}${two(dt.minute)}${two(dt.second)}Z';
  }

  @override
  Future<void> close() async {
    _http.close(force: false);
  }
}
