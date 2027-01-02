import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:uuid/uuid.dart';

import '../../infrastructure/flutter_secure_storage_port.dart';
import '../remote_files/remote_files_providers.dart';
import '../remote_files/remote_transfer_service.dart';
import '../terminal/ssh_hosts.dart';
import '../terminal/terminal_providers.dart';
import '../terminal/terminal_session.dart';
import '../workbench/workbench_controller.dart';
import 'remote_mcp_confirmation.dart';
import 'remote_mcp_server.dart';
import 'remote_mcp_settings.dart';
import 'remote_mcp_types.dart';
import 'ssh_remote_file_service.dart';
import 'ssh_terminal_service.dart';

/// 安全存储端口；测试可替换。
final Provider<SecureStoragePort> remoteMcpSecureStorageProvider =
    Provider<SecureStoragePort>((Ref ref) => const FlutterSecureStoragePort());

/// 外部调用的弹窗确认实现；测试可替换。
final Provider<Future<bool> Function(RemoteMcpConfirmationRequest request)>
remoteMcpConfirmationProvider =
    Provider<Future<bool> Function(RemoteMcpConfirmationRequest request)>(
      (Ref ref) => showRemoteMcpConfirmationDialog,
    );

/// 外部远程访问运行状态。
class RemoteMcpState {
  const RemoteMcpState({
    this.running = false,
    this.port = RemoteMcpSettings.defaultPort,
    this.error,
    this.audit = const <RemoteMcpAuditEntry>[],
  });

  final bool running;
  final int port;
  final String? error;
  final List<RemoteMcpAuditEntry> audit;

  RemoteMcpState copyWith({
    bool? running,
    int? port,
    String? error,
    bool clearError = false,
    List<RemoteMcpAuditEntry>? audit,
  }) {
    return RemoteMcpState(
      running: running ?? this.running,
      port: port ?? this.port,
      error: clearError ? null : (error ?? this.error),
      audit: audit ?? this.audit,
    );
  }
}

/// 外部远程访问控制器：管理本地 MCP Server 生命周期、客户端 Token、
/// 策略确认、审计环形记录与撤权联动。
class RemoteMcpController extends Notifier<RemoteMcpState> {
  RemoteMcpServer? _server;
  RemoteMcpSettings _settings = const RemoteMcpSettings();
  final List<RemoteMcpAuditEntry> _audit = <RemoteMcpAuditEntry>[];
  Future<void> _applyTail = Future<void>.value();
  bool _disposed = false;

  SecureStoragePort get _secure => ref.read(remoteMcpSecureStorageProvider);

  @override
  RemoteMcpState build() {
    AppSettings? settings;
    try {
      settings = ref.read(appSettingsProvider).value;
    } catch (_) {
      // 宿主尚未注入依赖时保持默认关闭；设置加载完成会通过监听补上。
    }
    if (settings != null) {
      _settings = RemoteMcpSettings.fromAppSettings(settings);
    }
    ref.listen<AsyncValue<AppSettings>>(appSettingsProvider, (
      AsyncValue<AppSettings>? previous,
      AsyncValue<AppSettings> next,
    ) {
      final AppSettings? value = next.value;
      if (value == null) return;
      final RemoteMcpSettings parsed = RemoteMcpSettings.fromAppSettings(value);
      unawaited(_apply(parsed));
    });
    ref.listen<AsyncValue<List<SshHost>>>(sshHostsProvider, (
      AsyncValue<List<SshHost>>? previous,
      AsyncValue<List<SshHost>> next,
    ) {
      final List<SshHost>? oldHosts = previous?.value;
      final List<SshHost>? newHosts = next.value;
      if (oldHosts == null || newHosts == null) return;
      for (final SshHost oldHost in oldHosts) {
        if (!oldHost.allowAiAccess) continue;
        SshHost? current;
        for (final SshHost host in newHosts) {
          if (host.id == oldHost.id) {
            current = host;
            break;
          }
        }
        if (current == null || !current.allowAiAccess) {
          unawaited(revokeHost(oldHost));
        }
      }
    });
    Future<void> cleanup() async {
      await _stopServer();
    }

    WorkbenchShutdownCoordinator.instance.registerCleanup(cleanup);
    ref.onDispose(() {
      _disposed = true;
      WorkbenchShutdownCoordinator.instance.unregisterCleanup(cleanup);
      unawaited(_stopServer());
    });
    if (_settings.enabled) {
      final RemoteMcpSettings initial = _settings;
      scheduleMicrotask(() => unawaited(_apply(initial)));
    }
    return RemoteMcpState(
      running: false,
      port: _settings.port,
      audit: List<RemoteMcpAuditEntry>.unmodifiable(_audit),
    );
  }

  Future<void> _apply(RemoteMcpSettings next) {
    final Future<void> previous = _applyTail;
    final Completer<void> done = Completer<void>();
    _applyTail = done.future;
    return previous.then((_) async {
      try {
        final RemoteMcpSettings before = _settings;
        _settings = next;
        if (!next.enabled) {
          await _stopServer();
          await closeAllExternalSessions();
          if (!_disposed) {
            state = state.copyWith(
              running: false,
              port: next.port,
              clearError: true,
            );
          }
          return;
        }
        final bool restart =
            _server == null || before.port != next.port || !(await _alive());
        if (restart) {
          await _startServer(next.port);
        } else if (!_disposed) {
          state = state.copyWith(
            running: true,
            port: next.port,
            clearError: true,
          );
        }
      } catch (error) {
        if (!_disposed) {
          state = state.copyWith(
            running: false,
            port: next.port,
            error: '外部远程访问服务处理失败：$error',
          );
        }
      } finally {
        done.complete();
      }
    });
  }

  bool _hostAllowed(String hostId) {
    if (_disposed) return false;
    final AsyncValue<List<SshHost>> hosts = ref.read(sshHostsProvider);
    final List<SshHost>? value = hosts.value;
    if (value == null) return true;
    for (final SshHost host in value) {
      if (host.id == hostId) return host.allowAiAccess;
    }
    return false;
  }

  Future<bool> _alive() async {
    final RemoteMcpServer? server = _server;
    return server != null && server.running;
  }

  Future<void> _startServer(int port) async {
    await _stopServer();
    try {
      final SshTerminalService terminalService = SshTerminalService(
        sessions: ref.read(terminalSessionsProvider.notifier),
        hosts: ref.read(sshHostRepositoryProvider),
      );
      final SshRemoteFileService fileService = SshRemoteFileService(
        repository: ref.read(sshHostRepositoryProvider),
        clientFactory: ref.read(remoteFileClientFactoryProvider),
        transfers: ref.read(remoteTransferServiceProvider),
      );
      final RemoteMcpServer server = RemoteMcpServer(
        port: port,
        settings: () => _settings,
        authenticate: authenticateToken,
        terminalService: terminalService,
        remoteFileService: fileService,
        confirm: (RemoteMcpConfirmationRequest request) async {
          final bool accepted = await ref.read(remoteMcpConfirmationProvider)(
            request,
          );
          return accepted;
        },
        audit: recordAudit,
        hostAllowed: _hostAllowed,
      );
      await server.start();
      _server = server;
      if (!_disposed) {
        state = RemoteMcpState(
          running: true,
          port: port,
          audit: List<RemoteMcpAuditEntry>.unmodifiable(_audit),
        );
      }
    } catch (error) {
      _server = null;
      if (!_disposed) {
        state = RemoteMcpState(
          running: false,
          port: port,
          error: '无法监听 127.0.0.1:$port：$error',
          audit: List<RemoteMcpAuditEntry>.unmodifiable(_audit),
        );
      }
    }
  }

  Future<void> _stopServer() async {
    final RemoteMcpServer? server = _server;
    _server = null;
    await server?.stop();
    if (!_disposed && state.running) {
      state = state.copyWith(running: false);
    }
  }

  /// 校验 Bearer Token 并返回对应客户端。
  Future<RemoteMcpClient?> authenticateToken(String token) async {
    if (token.isEmpty) return null;
    for (final RemoteMcpClient client in _settings.clients) {
      String? stored;
      try {
        stored = await _secure.read(
          '${RemoteMcpSettings.tokenKeyPrefix}${client.id}',
        );
      } catch (_) {
        continue;
      }
      if (stored != null && _constantTimeEquals(stored, token)) {
        return client;
      }
    }
    return null;
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    int result = 0;
    for (int i = 0; i < a.length; i++) {
      result |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return result == 0;
  }

  void recordAudit(RemoteMcpAuditEntry entry) {
    if (_disposed) return;
    _audit.add(entry);
    while (_audit.length > RemoteMcpSettings.auditLimit) {
      _audit.removeAt(0);
    }
    state = state.copyWith(
      audit: List<RemoteMcpAuditEntry>.unmodifiable(_audit),
    );
  }

  /// 从审计记录中真正删除指定条目。
  void deleteAuditEntry(RemoteMcpAuditEntry entry) {
    if (_disposed) return;
    final int index = _audit.indexWhere(
      (RemoteMcpAuditEntry item) => identical(item, entry),
    );
    if (index < 0) return;
    _audit.removeAt(index);
    state = state.copyWith(
      audit: List<RemoteMcpAuditEntry>.unmodifiable(_audit),
    );
  }

  /// 真正清空全部审计记录。
  void clearAudit() {
    if (_disposed || _audit.isEmpty) return;
    _audit.clear();
    state = state.copyWith(audit: const <RemoteMcpAuditEntry>[]);
  }

  /// 保存设置到全局设置库；控制器监听变化后自动启停 Server。
  Future<void> saveSettings(RemoteMcpSettings next) async {
    final AppSettings current = ref.read(appSettingsProvider).requireValue;
    await ref
        .read(appSettingsProvider.notifier)
        .saveSettings(
          current.copyWith(extra: RemoteMcpSettings.writeInto(current, next)),
        );
  }

  /// 新建客户端并返回一次性展示的明文 Token。
  Future<String> createClient(String name) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('客户端名称不能为空。');
    }
    final String id = const Uuid().v4();
    final String token = _newToken();
    await _secure.write('${RemoteMcpSettings.tokenKeyPrefix}$id', token);
    final RemoteMcpSettings next = _settings.copyWith(
      clients: <RemoteMcpClient>[
        ..._settings.clients,
        RemoteMcpClient(
          id: id,
          name: trimmed,
          createdMs: DateTime.now().millisecondsSinceEpoch,
        ),
      ],
    );
    _settings = next;
    await saveSettings(next);
    return token;
  }

  /// 轮换客户端 Token；旧 Token 立即失效。
  Future<String> rotateClientToken(String clientId) async {
    final RemoteMcpClient? client = _settings.clientById(clientId);
    if (client == null) {
      throw const FormatException('客户端不存在或已吊销。');
    }
    final String token = _newToken();
    await _secure.write('${RemoteMcpSettings.tokenKeyPrefix}$clientId', token);
    return token;
  }

  /// 吊销客户端：删除 Token、移除登记并关闭它的全部未接管会话。
  Future<void> revokeClient(String clientId) async {
    await _secure.delete('${RemoteMcpSettings.tokenKeyPrefix}$clientId');
    final RemoteMcpSettings next = _settings.copyWith(
      clients: <RemoteMcpClient>[
        for (final RemoteMcpClient client in _settings.clients)
          if (client.id != clientId) client,
      ],
    );
    _settings = next;
    await saveSettings(next);
    await _closeClientSessions(clientId);
  }

  /// 读取客户端当前 Token；设置页复制配置时使用。
  Future<String?> readClientToken(String clientId) =>
      _secure.read('${RemoteMcpSettings.tokenKeyPrefix}$clientId');

  String _newToken() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<void> _closeClientSessions(String clientId) async {
    final String conversationId = 'ext:$clientId';
    for (final TerminalSession session in List<TerminalSession>.of(
      ref.read(terminalSessionsProvider).sessions,
    )) {
      if (!session.isAgentOwned ||
          session.ownerSpaceId != externalTerminalOwnerSpaceId ||
          session.ownerConversationId != conversationId) {
        continue;
      }
      await ref
          .read(terminalSessionsProvider.notifier)
          .close(session.id, reason: TerminalEndReason.closedByAgent);
    }
  }

  /// 断开全部外部会话：AI 控制中的结束进程，用户已接管的仅断开 AI 关联。
  Future<void> closeAllExternalSessions() async {
    for (final TerminalSession session in List<TerminalSession>.of(
      ref.read(terminalSessionsProvider).sessions,
    )) {
      if (!session.isAgentOwned ||
          session.ownerSpaceId != externalTerminalOwnerSpaceId) {
        continue;
      }
      await ref
          .read(terminalSessionsProvider.notifier)
          .close(session.id, reason: TerminalEndReason.closedByAgent);
    }
  }

  /// 监听主机「允许 AI 访问」被撤销：关闭该主机的全部外部会话。
  Future<void> revokeHost(SshHost host) async {
    await ref
        .read(terminalSessionsProvider.notifier)
        .closeAgentSessionsForHost(host);
  }
}

final NotifierProvider<RemoteMcpController, RemoteMcpState>
remoteMcpControllerProvider =
    NotifierProvider<RemoteMcpController, RemoteMcpState>(
      RemoteMcpController.new,
    );
