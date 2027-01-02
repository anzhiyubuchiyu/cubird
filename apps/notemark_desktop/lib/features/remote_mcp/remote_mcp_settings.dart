import 'package:flutter/foundation.dart';
import 'package:notemark_core/notemark_core.dart';

/// 外部客户端调用某类能力时的策略。
enum RemoteMcpPolicy {
  allow('allow', '允许'),
  confirm('confirm', '弹窗确认'),
  deny('deny', '禁止');

  const RemoteMcpPolicy(this.wireName, this.label);

  final String wireName;
  final String label;

  static RemoteMcpPolicy fromWire(
    Object? value, {
    required RemoteMcpPolicy fallback,
  }) {
    for (final RemoteMcpPolicy policy in values) {
      if (policy.wireName == value) return policy;
    }
    return fallback;
  }
}

/// 一个已登记的外部 MCP 客户端；Token 单独存放在系统安全存储。
@immutable
class RemoteMcpClient {
  const RemoteMcpClient({
    required this.id,
    required this.name,
    required this.createdMs,
  });

  final String id;
  final String name;
  final int createdMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'createdMs': createdMs,
  };

  factory RemoteMcpClient.fromJson(Map<String, dynamic> json) =>
      RemoteMcpClient(
        id: '${json['id'] ?? ''}'.trim(),
        name: '${json['name'] ?? ''}'.trim(),
        createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
      );
}

/// 外部远程访问设置。
///
/// 全部设置落在 [AppSettings.extra] 的 `remoteMcp` 键下；客户端 Token 不写入
/// 设置库，按客户端 ID 存在系统安全存储。
@immutable
class RemoteMcpSettings {
  const RemoteMcpSettings({
    this.enabled = false,
    this.port = defaultPort,
    this.readPolicy = RemoteMcpPolicy.allow,
    this.terminalPolicy = RemoteMcpPolicy.allow,
    this.transferPolicy = RemoteMcpPolicy.allow,
    this.clients = const <RemoteMcpClient>[],
  });

  static const String extraKey = 'remoteMcp';
  static const int defaultPort = 17321;
  static const int minPort = 1024;
  static const int maxPort = 65535;
  static const String tokenKeyPrefix = 'notemark.remote-mcp.token.';
  static const int auditLimit = 200;

  final bool enabled;
  final int port;

  /// 只读能力：`ssh_read` 与 `remote_file(list)`。
  final RemoteMcpPolicy readPolicy;

  /// SSH 交互：`ssh_open`、`ssh_send`、`ssh_close`。
  final RemoteMcpPolicy terminalPolicy;

  /// SFTP 上传下载：`remote_file(upload)`、`remote_file(download)`。
  final RemoteMcpPolicy transferPolicy;

  final List<RemoteMcpClient> clients;

  RemoteMcpSettings copyWith({
    bool? enabled,
    int? port,
    RemoteMcpPolicy? readPolicy,
    RemoteMcpPolicy? terminalPolicy,
    RemoteMcpPolicy? transferPolicy,
    List<RemoteMcpClient>? clients,
  }) {
    return RemoteMcpSettings(
      enabled: enabled ?? this.enabled,
      port: port ?? this.port,
      readPolicy: readPolicy ?? this.readPolicy,
      terminalPolicy: terminalPolicy ?? this.terminalPolicy,
      transferPolicy: transferPolicy ?? this.transferPolicy,
      clients: clients ?? this.clients,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'enabled': enabled,
    'port': port,
    'policies': <String, dynamic>{
      'read': readPolicy.wireName,
      'terminal': terminalPolicy.wireName,
      'transfer': transferPolicy.wireName,
    },
    'clients': <Map<String, dynamic>>[
      for (final client in clients) client.toJson(),
    ],
  };

  factory RemoteMcpSettings.fromJson(Map<String, dynamic> json) {
    final Object? policies = json['policies'];
    final Map<String, dynamic> policyMap = policies is Map
        ? Map<String, dynamic>.from(policies)
        : const <String, dynamic>{};
    final Object? rawPort = json['port'];
    final int port = rawPort is num
        ? rawPort.toInt()
        : int.tryParse('$rawPort') ?? defaultPort;
    return RemoteMcpSettings(
      enabled: json['enabled'] == true,
      port: port.clamp(minPort, maxPort),
      readPolicy: RemoteMcpPolicy.fromWire(
        policyMap['read'],
        fallback: RemoteMcpPolicy.allow,
      ),
      terminalPolicy: RemoteMcpPolicy.fromWire(
        policyMap['terminal'],
        fallback: RemoteMcpPolicy.allow,
      ),
      transferPolicy: RemoteMcpPolicy.fromWire(
        policyMap['transfer'],
        fallback: RemoteMcpPolicy.allow,
      ),
      clients:
          <RemoteMcpClient>[
            if (json['clients'] is List)
              for (final Object? item in json['clients'] as List)
                if (item is Map)
                  RemoteMcpClient.fromJson(Map<String, dynamic>.from(item)),
          ].where((RemoteMcpClient client) {
            return client.id.isNotEmpty && client.name.isNotEmpty;
          }).toList(),
    );
  }

  /// 从全局设置的 `extra` 读取；没有配置时使用默认值。
  factory RemoteMcpSettings.fromAppSettings(AppSettings settings) {
    final Object? raw = settings.extra[extraKey];
    if (raw is Map) {
      return RemoteMcpSettings.fromJson(Map<String, dynamic>.from(raw));
    }
    return const RemoteMcpSettings();
  }

  static Map<String, dynamic> writeInto(
    AppSettings settings,
    RemoteMcpSettings value,
  ) {
    final Map<String, dynamic> extra = Map<String, dynamic>.of(settings.extra);
    extra[extraKey] = value.toJson();
    return extra;
  }

  RemoteMcpClient? clientById(String id) {
    for (final RemoteMcpClient client in clients) {
      if (client.id == id) return client;
    }
    return null;
  }
}
