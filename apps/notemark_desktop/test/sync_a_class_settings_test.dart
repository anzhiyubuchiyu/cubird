import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/remote_files/remote_trust_store.dart';
import 'package:notemark_desktop/features/sync/sync_providers.dart';
import 'package:notemark_desktop/infrastructure/sync/s3_sync_backend.dart';

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> data = <String, String>{};

  @override
  Future<void> delete(String key) async => data.remove(key);

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

void main() {
  test('S3ObjectStoreAdapter 正确拼接 Path-Style 与 Virtual-Hosted 地址且无双斜杠', () {
    final S3ObjectStoreAdapter pathStyle = S3ObjectStoreAdapter(
      profile: SyncServerProfile(
        id: 's3-1',
        name: 'RustFS',
        kind: SyncServerKind.s3,
        endpoint: 'http://127.0.0.1:9000/',
        capabilities: SyncServerCapabilities.s3,
        options: const <String, dynamic>{
          'bucket': 'cubird',
          'region': 'auto',
          'pathStyle': true,
        },
      ),
      accessKey: 'ak',
      secretKey: 'sk',
    );
    expect(
      pathStyle.objectUriFor('/cubird-sync/v1/meta').toString(),
      'http://127.0.0.1:9000/cubird/cubird-sync/v1/meta',
    );

    final S3ObjectStoreAdapter virtualHost = S3ObjectStoreAdapter(
      profile: SyncServerProfile(
        id: 's3-2',
        name: '七牛',
        kind: SyncServerKind.s3,
        endpoint: 'https://s3.cn-east-1.qiniucs.com/',
        capabilities: SyncServerCapabilities.s3,
        options: const <String, dynamic>{
          'bucket': 'my-bucket',
          'region': 'cn-east-1',
          'pathStyle': false,
        },
      ),
      accessKey: 'ak',
      secretKey: 'sk',
    );
    expect(
      virtualHost.objectUriFor('cubird-sync/v1/meta').toString(),
      'https://my-bucket.s3.cn-east-1.qiniucs.com/cubird-sync/v1/meta',
    );

    // 若 endpoint 已经带 bucket 子域名，不重复拼接。
    final S3ObjectStoreAdapter alreadyPrefixed = S3ObjectStoreAdapter(
      profile: SyncServerProfile(
        id: 's3-3',
        name: '七牛已带域名',
        kind: SyncServerKind.s3,
        endpoint: 'https://my-bucket.s3.cn-east-1.qiniucs.com/',
        capabilities: SyncServerCapabilities.s3,
        options: const <String, dynamic>{
          'bucket': 'my-bucket',
          'region': 'cn-east-1',
          'pathStyle': false,
        },
      ),
      accessKey: 'ak',
      secretKey: 'sk',
    );
    expect(
      alreadyPrefixed.objectUriFor('cubird-sync/v1/meta').toString(),
      'https://my-bucket.s3.cn-east-1.qiniucs.com/cubird-sync/v1/meta',
    );
  });

  test('S3ObjectStoreAdapter 真实 HTTP 读写与 If-Match 412 乐观锁校验', () async {
    final HttpServer server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final Map<String, ({List<int> bytes, String etag})> objects =
        <String, ({List<int> bytes, String etag})>{};
    int rev = 0;

    unawaited(
      server.forEach((HttpRequest req) async {
        final String key = req.uri.path;
        if (req.method == 'HEAD') {
          final item = objects[key];
          req.response.statusCode = item == null ? 404 : 200;
          if (item != null) {
            req.response.headers.set(HttpHeaders.etagHeader, item.etag);
          }
          await req.response.close();
          return;
        }
        if (req.method == 'PUT') {
          final String? ifMatch = req.headers.value(HttpHeaders.ifMatchHeader);
          final String? ifNoneMatch = req.headers.value(HttpHeaders.ifNoneMatchHeader);
          final existing = objects[key];
          if (ifNoneMatch == '*' && existing != null) {
            req.response.statusCode = 412;
            await req.response.close();
            return;
          }
          if (ifMatch != null && existing?.etag != ifMatch) {
            req.response.statusCode = 412;
            await req.response.close();
            return;
          }
          final List<int> bytes = <int>[];
          await for (final List<int> chunk in req) {
            bytes.addAll(chunk);
          }
          final String nextEtag = '"etag-${++rev}"';
          objects[key] = (bytes: bytes, etag: nextEtag);
          req.response.statusCode = 200;
          req.response.headers.set(HttpHeaders.etagHeader, nextEtag);
          await req.response.close();
          return;
        }
        if (req.method == 'GET') {
          final item = objects[key];
          if (item == null) {
            req.response.statusCode = 404;
            await req.response.close();
            return;
          }
          req.response.statusCode = 200;
          req.response.headers.set(HttpHeaders.etagHeader, item.etag);
          req.response.add(item.bytes);
          await req.response.close();
          return;
        }
        req.response.statusCode = 405;
        await req.response.close();
      }),
    );
    addTearDown(() => server.close(force: true));

    final S3ObjectStoreAdapter adapter = S3ObjectStoreAdapter(
      profile: SyncServerProfile(
        id: 's3-local',
        name: 'Local S3',
        kind: SyncServerKind.s3,
        endpoint: 'http://127.0.0.1:${server.port}',
        capabilities: SyncServerCapabilities.s3,
        options: const <String, dynamic>{
          'bucket': 'test-bucket',
          'region': 'auto',
          'pathStyle': true,
        },
      ),
      accessKey: 'ak',
      secretKey: 'sk',
    );
    addTearDown(adapter.close);

    await adapter.ping();
    expect(await adapter.exists('a/b.enc'), isFalse);

    final String? etag1 = await adapter.putObject(
      'a/b.enc',
      utf8.encode('v1'),
      exclusive: true,
    );
    expect(etag1, '"etag-1"');
    expect(await adapter.exists('a/b.enc'), isTrue);

    await expectLater(
      () => adapter.putObject('a/b.enc', utf8.encode('v2'), exclusive: true),
      throwsA(isA<SyncVersionConflict>()),
    );
    await expectLater(
      () => adapter.putObject('a/b.enc', utf8.encode('v2'), ifMatchEtag: '"wrong"'),
      throwsA(isA<SyncVersionConflict>()),
    );

    final String? etag2 = await adapter.putObject(
      'a/b.enc',
      utf8.encode('v2'),
      ifMatchEtag: etag1,
    );
    expect(etag2, '"etag-2"');
    final got = await adapter.getObject('a/b.enc');
    expect(utf8.decode(got!.bytes), 'v2');
  });

  test('createSyncBackend 接受并透传 SFTP askTrust 回调', () async {
    final Directory tmp = Directory.systemTemp.createTempSync('cubird-sftp-cfg-');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final _MemorySecureStorage sec = _MemorySecureStorage();
    await sec.write(
      SyncSecretKeys.serverAuth('sftp-1'),
      jsonEncode(<String, String>{'username': 'root', 'password': 'pw'}),
    );
    final backend = await createSyncBackend(
      profile: SyncServerProfile(
        id: 'sftp-1',
        name: 'NAS',
        kind: SyncServerKind.sftp,
        endpoint: '192.168.1.10',
        capabilities: SyncServerCapabilities.sftp,
        options: const <String, dynamic>{
          'host': '192.168.1.10',
          'port': 2222,
          'baseDir': '/srv/cubird-sync',
        },
      ),
      scopeKind: SyncScopeKind.space,
      deviceId: 'dev-1',
      secureStorage: sec,
      dataRoot: tmp.path,
      readCurrentCursor: () => SyncCursor.initial,
      askTrust: (String host, RemoteHostTrust offered, {required RemoteHostTrust? known}) async =>
          offered,
    );
    await backend.transport.close();
  });
}
