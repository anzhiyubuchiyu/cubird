import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/remote_files/remote_connection.dart';
import 'package:notemark_desktop/features/remote_files/remote_file_client.dart';
import 'package:notemark_desktop/features/remote_files/remote_files_providers.dart';
import 'package:notemark_desktop/features/remote_files/remote_transfer_service.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_server.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_settings.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_types.dart';
import 'package:notemark_desktop/features/remote_mcp/ssh_remote_file_service.dart';
import 'package:notemark_desktop/features/remote_mcp/ssh_terminal_service.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';
import 'package:path/path.dart' as p;

class _Hosts implements SshHostRepository {
  bool trusted = true;
  final List<SshHost> hosts = <SshHost>[
    const SshHost(
      id: 'host-1',
      name: '测试主机',
      host: 'unit.invalid',
      userName: 'user',
      privateKeyPath: r'C:\secret\id_ed25519',
      allowAiAccess: true,
    ),
  ];

  @override
  Future<List<SshHost>> loadHosts() async => List<SshHost>.of(hosts);

  @override
  Future<bool> isHostTrusted(SshHost host) async => trusted;

  @override
  Future<void> saveHost(
    SshHost host, {
    String? password,
    bool clearPassword = false,
  }) async {}

  @override
  Future<void> deleteHost(String id) async {}

  @override
  Future<String?> readPassword(String id) async => 'fixture-only';

  @override
  Future<void> clearPassword(String id) async {}

  @override
  String knownHostsPath(String id) => 'known-hosts/$id';

  @override
  Future<void> ensureKnownHostsDirectory() async {}

  @override
  Future<void> clearKnownHost(String id) async {}

  @override
  Future<String> exportHosts() async => '{"version":1,"hosts":[]}';

  @override
  Future<int> importHosts(String raw) async => 0;
}

class _TestSessions extends TerminalSessionsController {
  /// 非 0 时让配额检查直接返回该数量，并记录查询到的会话命名空间。
  int quotaCount = 0;
  String? quotaConversationId;

  List<TerminalSession> preset = const <TerminalSession>[];

  @override
  TerminalSessionsState build() => const TerminalSessionsState();

  void setPreset(List<TerminalSession> sessions) {
    preset = sessions;
    state = TerminalSessionsState(sessions: sessions);
  }

  @override
  int agentTerminalCount(String conversationId) {
    quotaConversationId = conversationId;
    return quotaCount;
  }

  @override
  void releaseToUser(String id) {
    for (final TerminalSession session in preset) {
      if (session.id == id) session.releaseToUser();
    }
  }
}

class _Files extends Fake implements RemoteFileClient, RemoteExclusiveUpload {
  _Files({this.midway});

  Future<void> Function()? midway;

  @override
  String get homePath => '/home/demo';

  @override
  Future<void> close() async {}

  @override
  Future<List<RemoteEntry>> list(String path) async => const <RemoteEntry>[
    RemoteEntry(name: 'dir', isDirectory: true),
    RemoteEntry(name: 'part.bin', isDirectory: false, size: 7),
  ];

  @override
  Future<void> download(
    String remotePath,
    String localPath, {
    void Function(int)? onProgress,
  }) async {
    await File(localPath).writeAsBytes(<int>[1, 2, 3, 4]);
    onProgress?.call(4);
    await midway?.call();
    await File(localPath).writeAsBytes(<int>[5, 6], mode: FileMode.append);
    onProgress?.call(6);
  }

  @override
  Future<void> uploadNew(
    String localPath,
    String remotePath, {
    required void Function(int) onProgress,
  }) async {
    final List<int> data = await File(localPath).readAsBytes();
    onProgress(data.length);
  }
}

void main() {
  test('传输策略默认直接允许', () {
    expect(const RemoteMcpSettings().transferPolicy, RemoteMcpPolicy.allow);
  });

  group('RemoteMcpServer', () {
    late ProviderContainer container;
    late _Hosts hosts;
    late _TestSessions sessions;
    late RemoteMcpServer server;
    late int port;
    late RemoteMcpSettings settings;
    late bool confirmAccepted;
    late bool confirmTimeout;
    late bool hostAllowedValue;
    late List<RemoteMcpAuditEntry> audits;
    late int connectCount;
    late bool revokeDownloadMidway;

    setUp(() async {
      hosts = _Hosts();
      confirmAccepted = true;
      confirmTimeout = false;
      hostAllowedValue = true;
      revokeDownloadMidway = false;
      audits = <RemoteMcpAuditEntry>[];
      connectCount = 0;
      settings = const RemoteMcpSettings(
        enabled: true,
        clients: <RemoteMcpClient>[
          RemoteMcpClient(id: 'client-1', name: '测试客户端', createdMs: 0),
        ],
      );
      port = await _freePort();
      container = ProviderContainer(
        overrides: [
          sshHostRepositoryProvider.overrideWithValue(hosts),
          terminalSessionsProvider.overrideWith(_TestSessions.new),
          remoteFileClientFactoryProvider.overrideWithValue((
            RemoteConnectRequest request,
          ) async {
            connectCount++;
            return _Files(
              midway: () async {
                if (revokeDownloadMidway) hostAllowedValue = false;
              },
            );
          }),
        ],
      );
      sessions =
          container.read(terminalSessionsProvider.notifier) as _TestSessions;
      final SshTerminalService terminalService = SshTerminalService(
        sessions: sessions,
        hosts: hosts,
      );
      final SshRemoteFileService fileService = SshRemoteFileService(
        repository: hosts,
        clientFactory: container.read(remoteFileClientFactoryProvider),
        transfers: container.read(remoteTransferServiceProvider),
      );
      server = RemoteMcpServer(
        port: port,
        settings: () => settings,
        authenticate: (String token) async =>
            token == 'good-token' ? settings.clients.first : null,
        terminalService: terminalService,
        remoteFileService: fileService,
        confirm: (RemoteMcpConfirmationRequest request) async {
          if (confirmTimeout) {
            throw TimeoutException('模拟确认超时');
          }
          return confirmAccepted;
        },
        audit: audits.add,
        hostAllowed: (String hostId) => hostAllowedValue,
      );
      await server.start();
    });

    tearDown(() async {
      await server.stop();
      container.dispose();
    });

    test('initialize 返回工具规则，tools/list 暴露 6 个工具', () async {
      final Map<String, dynamic> initialize = await _post(
        port,
        <String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'initialize',
          'params': <String, dynamic>{
            'protocolVersion': '2025-06-18',
            'capabilities': <String, dynamic>{},
            'clientInfo': <String, dynamic>{'name': 'test', 'version': '1'},
          },
        },
      );
      expect(initialize['result']['serverInfo']['name'], 'cubird-remote');
      expect(initialize['result']['instructions'], contains('ssh_list_hosts'));
      final Map<String, dynamic> list = await _post(port, <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/list',
      });
      expect(
        <String>[
          for (final Object? item in list['result']['tools'] as List)
            '${(item as Map)['name']}',
        ],
        <String>[
          'ssh_list_hosts',
          'ssh_open',
          'ssh_read',
          'ssh_send',
          'ssh_close',
          'remote_file',
        ],
      );
    });

    test('Bearer Token、Host 与 Origin 校验', () async {
      final Map<String, dynamic> unauthorized = await _post(
        port,
        <String, dynamic>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        token: 'bad-token',
      );
      expect(unauthorized['error'], isNotNull);
      final Map<String, dynamic> missingAuth = await _post(
        port,
        <String, dynamic>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        token: '',
      );
      expect(missingAuth['error'], isNotNull);
      final Map<String, dynamic> badHost = await _post(port, <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }, host: 'evil.example:$port');
      expect(badHost['status'], 403);
      final Map<String, dynamic> wrongPortHost = await _post(
        port,
        <String, dynamic>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        host: '127.0.0.1:${port + 1}',
      );
      expect(wrongPortHost['status'], 403);
      final Map<String, dynamic> badOrigin = await _post(
        port,
        <String, dynamic>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        origin: 'https://evil.example',
      );
      expect(badOrigin['status'], 403);
      final Map<String, dynamic> goodOrigin = await _post(
        port,
        <String, dynamic>{'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
        origin: 'http://127.0.0.1:$port',
      );
      expect(goodOrigin['result'], isNotNull);
    });

    test('ssh_list_hosts 返回授权主机与指纹状态，不泄露凭据路径', () async {
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_list_hosts',
        <String, dynamic>{},
      );
      expect(result['ok'], isTrue);
      expect(result['hosts'], hasLength(1));
      expect(result['hosts'][0]['id'], 'host-1');
      expect(result['hosts'][0]['trusted'], isTrue);
      expect(result['hosts'][0].toString(), isNot(contains('fixture-only')));
      expect(result['hosts'][0].toString(), isNot(contains('secret')));
      expect(result.containsKey('allowed_local_roots'), isFalse);
    });

    test('未开启 allowAiAccess 的主机不会出现在列表，也不能打开或传文件', () async {
      hosts.hosts[0] = hosts.hosts[0].copyWith(allowAiAccess: false);
      final Map<String, dynamic> listed = await _call(
        port,
        'ssh_list_hosts',
        <String, dynamic>{},
      );
      expect(listed['hosts'], isEmpty);
      final Map<String, dynamic> opened = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(opened['code'], 'host_not_allowed');
      final Map<String, dynamic> file = await _call(
        port,
        'remote_file',
        <String, dynamic>{'hostId': 'host-1', 'action': 'list'},
      );
      expect(file['code'], 'host_not_allowed');
      expect(connectCount, 0);
    });

    test('只读策略为禁止时 ssh_list_hosts、ssh_read 与 remote_file(list) 被拒绝', () async {
      settings = settings.copyWith(readPolicy: RemoteMcpPolicy.deny);
      expect(
        (await _call(port, 'ssh_list_hosts', <String, dynamic>{}))['code'],
        'feature_disabled',
      );
      expect(
        (await _call(port, 'ssh_read', <String, dynamic>{
          'action': 'list',
        }))['code'],
        'feature_disabled',
      );
      expect(
        (await _call(port, 'remote_file', <String, dynamic>{
          'hostId': 'host-1',
          'action': 'list',
        }))['code'],
        'feature_disabled',
      );
      expect(connectCount, 0);
    });

    test('remote_file(list) 不需要本地根目录即可浏览远端目录', () async {
      final Map<String, dynamic> result = await _call(
        port,
        'remote_file',
        <String, dynamic>{'hostId': 'host-1', 'action': 'list'},
      );
      expect(result['ok'], isTrue, reason: result.toString());
      expect(result['remote_path'], '/home/demo');
      expect(result['entries'][0]['name'], 'dir');
    });

    test('ssh_open 在建连前拒绝未核验指纹的主机', () async {
      hosts.trusted = false;
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'host_not_trusted');
      expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    });

    test('每客户端配额 4：超过后返回可重试的 quota_exceeded，不创建会话', () async {
      sessions.quotaCount = 4;
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'quota_exceeded');
      expect(result['retriable'], isTrue);
      expect(sessions.quotaConversationId, 'ext:client-1');
      expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    });

    test('策略为弹窗确认且等待超时返回 confirmation_timeout', () async {
      settings = settings.copyWith(terminalPolicy: RemoteMcpPolicy.confirm);
      confirmTimeout = true;
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'confirmation_timeout');
      expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    });

    test('策略为弹窗确认且用户拒绝时返回 confirmation_denied', () async {
      settings = settings.copyWith(terminalPolicy: RemoteMcpPolicy.confirm);
      confirmAccepted = false;
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'confirmation_denied');
      expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    });

    test('策略禁止时 ssh_open 不创建终端，返回 feature_disabled', () async {
      settings = settings.copyWith(terminalPolicy: RemoteMcpPolicy.deny);
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_open',
        <String, dynamic>{'host': 'host-1'},
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'feature_disabled');
      expect(container.read(terminalSessionsProvider).sessions, isEmpty);
    });

    test('用户接管后 ssh_send 拒绝写入，ssh_read 只读，ssh_close 仅断开 AI 关联', () async {
      final TerminalSession mine = TerminalSession(
        id: 'sess-mine',
        kind: TerminalKind.commandPrompt,
        title: '我的会话',
        columns: 80,
        lines: 24,
        origin: TerminalOrigin.agent,
        ownerSpaceId: externalTerminalOwnerSpaceId,
        ownerConversationId: 'ext:client-1',
        externalClientName: '测试客户端',
        lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
      )..markUserControl();
      final TerminalSession other = TerminalSession(
        id: 'sess-other',
        kind: TerminalKind.commandPrompt,
        title: '别的客户端',
        columns: 80,
        lines: 24,
        origin: TerminalOrigin.agent,
        ownerSpaceId: externalTerminalOwnerSpaceId,
        ownerConversationId: 'ext:client-2',
        externalClientName: '别的客户端',
        lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
      );
      addTearDown(mine.dispose);
      addTearDown(other.dispose);
      sessions.setPreset(<TerminalSession>[mine, other]);

      final Map<String, dynamic> muted = await _call(
        port,
        'ssh_send',
        <String, dynamic>{'sessionId': 'sess-mine', 'text': 'rm -rf /'},
      );
      expect(muted['ok'], isFalse);
      expect(muted['code'], 'user_controlled');
      expect(muted['user_controlled'], isTrue);
      expect(muted['can_send'], isFalse);
      expect(muted['input_sent'], isFalse);

      final Map<String, dynamic> emptyText = await _call(
        port,
        'ssh_send',
        <String, dynamic>{'sessionId': 'sess-mine', 'text': ''},
      );
      expect(emptyText['code'], 'invalid_arguments');
      expect(emptyText['input_sent'], isFalse);

      final Map<String, dynamic> read = await _call(
        port,
        'ssh_read',
        <String, dynamic>{'action': 'screen', 'sessionId': 'sess-mine'},
      );
      expect(read['ok'], isTrue);
      expect(read['user_controlled'], isTrue);
      expect(read['can_send'], isFalse);

      // 别的客户端的会话不可见。
      final Map<String, dynamic> foreign = await _call(
        port,
        'ssh_read',
        <String, dynamic>{'action': 'screen', 'sessionId': 'sess-other'},
      );
      expect(foreign['ok'], isFalse);
      expect(foreign['code'], 'session_not_found');
      final Map<String, dynamic> list = await _call(
        port,
        'ssh_read',
        <String, dynamic>{'action': 'list'},
      );
      expect(
        <String>[
          for (final Object? item in list['terminals'] as List)
            '${(item as Map)['session_id']}',
        ],
        <String>['sess-mine'],
      );

      final Map<String, dynamic> closed = await _call(
        port,
        'ssh_close',
        <String, dynamic>{'sessionId': 'sess-mine'},
      );
      expect(closed['ok'], isTrue);
      expect(closed['closed'], isFalse);
      expect(closed['released_to_user'], isTrue);
      expect(mine.isAgentOwned, isFalse, reason: '用户已接管的会话只断开 AI 关联');
    });

    test('参数校验：空 host、非法 action、缺少本地根目录与未知工具都有明确错误码', () async {
      Future<Map<String, dynamic>> call(
        String tool,
        Map<String, dynamic> args,
      ) => _call(port, tool, args);
      expect(
        (await call('ssh_open', <String, dynamic>{'host': '  '}))['code'],
        'invalid_arguments',
      );
      expect(
        (await call('ssh_read', <String, dynamic>{'action': 'scroll'}))['code'],
        'invalid_arguments',
      );
      expect(
        (await call('ssh_send', <String, dynamic>{
          'sessionId': 'missing',
          'text': '',
        }))['code'],
        'session_not_found',
      );
      expect(
        (await call('remote_file', <String, dynamic>{
          'hostId': 'host-1',
          'action': 'delete',
        }))['code'],
        'invalid_arguments',
      );
      expect(
        (await call('remote_file', <String, dynamic>{
          'hostId': 'host-1',
          'action': 'upload',
          'remotePath': 'x.txt',
          'localPath': 'relative.txt',
        }))['code'],
        'invalid_arguments',
      );
      expect(
        (await call('remote_file', <String, dynamic>{
          'hostId': 'host-1',
          'action': 'upload',
          'remotePath': 'x.txt',
        }))['code'],
        'invalid_arguments',
      );
      expect(
        (await call('no_such_tool', <String, dynamic>{}))['code'],
        'invalid_arguments',
      );
      expect(connectCount, 0);
    });

    test('撤权中止在途 SFTP 下载并清理未完成的本地文件', () async {
      final Directory root = await Directory.systemTemp.createTemp('mcp-xfer-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      // 下载传到一半时撤销主机授权，在途传输须立刻中止并清理文件。
      revokeDownloadMidway = true;
      final Map<String, dynamic> result = await _call(
        port,
        'remote_file',
        <String, dynamic>{
          'hostId': 'host-1',
          'action': 'download',
          'remotePath': 'report.bin',
          'localPath': p.join(root.path, 'report.bin'),
        },
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'transfer_failed');
      expect(await root.list().toList(), isEmpty, reason: '失败后不残留未完成的本地文件');
      expect(audits.last.resultCode, 'transfer_failed');
    });

    test('未知会话返回 session_not_found，审计不记录输入正文', () async {
      final Map<String, dynamic> result = await _call(
        port,
        'ssh_send',
        <String, dynamic>{
          'sessionId': 'missing',
          'text': 'secret-token-should-not-be-audited',
        },
      );
      expect(result['ok'], isFalse);
      expect(result['code'], 'session_not_found');
      expect(audits, hasLength(1));
      expect(
        jsonEncode(audits.single.toJson()),
        isNot(contains('secret-token-should-not-be-audited')),
      );
    });

    test('上传接受真实本地绝对路径，无需 localRootId', () async {
      final Directory temp = await Directory.systemTemp.createTemp('mcp-abs-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final File source = File(p.join(temp.path, 'hello.txt'));
      await source.writeAsString('hello');
      final Map<String, dynamic> result = await _call(
        port,
        'remote_file',
        <String, dynamic>{
          'hostId': 'host-1',
          'action': 'upload',
          'remotePath': 'hello.txt',
          'localPath': source.path,
        },
      );
      expect(result['ok'], isTrue);
      expect(result['local_path'], source.path);
      expect(connectCount, 1);
    });
  });
}

Future<int> _freePort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}

Future<Map<String, dynamic>> _post(
  int port,
  Map<String, dynamic> body, {
  String token = 'good-token',
  String? host,
  String? origin,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.postUrl(
      Uri.parse('http://127.0.0.1:$port/mcp'),
    );
    request.headers.contentType = ContentType.json;
    if (token.isNotEmpty) {
      request.headers.set('authorization', 'Bearer $token');
    }
    if (host != null) request.headers.set('host', host);
    if (origin != null) request.headers.set('origin', origin);
    request.write(jsonEncode(body));
    final HttpClientResponse response = await request.close();
    final String text = await utf8.decoder.bind(response).join();
    Object? decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
    if (decoded is Map<String, dynamic>) return decoded;
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
    return <String, dynamic>{'status': response.statusCode, 'body': text};
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, dynamic>> _call(
  int port,
  String tool,
  Map<String, dynamic> args,
) async {
  final Map<String, dynamic> response = await _post(port, <String, dynamic>{
    'jsonrpc': '2.0',
    'id': 9,
    'method': 'tools/call',
    'params': <String, dynamic>{'name': tool, 'arguments': args},
  });
  final Object? content = response['result']?['content'];
  if (content is List && content.isNotEmpty && content.first is Map) {
    final Object? text = (content.first as Map)['text'];
    if (text is String) {
      final Object? decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    }
  }
  return response;
}
