import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

import '../../infrastructure/sync/global_sync_adapter.dart';
import '../attachments/attachments_page.dart';
import '../knowledge/knowledge_providers.dart';
import 'sync_providers.dart';

/// 维护编辑器中尚未保存的内容 ID 集合，防止流式同步覆盖正在编辑的正文。
class SyncDirtyDocumentsRegistry {
  final Set<String> _ids = <String>{};

  Set<String> get snapshot => Set<String>.unmodifiable(_ids);

  void setDirty(String contentId, bool dirty) {
    if (dirty) {
      _ids.add(contentId);
    } else {
      _ids.remove(contentId);
    }
  }

  void clear() => _ids.clear();
}

final Provider<SyncDirtyDocumentsRegistry> syncDirtyDocumentsProvider =
    Provider<SyncDirtyDocumentsRegistry>((Ref ref) => SyncDirtyDocumentsRegistry());

/// 运行期常驻空间同步调度器：跟随当前空间、服务端档案与绑定配置自动启停或热切换。
class SyncRuntimeController extends Notifier<SyncStatusSnapshot> {
  SyncCoordinator? _coordinator;
  SpaceSyncEngine? _engine;
  NotemarkDatabase? _database;
  SyncTransport? _transport;
  SyncEventStream? _eventStream;
  StreamSubscription<SyncStatusSnapshot>? _statusSub;
  String? _activeKey;

  @override
  SyncStatusSnapshot build() {
    ref.onDispose(() => unawaited(_teardown()));
    final SpaceDescriptor? space = ref.watch(activeSpaceProvider);
    final SyncSpaceBinding? binding =
        ref.watch(activeSpaceSyncBindingProvider).value;
    final List<SyncServerProfile> servers =
        ref.watch(syncServersProvider).value ?? const <SyncServerProfile>[];

    final SyncServerProfile? server = binding == null
        ? null
        : servers
            .where((SyncServerProfile s) => s.id == binding.serverId)
            .firstOrNull;

    if (space == null || binding == null || !binding.enabled || server == null) {
      unawaited(_teardown());
      return const SyncStatusSnapshot(phase: SyncPhase.disabled);
    }

    final String key =
        '${space.id}|${server.id}|${binding.syncSpaceId}|${binding.mode.wireName}|${binding.enabledDomains.map((SyncDomain d) => d.wireName).join(",")}';
    if (_activeKey == key && _coordinator != null) {
      return _coordinator!.currentStatus;
    }

    // 同一空间与服务端仅切换模式时执行热切换，不重建连接与基线。
    if (_activeKey != null &&
        _activeKey!.startsWith('${space.id}|${server.id}|${binding.syncSpaceId}|') &&
        _coordinator != null) {
      _activeKey = key;
      unawaited(_coordinator!.switchMode(binding.mode));
      return _coordinator!.currentStatus;
    }

    _activeKey = key;
    unawaited(_boot(space, binding, server));
    return SyncStatusSnapshot(phase: SyncPhase.connecting, mode: binding.mode);
  }

  Future<void> _boot(
    SpaceDescriptor space,
    SyncSpaceBinding binding,
    SyncServerProfile server,
  ) async {
    await _teardown(keepKey: true);
    final AppDependencies deps = ref.read(appDependenciesProvider);
    final SecureStoragePort secureStorage = ref.read(syncSecureStorageProvider);
    final String? passphrase = await secureStorage.read(
      SyncSecretKeys.passphrase(binding.syncSpaceId),
    );
    if (passphrase == null || passphrase.isEmpty) {
      state = SyncStatusSnapshot(
        phase: SyncPhase.error,
        mode: binding.mode,
        lastError: '尚未设置同步口令',
      );
      return;
    }
    if (!ref.mounted) return;

    final NotemarkDatabase db = NotemarkDatabase.openSpace(
      deps.paths.databaseFile(space.id),
    );
    final SyncStateStore stateStore = SyncStateStore(db);
    final String deviceId = stateStore.ensureDeviceId(deps.ids.newId);
    final backend = await createSyncBackend(
      profile: server,
      scopeKind: SyncScopeKind.space,
      deviceId: deviceId,
      secureStorage: secureStorage,
      dataRoot: deps.environment.dataRoot,
      readCurrentCursor: stateStore.readCursor,
      pollIntervalSeconds: binding.pollIntervalSeconds,
    );
    if (!ref.mounted) {
      await backend.transport.close();
      await backend.eventStream?.close();
      db.close();
      return;
    }

    final SpaceSyncEngine engine = SpaceSyncEngine(
      database: db,
      scopeId: binding.syncSpaceId,
      attachmentsDir: deps.paths.attachmentsDir(space.id),
      transport: backend.transport,
      passphrase: passphrase,
      enabledDomains: binding.enabledDomains,
      spaceDisplayName: space.name,
      bodyConflictPolicy: binding.bodyConflictPolicy,
      backupDir: p.join(deps.paths.cacheDir(space.id), 'sync', 'backups'),
    );
    final SyncCoordinator coordinator = SyncCoordinator(
      engine: engine,
      capabilities: server.capabilities,
      eventStream: backend.eventStream,
      dirtyContentIdsProvider: () =>
          ref.read(syncDirtyDocumentsProvider).snapshot,
      initialMode: binding.mode,
      debounce: Duration(milliseconds: binding.debounceMs),
      pollInterval: Duration(seconds: binding.pollIntervalSeconds),
      onApplied: _onRemoteApplied,
    );

    _database = db;
    _transport = backend.transport;
    _eventStream = backend.eventStream;
    _engine = engine;
    _coordinator = coordinator;
    _statusSub = coordinator.statusStream.listen((SyncStatusSnapshot snapshot) {
      if (ref.mounted) state = snapshot;
    });

    try {
      await coordinator.start();
      if (ref.mounted) state = coordinator.currentStatus;
    } catch (error) {
      if (ref.mounted) {
        state = SyncStatusSnapshot(
          phase: SyncPhase.error,
          mode: binding.mode,
          lastError: '$error',
        );
      }
    }
  }

  /// 根据远端合入的受影响表局部刷新工作台 Provider。
  void _onRemoteApplied(SyncResult result) {
    if (!ref.mounted) return;
    final Set<String> tables = result.affectedTables;
    if (tables.any(
      (String t) =>
          t == 'content_rows' ||
          t == 'content_body_rows' ||
          t == 'document_rows',
    )) {
      ref.invalidate(documentsProvider);
      ref.invalidate(documentIndexProvider);
      ref.invalidate(knowledgeSnapshotProvider);
    }
    if (tables.any(
      (String t) =>
          t == 'tags' ||
          t == 'entity_tags' ||
          t == 'links' ||
          t == 'link_sets' ||
          t == 'link_set_members',
    )) {
      ref.invalidate(knowledgeSnapshotProvider);
    }
    if (tables.any(
      (String t) => t == 'todo_rows' || t.startsWith('task_node_'),
    )) {
      ref.invalidate(todosProvider);
      ref.invalidate(knowledgeSnapshotProvider);
    }
    if (tables.contains('file_objects')) {
      ref.invalidate(attachmentInventoryProvider);
    }
    ref.invalidate(activeSpaceSyncStatusProvider);
  }

  /// 通知调度器本地已写入数据库（流式/轮询模式下触发防抖推送）。
  void notifyLocalChange() {
    _coordinator?.notifyLocalChange();
  }

  Future<SyncPreview> previewSpace() async {
    final SyncCoordinator? coord = _coordinator;
    if (coord == null) {
      throw const SyncFailure('sync_not_active', '当前空间尚未启动同步调度器');
    }
    return coord.preview();
  }

  Future<SyncResult?> syncSpaceNow({bool createBackup = true}) async {
    final SyncCoordinator? coord = _coordinator;
    if (coord == null) {
      throw const SyncFailure('sync_not_active', '当前空间尚未启动同步调度器');
    }
    final SyncResult? res = await coord.syncNow(createBackup: createBackup);
    ref.invalidate(activeSpaceSyncStatusProvider);
    return res;
  }

  Future<void> switchMode(SyncMode next) async {
    await _coordinator?.switchMode(next);
  }

  Future<void> resolveConflict(
    String conflictId,
    SyncConflictResolution resolution,
  ) async {
    final SpaceSyncEngine? engine = _engine;
    if (engine == null) return;
    await engine.resolveConflict(conflictId, resolution);
    _onRemoteApplied(
      SyncResult(
        pulledOps: 0,
        appliedChanges: 1,
        pushedOps: 0,
        uploadedBlobs: 0,
        downloadedBlobs: 0,
        newConflicts: 0,
        cursor: engine.stateStore.readCursor(),
        affectedTables: const <String>{'content_rows', 'content_body_rows'},
      ),
    );
    state = _coordinator?.currentStatus ?? state;
  }

  List<File> listBackups() {
    final SpaceSyncEngine? engine = _engine;
    final String? dirPath = engine?.backupDir;
    if (dirPath == null || dirPath.isEmpty) return const <File>[];
    final Directory dir = Directory(dirPath);
    if (!dir.existsSync()) return const <File>[];
    return dir
        .listSync()
        .whereType<File>()
        .where((File f) => p.basename(f.path).startsWith('pre-sync-'))
        .toList()
      ..sort((File a, File b) => b.path.compareTo(a.path));
  }

  Future<void> rollbackToBackup(String backupPath) async {
    final SpaceSyncEngine? engine = _engine;
    if (engine == null) {
      throw const SyncFailure('sync_not_active', '当前空间尚未启动同步调度器');
    }
    engine.applier.restoreTablesFromBackup(backupPath);
    _onRemoteApplied(
      SyncResult(
        pulledOps: 0,
        appliedChanges: 1,
        pushedOps: 0,
        uploadedBlobs: 0,
        downloadedBlobs: 0,
        newConflicts: 0,
        cursor: engine.stateStore.readCursor(),
        affectedTables: const <String>{
          'content_rows',
          'content_body_rows',
          'todo_rows',
          'file_objects',
          'tags',
          'memories',
        },
      ),
    );
  }

  Future<({int localChanges, int remoteChanges, int fontUploads})>
      previewGlobal() async {
    return _withGlobalEngine((GlobalSyncEngine e) => e.preview());
  }

  Future<SyncResult> syncGlobalNow() async {
    final SyncResult res = await _withGlobalEngine(
      (GlobalSyncEngine e) => e.syncOnce(),
    );
    ref.invalidate(appSettingsProvider);
    ref.invalidate(spaceManagerProvider);
    return res;
  }

  Future<T> _withGlobalEngine<T>(
    Future<T> Function(GlobalSyncEngine engine) action,
  ) async {
    final SyncGlobalBinding? binding =
        await ref.read(syncGlobalBindingProvider.future);
    final List<SyncServerProfile> servers =
        await ref.read(syncServersProvider.future);
    if (binding == null || !binding.enabled) {
      throw const SyncFailure('global_sync_disabled', '尚未启用全局配置同步');
    }
    final SyncServerProfile? server = servers
        .where((SyncServerProfile s) => s.id == binding.serverId)
        .firstOrNull;
    if (server == null) {
      throw const SyncFailure('sync_server_missing', '全局同步绑定的服务端不存在');
    }
    final AppDependencies deps = ref.read(appDependenciesProvider);
    final SecureStoragePort secureStorage = ref.read(syncSecureStorageProvider);
    final String? passphrase = await secureStorage.read(
      SyncSecretKeys.passphrase(binding.globalScopeId),
    );
    if (passphrase == null || passphrase.isEmpty) {
      throw const SyncFailure('sync_passphrase_missing', '请先设置全局同步口令');
    }
    final NotemarkDatabase stateDb = GlobalSyncEngine.openStateDatabase(
      deps.environment.dataRoot,
    );
    try {
      final SyncStateStore stateStore = SyncStateStore(stateDb);
      final String deviceId = stateStore.ensureDeviceId(deps.ids.newId);
      final backend = await createSyncBackend(
        profile: server,
        scopeKind: SyncScopeKind.global,
        deviceId: deviceId,
        secureStorage: secureStorage,
        dataRoot: deps.environment.dataRoot,
        readCurrentCursor: stateStore.readCursor,
        pollIntervalSeconds: binding.pollIntervalSeconds,
      );
      try {
        final GlobalSyncEngine engine = GlobalSyncEngine(
          stateDatabase: stateDb,
          adapter: ref.read(globalSyncAdapterProvider),
          scopeId: binding.globalScopeId,
          transport: backend.transport,
          passphrase: passphrase,
          enabledDomains: binding.enabledDomains,
        );
        return await action(engine);
      } finally {
        await backend.transport.close();
        await backend.eventStream?.close();
      }
    } finally {
      stateDb.close();
    }
  }

  Future<void> _teardown({bool keepKey = false}) async {
    if (!keepKey) _activeKey = null;
    await _statusSub?.cancel();
    _statusSub = null;
    await _coordinator?.dispose();
    _coordinator = null;
    await _eventStream?.close();
    _eventStream = null;
    await _transport?.close();
    _transport = null;
    _engine = null;
    _database?.close();
    _database = null;
  }
}

final NotifierProvider<SyncRuntimeController, SyncStatusSnapshot>
    syncRuntimeProvider =
    NotifierProvider<SyncRuntimeController, SyncStatusSnapshot>(
      SyncRuntimeController.new,
    );
