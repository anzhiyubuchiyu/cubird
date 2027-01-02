import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_controller.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_settings.dart';
import 'package:notemark_desktop/features/remote_mcp/remote_mcp_types.dart';
import 'package:notemark_desktop/features/settings/remote_mcp_settings_panel.dart';
import 'package:notemark_desktop/features/terminal/ssh_hosts.dart';
import 'package:notemark_desktop/features/terminal/terminal_kind.dart';
import 'package:notemark_desktop/features/terminal/terminal_providers.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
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

class _MemorySecureStorage implements SecureStoragePort {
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

class _StaticRemoteMcpController extends RemoteMcpController {
  _StaticRemoteMcpController(this.initial);

  final RemoteMcpState initial;

  @override
  RemoteMcpState build() => initial;
}

class _RecordingSessions extends TerminalSessionsController {
  _RecordingSessions(this.preset);

  final List<TerminalSession> preset;
  final List<String> closedIds = <String>[];
  final List<TerminalEndReason> reasons = <TerminalEndReason>[];

  @override
  TerminalSessionsState build() => TerminalSessionsState(sessions: preset);

  @override
  Future<void> close(
    String id, {
    TerminalEndReason reason = TerminalEndReason.closedByUser,
  }) async {
    closedIds.add(id);
    reasons.add(reason);
  }

  @override
  void releaseToUser(String id) {
    for (final TerminalSession session in preset) {
      if (session.id == id) session.releaseToUser();
    }
  }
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

void main() {
  test('外部访问默认关闭，SSH 与传输策略均为直接允许', () {
    const RemoteMcpSettings settings = RemoteMcpSettings();
    expect(settings.enabled, isFalse);
    expect(settings.port, RemoteMcpSettings.defaultPort);
    expect(settings.readPolicy, RemoteMcpPolicy.allow);
    expect(settings.terminalPolicy, RemoteMcpPolicy.allow);
    expect(settings.transferPolicy, RemoteMcpPolicy.allow);
    expect(settings.clients, isEmpty);
  });

  test('旧配置缺少传输策略时回落到直接允许并保留客户端', () {
    final RemoteMcpSettings settings = RemoteMcpSettings.fromJson(
      <String, dynamic>{
        'enabled': true,
        'port': 19000,
        'policies': <String, dynamic>{'read': 'deny', 'terminal': 'confirm'},
        'clients': <Map<String, dynamic>>[
          <String, dynamic>{'id': 'c1', 'name': 'Cursor', 'createdMs': 1},
        ],
      },
    );
    expect(settings.transferPolicy, RemoteMcpPolicy.allow);
    expect(settings.readPolicy, RemoteMcpPolicy.deny);
    expect(settings.terminalPolicy, RemoteMcpPolicy.confirm);
    expect(settings.clients.single.name, 'Cursor');
  });

  test('往返序列化保留全部设置', () {
    const RemoteMcpSettings source = RemoteMcpSettings(
      enabled: true,
      port: 18080,
      readPolicy: RemoteMcpPolicy.confirm,
      terminalPolicy: RemoteMcpPolicy.allow,
      transferPolicy: RemoteMcpPolicy.deny,
      clients: <RemoteMcpClient>[
        RemoteMcpClient(id: 'c1', name: 'Claude Code', createdMs: 42),
      ],
    );
    final RemoteMcpSettings roundtrip = RemoteMcpSettings.fromJson(
      source.toJson(),
    );
    expect(roundtrip.enabled, isTrue);
    expect(roundtrip.port, 18080);
    expect(roundtrip.readPolicy, RemoteMcpPolicy.confirm);
    expect(roundtrip.transferPolicy, RemoteMcpPolicy.deny);
    expect(roundtrip.clients.single.id, 'c1');
  });

  group('RemoteMcpSettingsPanel', () {
    Future<({ProviderContainer container, _MemorySecureStorage secure})>
    pumpPanel(
      WidgetTester tester, {
      required RemoteMcpSettings initial,
      List<TerminalSession> preset = const <TerminalSession>[],
    }) async {
      tester.view.physicalSize = const ui.Size(1200, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final _MemorySecureStorage secure = _MemorySecureStorage();
      final AppSettings appSettings = AppSettings(
        extra: RemoteMcpSettings.writeInto(const AppSettings(), initial),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appSettingsProvider.overrideWith(
              () => _MemorySettings(appSettings),
            ),
            remoteMcpSecureStorageProvider.overrideWithValue(secure),
            sshHostRepositoryProvider.overrideWithValue(_Hosts()),
            terminalSessionsProvider.overrideWith(
              () => _RecordingSessions(preset),
            ),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: NotemarkTheme.light(),
            home: const Scaffold(
              body: SingleChildScrollView(child: RemoteMcpSettingsPanel()),
            ),
          ),
        ),
      );
      await tester.pump();
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(RemoteMcpSettingsPanel)),
      );
      return (container: container, secure: secure);
    }

    testWidgets('总开关切换后写入设置并启停本地服务', (WidgetTester tester) async {
      final int port = (await tester.runAsync(_freePort))!;
      final ({ProviderContainer container, _MemorySecureStorage secure})
      harness = await pumpPanel(
        tester,
        initial: RemoteMcpSettings(enabled: false, port: port),
      );
      final ProviderContainer container = harness.container;
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.runAsync(() async {
        final Stopwatch watch = Stopwatch()..start();
        while (!container.read(remoteMcpControllerProvider).running &&
            watch.elapsed < const Duration(seconds: 4)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
      expect(container.read(remoteMcpControllerProvider).running, isTrue);
      final RemoteMcpSettings saved = RemoteMcpSettings.fromAppSettings(
        container.read(appSettingsProvider).requireValue,
      );
      expect(saved.enabled, isTrue);
      expect(saved.port, port);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.runAsync(() async {
        final Stopwatch watch = Stopwatch()..start();
        while (container.read(remoteMcpControllerProvider).running &&
            watch.elapsed < const Duration(seconds: 4)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pump();
      expect(
        RemoteMcpSettings.fromAppSettings(
          container.read(appSettingsProvider).requireValue,
        ).enabled,
        isFalse,
      );
    });

    testWidgets('新建客户端后展示可复制的 Streamable HTTP 配置 JSON', (
      WidgetTester tester,
    ) async {
      final int port = (await tester.runAsync(_freePort))!;
      final ({ProviderContainer container, _MemorySecureStorage secure})
      harness = await pumpPanel(
        tester,
        initial: RemoteMcpSettings(enabled: false, port: port),
      );
      await tester.tap(find.text('新建客户端'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'Cursor',
      );
      await tester.tap(find.text('创建'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cursor 的 MCP 配置'), findsOneWidget);
      final RemoteMcpSettings saved = RemoteMcpSettings.fromAppSettings(
        harness.container.read(appSettingsProvider).requireValue,
      );
      expect(saved.clients.single.name, 'Cursor');
      final String? token =
          harness.secure.values['${RemoteMcpSettings.tokenKeyPrefix}'
              '${saved.clients.single.id}'];
      expect(token, isNotNull);

      final SelectableText config = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      final String text = config.data ?? '';
      final Map<String, dynamic> json =
          jsonDecode(text) as Map<String, dynamic>;
      final Map<String, dynamic> server =
          (json['mcpServers'] as Map<String, dynamic>)['cubird']
              as Map<String, dynamic>;
      expect(server['type'], 'http');
      expect(server['url'], 'http://127.0.0.1:$port/mcp');
      expect(
        (server['headers'] as Map<String, dynamic>)['Authorization'],
        'Bearer $token',
      );
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
    });

    testWidgets('断开全部外部会话只影响外部会话', (WidgetTester tester) async {
      final TerminalSession external = TerminalSession(
        id: 'ext-1',
        kind: TerminalKind.commandPrompt,
        title: '外部会话',
        columns: 80,
        lines: 24,
        origin: TerminalOrigin.agent,
        ownerSpaceId: externalTerminalOwnerSpaceId,
        ownerConversationId: 'ext:client-1',
        externalClientName: 'Cursor',
        lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
      );
      final TerminalSession internal = TerminalSession(
        id: 'ai-1',
        kind: TerminalKind.commandPrompt,
        title: '内部会话',
        columns: 80,
        lines: 24,
        origin: TerminalOrigin.agent,
        ownerSpaceId: 'space-1',
        ownerConversationId: 'conv-1',
        lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
      );
      addTearDown(external.dispose);
      addTearDown(internal.dispose);
      final ({ProviderContainer container, _MemorySecureStorage secure})
      harness = await pumpPanel(
        tester,
        initial: const RemoteMcpSettings(),
        preset: <TerminalSession>[external, internal],
      );
      final Finder button = find.text('断开全部外部会话');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();

      final _RecordingSessions sessions = harness.container.read(
        terminalSessionsProvider.notifier,
      ) as _RecordingSessions;
      expect(sessions.closedIds, <String>['ext-1']);
      expect(sessions.reasons, <TerminalEndReason>[
        TerminalEndReason.closedByAgent,
      ]);
      expect(find.text('已断开 1 个外部会话'), findsOneWidget);
    });

    testWidgets('已断开关联的外部会话不计入活动数量，为 0 时禁用断开按钮', (WidgetTester tester) async {
      final TerminalSession detached = TerminalSession(
        id: 'ext-detached',
        kind: TerminalKind.commandPrompt,
        title: '已断开会话',
        columns: 80,
        lines: 24,
        origin: TerminalOrigin.agent,
        ownerSpaceId: externalTerminalOwnerSpaceId,
        ownerConversationId: 'ext:c1',
        externalClientName: 'Cursor',
        lifecycle: const TerminalLifecyclePolicy(idleCloseAfter: null),
      );
      addTearDown(detached.dispose);
      detached.markUserControl();
      detached.releaseToUser();

      await pumpPanel(
        tester,
        initial: const RemoteMcpSettings(
          clients: <RemoteMcpClient>[
            RemoteMcpClient(id: 'c1', name: 'Cursor', createdMs: 1700000000000),
          ],
        ),
        preset: <TerminalSession>[detached],
      );
      expect(find.textContaining('0 个活动会话'), findsOneWidget);
      expect(find.text('1 个客户端 · 0 个外部会话'), findsOneWidget);
      final OutlinedButton disconnectButton = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '断开全部外部会话'),
      );
      expect(disconnectButton.onPressed, isNull);
    });

    testWidgets('新建客户端空名称给出校验提示，不静默关闭对话框', (WidgetTester tester) async {
      await pumpPanel(tester, initial: const RemoteMcpSettings());
      await tester.tap(find.text('新建客户端'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('创建'));
      await tester.pumpAndSettle();
      expect(find.text('客户端名称不能为空'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    });

    testWidgets('启用但未监听时显示启动中，只读能力包含 ssh_list_hosts，窄窗口不溢出', (
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const ui.Size(480, 1800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final int port = (await tester.runAsync(_freePort))!;
      final _MemorySecureStorage secure = _MemorySecureStorage();
      final RemoteMcpSettings initial = RemoteMcpSettings(
        enabled: true,
        port: port,
        clients: const <RemoteMcpClient>[
          RemoteMcpClient(
            id: 'c1',
            name: 'Claude Code',
            createdMs: 1700000000000,
          ),
        ],
      );
      final AppSettings appSettings = AppSettings(
        extra: RemoteMcpSettings.writeInto(const AppSettings(), initial),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            appSettingsProvider.overrideWith(
              () => _MemorySettings(appSettings),
            ),
            remoteMcpControllerProvider.overrideWith(
              () => _StaticRemoteMcpController(
                RemoteMcpState(running: false, port: port),
              ),
            ),
            remoteMcpSecureStorageProvider.overrideWithValue(secure),
            sshHostRepositoryProvider.overrideWithValue(_Hosts()),
            terminalSessionsProvider.overrideWith(
              () => _RecordingSessions(const <TerminalSession>[]),
            ),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: NotemarkTheme.light(),
            home: const Scaffold(
              body: SizedBox(
                width: 480,
                child: SingleChildScrollView(child: RemoteMcpSettingsPanel()),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('正在启动 127.0.0.1:$port…'), findsOneWidget);
      expect(find.text('查看主机、终端画面与远端目录'), findsOneWidget);
      expect(find.text('允许传输的本地根目录'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('审计列表展示主机 ID、中文状态、支持展开并可真正单条删除和清空', (
      WidgetTester tester,
    ) async {
      final ({ProviderContainer container, _MemorySecureStorage secure})
      harness = await pumpPanel(tester, initial: const RemoteMcpSettings());
      final RemoteMcpController controller = harness.container.read(
        remoteMcpControllerProvider.notifier,
      );
      for (int i = 0; i < 25; i++) {
        controller.recordAudit(
          RemoteMcpAuditEntry(
            atMs: 1700000000000 + i * 1000,
            clientName: 'Cursor',
            tool: 'ssh_open',
            action: 'ssh_open',
            resultCode: i == 24 ? 'host_not_allowed' : 'ok',
            durationMs: 12,
            hostId: 'host-$i',
          ),
        );
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('主机 host-24'), findsOneWidget);
      expect(find.text('主机未授权'), findsOneWidget);
      expect(find.text('展开全部（共 25 条）'), findsOneWidget);
      expect(find.textContaining('主机 host-0'), findsNothing);

      // 删除最新一条，验证控制器内部记录列表确实移除。
      await tester.tap(find.byTooltip('删除记录').first);
      await tester.pumpAndSettle();
      expect(harness.container.read(remoteMcpControllerProvider).audit, hasLength(24));
      expect(find.textContaining('主机 host-24'), findsNothing);

      await tester.tap(find.text('展开全部（共 24 条）'));
      await tester.pumpAndSettle();
      expect(find.textContaining('主机 host-0'), findsOneWidget);
      expect(find.text('收起记录'), findsOneWidget);

      await tester.tap(find.text('清空记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '清空'));
      await tester.pumpAndSettle();
      expect(harness.container.read(remoteMcpControllerProvider).audit, isEmpty);
      expect(find.text('暂无调用记录'), findsOneWidget);
      expect(find.text('已清空调用记录'), findsOneWidget);
    });

    testWidgets('服务未监听时查看配置弹窗展示警告提示', (WidgetTester tester) async {
      final int port = (await tester.runAsync(_freePort))!;
      final ({ProviderContainer container, _MemorySecureStorage secure})
      harness = await pumpPanel(
        tester,
        initial: RemoteMcpSettings(
          enabled: false,
          port: port,
          clients: const <RemoteMcpClient>[
            RemoteMcpClient(id: 'c1', name: 'Cursor', createdMs: 1700000000000),
          ],
        ),
      );
      await harness.secure.write(
        '${RemoteMcpSettings.tokenKeyPrefix}c1',
        'test-token',
      );
      await tester.tap(find.text('查看配置'));
      await tester.pumpAndSettle();
      expect(
        find.text('外部远程访问服务当前未监听 127.0.0.1:$port，请先开启总开关再连接。'),
        findsOneWidget,
      );
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
    });
  });
}
