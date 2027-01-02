import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

import 'object_store_sync_transport.dart';

/// A 类 WebDAV 存储适配器（坚果云 / InfiniCLOUD / Nextcloud / SFTPGo）。
class WebDavObjectStoreAdapter implements RemoteObjectStoreAdapter {
  WebDavObjectStoreAdapter({
    required this.profile,
    required this.username,
    required this.password,
  });

  final SyncServerProfile profile;
  final String username;
  final String password;
  final HttpClient _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  final Set<String> _ensuredDirs = <String>{};

  @override
  SyncServerCapabilities get capabilities => profile.capabilities;

  String get _basicAuth =>
      'Basic ${base64Encode(utf8.encode('$username:$password'))}';

  Uri _uri(String key) {
    final String base = profile.endpoint.trim().replaceAll(RegExp(r'/+$'), '');
    final String cleanKey = key.replaceAll(RegExp(r'^/+'), '');
    return Uri.parse('$base/$cleanKey');
  }

  Future<void> _ensureParentDirs(String key) async {
    final List<String> segments = key.split('/').where((String s) => s.isNotEmpty).toList();
    if (segments.length <= 1) return;
    String current = '';
    for (int i = 0; i < segments.length - 1; i++) {
      current = current.isEmpty ? segments[i] : '$current/${segments[i]}';
      if (_ensuredDirs.contains(current)) continue;
      final HttpClientRequest req = await _http.openUrl('MKCOL', _uri(current));
      req.headers.set(HttpHeaders.authorizationHeader, _basicAuth);
      final HttpClientResponse res = await req.close();
      await res.drain<void>();
      if (res.statusCode == 201 || res.statusCode == 405 || res.statusCode == 301) {
        _ensuredDirs.add(current);
      } else if (res.statusCode == 429) {
        throw const SyncRateLimitedFailure();
      } else if (res.statusCode == 401 || res.statusCode == 403) {
        throw const SyncAuthFailure('WebDAV 账号或应用密码验证失败');
      }
    }
  }

  @override
  Future<void> ping() async {
    final HttpClientRequest req = await _http.openUrl('PROPFIND', _uri(''));
    req.headers.set(HttpHeaders.authorizationHeader, _basicAuth);
    req.headers.set('Depth', '0');
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    _checkCommonErrors(res.statusCode, res.headers);
    if (res.statusCode != 200 && res.statusCode != 207) {
      throw SyncFailure('webdav_ping_failed', 'WebDAV 连接检查失败（HTTP ${res.statusCode}）');
    }
  }

  @override
  Future<({List<int> bytes, String? etag})?> getObject(String key) async {
    final HttpClientRequest req = await _http.getUrl(_uri(key));
    req.headers.set(HttpHeaders.authorizationHeader, _basicAuth);
    final HttpClientResponse res = await req.close();
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    _checkCommonErrors(res.statusCode, res.headers);
    if (res.statusCode != 200) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('webdav_get_failed', 'WebDAV 读取失败（HTTP ${res.statusCode}）：$body');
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
    await _ensureParentDirs(key);
    final HttpClientRequest req = await _http.putUrl(_uri(key));
    req.headers.set(HttpHeaders.authorizationHeader, _basicAuth);
    if (ifMatchEtag != null && ifMatchEtag.isNotEmpty) {
      req.headers.set(HttpHeaders.ifMatchHeader, ifMatchEtag);
    }
    if (exclusive) {
      req.headers.set(HttpHeaders.ifNoneMatchHeader, '*');
    }
    req.headers.contentType = ContentType.binary;
    req.contentLength = bytes.length;
    req.add(bytes);
    final HttpClientResponse res = await req.close();
    if (res.statusCode == 412) {
      await res.drain<void>();
      throw SyncVersionConflict(
        expected: ifMatchEtag ?? (exclusive ? 'none' : ''),
        actual: 'modified',
      );
    }
    _checkCommonErrors(res.statusCode, res.headers);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('webdav_put_failed', 'WebDAV 写入失败（HTTP ${res.statusCode}）：$body');
    }
    await res.drain<void>();
    return res.headers.value(HttpHeaders.etagHeader);
  }

  @override
  Future<bool> exists(String key) async {
    final HttpClientRequest req = await _http.headUrl(_uri(key));
    req.headers.set(HttpHeaders.authorizationHeader, _basicAuth);
    final HttpClientResponse res = await req.close();
    await res.drain<void>();
    if (res.statusCode == 404) return false;
    _checkCommonErrors(res.statusCode, res.headers);
    return res.statusCode == 200;
  }

  void _checkCommonErrors(int status, HttpHeaders headers) {
    if (status == 401 || status == 403) {
      throw const SyncAuthFailure('WebDAV 账号或应用密码验证失败');
    }
    if (status == 429) {
      final int? retryAfter = int.tryParse(
        headers.value(HttpHeaders.retryAfterHeader) ?? '',
      );
      throw SyncRateLimitedFailure(retryAfterSeconds: retryAfter);
    }
  }

  @override
  Future<void> close() async {
    _http.close(force: false);
  }
}
