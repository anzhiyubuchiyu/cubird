import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../terminal/ssh_hosts.dart';
import 'remote_mcp_settings.dart';
import 'remote_mcp_types.dart';
import 'ssh_remote_file_service.dart';
import 'ssh_terminal_service.dart';

/// 桌面端内置的本地 Streamable HTTP MCP Server。
///
/// 只绑定 `127.0.0.1`，每个请求都校验 Bearer Token、`Host` 与 `Origin`。
/// 业务动作全部委托给共享的 SSH 服务层；本类不持有任何凭据。
class RemoteMcpServer {
  RemoteMcpServer({
    required this.port,
    required this.settings,
    required this.authenticate,
    required this.terminalService,
    required this.remoteFileService,
    required this.confirm,
    required this.audit,
    this.hostAllowed,
  });

  final int port;
  final RemoteMcpSettings Function() settings;

  /// 用 Bearer Token 换取客户端身份；无效时返回 null。
  final Future<RemoteMcpClient?> Function(String token) authenticate;

  final SshTerminalService terminalService;
  final SshRemoteFileService remoteFileService;
  final Future<bool> Function(RemoteMcpConfirmationRequest request) confirm;
  final void Function(RemoteMcpAuditEntry entry) audit;

  /// 主机配置仍允许外部访问；在传输过程中用于立即中止已撤权的主机。
  final bool Function(String hostId)? hostAllowed;

  HttpServer? _server;
  final Set<String> _sessions = <String>{};
  int _sessionSequence = 0;

  bool get running => _server != null;

  Future<void> start() async {
    if (_server != null) return;
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server!.listen(_handle, onError: (Object _) {});
  }

  Future<void> stop() async {
    final HttpServer? server = _server;
    _server = null;
    _sessions.clear();
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final String? hostHeader = request.headers.value(HttpHeaders.hostHeader);
    if (!_validHost(hostHeader)) {
      await _writeText(request.response, HttpStatus.forbidden, 'invalid host');
      return;
    }
    if (!_validOrigin(request.headers.value('origin'))) {
      await _writeText(
        request.response,
        HttpStatus.forbidden,
        'invalid origin',
      );
      return;
    }
    if (request.uri.path != '/mcp') {
      await _writeText(request.response, HttpStatus.notFound, 'not found');
      return;
    }
    final String? authorization = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final String token = _bearerToken(authorization);
    final RemoteMcpClient? client = token.isEmpty
        ? null
        : await authenticate(token);
    if (client == null) {
      request.response.headers.set(HttpHeaders.wwwAuthenticateHeader, 'Bearer');
      await _writeJson(
        request.response,
        HttpStatus.unauthorized,
        <String, dynamic>{
          'jsonrpc': '2.0',
          'id': null,
          'error': <String, dynamic>{'code': -32001, 'message': 'unauthorized'},
        },
      );
      return;
    }
    if (!settings().enabled) {
      await _writeText(
        request.response,
        HttpStatus.serviceUnavailable,
        'feature_disabled',
      );
      return;
    }

    switch (request.method) {
      case 'POST':
        await _handlePost(request, client);
        return;
      case 'GET':
        request.response.headers.set(HttpHeaders.allowHeader, 'POST, DELETE');
        await _writeText(
          request.response,
          HttpStatus.methodNotAllowed,
          'SSE stream is not offered',
        );
        return;
      case 'DELETE':
        final String? sessionId = request.headers.value('Mcp-Session-Id');
        if (sessionId != null) _sessions.remove(sessionId);
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
        return;
      default:
        request.response.headers.set(
          HttpHeaders.allowHeader,
          'POST, GET, DELETE',
        );
        await _writeText(
          request.response,
          HttpStatus.methodNotAllowed,
          'method not allowed',
        );
    }
  }

  Future<void> _handlePost(HttpRequest request, RemoteMcpClient client) async {
    String body;
    try {
      body = await utf8.decoder.bind(request).join();
    } catch (_) {
      await _writeJson(
        request.response,
        HttpStatus.badRequest,
        _rpcError(null, -32700, 'Parse error'),
      );
      return;
    }
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {
      await _writeJson(
        request.response,
        HttpStatus.badRequest,
        _rpcError(null, -32700, 'Parse error'),
      );
      return;
    }
    if (decoded is! Map) {
      await _writeJson(
        request.response,
        HttpStatus.badRequest,
        _rpcError(null, -32600, 'Invalid Request'),
      );
      return;
    }
    final Map<String, dynamic> message = Map<String, dynamic>.from(decoded);
    final Object? id = message['id'];
    final String method = '${message['method'] ?? ''}';
    final bool notification = !message.containsKey('id');
    final String? sessionId = request.headers.value('Mcp-Session-Id');
    if (sessionId != null && !_sessions.contains(sessionId)) {
      await _writeJson(
        request.response,
        HttpStatus.notFound,
        _rpcError(id, -32000, 'Session not found'),
      );
      return;
    }

    if (notification) {
      // notifications/initialized 与取消通知不需要响应。
      request.response.statusCode = HttpStatus.accepted;
      await request.response.close();
      return;
    }

    switch (method) {
      case 'initialize':
        final String requested =
            '${(message['params'] as Map?)?['protocolVersion'] ?? '2025-06-18'}';
        const Set<String> supported = <String>{
          '2024-11-05',
          '2025-03-26',
          '2025-06-18',
        };
        final String protocol = supported.contains(requested)
            ? requested
            : '2025-06-18';
        final String session = 'cubird-mcp-${++_sessionSequence}';
        _sessions.add(session);
        request.response.headers.set('Mcp-Session-Id', session);
        await _writeJson(request.response, HttpStatus.ok, <String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, dynamic>{
            'protocolVersion': protocol,
            'capabilities': <String, dynamic>{'tools': <String, dynamic>{}},
            'serverInfo': <String, dynamic>{
              'name': 'cubird-remote',
              'title': 'Cubird 远程访问',
              'version': '1.0.0',
            },
            'instructions': _instructions,
          },
        });
        return;
      case 'ping':
        await _writeJson(request.response, HttpStatus.ok, <String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, dynamic>{},
        });
        return;
      case 'tools/list':
        await _writeJson(request.response, HttpStatus.ok, <String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, dynamic>{'tools': _toolDefinitions},
        });
        return;
      case 'tools/call':
        final Map<String, dynamic> params = message['params'] is Map
            ? Map<String, dynamic>.from(message['params'] as Map)
            : <String, dynamic>{};
        final String tool = '${params['name'] ?? ''}';
        final Map<String, dynamic> args = params['arguments'] is Map
            ? Map<String, dynamic>.from(params['arguments'] as Map)
            : <String, dynamic>{};
        final Map<String, dynamic> result = await _callTool(tool, args, client);
        await _writeJson(request.response, HttpStatus.ok, <String, dynamic>{
          'jsonrpc': '2.0',
          'id': id,
          'result': <String, dynamic>{
            'content': <Map<String, dynamic>>[
              <String, dynamic>{
                'type': 'text',
                'text': const JsonEncoder.withIndent('  ').convert(result),
              },
            ],
            'isError': result['ok'] != true,
          },
        });
        return;
      default:
        await _writeJson(
          request.response,
          HttpStatus.ok,
          _rpcError(id, -32601, 'Method not found: $method'),
        );
    }
  }

  Future<Map<String, dynamic>> _callTool(
    String tool,
    Map<String, dynamic> args,
    RemoteMcpClient client,
  ) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    final String action = tool == 'remote_file'
        ? '${args['action'] ?? ''}'
        : tool;
    final String hostId = '${args['hostId'] ?? args['host'] ?? ''}';
    final String path = '${args['remotePath'] ?? args['localPath'] ?? ''}';
    Map<String, dynamic> result;
    try {
      final RemoteMcpSettings current = settings();
      final RemoteMcpPolicy policy = _policyFor(tool, action, current);
      if (policy == RemoteMcpPolicy.deny) {
        throw const RemoteMcpToolException(
          'feature_disabled',
          '该能力已被 Cubird 的外部访问策略禁止。',
        );
      }
      if (policy == RemoteMcpPolicy.confirm) {
        bool accepted;
        try {
          accepted = await confirm(
            RemoteMcpConfirmationRequest(
              clientName: client.name,
              tool: tool,
              summary: await _confirmationSummary(tool, action, args),
            ),
          );
        } on TimeoutException {
          throw const RemoteMcpToolException(
            'confirmation_timeout',
            '等待用户确认超时，操作未执行。',
          );
        }
        if (!accepted) {
          throw const RemoteMcpToolException(
            'confirmation_denied',
            '用户拒绝了这次外部操作。',
          );
        }
      }
      result = await _dispatch(tool, args, client, current);
    } on RemoteMcpToolException catch (error) {
      result = error.toJson();
    } catch (error) {
      result = <String, dynamic>{
        'ok': false,
        'code': 'internal_error',
        'error': '$error',
        'retriable': true,
      };
    }
    stopwatch.stop();
    audit(
      RemoteMcpAuditEntry(
        atMs: DateTime.now().millisecondsSinceEpoch,
        clientName: client.name,
        tool: tool,
        action: action,
        resultCode:
            '${result['code'] ?? (result['ok'] == true ? 'ok' : 'error')}',
        durationMs: stopwatch.elapsedMilliseconds,
        hostId: hostId,
        path: path,
      ),
    );
    return result;
  }

  Future<Map<String, dynamic>> _dispatch(
    String tool,
    Map<String, dynamic> args,
    RemoteMcpClient client,
    RemoteMcpSettings current,
  ) async {
    const String externalSpace = 'external';
    final String conversationId = 'ext:${client.id}';
    switch (tool) {
      case 'ssh_list_hosts':
        return terminalService.listHosts();
      case 'ssh_open':
        return terminalService.open(
          host: '${args['host'] ?? ''}',
          spaceId: externalSpace,
          conversationId: conversationId,
          name: _sessionName(args['name']),
          externalClientName: client.name,
          requireTrust: true,
          allowed: () =>
              settings().enabled && settings().clientById(client.id) != null,
          readyTimeout: Duration.zero,
          allowStarting: true,
        );
      case 'ssh_read':
        final String action = '${args['action'] ?? 'screen'}';
        if (action != 'list' && action != 'screen') {
          throw const RemoteMcpToolException(
            'invalid_arguments',
            'action 必须是 list 或 screen。',
          );
        }
        return terminalService.read(
          action: action,
          sessionId: '${args['sessionId'] ?? ''}',
          spaceId: externalSpace,
          conversationId: conversationId,
          count: (args['count'] as num?)?.toInt() ?? 40,
          offset: (args['offset'] as num?)?.toInt() ?? 0,
          since: (args['since'] as num?)?.toInt(),
        );
      case 'ssh_send':
        return terminalService.send(
          sessionId: '${args['sessionId'] ?? ''}',
          text: '${args['text'] ?? ''}',
          submit: args['submit'] != false,
          spaceId: externalSpace,
          conversationId: conversationId,
          count: (args['count'] as num?)?.toInt() ?? 40,
          since: (args['since'] as num?)?.toInt(),
          allowed: () =>
              settings().enabled && settings().clientById(client.id) != null,
        );
      case 'ssh_close':
        return terminalService.close(
          sessionId: '${args['sessionId'] ?? ''}',
          spaceId: externalSpace,
          conversationId: conversationId,
        );
      case 'remote_file':
        final String action = '${args['action'] ?? ''}';
        if (!const <String>{'list', 'upload', 'download'}.contains(action)) {
          throw const RemoteMcpToolException(
            'invalid_arguments',
            'action 必须是 list、upload 或 download。',
          );
        }
        if (action != 'list') {
          final String localPath = '${args['localPath'] ?? ''}'.trim();
          if (localPath.isEmpty) {
            throw const RemoteMcpToolException(
              'invalid_arguments',
              'upload/download 需要 localPath。',
            );
          }
        }
        return remoteFileService.run(
          <String, dynamic>{
            'hostId': '${args['hostId'] ?? ''}',
            'action': action,
            'remotePath': '${args['remotePath'] ?? ''}',
            'localPath': '${args['localPath'] ?? ''}',
            'sha256': '${args['sha256'] ?? ''}',
            'offset': args['offset'],
            'count': args['count'],
          },
          workspace: '',
          restrictToWorkspace: false,
          requireTrust: true,
          allowed: () {
            final RemoteMcpSettings now = settings();
            return now.enabled &&
                now.clientById(client.id) != null &&
                (hostAllowed?.call('${args['hostId'] ?? ''}') ?? true);
          },
          sourceLabel: (SshHost host) =>
              '外部 · ${client.name} · ${host.displayName}',
        );
      default:
        throw RemoteMcpToolException('invalid_arguments', '未知工具：$tool');
    }
  }

  RemoteMcpPolicy _policyFor(
    String tool,
    String action,
    RemoteMcpSettings current,
  ) {
    if (tool == 'ssh_read' || tool == 'ssh_list_hosts') {
      return current.readPolicy;
    }
    if (tool == 'remote_file') {
      return action == 'list' ? current.readPolicy : current.transferPolicy;
    }
    return current.terminalPolicy;
  }

  /// 会话标题最长 60 个字符；超出部分截断，避免外部输入撑坏会话列表。
  static String _sessionName(Object? raw) {
    final String name = '${raw ?? ''}'.trim();
    final List<int> runes = name.runes.toList();
    if (runes.length <= 60) return name;
    return String.fromCharCodes(runes.take(60));
  }

  Future<String> _confirmationSummary(
    String tool,
    String action,
    Map<String, dynamic> args,
  ) async {
    Future<String> resolveHostLabel(String raw) async {
      final String wanted = raw.trim();
      if (wanted.isEmpty) return '';
      try {
        final SshHost? matched = terminalService.matchHost(
          await terminalService.loadHosts(),
          wanted,
        );
        if (matched != null) {
          return matched.displayName == matched.host
              ? matched.host
              : '${matched.displayName}（${matched.host}）';
        }
      } catch (_) {}
      return wanted;
    }

    if (tool == 'remote_file') {
      final String hostLabel = await resolveHostLabel('${args['hostId'] ?? ''}');
      final String remotePath = '${args['remotePath'] ?? ''}'.trim();
      final String localPath = '${args['localPath'] ?? ''}'.trim();
      final List<String> lines = <String>[
        if (hostLabel.isNotEmpty) '主机：$hostLabel',
        '操作：$action',
        if (remotePath.isNotEmpty) '远端路径：$remotePath',
        if (localPath.isNotEmpty) '本地路径：$localPath',
      ];
      return lines.join('\n');
    }
    if (tool == 'ssh_open') {
      final String hostLabel = await resolveHostLabel('${args['host'] ?? ''}');
      final String name = _sessionName(args['name']);
      return <String>[
        if (hostLabel.isNotEmpty) '主机：$hostLabel',
        if (name.isNotEmpty) '会话名称：$name',
      ].join('\n');
    }
    final String sessionId = '${args['sessionId'] ?? ''}'.trim();
    if (tool == 'ssh_send') {
      final String text = '${args['text'] ?? ''}';
      final bool submit = args['submit'] != false;
      return <String>[
        if (sessionId.isNotEmpty) '会话：$sessionId',
        '提交回车：${submit ? '是' : '否'}',
        '输入内容：\n$text',
      ].join('\n');
    }
    return sessionId.isEmpty ? action : '会话：$sessionId';
  }

  bool _validHost(String? header) {
    final String value = (header ?? '').trim().toLowerCase();
    return value == '127.0.0.1:$port' || value == 'localhost:$port';
  }

  bool _validOrigin(String? header) {
    final String value = (header ?? '').trim();
    if (value.isEmpty) return true;
    final Uri? origin = Uri.tryParse(value);
    if (origin == null || origin.scheme != 'http') return false;
    if (origin.host != '127.0.0.1' && origin.host != 'localhost') return false;
    return origin.hasPort && origin.port == port;
  }

  static String _bearerToken(String? header) {
    final String value = (header ?? '').trim();
    if (value.length <= 7) return '';
    if (value.substring(0, 7).toLowerCase() != 'bearer ') return '';
    return value.substring(7).trim();
  }

  static Map<String, dynamic> _rpcError(Object? id, int code, String message) =>
      <String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, dynamic>{'code': code, 'message': message},
      };

  static Future<void> _writeJson(
    HttpResponse response,
    int status,
    Object body,
  ) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  static Future<void> _writeText(
    HttpResponse response,
    int status,
    String body,
  ) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.text;
    response.write(body);
    await response.close();
  }

  static const String _instructions = '''
Cubird 已通过本地 MCP 暴露保存的 SSH 主机与派生 SFTP 能力。请遵守以下规则：
- 先调用 ssh_list_hosts 获取授权主机与 host.id。
- ssh_open 返回的 status 只代表 ssh.exe 进程状态；登录横幅、2FA 或交互提示仍须继续 ssh_read 观察。
- ssh_send 仅表示输入字节已写入，不代表命令完成；须结合 ssh_read 确认输出与提示符。
- 收到 user_controlled: true 或 can_send: false 时立即暂停操作，等待用户指示。
- 禁止替用户输入密码、验证码或私钥口令；遇到 host_not_trusted 时提醒用户在 Cubird 中核验指纹。
- remote_file 的 upload/download 仅创建新文件、不覆盖已有文件，localPath 使用本地绝对文件路径。
''';

  static const List<Map<String, dynamic>> _toolDefinitions =
      <Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'ssh_list_hosts',
          'description': '列出已开启「允许 AI 访问」的 SSH 主机（含指纹信任状态）。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{},
          },
          'annotations': <String, dynamic>{'readOnlyHint': true},
        },
        <String, dynamic>{
          'name': 'ssh_open',
          'description':
              '按主机 id、名称或地址建立交互式 SSH 终端。status 只代表 ssh.exe 进程状态，'
              '登录横幅、2FA 或交互提示仍需继续 ssh_read 观察。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'host': <String, dynamic>{
                'type': 'string',
                'description': 'ssh_list_hosts 返回的 id、名称或地址',
              },
              'name': <String, dynamic>{
                'type': 'string',
                'description': '会话标题，最长 60 字符',
              },
            },
            'required': <String>['host'],
          },
        },
        <String, dynamic>{
          'name': 'ssh_read',
          'description': 'list 列出本客户端持有的 SSH 会话；screen 增量读取屏幕。传入上次的 screen_cursor 作为 since 只读新增行。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'action': <String, dynamic>{
                'type': 'string',
                'enum': <String>['list', 'screen'],
                'default': 'screen',
              },
              'sessionId': <String, dynamic>{'type': 'string'},
              'since': <String, dynamic>{'type': 'integer', 'minimum': 0},
              'offset': <String, dynamic>{
                'type': 'integer',
                'minimum': 0,
                'default': 0,
              },
              'count': <String, dynamic>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 200,
                'default': 40,
              },
            },
          },
        },
        <String, dynamic>{
          'name': 'ssh_send',
          'description':
              '向指定 SSH 会话串行发送输入并 500ms 回读。只确认输入已写入，不代表命令完成；用户接管后拒绝写入。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'sessionId': <String, dynamic>{'type': 'string'},
              'text': <String, dynamic>{'type': 'string'},
              'submit': <String, dynamic>{'type': 'boolean', 'default': true},
              'count': <String, dynamic>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 200,
                'default': 40,
              },
              'since': <String, dynamic>{'type': 'integer', 'minimum': 0},
            },
            'required': <String>['sessionId', 'text'],
          },
        },
        <String, dynamic>{
          'name': 'ssh_close',
          'description': '关闭 AI 控制的 SSH 会话；用户已接管时仅断开 AI 关联，保留用户终端。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'sessionId': <String, dynamic>{'type': 'string'},
            },
            'required': <String>['sessionId'],
          },
        },
        <String, dynamic>{
          'name': 'remote_file',
          'description':
              '对 SSH 派生 SFTP 执行 list、upload、download。上传下载仅创建新文件、不覆盖已有文件；'
              '下载可选 sha256 校验，校验失败会删除新创建的本地文件。',
          'inputSchema': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'hostId': <String, dynamic>{'type': 'string'},
              'action': <String, dynamic>{
                'type': 'string',
                'enum': <String>['list', 'upload', 'download'],
              },
              'remotePath': <String, dynamic>{'type': 'string'},
              'localPath': <String, dynamic>{
                'type': 'string',
                'description': '本地绝对文件路径',
              },
              'sha256': <String, dynamic>{'type': 'string'},
              'offset': <String, dynamic>{'type': 'integer', 'minimum': 0},
              'count': <String, dynamic>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 200,
                'default': 100,
              },
            },
            'required': <String>['hostId', 'action'],
          },
        },
      ];
}
