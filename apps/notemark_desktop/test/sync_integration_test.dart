import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/infrastructure/sync/cubird_server_backend.dart';
import 'package:notemark_desktop/infrastructure/sync/global_sync_adapter.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> data = <String, String>{};

  @override
  Future<void> delete(String key) async => data.remove(key);

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

/// 模拟 Cloudflare Worker + DO + R2 协议的本地真实 HTTP/WS 测试服务。
class _LocalProtocolServer {
  _LocalProtocolServer({required this.token});

  final String token;
  late final HttpServer server;
  final Map<String, List<int>> metas = <String, List<int>>{};
  final Map<String, List<Map<String, dynamic>>> ops =
      <String, List<Map<String, dynamic>>>{};
  final Map<String, Map<String, List<int>>> blobs =
      <String, Map<String, List<int>>>{};
  final List<WebSocket> sockets = <WebSocket>[];

  String get endpoint => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    unawaited(
      server.forEach((HttpRequest req) async {
        final List<String> parts =
            req.uri.path.split('/').where((String s) => s.isNotEmpty).toList();
        if (parts.length == 2 && parts[0] == 'v1' && parts[1] == 'health') {
          _sendJson(req.response, <String, dynamic>{'ok': true, 'protocol': 1});
          return;
        }
        final String auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
        if (auth != 'Bearer $token') {
          _sendJson(req.response, <String, dynamic>{'error': 'unauthorized'}, status: 401);
          return;
        }
        if (parts.length < 4 || parts[0] != 'v1' || parts[1] != 'scopes') {
          _sendJson(req.response, <String, dynamic>{'error': 'not_found'}, status: 404);
          return;
        }
        final String scopeId = Uri.decodeComponent(parts[2]);
        final String action = parts[3];
        final String deviceId = req.headers.value('X-Cubird-Device-Id') ?? 'unknown';

        if (action == 'stream' && WebSocketTransformer.isUpgradeRequest(req)) {
          final WebSocket ws = await WebSocketTransformer.upgrade(req);
          sockets.add(ws);
          ws.listen(
            (Object? raw) {
              if (raw == 'ping') ws.add('pong');
            },
            onDone: () => sockets.remove(ws),
          );
          return;
        }
        if (action == 'meta' && req.method == 'GET') {
          final List<int>? bytes = metas[scopeId];
          if (bytes == null) {
            _sendJson(req.response, <String, dynamic>{'error': 'not_found'}, status: 404);
            return;
          }
          req.response.statusCode = 200;
          req.response.add(bytes);
          await req.response.close();
          return;
        }
        if (action == 'init' && req.method == 'POST') {
          if (metas.containsKey(scopeId)) {
            _sendJson(req.response, <String, dynamic>{'error': 'exists'}, status: 409);
            return;
          }
          metas[scopeId] = await _readBytes(req);
          _sendJson(req.response, <String, dynamic>{'serverSeq': 0}, status: 201);
          return;
        }
        if (action == 'ops' && req.method == 'GET') {
          final int since = int.tryParse(req.uri.queryParameters['since'] ?? '0') ?? 0;
          final List<Map<String, dynamic>> list = ops[scopeId] ?? <Map<String, dynamic>>[];
          final List<Map<String, dynamic>> page =
              list.where((Map<String, dynamic> o) => (o['serverSeq'] as int) > since).toList();
          final int nextSeq = page.isEmpty ? since : (page.last['serverSeq'] as int);
          _sendJson(req.response, <String, dynamic>{
            'ops': page,
            'nextSeq': nextSeq,
            'hasMore': false,
          });
          return;
        }
        if (action == 'ops' && req.method == 'POST') {
          final Map<String, dynamic> body =
              jsonDecode(utf8.decode(await _readBytes(req))) as Map<String, dynamic>;
          final List<Map<String, dynamic>> list =
              ops.putIfAbsent(scopeId, () => <Map<String, dynamic>>[]);
          if (body['expectedSeq'] != list.length) {
            _sendJson(
              req.response,
              <String, dynamic>{'error': 'conflict', 'currentSeq': list.length},
              status: 409,
            );
            return;
          }
          int accepted = 0;
          for (final Object? rawOp in body['ops'] as List<dynamic>) {
            final Map<String, dynamic> op = Map<String, dynamic>.from(rawOp as Map);
            list.add(<String, dynamic>{
              'serverSeq': list.length + 1,
              'clientOpId': op['clientOpId'],
              'deviceId': deviceId,
              'hlc': op['hlc'],
              'cipherBase64': op['cipherBase64'],
              'createdMs': DateTime.now().millisecondsSinceEpoch,
            });
            accepted++;
          }
          final String event = jsonEncode(<String, dynamic>{
            'type': 'cursor',
            'seq': list.length,
            'originDeviceId': deviceId,
          });
          for (final WebSocket ws in List<WebSocket>.from(sockets)) {
            ws.add(event);
          }
          _sendJson(req.response, <String, dynamic>{
            'serverSeq': list.length,
            'acceptedCount': accepted,
            'deduplicatedCount': 0,
          });
          return;
        }
        if (action == 'blobs' && parts.length == 5 && parts[4] == 'check') {
          final Map<String, dynamic> body =
              jsonDecode(utf8.decode(await _readBytes(req))) as Map<String, dynamic>;
          final Map<String, List<int>> store = blobs[scopeId] ?? <String, List<int>>{};
          final List<String> missing = (body['sha256List'] as List<dynamic>)
              .map((Object? e) => '$e')
              .where((String sha) => !store.containsKey(sha))
              .toList();
          _sendJson(req.response, <String, dynamic>{'missing': missing});
          return;
        }
        if (action == 'blobs' && parts.length == 5) {
          final String sha = parts[4];
          if (req.method == 'PUT') {
            final List<int> bytes = await _readBytes(req);
            blobs.putIfAbsent(scopeId, () => <String, List<int>>{})[sha] = bytes;
            _sendJson(req.response, <String, dynamic>{'sha256': sha, 'bytes': bytes.length}, status: 201);
            return;
          }
          if (req.method == 'GET') {
            final List<int>? bytes = blobs[scopeId]?[sha];
            if (bytes == null) {
              _sendJson(req.response, <String, dynamic>{'error': 'not_found'}, status: 404);
              return;
            }
            req.response.statusCode = 200;
            req.response.add(bytes);
            await req.response.close();
            return;
          }
        }
        _sendJson(req.response, <String, dynamic>{'error': 'bad_request'}, status: 400);
      }),
    );
  }

  Future<void> stop() async {
    for (final WebSocket ws in List<WebSocket>.from(sockets)) {
      await ws.close();
    }
    await server.close(force: true);
  }

  Future<List<int>> _readBytes(HttpRequest req) async {
    final List<int> out = <int>[];
    await for (final List<int> chunk in req) {
      out.addAll(chunk);
    }
    return out;
  }

  void _sendJson(HttpResponse res, Map<String, dynamic> body, {int status = 200}) {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    unawaited(res.close());
  }
}

void main() {
  test('CubirdServerBackend 完成 HTTP/WS 端到端协议交互与全局域同步（含自定义字体、偏好、空间清单与加密凭据）', () async {
    final _LocalProtocolServer server = _LocalProtocolServer(token: 'tok-123');
    await server.start();
    final Directory rootA = Directory.systemTemp.createTempSync('cubird-gsync-a-');
    final Directory rootB = Directory.systemTemp.createTempSync('cubird-gsync-b-');
    addTearDown(() async {
      await server.stop();
      if (rootA.existsSync()) rootA.deleteSync(recursive: true);
      if (rootB.existsSync()) rootB.deleteSync(recursive: true);
    });

    final SyncServerProfile profile = SyncServerProfile(
      id: 'srv-1',
      name: 'Cloudflare 测试',
      kind: SyncServerKind.cubirdServer,
      endpoint: server.endpoint,
      capabilities: SyncServerCapabilities.cubirdServer,
    );

    final CubirdServerBackend backendA = CubirdServerBackend(
      profile: profile,
      bearerToken: 'tok-123',
      deviceId: 'dev-a',
    );
    final CubirdServerBackend backendB = CubirdServerBackend(
      profile: profile,
      bearerToken: 'tok-123',
      deviceId: 'dev-b',
    );
    addTearDown(backendA.close);
    addTearDown(backendB.close);

    // 验证健康检查与 WS 游标广播
    await backendA.ping();
    final List<SyncRemoteEvent> received = <SyncRemoteEvent>[];
    final StreamSubscription<SyncRemoteEvent> sub = backendB
        .watch('global-1', since: SyncCursor.initial)
        .listen(received.add);
    addTearDown(sub.cancel);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    // 准备 A 端全局设置（含自定义字体文件）、偏好、技能、空间清单、Vault 密钥与 SSH 主机
    final NotemarkV2PathsImpl pathsA = NotemarkV2PathsImpl(rootA.path);
    final NotemarkV2PathsImpl pathsB = NotemarkV2PathsImpl(rootB.path);
    final NotemarkAiPathsImpl aiA = NotemarkAiPathsImpl(rootA.path);
    final NotemarkAiPathsImpl aiB = NotemarkAiPathsImpl(rootB.path);

    final NotemarkDatabase settingsDbA = NotemarkDatabase.openSettings(pathsA.settingsDatabase);
    final NotemarkDatabase settingsDbB = NotemarkDatabase.openSettings(pathsB.settingsDatabase);
    final NotemarkDatabase regDbA = NotemarkDatabase.openRegistry(pathsA.registryDatabase);
    final NotemarkDatabase regDbB = NotemarkDatabase.openRegistry(pathsB.registryDatabase);
    final NotemarkDatabase stateDbA = GlobalSyncEngine.openStateDatabase(rootA.path);
    final NotemarkDatabase stateDbB = GlobalSyncEngine.openStateDatabase(rootB.path);
    addTearDown(settingsDbA.close);
    addTearDown(settingsDbB.close);
    addTearDown(regDbA.close);
    addTearDown(regDbB.close);
    addTearDown(stateDbA.close);
    addTearDown(stateDbB.close);

    final File fontFileA = File(p.join(rootA.path, 'my-font.ttf'));
    final List<int> fontBytes = utf8.encode('fake-ttf-font-data');
    fontFileA.writeAsBytesSync(fontBytes);

    final SqliteAppSettingsRepository settingsA = SqliteAppSettingsRepository(settingsDbA);
    final SqliteAppSettingsRepository settingsB = SqliteAppSettingsRepository(settingsDbB);
    await settingsA.save(
      AppSettings(
        themePreference: ThemePreference.dark,
        closeToTray: true,
        bodyFontSize: 18,
        extra: <String, dynamic>{
          'customFontPath': fontFileA.path,
          'themeLibrary': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'custom-1',
              'typography': <String, dynamic>{'fontFilePath': fontFileA.path},
            },
          ],
        },
      ),
    );
    await settingsB.save(const AppSettings(closeToTray: false));

    final SqliteAssistantPreferencesRepository prefsA =
        SqliteAssistantPreferencesRepository(settingsDbA);
    final SqliteAssistantPreferencesRepository prefsB =
        SqliteAssistantPreferencesRepository(settingsDbB);
    await prefsA.write('systemPrompt', '保持简洁中文回答');

    final File skillA = File(p.join(aiA.skillsDirectory, 'demo', 'SKILL.md'));
    skillA.parent.createSync(recursive: true);
    skillA.writeAsStringSync('# demo skill');

    final SqliteSpaceRegistry regA = SqliteSpaceRegistry(regDbA);
    final SqliteSpaceRegistry regB = SqliteSpaceRegistry(regDbB);
    await regA.register(
      SpaceDescriptor(
        id: 'sp-alpha',
        name: '工作空间 Alpha',
        rootPath: p.join(rootA.path, 'custom-alpha'),
        createdMs: 100,
        lastOpenedMs: 100,
      ),
    );

    final SqliteCredentialVault vaultA = SqliteCredentialVault(
      settingsDbA,
      keyBytes: List<int>.filled(32, 1),
    );
    final SqliteCredentialVault vaultB = SqliteCredentialVault(
      settingsDbB,
      keyBytes: List<int>.filled(32, 2),
    );
    await vaultA.write(<String, String>{'openai': 'sk-test-secret'});

    final _MemorySecureStorage secA = _MemorySecureStorage();
    final _MemorySecureStorage secB = _MemorySecureStorage();
    await secA.write('notemark.terminal.ssh.password.host-1', 'ssh-pass');
    final File sshFileA = File(p.join(rootA.path, 'terminal', 'ssh-hosts.json'));
    sshFileA.parent.createSync(recursive: true);
    sshFileA.writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'version': 1,
        'hosts': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'host-1', 'host': '10.0.0.1', 'user': 'root'},
        ],
      }),
    );

    const Set<SyncDomain> allGlobal = <SyncDomain>{
      SyncDomain.appSettings,
      SyncDomain.aiConfig,
      SyncDomain.spaceRegistry,
      SyncDomain.aiCredentials,
      SyncDomain.remoteCredentials,
    };

    final SyncCrypto crypto = SyncCrypto(defaultIterations: 1000);
    final GlobalSyncEngine engineA = GlobalSyncEngine(
      stateDatabase: stateDbA,
      adapter: GlobalSyncAdapter(
        paths: pathsA,
        aiPaths: aiA,
        settingsRepository: settingsA,
        assistantPreferences: prefsA,
        registry: regA,
        secureStorage: secA,
        vault: vaultA,
      ),
      scopeId: 'global-1',
      transport: backendA,
      passphrase: 'global-password',
      enabledDomains: allGlobal,
      crypto: crypto,
    );
    final GlobalSyncEngine engineB = GlobalSyncEngine(
      stateDatabase: stateDbB,
      adapter: GlobalSyncAdapter(
        paths: pathsB,
        aiPaths: aiB,
        settingsRepository: settingsB,
        assistantPreferences: prefsB,
        registry: regB,
        secureStorage: secB,
        vault: vaultB,
      ),
      scopeId: 'global-1',
      transport: backendB,
      passphrase: 'global-password',
      enabledDomains: allGlobal,
      crypto: crypto,
    );

    final SyncResult pushA = await engineA.syncOnce();
    expect(pushA.pushedOps, greaterThanOrEqualTo(5));
    expect(pushA.uploadedBlobs, 1);

    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(
      received.any((SyncRemoteEvent e) => e is SyncCursorAdvancedEvent),
      isTrue,
    );

    final SyncResult pullB = await engineB.syncOnce();
    expect(pullB.downloadedBlobs, 1);

    // 验证外观设置（保留本机 closeToTray=false，同步 dark 与字号 18，字体文件已落盘并重写路径）
    final AppSettings loadedB = await settingsB.load();
    expect(loadedB.themePreference, ThemePreference.dark);
    expect(loadedB.bodyFontSize, 18);
    expect(loadedB.closeToTray, isFalse);
    final String fontPathB = loadedB.extra['customFontPath'] as String;
    expect(fontPathB, startsWith(p.join(rootB.path, 'fonts')));
    expect(File(fontPathB).readAsBytesSync(), fontBytes);

    // 验证 assistant_preferences 与 skills
    expect(await prefsB.read('systemPrompt'), '保持简洁中文回答');
    final File skillB = File(p.join(aiB.skillsDirectory, 'demo', 'SKILL.md'));
    expect(skillB.readAsStringSync(), '# demo skill');

    // 验证多空间逻辑清单（未照搬 A 机磁盘路径）
    final SpaceRegistryDocument regDocB = await regB.load();
    final SpaceDescriptor? spAlpha = regDocB.findById('sp-alpha');
    expect(spAlpha, isNotNull);
    expect(spAlpha!.rootPath, pathsB.spaceRoot('sp-alpha'));

    // 验证解密重加密的 Vault 密钥与 SSH 主机/口令
    final Map<String, String> secretsB = await vaultB.read();
    expect(secretsB['openai'], 'sk-test-secret');
    expect(await secB.read('notemark.terminal.ssh.password.host-1'), 'ssh-pass');
    expect(
      File(p.join(rootB.path, 'terminal', 'ssh-hosts.json')).existsSync(),
      isTrue,
    );
  });
}
