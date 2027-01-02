import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_controller.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_settings.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_types.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_session.dart';

class _MemorySettings extends SettingsController {
  _MemorySettings(this.value);

  AppSettings value;

  @override
  FutureOr<AppSettings> build() => value;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    value = settings;
    state = AsyncData(settings);
  }
}

class _MemorySecure implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _Hosts extends Fake implements SshHostRepository {
  @override
  Future<List<SshHost>> loadHosts() async => const <SshHost>[];

  @override
  Future<bool> isHostTrusted(SshHost host) async => true;

  @override
  String knownHostsPath(String id) => 'known-hosts/$id';

  @override
  Future<void> ensureKnownHostsDirectory() async {}

  @override
  Future<String?> readPassword(String id) async => null;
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

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!predicate()) {
    if (watch.elapsed > timeout) {
      fail('等待条件超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late _MemorySecure secure;

  ProviderContainer makeContainer(
    RemoteMcpSettings initial, {
    List<Override> overrides = const <Override>[],
  }) {
    secure = _MemorySecure();
    final AppSettings appSettings = AppSettings(
      extra: RemoteMcpSettings.writeInto(const AppSettings(), initial),
    );
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        appSettingsProvider.overrideWith(() => _MemorySettings(appSettings)),
        sshHostRepositoryProvider.overrideWithValue(_Hosts()),
        remoteMcpSecureStorageProvider.overrideWithValue(secure),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  RemoteMcpSettings savedSettings(ProviderContainer container) =>
      RemoteMcpSettings.fromAppSettings(
        container.read(appSettingsProvider).requireValue,
      );

  test('总开关：开启后监听回环端口并持久化，关闭后停止监听', () async {
    final int port = await _freePort();
    final ProviderContainer container = makeContainer(
      RemoteMcpSettings(enabled: false, port: port),
    );
    await container.read(appSettingsProvider.future);
    final RemoteMcpController controller = container.read(
      remoteMcpControllerProvider.notifier,
    );
    expect(container.read(remoteMcpControllerProvider).running, isFalse);

    await controller.saveSettings(
      savedSettings(container).copyWith(enabled: true),
    );
    await _waitFor(() => container.read(remoteMcpControllerProvider).running);
    expect(container.read(remoteMcpControllerProvider).port, port);
    expect(savedSettings(container).enabled, isTrue);
    expect(savedSettings(container).port, port);

    await controller.saveSettings(
      savedSettings(container).copyWith(enabled: false),
    );
    await _waitFor(() => !container.read(remoteMcpControllerProvider).running);
    expect(savedSettings(container).enabled, isFalse);
  });

  test('客户端 Token：新建、鉴权、轮换后旧 Token 立即失效、吊销后全部失效', () async {
    final ProviderContainer container = makeContainer(
      const RemoteMcpSettings(),
    );
    await container.read(appSettingsProvider.future);
    final RemoteMcpController controller = container.read(
      remoteMcpControllerProvider.notifier,
    );

    final String token = await controller.createClient('Cursor');
    expect(token.length, greaterThanOrEqualTo(43));
    expect(token.contains('='), isFalse);
    final RemoteMcpSettings afterCreate = savedSettings(container);
    expect(afterCreate.clients, hasLength(1));
    expect(afterCreate.clients.single.name, 'Cursor');
    final RemoteMcpClient client = afterCreate.clients.single;
    expect(await controller.readClientToken(client.id), token);
    expect((await controller.authenticateToken(token))?.id, client.id);
    expect(await controller.authenticateToken('wrong-token'), isNull);

    final String rotated = await controller.rotateClientToken(client.id);
    expect(rotated, isNot(token));
    expect(
      await controller.authenticateToken(token),
      isNull,
      reason: '旧 Token 立即失效',
    );
    expect((await controller.authenticateToken(rotated))?.id, client.id);
    expect(await controller.readClientToken(client.id), rotated);

    await controller.revokeClient(client.id);
    expect(await controller.authenticateToken(rotated), isNull);
    expect(await controller.readClientToken(client.id), isNull);
    expect(savedSettings(container).clients, isEmpty);
  });

  test('吊销客户端：关闭未接管的外部会话，已接管的会话保留给用户', () async {
    final ProviderContainer container = makeContainer(
      const RemoteMcpSettings(),
    );
    await container.read(appSettingsProvider.future);
    final RemoteMcpController controller = container.read(
      remoteMcpControllerProvider.notifier,
    );
    await controller.createClient('测试客户端');
    final RemoteMcpClient client = savedSettings(container).clients.single;
    final TerminalSessionsController sessions = container.read(
      terminalSessionsProvider.notifier,
    );
    final String conversationId = 'ext:${client.id}';
    final TerminalSession active = sessions.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: conversationId,
    );
    final TerminalSession taken = sessions.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: conversationId,
    );
    taken.markUserControl();
    addTearDown(() async {
      try {
        await container.read(terminalSessionsProvider.notifier).closeAll();
      } catch (_) {}
    });

    await controller.revokeClient(client.id);
    final List<TerminalSession> remaining = container
        .read(terminalSessionsProvider)
        .sessions;
    expect(
      remaining.map((TerminalSession session) => session.id).toList(),
      <String>[taken.id],
    );
    expect(
      remaining.any((TerminalSession session) => session.id == active.id),
      isFalse,
    );
    expect(taken.isAgentOwned, isFalse, reason: '已接管的会话只断开 AI 关联');
    expect(taken.userControlled, isTrue);
    await sessions.closeAll();
  });

  test('关闭总开关：结束未接管的外部会话，保留用户已接管的会话', () async {
    final int port = await _freePort();
    final ProviderContainer container = makeContainer(
      RemoteMcpSettings(enabled: false, port: port),
    );
    await container.read(appSettingsProvider.future);
    final RemoteMcpController controller = container.read(
      remoteMcpControllerProvider.notifier,
    );
    await controller.createClient('测试客户端');
    final RemoteMcpClient client = savedSettings(container).clients.single;
    final TerminalSessionsController sessions = container.read(
      terminalSessionsProvider.notifier,
    );
    final String conversationId = 'ext:${client.id}';
    final TerminalSession active = sessions.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: conversationId,
    );
    final TerminalSession taken = sessions.createLocal(
      TerminalKind.commandPrompt,
      origin: TerminalOrigin.agent,
      ownerSpaceId: externalTerminalOwnerSpaceId,
      ownerConversationId: conversationId,
    );
    taken.markUserControl();
    addTearDown(() async {
      try {
        await container.read(terminalSessionsProvider.notifier).closeAll();
      } catch (_) {}
    });

    await controller.saveSettings(
      savedSettings(container).copyWith(enabled: true),
    );
    await _waitFor(() => container.read(remoteMcpControllerProvider).running);

    await controller.saveSettings(
      savedSettings(container).copyWith(enabled: false),
    );
    await _waitFor(() => !container.read(remoteMcpControllerProvider).running);
    final List<TerminalSession> remaining = container
        .read(terminalSessionsProvider)
        .sessions;
    expect(
      remaining.map((TerminalSession session) => session.id).toList(),
      <String>[taken.id],
    );
    expect(
      remaining.any((TerminalSession session) => session.id == active.id),
      isFalse,
    );
    expect(taken.isAgentOwned, isFalse);
    await sessions.closeAll();
  });

  test('审计记录支持按条目删除和全部清空', () async {
    final ProviderContainer container = makeContainer(
      const RemoteMcpSettings(),
    );
    await container.read(appSettingsProvider.future);
    final RemoteMcpController controller = container.read(
      remoteMcpControllerProvider.notifier,
    );
    const RemoteMcpAuditEntry first = RemoteMcpAuditEntry(
      atMs: 1,
      clientName: 'Cursor',
      tool: 'ssh_open',
      action: 'ssh_open',
      resultCode: 'ok',
      durationMs: 5,
    );
    const RemoteMcpAuditEntry duplicate = RemoteMcpAuditEntry(
      atMs: 1,
      clientName: 'Cursor',
      tool: 'ssh_open',
      action: 'ssh_open',
      resultCode: 'ok',
      durationMs: 5,
    );
    controller.recordAudit(first);
    controller.recordAudit(duplicate);
    // 非 const 实例验证精确引用删除只移走目标条目。
    final RemoteMcpAuditEntry second = RemoteMcpAuditEntry(
      atMs: 2,
      clientName: 'Cursor',
      tool: 'ssh_send',
      action: 'ssh_send',
      resultCode: 'ok',
      durationMs: 6,
    );
    controller.recordAudit(second);
    expect(container.read(remoteMcpControllerProvider).audit, hasLength(3));

    controller.deleteAuditEntry(second);
    expect(container.read(remoteMcpControllerProvider).audit, hasLength(2));
    expect(
      container.read(remoteMcpControllerProvider).audit.any(
        (RemoteMcpAuditEntry e) => identical(e, second),
      ),
      isFalse,
    );

    controller.clearAudit();
    expect(container.read(remoteMcpControllerProvider).audit, isEmpty);
  });
}
