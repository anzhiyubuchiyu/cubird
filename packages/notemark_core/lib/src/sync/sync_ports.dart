import 'sync_models.dart';

/// 同步传输端口：A 类对象/文件存储与 B 类专用同步服务端统一实现。
abstract interface class SyncTransport {
  SyncServerCapabilities get capabilities;

  Future<void> ping();

  /// 读取远端作用域加密元数据；未初始化返回 null。
  Future<List<int>?> readScopeMeta(String scopeId);

  /// 排他初始化远端作用域加密元数据；已存在时抛 [SyncVersionConflict]。
  Future<void> initScopeMeta(String scopeId, List<int> metaCipherBytes);

  /// 从 [since] 之后增量拉取加密变更信封。
  Future<SyncPullResult> pullChanges(
    String scopeId, {
    required SyncCursor since,
    int limit = 200,
  });

  /// 推送加密变更信封，返回新游标；游标过期时抛 [SyncVersionConflict]。
  Future<SyncPushResult> pushChanges(
    String scopeId, {
    required List<SyncOpEnvelope> ops,
    required SyncCursor expectedCursor,
  });

  /// 返回远端尚不存在的附件 SHA-256 列表。
  Future<List<String>> missingBlobs(String scopeId, List<String> sha256List);

  Future<void> putBlob(String scopeId, String sha256, List<int> cipherBytes);

  Future<List<int>> getBlob(String scopeId, String sha256);

  Future<void> close();
}

/// 远端游标事件流：B 类由 WebSocket 实现，A 类准实时由低频轮询包装实现。
abstract interface class SyncEventStream {
  Stream<SyncRemoteEvent> watch(String scopeId, {required SyncCursor since});

  Future<void> close();
}

/// 同步服务端与绑定关系仓储（配置本身不含敏感凭据）。
abstract interface class SyncProfileRepository {
  Future<List<SyncServerProfile>> listServers();

  Future<void> saveServer(SyncServerProfile profile);

  Future<void> deleteServer(String serverId);

  Future<SyncSpaceBinding?> loadSpaceBinding(String localSpaceId);

  Future<List<SyncSpaceBinding>> listSpaceBindings();

  Future<void> saveSpaceBinding(SyncSpaceBinding binding);

  Future<void> deleteSpaceBinding(String localSpaceId);

  Future<SyncGlobalBinding?> loadGlobalBinding();

  Future<void> saveGlobalBinding(SyncGlobalBinding binding);

  Future<void> deleteGlobalBinding();
}

/// 安全存储键规则：凭据与口令均写入 `SecureStoragePort`，不落入同步库。
abstract final class SyncSecretKeys {
  static const String serverAuthPrefix = 'notemark.sync.serverAuth.';
  static const String passphrasePrefix = 'notemark.sync.passphrase.';

  static String serverAuth(String serverId) => '$serverAuthPrefix$serverId';

  static String passphrase(String scopeId) => '$passphrasePrefix$scopeId';
}
