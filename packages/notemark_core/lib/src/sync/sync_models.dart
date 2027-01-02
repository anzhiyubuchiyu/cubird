import 'package:meta/meta.dart';

import '../errors/app_failure.dart';

/// 同步服务端协议类型。
enum SyncServerKind {
  cubirdServer('cubird-server'),
  s3('s3'),
  webdav('webdav'),
  sftp('sftp');

  const SyncServerKind(this.wireName);

  final String wireName;

  static SyncServerKind fromWire(String? value) {
    for (final SyncServerKind kind in SyncServerKind.values) {
      if (kind.wireName == value) return kind;
    }
    return SyncServerKind.cubirdServer;
  }

  /// 是否为支持真流式推送的专用同步服务端。
  bool get isDedicatedServer => this == SyncServerKind.cubirdServer;
}

/// 同步作用域：空间级或全局级。
enum SyncScopeKind {
  space('space'),
  global('global');

  const SyncScopeKind(this.wireName);

  final String wireName;

  static SyncScopeKind fromWire(String? value) =>
      value == global.wireName ? SyncScopeKind.global : SyncScopeKind.space;
}

/// 可独立开关的同步数据域。
enum SyncDomain {
  // 空间级
  knowledge('knowledge', SyncScopeKind.space, '知识库与笔记'),
  todos('todos', SyncScopeKind.space, '待办'),
  attachments('attachments', SyncScopeKind.space, '附件'),
  memories('memories', SyncScopeKind.space, 'AI 长期记忆'),
  learning('learning', SyncScopeKind.space, '学习记录'),
  // 全局级
  appSettings('app-settings', SyncScopeKind.global, '外观与字体'),
  aiConfig('ai-config', SyncScopeKind.global, 'AI 偏好与技能'),
  piGlobalConfig('pi-global-config', SyncScopeKind.global, 'Pi 全局配置'),
  spaceRegistry('space-registry', SyncScopeKind.global, '空间列表'),
  aiCredentials('ai-credentials', SyncScopeKind.global, 'AI 密钥与 OAuth'),
  remoteCredentials('remote-credentials', SyncScopeKind.global, 'SSH 与远程连接');

  const SyncDomain(this.wireName, this.scope, this.label);

  final String wireName;
  final SyncScopeKind scope;
  final String label;

  /// 是否属于高敏感凭据域（默认关闭，需二次确认）。
  bool get isSensitive =>
      this == SyncDomain.aiCredentials || this == SyncDomain.remoteCredentials;

  static const Set<SyncDomain> defaultSpaceDomains = <SyncDomain>{
    SyncDomain.knowledge,
    SyncDomain.todos,
    SyncDomain.attachments,
    SyncDomain.memories,
    SyncDomain.learning,
  };

  static const Set<SyncDomain> defaultGlobalDomains = <SyncDomain>{
    SyncDomain.appSettings,
    SyncDomain.aiConfig,
    SyncDomain.spaceRegistry,
  };

  static SyncDomain? tryFromWire(String? value) {
    for (final SyncDomain domain in SyncDomain.values) {
      if (domain.wireName == value) return domain;
    }
    return null;
  }
}

/// 同步调度模式。
enum SyncMode {
  /// 非流式：仅手动触发或显式检查差异后提交。
  manual('manual', '手动'),

  /// 准实时：对象或文件存储基于 ETag 的定时低频轮询。
  polling('polling', '定时检查'),

  /// 真流式：专用服务端通过 WebSocket 推送游标并防抖推送本地变更。
  streaming('streaming', '实时');

  const SyncMode(this.wireName, this.label);

  final String wireName;
  final String label;

  static SyncMode fromWire(String? value) {
    for (final SyncMode mode in SyncMode.values) {
      if (mode.wireName == value) return mode;
    }
    return SyncMode.manual;
  }
}

/// 正文/记忆页面等可复制内容的默认冲突策略。
enum SyncConflictPolicy {
  keepCopy('keep-copy', '另存为冲突副本'),
  preferLocal('prefer-local', '保留本地'),
  preferRemote('prefer-remote', '采用远端');

  const SyncConflictPolicy(this.wireName, this.label);

  final String wireName;
  final String label;

  static SyncConflictPolicy fromWire(String? value) {
    for (final SyncConflictPolicy policy in SyncConflictPolicy.values) {
      if (policy.wireName == value) return policy;
    }
    return SyncConflictPolicy.keepCopy;
  }
}

/// 服务端能力声明：决定设置界面可用模式与限流策略。
@immutable
class SyncServerCapabilities {
  const SyncServerCapabilities({
    required this.supportsManual,
    required this.supportsPolling,
    required this.supportsRealtimeStream,
    required this.supportsOptimisticLock,
    required this.minPollIntervalSeconds,
    this.maxRequestBodyBytes,
    this.maxOpBytes,
    this.rateLimitHint,
  });

  final bool supportsManual;
  final bool supportsPolling;
  final bool supportsRealtimeStream;
  final bool supportsOptimisticLock;
  final int minPollIntervalSeconds;
  final int? maxRequestBodyBytes;
  final int? maxOpBytes;
  final String? rateLimitHint;

  bool supportsMode(SyncMode mode) => switch (mode) {
    SyncMode.manual => supportsManual,
    SyncMode.polling => supportsPolling,
    SyncMode.streaming => supportsRealtimeStream,
  };

  /// 按能力约束降级模式，避免将网盘配置为真流式。
  SyncMode resolveMode(SyncMode requested) {
    if (supportsMode(requested)) return requested;
    if (requested == SyncMode.streaming && supportsPolling) {
      return SyncMode.polling;
    }
    return SyncMode.manual;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'supportsManual': supportsManual,
    'supportsPolling': supportsPolling,
    'supportsRealtimeStream': supportsRealtimeStream,
    'supportsOptimisticLock': supportsOptimisticLock,
    'minPollIntervalSeconds': minPollIntervalSeconds,
    'maxRequestBodyBytes': maxRequestBodyBytes,
    'maxOpBytes': maxOpBytes,
    'rateLimitHint': rateLimitHint,
  };

  factory SyncServerCapabilities.fromJson(Map<String, dynamic> json) =>
      SyncServerCapabilities(
        supportsManual: json['supportsManual'] != false,
        supportsPolling: json['supportsPolling'] == true,
        supportsRealtimeStream: json['supportsRealtimeStream'] == true,
        supportsOptimisticLock: json['supportsOptimisticLock'] != false,
        minPollIntervalSeconds:
            (json['minPollIntervalSeconds'] as num?)?.toInt() ?? 30,
        maxRequestBodyBytes: (json['maxRequestBodyBytes'] as num?)?.toInt(),
        maxOpBytes: (json['maxOpBytes'] as num?)?.toInt(),
        rateLimitHint: json['rateLimitHint'] as String?,
      );

  /// B 类：Cloudflare Workers + SQLite Durable Objects + R2。
  static const SyncServerCapabilities cubirdServer = SyncServerCapabilities(
    supportsManual: true,
    supportsPolling: true,
    supportsRealtimeStream: true,
    supportsOptimisticLock: true,
    minPollIntervalSeconds: 15,
    maxRequestBodyBytes: 90 * 1024 * 1024,
    maxOpBytes: 4 * 1024 * 1024,
  );

  /// A 类：S3 兼容对象存储（R2 / 七牛 / B2 / Garage / RustFS / SeaweedFS）。
  static const SyncServerCapabilities s3 = SyncServerCapabilities(
    supportsManual: true,
    supportsPolling: true,
    supportsRealtimeStream: false,
    supportsOptimisticLock: true,
    minPollIntervalSeconds: 30,
  );

  /// A 类：通用 WebDAV（InfiniCLOUD / Nextcloud / SFTPGo）。
  static const SyncServerCapabilities webdav = SyncServerCapabilities(
    supportsManual: true,
    supportsPolling: true,
    supportsRealtimeStream: false,
    supportsOptimisticLock: true,
    minPollIntervalSeconds: 300,
    rateLimitHint: '建议手动同步或保持 ≥5 分钟间隔',
  );

  /// A 类：坚果云 WebDAV（受 600 次/30 分钟限制，禁用自动轮询）。
  static const SyncServerCapabilities webdavNutstore = SyncServerCapabilities(
    supportsManual: true,
    supportsPolling: false,
    supportsRealtimeStream: false,
    supportsOptimisticLock: true,
    minPollIntervalSeconds: 300,
    rateLimitHint: '坚果云免费版限制每 30 分钟 ≤600 次请求，仅支持手动同步',
  );

  /// A 类：SFTP 存储（复用 SSH / SFTP 客户端）。
  static const SyncServerCapabilities sftp = SyncServerCapabilities(
    supportsManual: true,
    supportsPolling: true,
    supportsRealtimeStream: false,
    supportsOptimisticLock: true,
    minPollIntervalSeconds: 30,
  );

  static SyncServerCapabilities defaultsFor(
    SyncServerKind kind, {
    String? endpoint,
  }) => switch (kind) {
    SyncServerKind.cubirdServer => cubirdServer,
    SyncServerKind.s3 => s3,
    SyncServerKind.webdav =>
      endpoint != null && endpoint.toLowerCase().contains('jianguoyun.com')
          ? webdavNutstore
          : webdav,
    SyncServerKind.sftp => sftp,
  };
}

/// 同步服务端档案（不含密码、Token、Secret Key 等敏感凭据）。
@immutable
class SyncServerProfile {
  const SyncServerProfile({
    required this.id,
    required this.name,
    required this.kind,
    required this.endpoint,
    required this.capabilities,
    this.options = const <String, dynamic>{},
    this.createdMs = 0,
    this.updatedMs = 0,
  });

  final String id;
  final String name;
  final SyncServerKind kind;
  final String endpoint;
  final SyncServerCapabilities capabilities;
  final Map<String, dynamic> options;
  final int createdMs;
  final int updatedMs;

  SyncServerProfile copyWith({
    String? name,
    SyncServerKind? kind,
    String? endpoint,
    SyncServerCapabilities? capabilities,
    Map<String, dynamic>? options,
    int? updatedMs,
  }) => SyncServerProfile(
    id: id,
    name: name ?? this.name,
    kind: kind ?? this.kind,
    endpoint: endpoint ?? this.endpoint,
    capabilities: capabilities ?? this.capabilities,
    options: options ?? this.options,
    createdMs: createdMs,
    updatedMs: updatedMs ?? this.updatedMs,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'kind': kind.wireName,
    'endpoint': endpoint,
    'capabilities': capabilities.toJson(),
    'options': options,
    'createdMs': createdMs,
    'updatedMs': updatedMs,
  };

  factory SyncServerProfile.fromJson(Map<String, dynamic> json) {
    final SyncServerKind kind = SyncServerKind.fromWire(json['kind'] as String?);
    final String endpoint = '${json['endpoint'] ?? ''}';
    final Object? capsRaw = json['capabilities'];
    return SyncServerProfile(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      kind: kind,
      endpoint: endpoint,
      capabilities: capsRaw is Map
          ? SyncServerCapabilities.fromJson(Map<String, dynamic>.from(capsRaw))
          : SyncServerCapabilities.defaultsFor(kind, endpoint: endpoint),
      options: json['options'] is Map
          ? Map<String, dynamic>.from(json['options'] as Map)
          : const <String, dynamic>{},
      createdMs: (json['createdMs'] as num?)?.toInt() ?? 0,
      updatedMs: (json['updatedMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 单个本地空间与远端逻辑空间的同步绑定。
@immutable
class SyncSpaceBinding {
  const SyncSpaceBinding({
    required this.localSpaceId,
    required this.serverId,
    required this.syncSpaceId,
    this.mode = SyncMode.manual,
    this.enabledDomains = SyncDomain.defaultSpaceDomains,
    this.pollIntervalSeconds = 60,
    this.debounceMs = 2000,
    this.autoSaveDraftForStreaming = false,
    this.bodyConflictPolicy = SyncConflictPolicy.keepCopy,
    this.enabled = true,
  });

  final String localSpaceId;
  final String serverId;
  final String syncSpaceId;
  final SyncMode mode;
  final Set<SyncDomain> enabledDomains;
  final int pollIntervalSeconds;
  final int debounceMs;
  final bool autoSaveDraftForStreaming;
  final SyncConflictPolicy bodyConflictPolicy;
  final bool enabled;

  SyncSpaceBinding copyWith({
    String? serverId,
    String? syncSpaceId,
    SyncMode? mode,
    Set<SyncDomain>? enabledDomains,
    int? pollIntervalSeconds,
    int? debounceMs,
    bool? autoSaveDraftForStreaming,
    SyncConflictPolicy? bodyConflictPolicy,
    bool? enabled,
  }) => SyncSpaceBinding(
    localSpaceId: localSpaceId,
    serverId: serverId ?? this.serverId,
    syncSpaceId: syncSpaceId ?? this.syncSpaceId,
    mode: mode ?? this.mode,
    enabledDomains: enabledDomains ?? this.enabledDomains,
    pollIntervalSeconds: pollIntervalSeconds ?? this.pollIntervalSeconds,
    debounceMs: debounceMs ?? this.debounceMs,
    autoSaveDraftForStreaming:
        autoSaveDraftForStreaming ?? this.autoSaveDraftForStreaming,
    bodyConflictPolicy: bodyConflictPolicy ?? this.bodyConflictPolicy,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'localSpaceId': localSpaceId,
    'serverId': serverId,
    'syncSpaceId': syncSpaceId,
    'mode': mode.wireName,
    'enabledDomains': enabledDomains
        .where((SyncDomain d) => d.scope == SyncScopeKind.space)
        .map((SyncDomain d) => d.wireName)
        .toList(),
    'pollIntervalSeconds': pollIntervalSeconds,
    'debounceMs': debounceMs,
    'autoSaveDraftForStreaming': autoSaveDraftForStreaming,
    'bodyConflictPolicy': bodyConflictPolicy.wireName,
    'enabled': enabled,
  };

  factory SyncSpaceBinding.fromJson(Map<String, dynamic> json) {
    final Set<SyncDomain> domains = _parseDomains(
      json['enabledDomains'],
      scope: SyncScopeKind.space,
      fallback: SyncDomain.defaultSpaceDomains,
    );
    return SyncSpaceBinding(
      localSpaceId: '${json['localSpaceId'] ?? ''}',
      serverId: '${json['serverId'] ?? ''}',
      syncSpaceId: '${json['syncSpaceId'] ?? ''}',
      mode: SyncMode.fromWire(json['mode'] as String?),
      enabledDomains: domains,
      pollIntervalSeconds: (json['pollIntervalSeconds'] as num?)?.toInt() ?? 60,
      debounceMs: (json['debounceMs'] as num?)?.toInt() ?? 2000,
      autoSaveDraftForStreaming: json['autoSaveDraftForStreaming'] == true,
      bodyConflictPolicy: SyncConflictPolicy.fromWire(
        json['bodyConflictPolicy'] as String?,
      ),
      enabled: json['enabled'] != false,
    );
  }
}

/// 跨空间共享的全局级同步绑定。
@immutable
class SyncGlobalBinding {
  const SyncGlobalBinding({
    required this.serverId,
    required this.globalScopeId,
    this.mode = SyncMode.manual,
    this.enabledDomains = SyncDomain.defaultGlobalDomains,
    this.pollIntervalSeconds = 120,
    this.debounceMs = 2000,
    this.syncHostLocalPrefs = false,
    this.enabled = false,
  });

  final String serverId;
  final String globalScopeId;
  final SyncMode mode;
  final Set<SyncDomain> enabledDomains;
  final int pollIntervalSeconds;
  final int debounceMs;
  final bool syncHostLocalPrefs;
  final bool enabled;

  SyncGlobalBinding copyWith({
    String? serverId,
    String? globalScopeId,
    SyncMode? mode,
    Set<SyncDomain>? enabledDomains,
    int? pollIntervalSeconds,
    int? debounceMs,
    bool? syncHostLocalPrefs,
    bool? enabled,
  }) => SyncGlobalBinding(
    serverId: serverId ?? this.serverId,
    globalScopeId: globalScopeId ?? this.globalScopeId,
    mode: mode ?? this.mode,
    enabledDomains: enabledDomains ?? this.enabledDomains,
    pollIntervalSeconds: pollIntervalSeconds ?? this.pollIntervalSeconds,
    debounceMs: debounceMs ?? this.debounceMs,
    syncHostLocalPrefs: syncHostLocalPrefs ?? this.syncHostLocalPrefs,
    enabled: enabled ?? this.enabled,
  );

  Map<String, dynamic> toJson() => <String, dynamic>{
    'serverId': serverId,
    'globalScopeId': globalScopeId,
    'mode': mode.wireName,
    'enabledDomains': enabledDomains
        .where((SyncDomain d) => d.scope == SyncScopeKind.global)
        .map((SyncDomain d) => d.wireName)
        .toList(),
    'pollIntervalSeconds': pollIntervalSeconds,
    'debounceMs': debounceMs,
    'syncHostLocalPrefs': syncHostLocalPrefs,
    'enabled': enabled,
  };

  factory SyncGlobalBinding.fromJson(Map<String, dynamic> json) {
    final Set<SyncDomain> domains = _parseDomains(
      json['enabledDomains'],
      scope: SyncScopeKind.global,
      fallback: SyncDomain.defaultGlobalDomains,
    );
    return SyncGlobalBinding(
      serverId: '${json['serverId'] ?? ''}',
      globalScopeId: '${json['globalScopeId'] ?? ''}',
      mode: SyncMode.fromWire(json['mode'] as String?),
      enabledDomains: domains,
      pollIntervalSeconds:
          (json['pollIntervalSeconds'] as num?)?.toInt() ?? 120,
      debounceMs: (json['debounceMs'] as num?)?.toInt() ?? 2000,
      syncHostLocalPrefs: json['syncHostLocalPrefs'] == true,
      enabled: json['enabled'] == true,
    );
  }
}

Set<SyncDomain> _parseDomains(
  Object? raw, {
  required SyncScopeKind scope,
  required Set<SyncDomain> fallback,
}) {
  if (raw is! List) return fallback;
  final Set<SyncDomain> result = <SyncDomain>{};
  for (final Object? item in raw) {
    final SyncDomain? parsed = SyncDomain.tryFromWire(item?.toString());
    if (parsed != null && parsed.scope == scope) {
      result.add(parsed);
    }
  }
  return result;
}

/// 逻辑游标：B 类对应 serverSeq；A 类对应 commitId + etag。
@immutable
class SyncCursor {
  const SyncCursor({
    this.serverSeq = 0,
    this.commitId,
    this.etag,
  });

  static const SyncCursor initial = SyncCursor();

  final int serverSeq;
  final String? commitId;
  final String? etag;

  bool get isEmpty => serverSeq == 0 && commitId == null && etag == null;

  String get displayToken => commitId ?? '$serverSeq';

  Map<String, dynamic> toJson() => <String, dynamic>{
    'serverSeq': serverSeq,
    'commitId': commitId,
    'etag': etag,
  };

  factory SyncCursor.fromJson(Map<String, dynamic> json) => SyncCursor(
    serverSeq: (json['serverSeq'] as num?)?.toInt() ?? 0,
    commitId: json['commitId'] as String?,
    etag: json['etag'] as String?,
  );

  @override
  bool operator ==(Object other) =>
      other is SyncCursor &&
      other.serverSeq == serverSeq &&
      other.commitId == commitId &&
      other.etag == etag;

  @override
  int get hashCode => Object.hash(serverSeq, commitId, etag);
}

/// 加密后的变更操作信封（服务端零知识）。
@immutable
class SyncOpEnvelope {
  const SyncOpEnvelope({
    required this.clientOpId,
    required this.deviceId,
    required this.hlc,
    required this.cipherBytes,
    this.serverSeq,
    this.createdMs = 0,
  });

  final String clientOpId;
  final String deviceId;
  final String hlc;
  final List<int> cipherBytes;
  final int? serverSeq;
  final int createdMs;
}

class SyncPullResult {
  const SyncPullResult({
    required this.ops,
    required this.nextCursor,
    required this.hasMore,
  });

  final List<SyncOpEnvelope> ops;
  final SyncCursor nextCursor;
  final bool hasMore;
}

class SyncPushResult {
  const SyncPushResult({
    required this.cursor,
    required this.acceptedCount,
    required this.deduplicatedCount,
  });

  final SyncCursor cursor;
  final int acceptedCount;
  final int deduplicatedCount;
}

sealed class SyncRemoteEvent {
  const SyncRemoteEvent();
}

final class SyncCursorAdvancedEvent extends SyncRemoteEvent {
  const SyncCursorAdvancedEvent(this.cursor, {this.originDeviceId});

  final SyncCursor cursor;
  final String? originDeviceId;
}

final class SyncStreamStateEvent extends SyncRemoteEvent {
  const SyncStreamStateEvent(this.connected, {this.reason});

  final bool connected;
  final String? reason;
}

final class SyncHeartbeatEvent extends SyncRemoteEvent {
  const SyncHeartbeatEvent(this.serverTimeMs);

  final int serverTimeMs;
}

/// 同步冲突类型。
enum SyncConflictKind {
  updateUpdate('update_update', '双方同时修改'),
  deleteUpdate('delete_update', '本地删除 / 远端修改'),
  updateDelete('update_delete', '本地修改 / 远端删除'),
  uniqueKey('unique_key', '唯一键冲突'),
  dirtyEditor('dirty_editor', '文档有未保存编辑');

  const SyncConflictKind(this.wireName, this.label);

  final String wireName;
  final String label;

  static SyncConflictKind fromWire(String? value) {
    for (final SyncConflictKind kind in SyncConflictKind.values) {
      if (kind.wireName == value) return kind;
    }
    return SyncConflictKind.updateUpdate;
  }
}

/// 冲突记录。
@immutable
class SyncConflictRecord {
  const SyncConflictRecord({
    required this.id,
    required this.tableName,
    required this.rowKey,
    required this.kind,
    required this.localHlc,
    required this.remoteHlc,
    required this.createdMs,
    this.localPayload,
    this.remotePayload,
    this.resolvedMs,
  });

  final String id;
  final String tableName;
  final String rowKey;
  final SyncConflictKind kind;
  final String localHlc;
  final String remoteHlc;
  final String? localPayload;
  final String? remotePayload;
  final int createdMs;
  final int? resolvedMs;

  bool get isResolved => resolvedMs != null;
}

/// 冲突裁决选择。
enum SyncConflictResolution {
  keepLocal,
  useRemote,
  keepBothAsCopy,
}

/// 手动同步 Dry-run 预览摘要。
@immutable
class SyncPreview {
  const SyncPreview({
    required this.localPendingCount,
    required this.remoteOpCount,
    required this.plannedUploadBlobs,
    required this.plannedDownloadBlobs,
    required this.conflicts,
    required this.nextCursor,
  });

  final int localPendingCount;
  final int remoteOpCount;
  final int plannedUploadBlobs;
  final int plannedDownloadBlobs;
  final List<SyncConflictRecord> conflicts;
  final SyncCursor nextCursor;

  bool get hasChanges =>
      localPendingCount > 0 || remoteOpCount > 0 || conflicts.isNotEmpty;
}

/// 单次同步执行结果。
@immutable
class SyncResult {
  const SyncResult({
    required this.pulledOps,
    required this.appliedChanges,
    required this.pushedOps,
    required this.uploadedBlobs,
    required this.downloadedBlobs,
    required this.newConflicts,
    required this.cursor,
    this.backupPath,
    this.affectedTables = const <String>{},
    this.changedContentIds = const <String>{},
    this.changedTodoIds = const <String>{},
    this.changedMemoryIds = const <String>{},
  });

  final int pulledOps;
  final int appliedChanges;
  final int pushedOps;
  final int uploadedBlobs;
  final int downloadedBlobs;
  final int newConflicts;
  final SyncCursor cursor;
  final String? backupPath;
  final Set<String> affectedTables;
  final Set<String> changedContentIds;
  final Set<String> changedTodoIds;
  final Set<String> changedMemoryIds;
}

/// 调度器运行态。
enum SyncPhase {
  disabled('未启用'),
  manualIdle('手动就绪'),
  connecting('连接中'),
  connected('实时已连接'),
  syncing('正在同步'),
  backoff('重连中'),
  error('需要处理');

  const SyncPhase(this.label);

  final String label;
}

@immutable
class SyncStatusSnapshot {
  const SyncStatusSnapshot({
    this.phase = SyncPhase.disabled,
    this.mode = SyncMode.manual,
    this.pendingOutboxCount = 0,
    this.openConflictCount = 0,
    this.lastSyncMs,
    this.lastError,
  });

  final SyncPhase phase;
  final SyncMode mode;
  final int pendingOutboxCount;
  final int openConflictCount;
  final int? lastSyncMs;
  final String? lastError;

  SyncStatusSnapshot copyWith({
    SyncPhase? phase,
    SyncMode? mode,
    int? pendingOutboxCount,
    int? openConflictCount,
    int? lastSyncMs,
    String? lastError,
    bool clearError = false,
  }) => SyncStatusSnapshot(
    phase: phase ?? this.phase,
    mode: mode ?? this.mode,
    pendingOutboxCount: pendingOutboxCount ?? this.pendingOutboxCount,
    openConflictCount: openConflictCount ?? this.openConflictCount,
    lastSyncMs: lastSyncMs ?? this.lastSyncMs,
    lastError: clearError ? null : (lastError ?? this.lastError),
  );
}

/// 同步失败基类。
class SyncFailure extends AppFailure {
  const SyncFailure(super.code, super.message, {super.cause});
}

class SyncVersionConflict extends SyncFailure {
  const SyncVersionConflict({required this.expected, required this.actual})
      : super('sync_version_conflict', '远端版本已变化（期望 $expected，实际 $actual）');

  final String expected;
  final String actual;
}

class SyncAuthFailure extends SyncFailure {
  const SyncAuthFailure(String message, {super.cause})
      : super('sync_auth_failed', message);
}

class SyncCryptoFailure extends SyncFailure {
  const SyncCryptoFailure(String message, {super.cause})
      : super('sync_crypto_failed', message);
}

class SyncRateLimitedFailure extends SyncFailure {
  const SyncRateLimitedFailure({this.retryAfterSeconds})
      : super('sync_rate_limited', '同步服务端请求过于频繁，请稍后重试');

  final int? retryAfterSeconds;
}
