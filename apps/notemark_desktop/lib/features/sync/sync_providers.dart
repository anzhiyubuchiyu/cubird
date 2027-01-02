import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/flutter_secure_storage_port.dart';
import '../../infrastructure/sync/cubird_server_backend.dart';
import '../../infrastructure/sync/global_sync_adapter.dart';
import '../../infrastructure/sync/object_store_sync_transport.dart';
import '../../infrastructure/sync/polling_event_stream.dart';
import '../../infrastructure/sync/s3_sync_backend.dart';
import '../../infrastructure/sync/sftp_sync_backend.dart';
import '../../infrastructure/sync/webdav_sync_backend.dart';
import '../remote_files/remote_trust_store.dart';
import '../remote_files/sftp_file_client.dart';

/// 同步配置仓储 Provider（独立打开 `user-settings.db` 读取 `sync_*` 记录）。
final Provider<SqliteSyncProfileRepository> syncProfileRepositoryProvider =
    Provider<SqliteSyncProfileRepository>((Ref ref) {
      final AppDependencies deps = ref.watch(appDependenciesProvider);
      final NotemarkDatabase db = NotemarkDatabase.openSettings(
        deps.paths.settingsDatabase,
      );
      ref.onDispose(db.close);
      return SqliteSyncProfileRepository(db);
    });

/// 同步服务端列表 Provider。
final FutureProvider<List<SyncServerProfile>> syncServersProvider =
    FutureProvider<List<SyncServerProfile>>((Ref ref) async {
      return ref.watch(syncProfileRepositoryProvider).listServers();
    });

/// 当前激活空间的同步绑定 Provider。
final FutureProvider<SyncSpaceBinding?> activeSpaceSyncBindingProvider =
    FutureProvider<SyncSpaceBinding?>((Ref ref) async {
      final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
      if (space == null) return null;
      return ref.watch(syncProfileRepositoryProvider).loadSpaceBinding(space.id);
    });

/// 全局级同步绑定 Provider。
final FutureProvider<SyncGlobalBinding?> syncGlobalBindingProvider =
    FutureProvider<SyncGlobalBinding?>((Ref ref) async {
      return ref.watch(syncProfileRepositoryProvider).loadGlobalBinding();
    });

/// 同步安全存储适配器（与终端/远程文件复用系统安全存储）。
final Provider<SecureStoragePort> syncSecureStorageProvider =
    Provider<SecureStoragePort>((Ref ref) => const FlutterSecureStoragePort());

/// 全局同步域数据适配器 Provider。
final Provider<GlobalSyncAdapter> globalSyncAdapterProvider =
    Provider<GlobalSyncAdapter>((Ref ref) {
      final AppDependencies deps = ref.watch(appDependenciesProvider);
      final SecureStoragePort secureStorage = ref.watch(syncSecureStorageProvider);
      final String? home = Platform.environment['USERPROFILE'] ??
          Platform.environment['HOME'];
      final String? piDir =
          home == null || home.isEmpty ? null : p.join(home, '.pi', 'agent');
      return GlobalSyncAdapter(
        paths: deps.paths,
        aiPaths: deps.aiPaths ?? NotemarkAiPathsImpl(deps.paths.root),
        settingsRepository: deps.settings,
        assistantPreferences: deps.assistantPreferences,
        registry: deps.registry,
        secureStorage: secureStorage,
        vault: deps.vault,
        piAgentDir: piDir,
      );
    });

/// 按服务端配置创建对应的 [SyncTransport] 与可选 [SyncEventStream]。
Future<({SyncTransport transport, SyncEventStream? eventStream})>
createSyncBackend({
  required SyncServerProfile profile,
  required SyncScopeKind scopeKind,
  required String deviceId,
  required SecureStoragePort secureStorage,
  required String dataRoot,
  required SyncCursor Function() readCurrentCursor,
  int pollIntervalSeconds = 60,
  RemoteTrustPrompt? askTrust,
}) async {
  final String? authRaw = await secureStorage.read(
    SyncSecretKeys.serverAuth(profile.id),
  );
  final Map<String, dynamic> auth = authRaw == null || authRaw.isEmpty
      ? const <String, dynamic>{}
      : Map<String, dynamic>.from(jsonDecode(authRaw) as Map);

  switch (profile.kind) {
    case SyncServerKind.cubirdServer:
      final CubirdServerBackend backend = CubirdServerBackend(
        profile: profile,
        bearerToken: '${auth['bearerToken'] ?? ''}',
        deviceId: deviceId,
      );
      return (transport: backend, eventStream: backend);
    case SyncServerKind.s3:
      final ObjectStoreSyncTransport transport = ObjectStoreSyncTransport(
        scopeKind: scopeKind,
        adapter: S3ObjectStoreAdapter(
          profile: profile,
          accessKey: '${auth['accessKey'] ?? ''}',
          secretKey: '${auth['secretKey'] ?? ''}',
        ),
      );
      final SyncEventStream? stream = profile.capabilities.supportsPolling
          ? PollingEventStream(
              transport: transport,
              readCurrentCursor: readCurrentCursor,
              interval: Duration(seconds: pollIntervalSeconds),
            )
          : null;
      return (transport: transport, eventStream: stream);
    case SyncServerKind.webdav:
      final ObjectStoreSyncTransport transport = ObjectStoreSyncTransport(
        scopeKind: scopeKind,
        adapter: WebDavObjectStoreAdapter(
          profile: profile,
          username: '${auth['username'] ?? ''}',
          password: '${auth['password'] ?? ''}',
        ),
      );
      return (transport: transport, eventStream: null);
    case SyncServerKind.sftp:
      final ObjectStoreSyncTransport transport = ObjectStoreSyncTransport(
        scopeKind: scopeKind,
        adapter: SftpObjectStoreAdapter(
          profile: profile,
          username: '${auth['username'] ?? ''}',
          password: '${auth['password'] ?? ''}',
          trustStore: FileRemoteTrustStore(rootDirectory: dataRoot),
          askTrust: askTrust,
        ),
      );
      final SyncEventStream? stream = profile.capabilities.supportsPolling
          ? PollingEventStream(
              transport: transport,
              readCurrentCursor: readCurrentCursor,
              interval: Duration(seconds: pollIntervalSeconds),
            )
          : null;
      return (transport: transport, eventStream: stream);
  }
}

/// 读出某空间本地待处理同步状态（不建立网络连接）。
final FutureProvider<SyncStatusSnapshot> activeSpaceSyncStatusProvider =
    FutureProvider<SyncStatusSnapshot>((Ref ref) async {
      final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
      final SyncSpaceBinding? binding =
          await ref.watch(activeSpaceSyncBindingProvider.future);
      if (space == null || binding == null || !binding.enabled) {
        return const SyncStatusSnapshot(phase: SyncPhase.disabled);
      }
      final AppDependencies deps = ref.watch(appDependenciesProvider);
      final NotemarkDatabase db = NotemarkDatabase.openSpace(
        deps.paths.databaseFile(space.id),
      );
      try {
        final SyncStateStore store = SyncStateStore(db);
        return SyncStatusSnapshot(
          phase: binding.mode == SyncMode.streaming
              ? SyncPhase.connected
              : SyncPhase.manualIdle,
          mode: binding.mode,
          pendingOutboxCount: store.countOutbox(),
          openConflictCount: store.countOpenConflicts(),
          lastSyncMs: int.tryParse(
            store.readMeta(SyncStateStore.metaLastSyncMs) ?? '',
          ),
        );
      } finally {
        db.close();
      }
    });
