import '../terminal/ssh_hosts.dart';
import '../terminal/terminal_kind.dart';
import '../terminal/terminal_providers.dart';
import '../terminal/terminal_session.dart';

/// SSH 终端共享服务：主机匹配、建连、会话读取、串行输入与关闭。
///
/// 不依赖 Riverpod `Ref`，应用内助手与外部 MCP Server 使用同一份行为。
class SshTerminalService {
  SshTerminalService({required this.sessions, this.hosts});

  final TerminalSessionsController sessions;

  /// 主机配置仓储；仅 open 与 listHosts 使用，纯会话操作可省略。
  final SshHostRepository? hosts;

  static const int defaultQuota = 4;

  /// 按 id、名称或地址匹配已保存主机。
  SshHost? matchHost(List<SshHost> list, String wanted) {
    final String needle = wanted.trim().toLowerCase();
    if (needle.isEmpty) return null;
    for (final SshHost host in list) {
      if (host.id == wanted) return host;
    }
    SshHost? byName;
    SshHost? byAddress;
    for (final SshHost host in list) {
      if (byName == null &&
          (host.id.toLowerCase() == needle ||
              host.displayName.toLowerCase() == needle)) {
        byName = host;
      }
      if (byAddress == null &&
          (host.host.toLowerCase() == needle ||
              host.target.toLowerCase() == needle)) {
        byAddress = host;
      }
    }
    return byName ?? byAddress;
  }

  Future<List<SshHost>> loadHosts() {
    final SshHostRepository? repository = hosts;
    if (repository == null) {
      return Future<List<SshHost>>.value(const <SshHost>[]);
    }
    return repository.loadHosts();
  }

  /// 列出已开启「允许 AI 访问」的主机与指纹信任状态。
  Future<Map<String, dynamic>> listHosts() async {
    final List<SshHost> saved = await loadHosts();
    final List<Map<String, dynamic>> items = <Map<String, dynamic>>[];
    for (final SshHost host in saved) {
      if (!host.allowAiAccess || host.id.isEmpty) continue;
      items.add(<String, dynamic>{
        'id': host.id,
        'name': host.displayName,
        'host': host.host,
        'port': host.port,
        'auth_method': host.authMethod.wireName,
        'trusted':
            await (hosts?.isHostTrusted(host) ?? Future<bool>.value(false)),
      });
    }
    return <String, dynamic>{'ok': true, 'hosts': items};
  }

  /// 某客户端/会话持有的终端集合（用户接管仍保留，断开 AI 关联后不再返回）。
  List<TerminalSession> ownedSessions(String spaceId, String conversationId) {
    if (conversationId.isEmpty) return const <TerminalSession>[];
    return <TerminalSession>[
      for (final TerminalSession session in sessions.allSessions)
        if (session.isAgentOwned &&
            (spaceId.isEmpty || session.ownerSpaceId == spaceId) &&
            session.ownerConversationId == conversationId)
          session,
    ];
  }

  TerminalSession? ownedSession(
    String sessionId,
    String spaceId,
    String conversationId,
  ) {
    if (sessionId.isEmpty) return null;
    for (final TerminalSession session in ownedSessions(
      spaceId,
      conversationId,
    )) {
      if (session.id == sessionId) return session;
    }
    return null;
  }

  Map<String, dynamic> terminalSummary(TerminalSession session) =>
      <String, dynamic>{
        'session_id': session.id,
        'title': session.title,
        'kind': session.kind.wireName,
        'user_controlled': session.userControlled,
        'can_send': session.acceptsAgentInput,
        'status': session.statusLabel,
        'columns': session.columns,
        'rows': session.lines,
        'alternate_screen': session.screen.isAlternateScreen,
        if (session.sshHost != null) ...{
          'host': session.sshHost!.displayName,
          'host_id': session.sshHost!.id,
          'reconnect_state': session.reconnectState.phase.name,
          'reconnect_attempt': session.reconnectState.attempt,
        },
        if (session.hasEnded && session.exitCode != null)
          'exit_code': session.exitCode,
        if (session.endReason != null) 'end_reason': session.endReason!.name,
        'idle_ms': session.idleMs,
        'idle': session.isIdle,
        'polling_tier': session.pollingTier.name,
      };

  Map<String, dynamic> terminalState(
    TerminalSession session, {
    int lines = 40,
    int offset = 0,
    int? since,
  }) {
    final frame = session.readScreen(
      count: lines,
      offset: offset,
      since: since,
    );
    return <String, dynamic>{
      'ok': true,
      ...terminalSummary(session),
      'origin': session.origin.label,
      if (session.ownerConversationId.isNotEmpty)
        'owner_conversation_id': session.ownerConversationId,
      if (session.errorMessage != null) 'error': session.errorMessage,
      if (frame.cursor != null) 'screen_cursor': frame.cursor,
      'screen_mode': frame.mode,
      if (frame.reset != null) 'screen_reset': frame.reset,
      'screen': frame.text,
    };
  }

  /// 异步启动或写入后只在控制权仍属于原对话时附带画面。
  Map<String, dynamic>? controlChangeAfterWait(
    TerminalSession session,
    String spaceId,
    String conversationId,
  ) {
    final bool linked = identical(
      ownedSession(session.id, spaceId, conversationId),
      session,
    );
    if (linked && session.agentControlled) return null;
    return <String, dynamic>{
      'session_id': session.id,
      'user_controlled': session.userControlled,
      'can_send': false,
      if (!linked && session.userControlled) 'released_to_user': true,
      'notice': linked ? '用户已接管。暂停该终端相关操作，等用户指示。' : '终端已关闭或断开关联。不要重复发送或另开终端重试。',
    };
  }

  Future<void> awaitRemoteReady(
    TerminalSession session, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final DateTime deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (session.hasEnded || session.userControlled || session.isRunning) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    // 给登录横幅与提示符留出渲染时间，返回的屏幕才有内容可看。
    await Future<void>.delayed(const Duration(milliseconds: 700));
  }

  /// 打开一条 SSH 终端。
  ///
  /// [requireTrust] 为真时在建连前预检 `known_hosts`；外部 MCP 调用使用该
  /// 模式，避免把指纹核验提示留在无人可交互的后台终端里。
  Future<Map<String, dynamic>> open({
    required String host,
    required String spaceId,
    required String conversationId,
    String? name,
    String externalClientName = '',
    bool requireTrust = false,
    int quota = defaultQuota,
    bool Function()? allowed,
    Duration readyTimeout = const Duration(seconds: 20),
    bool allowStarting = false,
  }) async {
    if (allowed?.call() == false) {
      return _error('feature_disabled', '该客户端已停用或外部访问已关闭。');
    }
    if (conversationId.isEmpty) {
      return _error('session_owner_required', '终端需要明确的会话归属。');
    }
    final String wanted = host.trim();
    if (wanted.isEmpty) {
      return _error('invalid_arguments', 'host 不能为空。');
    }
    final SshHost? matched = matchHost(await loadHosts(), wanted);
    if (matched == null) {
      return _error(
        'host_not_allowed',
        '没有找到主机「$wanted」。请确认已在终端 › SSH 连接管理中保存该主机。',
      );
    }
    if (!matched.allowAiAccess) {
      return _error(
        'host_not_allowed',
        '主机「${matched.displayName}」未开启「允许 AI 访问」，'
            '请先在终端 › SSH 连接管理中打开并保存。',
      );
    }
    if (requireTrust &&
        !(await (hosts?.isHostTrusted(matched) ?? Future<bool>.value(false)))) {
      return _error(
        'host_not_trusted',
        '主机「${matched.displayName}」尚未在 Cubird 中完成指纹核验，'
            '请先在终端或远程文件中连接并核验。',
      );
    }
    final int active = sessions.agentTerminalCount(conversationId);
    if (active >= quota) {
      return _error(
        'quota_exceeded',
        '本会话已有 $active 个后台终端在运行，最多同时保留 $quota 个；'
            '请先关闭不用的终端。',
        retriable: true,
      );
    }
    final String? ssh = TerminalLauncher.findExecutable(<String>['ssh']);
    if (ssh == null) {
      return _error('ssh_unavailable', '没有找到 ssh.exe，请先安装 OpenSSH 客户端。');
    }
    if (allowed?.call() == false) {
      return _error('feature_disabled', '该客户端已停用或外部访问已关闭。');
    }
    final String? password = matched.authMethod == SshAuthMethod.password
        ? await hosts!.readPassword(matched.id)
        : null;
    final TerminalSession session = sessions.createSsh(
      matched,
      password: password,
      sshExecutable: ssh,
      origin: TerminalOrigin.agent,
      ownerSpaceId: spaceId,
      ownerConversationId: conversationId,
      externalClientName: externalClientName,
      title: (name ?? '').trim().isEmpty ? null : name,
    );
    await awaitRemoteReady(session, timeout: readyTimeout);
    if (allowed?.call() == false) {
      await sessions.close(session.id, reason: TerminalEndReason.closedByAgent);
      return _error('feature_disabled', '该客户端已停用或外部访问已关闭。');
    }
    final change = controlChangeAfterWait(session, spaceId, conversationId);
    if (change != null) return <String, dynamic>{'ok': true, ...change};
    if (session.status == TerminalSessionStatus.failed) {
      return <String, dynamic>{
        ...terminalState(session),
        'ok': false,
        'code': 'terminal_failed',
        'error': session.errorMessage ?? '远端终端启动失败。',
        'retriable': false,
      };
    }
    if (session.status == TerminalSessionStatus.starting) {
      if (allowStarting) {
        return <String, dynamic>{
          ...terminalState(session),
          'ok': true,
          'notice': 'ssh.exe 已启动，但终端仍在连接；继续 ssh_read 观察认证、2FA 或提示符。',
        };
      }
      return <String, dynamic>{
        ...terminalState(session),
        'ok': false,
        'code': 'terminal_connecting',
        'error': '终端仍在连接，请继续读取屏幕观察认证或提示符状态。',
        'retriable': true,
      };
    }
    return terminalState(session, lines: 40);
  }

  /// 列出本会话的终端或读取其中一个会话的屏幕。
  Map<String, dynamic> read({
    required String action,
    String sessionId = '',
    String spaceId = '',
    required String conversationId,
    int count = 40,
    int offset = 0,
    int? since,
  }) {
    if (action == 'list') {
      return <String, dynamic>{
        'ok': true,
        'terminals': <Map<String, dynamic>>[
          for (final TerminalSession session in ownedSessions(
            spaceId,
            conversationId,
          ))
            <String, dynamic>{
              ...terminalSummary(session),
              'started_at': session.startedAtMs,
            },
        ],
      };
    }
    final TerminalSession? session = ownedSession(
      sessionId,
      spaceId,
      conversationId,
    );
    if (session == null) {
      return _error('session_not_found', '没有找到该客户端持有的 SSH 会话。');
    }
    final Map<String, dynamic> result = terminalState(
      session,
      lines: count.clamp(1, 200),
      offset: offset.clamp(0, 100000),
      since: since,
    );
    if (session.agentControlled) session.touchActivity();
    return result;
  }

  /// 向持有的会话串行发送输入，并在 500ms 后回读屏幕。
  Future<Map<String, dynamic>> send({
    required String sessionId,
    required String text,
    bool submit = true,
    String spaceId = '',
    required String conversationId,
    int count = 40,
    int? since,
    bool Function()? allowed,
  }) async {
    final TerminalSession? session = ownedSession(
      sessionId,
      spaceId,
      conversationId,
    );
    if (session == null) {
      return <String, dynamic>{
        ..._error('session_not_found', '没有找到该客户端持有的 SSH 会话。'),
        'input_sent': false,
      };
    }
    if (text.isEmpty) {
      return <String, dynamic>{
        ..._error('invalid_arguments', 'text 不能为空。'),
        'input_sent': false,
      };
    }
    if (session.userControlled) {
      return <String, dynamic>{
        ..._error('user_controlled', '该终端已由用户接管，外部客户端仅可查看。暂停相关操作，等用户指示。'),
        'session_id': session.id,
        'user_controlled': true,
        'can_send': false,
        'input_sent': false,
      };
    }
    return session.queueAgentSend((int sequence, StringBuffer output) async {
      if (allowed?.call() == false) {
        return <String, dynamic>{
          ..._error('feature_disabled', '操作已取消或不再允许输入。'),
          'input_sent': false,
          'command_sequence': sequence,
        };
      }
      final Map<String, dynamic>? changed = controlChangeAfterWait(
        session,
        spaceId,
        conversationId,
      );
      if (changed != null) {
        return <String, dynamic>{
          ...changed,
          ..._error('user_controlled', '终端已关闭或由用户接管，输入未发送。'),
          'input_sent': false,
          'command_sequence': sequence,
        };
      }
      final int? cursor = since ?? session.lastScreenCursor;
      final TerminalInputResult result = session.sendAgentInput(
        submit ? '$text\r' : text,
      );
      if (result != TerminalInputResult.sent) {
        final bool partial = result == TerminalInputResult.partial;
        return <String, dynamic>{
          ...terminalSummary(session),
          ..._error(
            'input_rejected',
            partial
                ? '终端只收到部分输入，请先检查屏幕和输入行，不要直接重发。'
                : '终端未接收输入（${session.statusLabel}），请先读取最新状态。',
          ),
          'input_sent': false,
          if (partial) 'input_partial': true,
          'command_sequence': sequence,
          'command_status': 'unknown',
        };
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final Map<String, dynamic>? change = controlChangeAfterWait(
        session,
        spaceId,
        conversationId,
      );
      return <String, dynamic>{
        'ok': true,
        'input_sent': true,
        'command_sequence': sequence,
        'command_status': 'unknown',
        if (change != null)
          ...change
        else ...<String, dynamic>{
          ...terminalState(session, lines: count.clamp(1, 200), since: cursor),
          if (output.isNotEmpty) 'raw_output': output.toString(),
        },
      };
    });
  }

  /// 关闭持有的会话；用户已接管时只断开 AI 关联，保留用户终端。
  Future<Map<String, dynamic>> close({
    required String sessionId,
    String spaceId = '',
    required String conversationId,
  }) async {
    final TerminalSession? session = ownedSession(
      sessionId,
      spaceId,
      conversationId,
    );
    if (session == null) {
      return _error('session_not_found', '没有找到该客户端持有的 SSH 会话。');
    }
    final String id = session.id;
    if (session.userControlled) {
      sessions.releaseToUser(id);
      return <String, dynamic>{
        'ok': true,
        'session_id': id,
        'closed': false,
        'released_to_user': true,
      };
    }
    await sessions.close(id, reason: TerminalEndReason.closedByAgent);
    return <String, dynamic>{'ok': true, 'session_id': id, 'closed': true};
  }

  static Map<String, dynamic> _error(
    String code,
    String message, {
    bool retriable = false,
  }) => <String, dynamic>{
    'ok': false,
    'code': code,
    'error': message,
    'retriable': retriable,
  };
}
