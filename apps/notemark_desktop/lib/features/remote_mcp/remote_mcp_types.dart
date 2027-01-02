import 'package:flutter/foundation.dart';

/// 外部 MCP 工具失败：携带稳定错误码、可读消息与是否可重试。
class RemoteMcpToolException implements Exception {
  const RemoteMcpToolException(
    this.code,
    this.message, {
    this.retriable = false,
  });

  final String code;
  final String message;
  final bool retriable;

  @override
  String toString() => message;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': false,
    'code': code,
    'error': message,
    'retriable': retriable,
  };
}

/// 需要用户确认的一次外部调用。
@immutable
class RemoteMcpConfirmationRequest {
  const RemoteMcpConfirmationRequest({
    required this.clientName,
    required this.tool,
    required this.summary,
  });

  final String clientName;
  final String tool;
  final String summary;
}

/// 一次外部工具调用的审计记录；不保存 `ssh_send` 的输入正文。
@immutable
class RemoteMcpAuditEntry {
  const RemoteMcpAuditEntry({
    required this.atMs,
    required this.clientName,
    required this.tool,
    required this.action,
    required this.resultCode,
    required this.durationMs,
    this.hostId = '',
    this.path = '',
  });

  final int atMs;
  final String clientName;
  final String tool;
  final String action;
  final String resultCode;
  final int durationMs;
  final String hostId;
  final String path;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'at_ms': atMs,
    'client': clientName,
    'tool': tool,
    'action': action,
    'result_code': resultCode,
    'duration_ms': durationMs,
    if (hostId.isNotEmpty) 'host_id': hostId,
    if (path.isNotEmpty) 'path': path,
  };
}
