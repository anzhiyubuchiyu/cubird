import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../terminal/terminal_providers.dart';
import '../terminal/ssh_hosts.dart';
import 'remote_connection.dart';
import 'remote_file_client.dart';
import 'remote_files_providers.dart';
import 'remote_trust_store.dart';
import 'remote_transfer_service.dart';

/// 远端连接的生命周期状态。
///
/// 会话建立后由健康探测持续确认链路；探测失败立即进入 [reconnecting]，
/// 自动重连用尽次数后停在 [interrupted]，等待用户手动重连或断开。
enum RemoteLinkState {
  /// 链路正常，可以浏览与传输。
  connected('已连接'),

  /// 已检测到掉线，正在按退避策略自动重连。
  reconnecting('正在重连'),

  /// 自动重连已停止，等待用户手动重连或断开。
  interrupted('连接已断开');

  const RemoteLinkState(this.label);

  final String label;
}

/// 远程文件工作区的界面状态。
@immutable
class RemoteFilesWorkspaceState {
  const RemoteFilesWorkspaceState({
    this.connecting = false,
    this.error,
    this.session,
    this.loadingEntries = false,
    this.link = RemoteLinkState.connected,
    this.linkMessage,
    this.reconnectAttempt = 0,
  });

  /// 是否正在建连。
  final bool connecting;

  /// 最近一次连接失败的可读原因。
  final String? error;

  /// 已打开的远端会话；为空表示还没连上。
  final RemoteSession? session;

  /// 是否正在读取当前目录。
  final bool loadingEntries;

  /// 当前会话的链路状态。
  final RemoteLinkState link;

  /// 掉线原因或重连进度说明。
  final String? linkMessage;

  /// 已进行的自动重连次数；0 表示不在重连流程里。
  final int reconnectAttempt;

  /// 是否处于可正常操作的状态。
  bool get linkUsable => session != null && link == RemoteLinkState.connected;

  RemoteFilesWorkspaceState copyWith({
    bool? connecting,
    String? error,
    bool clearError = false,
    RemoteSession? session,
    bool clearSession = false,
    bool? loadingEntries,
    RemoteLinkState? link,
    String? linkMessage,
    bool clearLinkMessage = false,
    int? reconnectAttempt,
  }) {
    return RemoteFilesWorkspaceState(
      connecting: connecting ?? this.connecting,
      error: clearError ? null : (error ?? this.error),
      session: clearSession ? null : (session ?? this.session),
      loadingEntries: loadingEntries ?? this.loadingEntries,
      link: link ?? this.link,
      linkMessage: clearLinkMessage ? null : (linkMessage ?? this.linkMessage),
      reconnectAttempt: reconnectAttempt ?? this.reconnectAttempt,
    );
  }
}

/// 远程文件工作区：当前连接与远端浏览操作。
///
/// 左侧导航面板负责连接清单与新建入口，工作台标签只负责目录浏览，两侧
/// 共享这份状态。连接不随标签创建或销毁：面板常驻，连接由「断开」按钮、
/// 删除连接或退出应用结束。会话存活期间由周期健康探测保活；链路失效时
/// 保留已浏览的目录，并按退避策略自动重连。
class RemoteFilesWorkspace extends Notifier<RemoteFilesWorkspaceState> {
  /// 空闲期健康探测间隔：既确认链路可用，也充当 FTP 等协议的空闲保活。
  static const Duration _healthCheckInterval = Duration(seconds: 15);

  /// 单次探测的最长等待；超过即视为链路异常，交给重连流程。
  static const Duration _healthCheckTimeout = Duration(seconds: 8);

  /// 自动重连的连续尝试上限；用尽后停在「连接已断开」等待手动重连。
  static const int _maxReconnectAttempts = 5;

  static const Duration _reconnectInitialDelay = Duration(seconds: 2);

  static const Duration _reconnectMaxDelay = Duration(seconds: 30);

  /// 当前会话的镜像：provider 销毁（应用退出）时用它关闭底层连接。
  RemoteSession? _liveSession;

  /// 周期性健康探测；只在存在会话且链路正常时运行。
  Timer? _healthTimer;

  /// 自动重连的退避计时器。
  Timer? _reconnectTimer;

  /// 防止上一轮探测尚未结束时叠加新的探测。
  bool _probing = false;

  int _reconnectAttempt = 0;

  /// 会话代号：每次建连、断开、确认掉线或换新客户端都递增，
  /// 用来丢弃异步探测与重连里已经过期的结果。
  int _sessionRevision = 0;

  @override
  RemoteFilesWorkspaceState build() {
    ref.listen(sshHostsProvider, (_, next) {
      final connection = _liveSession?.connection;
      if (connection == null || !connection.fromSsh || !next.hasValue) return;
      if (!next.requireValue.any((host) => _matches(connection, host))) {
        unawaited(disconnect());
      }
    });
    ref.onDispose(() {
      _healthTimer?.cancel();
      _healthTimer = null;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _sessionRevision += 1;
      final RemoteSession? session = _liveSession;
      _liveSession = null;
      if (session != null) {
        unawaited(session.client.close());
      }
    });
    return const RemoteFilesWorkspaceState();
  }

  @override
  set state(RemoteFilesWorkspaceState next) {
    _liveSession = next.session;
    super.state = next;
  }

  bool _matches(RemoteConnection connection, SshHost host) =>
      host.id == connection.id &&
      host.host == connection.host &&
      host.port == connection.port &&
      host.userName == connection.userName &&
      host.updatedMs == connection.updatedMs;

  void clearError() => state = state.copyWith(clearError: true);

  /// 选中一条已保存连接：直接用保存的配置与口令建连。
  ///
  /// 「选择已保存的连接可一键重连」是这一页的主路径：点一下就把口令、
  /// 主机信任与目录都带过来，不需要再填一遍表单。
  Future<void> selectConnection(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    if (state.connecting) return;
    if (state.session != null) {
      await disconnect();
    }
    state = state.copyWith(clearError: true);
    if (!context.mounted) {
      return;
    }
    // 已保存口令的连接由服务端直接认证；没有口令时连接过程会就地询问。
    await connect(context, connection);
  }

  /// 建连：打开远端会话并读出家目录；口令已存时自动使用，未存时就地询问。
  Future<void> connect(
    BuildContext context,
    RemoteConnection connection,
  ) async {
    if (state.connecting) {
      return;
    }
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _reconnectAttempt = 0;
    state = state.copyWith(
      connecting: true,
      clearError: true,
      link: RemoteLinkState.connected,
      clearLinkMessage: true,
      reconnectAttempt: 0,
    );
    try {
      final RemoteConnectRequest request = await _buildRequest(
        connection,
        context: context,
      );
      final RemoteSession session = await openRemoteSession(
        ref.read(remoteFileClientFactoryProvider),
        'remote-session-${connection.sourceKey}',
        request,
      );
      if (!ref.mounted) {
        await session.client.close();
        return;
      }
      if (connection.fromSsh &&
          !(await ref.read(sshHostRepositoryProvider).loadHosts()).any(
            (h) => _matches(connection, h),
          )) {
        await session.client.close();
        throw const RemoteFileException('SSH 主机已变更或删除。');
      }
      _sessionRevision += 1;
      state = state.copyWith(
        session: session,
        connecting: false,
        link: RemoteLinkState.connected,
        clearLinkMessage: true,
        reconnectAttempt: 0,
      );
      _startHealthMonitor();
      _watchTransport(session);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        connecting: false,
        error: describeFailure(error, action: '连接').toString(),
      );
    }
  }

  /// 手动重连当前会话：沿用原连接、当前目录与浏览历史。
  ///
  /// 自动重连失败或用户主动点击「重新连接」时使用；这里允许就地询问口令
  /// 与主机指纹，因此可能弹出认证对话框。
  Future<void> reconnect(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null || state.connecting) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _healthTimer?.cancel();
    _healthTimer = null;
    _reconnectAttempt = 0;
    _sessionRevision += 1;
    state = state.copyWith(
      connecting: true,
      link: RemoteLinkState.reconnecting,
      linkMessage: '正在重新连接…',
      reconnectAttempt: 0,
      clearError: true,
    );
    try {
      final RemoteConnectRequest request = await _buildRequest(
        session.connection,
        context: context,
      );
      final RemoteSession fresh = await openRemoteSession(
        ref.read(remoteFileClientFactoryProvider),
        session.id,
        request,
        initialPath: session.path,
        history: session.history,
      );
      if (!ref.mounted) {
        await fresh.client.close();
        return;
      }
      _sessionRevision += 1;
      state = state.copyWith(
        session: fresh,
        connecting: false,
        link: RemoteLinkState.connected,
        clearLinkMessage: true,
        reconnectAttempt: 0,
      );
      await session.client.close();
      _startHealthMonitor();
      _watchTransport(fresh);
    } catch (error) {
      if (!ref.mounted) return;
      state = state.copyWith(
        connecting: false,
        link: RemoteLinkState.interrupted,
        linkMessage: describeFailure(error, action: '重新连接').toString(),
        reconnectAttempt: 0,
      );
    }
  }

  /// 构造连接请求；[allowPrompts] 为假时只使用已保存口令与已知主机信任。
  ///
  /// 自动重连走静默分支：没有保存凭据时宁可失败后等待用户手动重连，
  /// 也不在用户浏览文件时突然弹出密码或指纹对话框。
  Future<RemoteConnectRequest> _buildRequest(
    RemoteConnection connection, {
    BuildContext? context,
    bool allowPrompts = true,
  }) async {
    final bool interactive = allowPrompts && context != null;
    Future<RemoteHostTrust?> askTrust(
      String host,
      RemoteHostTrust offered, {
      required RemoteHostTrust? known,
    }) => _askTrust(context!, connection.id, host, offered, known: known);
    Future<String?> askPassword() => _askPasswordInline(context!);
    if (connection.fromSsh) {
      final SshHostRepository repository = ref.read(sshHostRepositoryProvider);
      final SshHost? host = (await repository.loadHosts())
          .where((h) => _matches(connection, h))
          .firstOrNull;
      if (host == null) {
        throw const RemoteFileException('SSH 主机已变更或删除，请重新选择已保存的连接。');
      }
      return sshFileRequest(
        repository,
        host,
        askTrust: interactive ? askTrust : null,
        askPassword: interactive ? askPassword : null,
      );
    }
    return RemoteConnectRequest(
      connection: connection,
      password: await ref
          .read(remoteConnectionRepositoryProvider)
          .readPassword(connection.id),
      askTrust: interactive ? askTrust : null,
      askPassword: interactive ? askPassword : null,
    );
  }

  /// 断开当前连接；远端连接对象与所有后台探测/重连计时器随之结束。
  Future<void> disconnect() async {
    _healthTimer?.cancel();
    _healthTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    _sessionRevision += 1;
    final RemoteSession? session = state.session;
    state = state.copyWith(
      clearSession: true,
      loadingEntries: false,
      link: RemoteLinkState.connected,
      clearLinkMessage: true,
      reconnectAttempt: 0,
    );
    if (session != null) {
      await session.client.close();
    }
  }

  /// 界面恢复前台或重新打开时立即探测一次链路。
  ///
  /// 系统休眠会暂停 Dart 计时器，恢复后不能等下一个健康周期才发现旧连接
  /// 已经失效；页面在初始化与窗口恢复时主动调用这里。
  Future<void> checkConnection() => _probeConnection(force: true);

  /// 开始周期健康探测；已有计时器会被替换。
  void _startHealthMonitor() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(
      _healthCheckInterval,
      (_) => unawaited(_probeConnection()),
    );
  }

  /// 是否有正在进行的传输：传输期间跳过探测，避免与读写共用协议通道。
  bool _hasRunningTransfer() => ref
      .read(remoteTransfersProvider)
      .any((RemoteTransferTask task) => !task.done);

  /// 主动探测当前链路；失败即进入自动重连，而不是等用户下一次操作。
  Future<void> _probeConnection({bool force = false}) async {
    if (_probing) return;
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) return;
    if (!force && (_hasRunningTransfer() || state.loadingEntries)) return;
    final RemoteFileClient client = session.client;
    if (client is! RemoteFileHealth) return;
    _probing = true;
    final int revision = _sessionRevision;
    try {
      await (client as RemoteFileHealth).checkHealth().timeout(
        _healthCheckTimeout,
      );
    } catch (error) {
      if (!ref.mounted || revision != _sessionRevision) return;
      if (!identical(state.session?.client, client)) return;
      if (state.link != RemoteLinkState.connected) return;
      _handleLinkLost(describeFailure(error, action: '连接检测').message);
    } finally {
      _probing = false;
    }
  }

  /// 监听支持传输层通知的客户端：链路被远端关闭时立即响应。
  void _watchTransport(RemoteSession session) {
    final RemoteFileClient client = session.client;
    if (client is! RemoteTransportWatcher) return;
    final int revision = _sessionRevision;
    unawaited(() async {
      try {
        await (client as RemoteTransportWatcher).done;
      } catch (_) {
        // 传输层异常同样是连接结束，统一按掉线处理。
      }
      if (!ref.mounted || revision != _sessionRevision) return;
      if (!identical(state.session?.client, client)) return;
      _handleLinkLost('连接已断开。');
    }());
  }

  /// 链路已失效：停止探测、释放旧客户端并开始自动重连。
  void _handleLinkLost(String message) {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) return;
    _healthTimer?.cancel();
    _healthTimer = null;
    _sessionRevision += 1;
    _reconnectAttempt = 0;
    state = state.copyWith(
      link: RemoteLinkState.reconnecting,
      linkMessage: message,
      reconnectAttempt: 0,
      loadingEntries: false,
    );
    // 旧客户端已不可用；先关闭释放底层资源，重连使用全新客户端。
    unawaited(session.client.close());
    _scheduleReconnect();
  }

  /// 按指数退避排定下一次自动重连；用尽次数后停在可手动重连的状态。
  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (_reconnectAttempt >= _maxReconnectAttempts) {
      state = state.copyWith(
        link: RemoteLinkState.interrupted,
        reconnectAttempt: _reconnectAttempt,
        linkMessage: '已连续重连 $_maxReconnectAttempts 次仍未成功，请检查网络后重试。',
      );
      return;
    }
    _reconnectAttempt += 1;
    final Duration delay = _reconnectDelay(_reconnectAttempt);
    state = state.copyWith(
      link: RemoteLinkState.reconnecting,
      reconnectAttempt: _reconnectAttempt,
      linkMessage: '连接已断开，正在重新连接…',
    );
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(_attemptReconnect());
    });
  }

  Duration _reconnectDelay(int attempt) {
    final int exponent = (attempt - 1).clamp(0, 16);
    final Duration raw = _reconnectInitialDelay * (1 << exponent);
    return raw > _reconnectMaxDelay ? _reconnectMaxDelay : raw;
  }

  /// 执行一次静默重连：只使用已保存凭据，保留目录与浏览历史。
  Future<void> _attemptReconnect() async {
    if (!ref.mounted) return;
    final RemoteSession? current = state.session;
    if (current == null || state.link != RemoteLinkState.reconnecting) return;
    final int revision = _sessionRevision;
    try {
      final RemoteConnectRequest request = await _buildRequest(
        current.connection,
        allowPrompts: false,
      );
      if (!ref.mounted || revision != _sessionRevision) return;
      if (!identical(state.session, current)) return;
      final RemoteSession fresh = await openRemoteSession(
        ref.read(remoteFileClientFactoryProvider),
        current.id,
        request,
        initialPath: current.path,
        history: current.history,
      );
      if (!ref.mounted ||
          revision != _sessionRevision ||
          !identical(state.session, current)) {
        await fresh.client.close();
        return;
      }
      _reconnectAttempt = 0;
      _sessionRevision += 1;
      state = state.copyWith(
        session: fresh,
        link: RemoteLinkState.connected,
        clearLinkMessage: true,
        reconnectAttempt: 0,
        loadingEntries: false,
      );
      _startHealthMonitor();
      _watchTransport(fresh);
    } catch (error) {
      if (!ref.mounted || revision != _sessionRevision) return;
      if (!identical(state.session, current)) return;
      if (_reconnectAttempt >= _maxReconnectAttempts) {
        state = state.copyWith(
          link: RemoteLinkState.interrupted,
          reconnectAttempt: _reconnectAttempt,
          linkMessage: '自动重连失败：${describeFailure(error, action: '连接').message}',
        );
        return;
      }
      _scheduleReconnect();
    }
  }

  /// 打开远端目录并刷新内容。
  ///
  /// [remember] 为真时把当前目录压进历史栈，供工具栏「返回」逐级回退；
  /// 刷新与「返回」自身都用假值，避免在同一对目录之间来回堆栈。
  Future<void> openPath(
    BuildContext context,
    String path, {
    bool remember = true,
  }) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    state = state.copyWith(loadingEntries: true);
    try {
      final List<RemoteEntry> entries = await session.client.list(path);
      if (!identical(state.session?.client, session.client) ||
          state.link != RemoteLinkState.connected) {
        return;
      }
      final List<String> history = remember && path != session.path
          ? <String>[...session.history, session.path]
          : session.history;
      state = state.copyWith(
        session: session.copyWith(
          path: path,
          entries: entries,
          loading: false,
          history: history,
        ),
        loadingEntries: false,
      );
    } catch (error) {
      if (!identical(state.session?.client, session.client)) {
        return;
      }
      state = state.copyWith(loadingEntries: false);
      // 操作失败也可能是链路刚断：立即补一次探测，尽早进入重连流程。
      unawaited(_probeConnection(force: true));
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '读取目录').message,
          failed: true,
        );
      }
    }
  }

  /// 回到上一个浏览过的目录；没有历史时留在原地。
  Future<void> goBack(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null || session.history.isEmpty) {
      return;
    }
    final List<String> history = List<String>.of(session.history);
    final String target = history.removeLast();
    if (!context.mounted) {
      return;
    }
    await openPath(context, target, remember: false);
    // openPath 用旧的 history 组装会话，这里把弹出栈顶后的结果写回去。
    final RemoteSession? current = state.session;
    if (current != null && identical(current.client, session.client)) {
      state = state.copyWith(session: current.copyWith(history: history));
    }
  }

  Future<void> refresh(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    await openPath(context, session.path, remember: false);
  }

  /// 上传：选本地文件后逐个写入当前远端目录。
  Future<void> upload(BuildContext context) async {
    final List<XFile> files = await openFiles();
    if (files.isEmpty || !context.mounted) {
      return;
    }
    await uploadPaths(context, files.map((XFile file) => file.path));
  }

  /// 上传一批本地路径到当前远端目录。
  ///
  /// 工具栏的「上传」与把文件拖进页面走同一条路径：进度、失败提示与刷新
  /// 行为一致，拖入的文件不会绕过传输队列。
  Future<void> uploadPaths(
    BuildContext context,
    Iterable<String> localPaths,
  ) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    final List<String> paths = <String>[
      for (final String path in localPaths)
        if (path.trim().isNotEmpty) path,
    ];
    if (paths.isEmpty) {
      return;
    }
    final transfers = ref.read(remoteTransferServiceProvider);
    for (final String localPath in paths) {
      if (!identical(state.session?.client, session.client)) break;
      final String name = p.basename(localPath);
      final String remotePath = RemotePath.join(
        session.connection.protocol,
        session.path,
        name,
      );
      try {
        await transfers.transfer(
          client: session.client,
          direction: RemoteTransferDirection.upload,
          localPath: localPath,
          remotePath: remotePath,
          allowed: () =>
              ref.mounted && identical(state.session?.client, session.client),
        );
      } catch (error) {
        unawaited(_probeConnection(force: true));
        if (context.mounted) {
          _toast(
            context,
            describeFailure(error, action: '上传 $name').message,
            failed: true,
          );
        }
        continue;
      }
    }
    if (context.mounted && identical(state.session?.client, session.client)) {
      await refresh(context);
    }
  }

  /// 下载：把远端文件存到用户选定的位置。
  Future<void> download(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: entry.name,
    );
    if (location == null || !context.mounted) {
      return;
    }
    if (!identical(state.session?.client, session.client) ||
        state.link != RemoteLinkState.connected) {
      return;
    }
    try {
      await ref
          .read(remoteTransferServiceProvider)
          .transfer(
            client: session.client,
            direction: RemoteTransferDirection.download,
            localPath: location.path,
            remotePath: remotePath,
            size: entry.size,
            allowed: () =>
                ref.mounted && identical(state.session?.client, session.client),
          );
      if (context.mounted) {
        _toast(context, '已下载到 ${location.path}', failed: false);
      }
    } catch (error) {
      unawaited(_probeConnection(force: true));
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '下载 ${entry.name}').message,
          failed: true,
        );
      }
    }
  }

  /// 新建远端目录。
  ///
  /// 输入框控制器由对话框自身所在的页面持有，关闭后延迟到下一帧再释放：
  /// 弹窗退场动画期间输入框仍在构建，提前释放会读到已销毁的控制器。
  Future<void> createDirectory(BuildContext context) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    final TextEditingController controller = TextEditingController();
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('新建目录'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '目录名称'),
          onSubmitted: (String text) => Navigator.of(context).pop(text.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (name == null || name.isEmpty || !context.mounted) {
      return;
    }
    if (!identical(state.session?.client, session.client) ||
        state.link != RemoteLinkState.connected) {
      return;
    }
    try {
      await session.client.createDirectory(session.path, name);
      if (context.mounted) {
        await refresh(context);
      }
    } catch (error) {
      unawaited(_probeConnection(force: true));
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '新建目录').message,
          failed: true,
        );
      }
    }
  }

  /// 删除：目录要求为空，删除前确认。
  Future<void> delete(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null || state.link != RemoteLinkState.connected) {
      return;
    }
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: const LucideIcon('triangle-alert'),
        title: const Text('删除远端条目'),
        content: Text(
          entry.isDirectory
              ? '将删除目录「${entry.name}」。目录必须为空，否则删除会失败。'
              : '将删除文件「${entry.name}」，此操作不可撤销。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    if (!identical(state.session?.client, session.client) ||
        state.link != RemoteLinkState.connected) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    try {
      await session.client.delete(remotePath, isDirectory: entry.isDirectory);
      if (context.mounted) {
        await refresh(context);
      }
    } catch (error) {
      unawaited(_probeConnection(force: true));
      if (context.mounted) {
        _toast(
          context,
          describeFailure(error, action: '删除').message,
          failed: true,
        );
      }
    }
  }

  Future<void> copyPath(BuildContext context, RemoteEntry entry) async {
    final RemoteSession? session = state.session;
    if (session == null) {
      return;
    }
    final String remotePath = RemotePath.join(
      session.connection.protocol,
      session.path,
      entry.name,
    );
    await Clipboard.setData(ClipboardData(text: remotePath));
    if (context.mounted) {
      _toast(context, '已复制远端路径', failed: false);
    }
  }

  /// 主机指纹核验：首次连接询问是否信任，已记录但变化时提示风险。
  Future<RemoteHostTrust?> _askTrust(
    BuildContext context,
    String connectionId,
    String host,
    RemoteHostTrust offered, {
    required RemoteHostTrust? known,
  }) async {
    if (!context.mounted) {
      return null;
    }
    final RemoteHostTrust? previous = known;
    final bool changed = previous != null && previous != offered;
    final bool? accepted = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        icon: LucideIcon(changed ? 'triangle-alert' : 'shield'),
        title: Text(changed ? '主机指纹已改变' : '确认主机指纹'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              changed
                  ? '这台主机返回的指纹与上次记录不一致。除非你确认服务器换过密钥，'
                        '否则可能是中间人攻击，建议取消连接。'
                  : '首次连接需要确认主机指纹。请与服务器管理员提供的指纹核对，'
                        '确认后本机会记住它，后续连接不再询问。',
            ),
            const SizedBox(height: AppSpacing.md),
            AppSelectableText(
              '$host\n${offered.type}\n${offered.fingerprint}',
              style: const TextStyle(
                fontFamily: NotemarkTheme.monoFont,
                fontFamilyFallback: NotemarkTheme.monoFallback,
                fontSize: AppTextSize.footnote,
                height: 1.6,
              ),
            ),
            if (changed) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                '上次记录：${previous.fingerprint}',
                style: TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontSize: AppTextSize.footnote,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(changed ? '仍然信任并替换' : '信任并连接'),
          ),
        ],
      ),
    );
    if (accepted != true) {
      return null;
    }
    if (changed) {
      await ref.read(remoteTrustStoreProvider).write(connectionId, offered);
    }
    return offered;
  }

  /// 服务器要求口令但本地没有保存时，就地询问一次。
  Future<String?> _askPasswordInline(BuildContext context) async {
    if (!context.mounted) {
      return null;
    }
    final TextEditingController controller = TextEditingController();
    final String? value = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: const Text('输入登录口令'),
        content: TextField(
          controller: controller,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: '密码'),
          onSubmitted: (String text) => Navigator.of(context).pop(text),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('连接'),
          ),
        ],
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    return value;
  }

  void _toast(BuildContext context, String message, {required bool failed}) {
    if (!context.mounted) {
      return;
    }
    NotemarkToast.show(
      context,
      message,
      tone: failed ? NotemarkTone.danger : NotemarkTone.success,
    );
  }
}

final remoteFilesWorkspaceProvider =
    NotifierProvider<RemoteFilesWorkspace, RemoteFilesWorkspaceState>(
      RemoteFilesWorkspace.new,
    );
