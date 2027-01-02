import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';

/// B 类专用同步服务端适配器（Cloudflare Workers + SQLite DO + R2）。
class CubirdServerBackend implements SyncTransport, SyncEventStream {
  CubirdServerBackend({
    required this.profile,
    required this.bearerToken,
    required this.deviceId,
    HttpClient Function()? httpClientFactory,
  }) : _httpFactory = httpClientFactory ?? HttpClient.new;

  final SyncServerProfile profile;
  final String bearerToken;
  final String deviceId;
  final HttpClient Function() _httpFactory;

  HttpClient? _client;
  WebSocket? _socket;
  StreamController<SyncRemoteEvent>? _streamController;
  Timer? _pingTimer;

  HttpClient get _http => _client ??= _httpFactory()
    ..connectionTimeout = const Duration(seconds: 15);

  @override
  SyncServerCapabilities get capabilities => profile.capabilities;

  Uri _endpointUri(String path, [Map<String, String>? query]) {
    final String base = profile.endpoint.trim().replaceAll(RegExp(r'/+$'), '');
    final Uri parsed = Uri.parse('$base$path');
    if (query == null || query.isEmpty) return parsed;
    return parsed.replace(queryParameters: query);
  }

  Uri _wsUri(String scopeId, {required SyncCursor since}) {
    final Uri httpUri = _endpointUri(
      '/v1/scopes/${Uri.encodeComponent(scopeId)}/stream',
      <String, String>{'since': '${since.serverSeq}'},
    );
    return httpUri.replace(
      scheme: httpUri.scheme == 'https' ? 'wss' : 'ws',
    );
  }

  void _applyHeaders(HttpClientRequest req) {
    if (bearerToken.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearerToken');
    }
    req.headers.set('X-Cubird-Device-Id', deviceId);
  }

  @override
  Future<void> ping() async {
    final HttpClientRequest req = await _http.getUrl(_endpointUri('/v1/health'));
    _applyHeaders(req);
    final HttpClientResponse res = await req.close();
    final String body = await utf8.decodeStream(res);
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw const SyncAuthFailure('同步服务端 Token 验证失败');
    }
    if (res.statusCode != 200) {
      throw SyncFailure('sync_ping_failed', '服务端健康检查失败（HTTP ${res.statusCode}）：$body');
    }
  }

  @override
  Future<List<int>?> readScopeMeta(String scopeId) async {
    final HttpClientRequest req = await _http.getUrl(
      _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/meta'),
    );
    _applyHeaders(req);
    final HttpClientResponse res = await req.close();
    if (res.statusCode == 404) {
      await res.drain<void>();
      return null;
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const SyncAuthFailure('同步服务端 Token 验证失败');
    }
    if (res.statusCode != 200) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('sync_meta_failed', '读取远端元数据失败（HTTP ${res.statusCode}）：$body');
    }
    return _readAllBytes(res);
  }

  @override
  Future<void> initScopeMeta(String scopeId, List<int> metaCipherBytes) async {
    final HttpClientRequest req = await _http.postUrl(
      _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/init'),
    );
    _applyHeaders(req);
    req.headers.contentType = ContentType.binary;
    req.contentLength = metaCipherBytes.length;
    req.add(metaCipherBytes);
    final HttpClientResponse res = await req.close();
    if (res.statusCode == 409) {
      final String body = await utf8.decodeStream(res);
      throw SyncVersionConflict(expected: 'none', actual: body);
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const SyncAuthFailure('同步服务端 Token 验证失败');
    }
    if (res.statusCode != 201 && res.statusCode != 200) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('sync_init_failed', '初始化远端空间失败（HTTP ${res.statusCode}）：$body');
    }
    await res.drain<void>();
  }

  @override
  Future<SyncPullResult> pullChanges(
    String scopeId, {
    required SyncCursor since,
    int limit = 200,
  }) async {
    final HttpClientRequest req = await _http.getUrl(
      _endpointUri(
        '/v1/scopes/${Uri.encodeComponent(scopeId)}/ops',
        <String, String>{'since': '${since.serverSeq}', 'limit': '$limit'},
      ),
    );
    _applyHeaders(req);
    final HttpClientResponse res = await req.close();
    final String body = await utf8.decodeStream(res);
    _throwIfAuthOrRateLimited(res, body);
    if (res.statusCode != 200) {
      throw SyncFailure('sync_pull_failed', '拉取变更失败（HTTP ${res.statusCode}）：$body');
    }
    final Map<String, dynamic> json =
        jsonDecode(body) as Map<String, dynamic>;
    final List<dynamic> rawOps = json['ops'] as List<dynamic>? ?? const <dynamic>[];
    final List<SyncOpEnvelope> ops = <SyncOpEnvelope>[
      for (final Object? item in rawOps)
        if (item is Map)
          SyncOpEnvelope(
            clientOpId: '${item['clientOpId'] ?? ''}',
            deviceId: '${item['deviceId'] ?? ''}',
            hlc: '${item['hlc'] ?? ''}',
            cipherBytes: base64Decode('${item['cipherBase64'] ?? ''}'),
            serverSeq: (item['serverSeq'] as num?)?.toInt(),
            createdMs: (item['createdMs'] as num?)?.toInt() ?? 0,
          ),
    ];
    final int nextSeq = (json['nextSeq'] as num?)?.toInt() ?? since.serverSeq;
    return SyncPullResult(
      ops: ops,
      nextCursor: SyncCursor(serverSeq: nextSeq),
      hasMore: json['hasMore'] == true,
    );
  }

  @override
  Future<SyncPushResult> pushChanges(
    String scopeId, {
    required List<SyncOpEnvelope> ops,
    required SyncCursor expectedCursor,
  }) async {
    final String payload = jsonEncode(<String, dynamic>{
      'expectedSeq': expectedCursor.serverSeq,
      'ops': <Map<String, dynamic>>[
        for (final SyncOpEnvelope env in ops)
          <String, dynamic>{
            'clientOpId': env.clientOpId,
            'hlc': env.hlc,
            'cipherBase64': base64Encode(env.cipherBytes),
          },
      ],
    });
    final List<int> bytes = utf8.encode(payload);
    final HttpClientRequest req = await _http.postUrl(
      _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/ops'),
    );
    _applyHeaders(req);
    req.headers.contentType = ContentType.json;
    req.contentLength = bytes.length;
    req.add(bytes);
    final HttpClientResponse res = await req.close();
    final String body = await utf8.decodeStream(res);
    _throwIfAuthOrRateLimited(res, body);
    if (res.statusCode == 409) {
      final Object? decoded = jsonDecode(body);
      final String actual = decoded is Map ? '${decoded['currentSeq']}' : body;
      throw SyncVersionConflict(
        expected: '${expectedCursor.serverSeq}',
        actual: actual,
      );
    }
    if (res.statusCode != 200) {
      throw SyncFailure('sync_push_failed', '推送变更失败（HTTP ${res.statusCode}）：$body');
    }
    final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
    return SyncPushResult(
      cursor: SyncCursor(
        serverSeq: (json['serverSeq'] as num?)?.toInt() ?? expectedCursor.serverSeq,
      ),
      acceptedCount: (json['acceptedCount'] as num?)?.toInt() ?? 0,
      deduplicatedCount: (json['deduplicatedCount'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<List<String>> missingBlobs(
    String scopeId,
    List<String> sha256List,
  ) async {
    final List<String> missing = <String>[];
    for (int i = 0; i < sha256List.length; i += 200) {
      final int end = (i + 200 < sha256List.length) ? i + 200 : sha256List.length;
      final List<String> chunk = sha256List.sublist(i, end);
      final List<int> bytes = utf8.encode(
        jsonEncode(<String, dynamic>{'sha256List': chunk}),
      );
      final HttpClientRequest req = await _http.postUrl(
        _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/blobs/check'),
      );
      _applyHeaders(req);
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
      final HttpClientResponse res = await req.close();
      final String body = await utf8.decodeStream(res);
      _throwIfAuthOrRateLimited(res, body);
      if (res.statusCode != 200) {
        throw SyncFailure('sync_blob_check_failed', '检查远端附件失败（HTTP ${res.statusCode}）：$body');
      }
      final Map<String, dynamic> json = jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> list = json['missing'] as List<dynamic>? ?? const <dynamic>[];
      missing.addAll(list.map((Object? e) => '$e'));
    }
    return missing;
  }

  @override
  Future<void> putBlob(
    String scopeId,
    String sha256,
    List<int> cipherBytes,
  ) async {
    final HttpClientRequest req = await _http.putUrl(
      _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/blobs/$sha256'),
    );
    _applyHeaders(req);
    req.headers.contentType = ContentType.binary;
    req.contentLength = cipherBytes.length;
    req.add(cipherBytes);
    final HttpClientResponse res = await req.close();
    final String body = await utf8.decodeStream(res);
    _throwIfAuthOrRateLimited(res, body);
    if (res.statusCode != 201 && res.statusCode != 200) {
      throw SyncFailure('sync_blob_put_failed', '上传附件失败（HTTP ${res.statusCode}）：$body');
    }
  }

  @override
  Future<List<int>> getBlob(String scopeId, String sha256) async {
    final HttpClientRequest req = await _http.getUrl(
      _endpointUri('/v1/scopes/${Uri.encodeComponent(scopeId)}/blobs/$sha256'),
    );
    _applyHeaders(req);
    final HttpClientResponse res = await req.close();
    if (res.statusCode == 401 || res.statusCode == 403) {
      await res.drain<void>();
      throw const SyncAuthFailure('同步服务端 Token 验证失败');
    }
    if (res.statusCode != 200) {
      final String body = await utf8.decodeStream(res);
      throw SyncFailure('sync_blob_get_failed', '下载附件失败（HTTP ${res.statusCode}）：$body');
    }
    return _readAllBytes(res);
  }

  @override
  Stream<SyncRemoteEvent> watch(String scopeId, {required SyncCursor since}) {
    _closeSocket();
    final StreamController<SyncRemoteEvent> controller =
        StreamController<SyncRemoteEvent>.broadcast();
    _streamController = controller;
    unawaited(_connectWs(scopeId, since: since, controller: controller));
    return controller.stream;
  }

  Future<void> _connectWs(
    String scopeId, {
    required SyncCursor since,
    required StreamController<SyncRemoteEvent> controller,
  }) async {
    try {
      final WebSocket ws = await WebSocket.connect(
        _wsUri(scopeId, since: since).toString(),
        headers: <String, dynamic>{
          if (bearerToken.isNotEmpty)
            HttpHeaders.authorizationHeader: 'Bearer $bearerToken',
          'X-Cubird-Device-Id': deviceId,
        },
      );
      if (controller.isClosed) {
        await ws.close();
        return;
      }
      _socket = ws;
      controller.add(const SyncStreamStateEvent(true));

      _pingTimer?.cancel();
      _pingTimer = Timer.periodic(const Duration(seconds: 25), (_) {
        try {
          ws.add('ping');
        } catch (_) {
          // 交由监听结束处理重连。
        }
      });

      ws.listen(
        (Object? raw) {
          if (raw is! String || controller.isClosed) return;
          if (raw == 'pong') {
            controller.add(
              SyncHeartbeatEvent(DateTime.now().millisecondsSinceEpoch),
            );
            return;
          }
          try {
            final Object? decoded = jsonDecode(raw);
            if (decoded is! Map) return;
            final String type = '${decoded['type'] ?? ''}';
            if (type == 'cursor') {
              final int seq = (decoded['seq'] as num?)?.toInt() ?? 0;
              controller.add(
                SyncCursorAdvancedEvent(
                  SyncCursor(serverSeq: seq),
                  originDeviceId: decoded['originDeviceId'] as String?,
                ),
              );
            } else if (type == 'pong') {
              controller.add(
                SyncHeartbeatEvent(
                  (decoded['serverTimeMs'] as num?)?.toInt() ??
                      DateTime.now().millisecondsSinceEpoch,
                ),
              );
            }
          } on FormatException {
            // 忽略非预期文本帧。
          }
        },
        onError: (Object error) {
          if (!controller.isClosed) {
            controller.add(SyncStreamStateEvent(false, reason: '$error'));
          }
        },
        onDone: () {
          if (!controller.isClosed) {
            controller.add(const SyncStreamStateEvent(false, reason: '连接已关闭'));
            unawaited(controller.close());
          }
        },
      );
    } catch (error) {
      if (!controller.isClosed) {
        controller.add(SyncStreamStateEvent(false, reason: '$error'));
        await controller.close();
      }
    }
  }

  void _throwIfAuthOrRateLimited(HttpClientResponse res, String body) {
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw const SyncAuthFailure('同步服务端 Token 验证失败');
    }
    if (res.statusCode == 429) {
      final int? retryAfter = int.tryParse(
        res.headers.value(HttpHeaders.retryAfterHeader) ?? '',
      );
      throw SyncRateLimitedFailure(retryAfterSeconds: retryAfter);
    }
  }

  Future<List<int>> _readAllBytes(HttpClientResponse res) async {
    final List<int> out = <int>[];
    await for (final List<int> chunk in res) {
      out.addAll(chunk);
    }
    return out;
  }

  void _closeSocket() {
    _pingTimer?.cancel();
    _pingTimer = null;
    final WebSocket? ws = _socket;
    _socket = null;
    if (ws != null) {
      unawaited(ws.close());
    }
    final StreamController<SyncRemoteEvent>? c = _streamController;
    _streamController = null;
    if (c != null && !c.isClosed) {
      unawaited(c.close());
    }
  }

  @override
  Future<void> close() async {
    _closeSocket();
    _client?.close(force: false);
    _client = null;
  }
}
