import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' show Row;

import '../database/database.dart';
import '../database/schema_sync.dart';
import 'hlc.dart';
import 'sync_applier.dart';
import 'sync_codec.dart';
import 'sync_crypto.dart';
import 'sync_merger.dart';
import 'sync_state_store.dart';

/// 空间级同步引擎：驱动 E2EE 编解码、拉取合并、冲突记录、附件传输与推送。
class SpaceSyncEngine {
  SpaceSyncEngine({
    required this.database,
    required this.scopeId,
    required this.attachmentsDir,
    required this.transport,
    required this.passphrase,
    required this.enabledDomains,
    this.spaceDisplayName = 'Cubird Space',
    this.bodyConflictPolicy = SyncConflictPolicy.keepCopy,
    this.backupDir,
    SyncCrypto? crypto,
    SyncMerger? merger,
    String Function()? newId,
    int Function()? nowMs,
  }) : _crypto = crypto ?? SyncCrypto(),
       _merger = merger ?? const SyncMerger(),
       _newId =
           newId ??
           (() =>
               'sync-${DateTime.now().microsecondsSinceEpoch}-${SyncCrypto.sha256Hex(SyncCrypto.randomBytes(8)).substring(0, 8)}'),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch),
       stateStore = SyncStateStore(database) {
    applier = SyncApplier(
      database: database,
      stateStore: stateStore,
      attachmentsDir: attachmentsDir,
      backupDir: backupDir,
    );
    _deviceId = stateStore.ensureDeviceId(_newId);
    _clock = HlcClock(
      deviceId: _deviceId,
      nowMs: _nowMs,
      initialHlc: stateStore.readMeta(SyncStateStore.metaLastHlc),
    );
  }

  final NotemarkDatabase database;
  final String scopeId;
  final String attachmentsDir;
  final SyncTransport transport;
  final String passphrase;
  final Set<SyncDomain> enabledDomains;
  final String spaceDisplayName;
  final SyncConflictPolicy bodyConflictPolicy;
  final String? backupDir;
  final SyncCrypto _crypto;
  final SyncMerger _merger;
  final String Function() _newId;
  final int Function() _nowMs;

  final SyncStateStore stateStore;
  late final SyncApplier applier;
  late final String _deviceId;
  late final HlcClock _clock;

  SyncKeyMaterial? _keys;

  String get deviceId => _deviceId;

  bool get _attachmentsEnabled => enabledDomains.contains(SyncDomain.attachments);

  /// 确保远端作用域已初始化并解锁 E2EE DEK；本地首次开启时启用捕获并 seed。
  Future<SyncKeyMaterial> ensureUnlockedAndSeeded() async {
    if (_keys != null) return _keys!;
    final List<int>? remoteMeta = await transport.readScopeMeta(scopeId);
    if (remoteMeta == null) {
      final created = await _crypto.createSpaceMeta(
        scopeId: scopeId,
        scopeKind: SyncScopeKind.space.wireName,
        name: spaceDisplayName,
        passphrase: passphrase,
        createdMs: _nowMs(),
      );
      try {
        await transport.initScopeMeta(scopeId, created.metaBytes);
        _keys = created.keys;
      } on SyncVersionConflict {
        final List<int>? racedMeta = await transport.readScopeMeta(scopeId);
        if (racedMeta == null) rethrow;
        _keys = (await _crypto.unlockSpaceMeta(
          scopeId: scopeId,
          metaBytes: racedMeta,
          passphrase: passphrase,
        )).keys;
      }
    } else {
      _keys = (await _crypto.unlockSpaceMeta(
        scopeId: scopeId,
        metaBytes: remoteMeta,
        passphrase: passphrase,
      )).keys;
    }

    stateStore.writeMeta(SyncStateStore.metaScopeId, scopeId);
    if (!stateStore.isCaptureEnabled) {
      stateStore.setCaptureEnabled(true);
    }
    if (stateStore.readMeta(SyncStateStore.metaSeeded) != '1') {
      seedExistingRows();
      stateStore.writeMeta(SyncStateStore.metaSeeded, '1');
    }
    return _keys!;
  }

  /// 将现有表中尚未入队的历史数据一次性写入 `sync_outbox`。
  int seedExistingRows() {
    int count = 0;
    database.transaction(() {
      int seq = stateStore.nextLocalSeq();
      for (final SyncTableSpec spec in allSpaceSyncTables) {
        if (!enabledDomains.contains(spec.domain)) continue;
        if (!_tableExists(spec.table)) continue;
        final rows = database.select('SELECT * FROM ${spec.table}');
        for (final Row row in rows) {
          final Map<String, Object?> map = <String, Object?>{
            for (final String col in row.keys) col: row[col],
          };
          final String rowKey = spec.rowKeyFromRow(map);
          if (stateStore.findVersion(spec.table, rowKey) != null) continue;
          if (stateStore.findOutbox(spec.table, rowKey) != null) continue;
          stateStore.upsertOutbox(
            SyncOutboxEntry(
              tableName: spec.table,
              rowKey: rowKey,
              op: 'upsert',
              hlc: _clock.next(),
              clientOpId: _newId(),
              localSeq: seq++,
            ),
          );
          count++;
        }
      }
      stateStore.writeMeta(SyncStateStore.metaLastHlc, _clock.current);
    });
    return count;
  }

  /// Dry-run 预览：计算本地待推、远端待拉、附件增减与冲突列表，不修改本地库。
  Future<SyncPreview> preview({Set<String> dirtyContentIds = const <String>{}}) async {
    final SyncKeyMaterial keys = await ensureUnlockedAndSeeded();
    final SyncCursor startCursor = stateStore.readCursor();
    final ({List<SyncDecodedOp> ops, SyncCursor nextCursor}) pulled =
        await _pullAllDecoded(keys, startCursor);
    final Map<String, String> pathToFileId = _buildPathToFileId();

    int remoteCount = 0;
    final List<SyncConflictRecord> conflicts = <SyncConflictRecord>[];
    final Set<String> neededDownloadBlobs = <String>{};

    for (final SyncDecodedOp op in pulled.ops) {
      final SyncTableSpec? spec = syncTableSpecOf(op.tableName);
      if (spec == null || !enabledDomains.contains(spec.domain)) continue;
      if (op.deviceId == _deviceId) continue;

      final Map<String, Object?>? currentRow = _readNormalizedRow(
        op.tableName,
        op.rowKey,
        pathToFileId,
      );
      final SyncMergeAction action = _merger.decide(
        op: op,
        localVersion: stateStore.findVersion(op.tableName, op.rowKey),
        pendingOutbox: stateStore.findOutbox(op.tableName, op.rowKey),
        currentLocalRow: currentRow,
        dirtyContentIds: dirtyContentIds,
      );
      switch (action) {
        case ApplyRemoteAction():
          remoteCount++;
          if (_attachmentsEnabled && op.tableName == 'file_objects' && op.row != null) {
            final String? sha = op.row!['sha256'] as String?;
            if (sha != null && sha.isNotEmpty && _findLocalFileBySha(sha) == null) {
              neededDownloadBlobs.add(sha);
            }
          }
        case ConflictAction(
          :final op,
          :final kind,
          :final localHlc,
          :final localPayload,
          :final remotePayload,
        ):
          conflicts.add(
            SyncConflictRecord(
              id: _newId(),
              tableName: op.tableName,
              rowKey: op.rowKey,
              kind: kind,
              localHlc: localHlc,
              remoteHlc: op.hlc,
              localPayload: localPayload,
              remotePayload: remotePayload,
              createdMs: _nowMs(),
            ),
          );
        case SkipRemoteAction():
          break;
      }
    }

    int uploadBlobs = 0;
    if (_attachmentsEnabled) {
      final List<String> localShas = _collectPendingUploadShas();
      if (localShas.isNotEmpty) {
        uploadBlobs = (await transport.missingBlobs(scopeId, localShas)).length;
      }
    }

    return SyncPreview(
      localPendingCount: _filteredOutbox().length,
      remoteOpCount: remoteCount,
      plannedUploadBlobs: uploadBlobs,
      plannedDownloadBlobs: neededDownloadBlobs.length,
      conflicts: conflicts,
      nextCursor: pulled.nextCursor,
    );
  }

  /// 执行完整一次同步：拉取合并 → 上传附件与推送本地变更。
  Future<SyncResult> syncOnce({
    bool createBackup = false,
    Set<String> dirtyContentIds = const <String>{},
    bool autoCopyBodyConflicts = true,
  }) async {
    await ensureUnlockedAndSeeded();
    final SyncResult pulled = await pullOnce(
      createBackup: createBackup,
      dirtyContentIds: dirtyContentIds,
      autoCopyBodyConflicts: autoCopyBodyConflicts,
    );
    final ({int pushedOps, int uploadedBlobs, SyncCursor cursor}) pushed =
        await pushPending();
    stateStore.writeMeta(SyncStateStore.metaLastSyncMs, '${_nowMs()}');
    return SyncResult(
      pulledOps: pulled.pulledOps,
      appliedChanges: pulled.appliedChanges,
      pushedOps: pushed.pushedOps,
      uploadedBlobs: pushed.uploadedBlobs,
      downloadedBlobs: pulled.downloadedBlobs,
      newConflicts: pulled.newConflicts,
      cursor: pushed.cursor,
      backupPath: pulled.backupPath,
      affectedTables: pulled.affectedTables,
      changedContentIds: pulled.changedContentIds,
      changedTodoIds: pulled.changedTodoIds,
      changedMemoryIds: pulled.changedMemoryIds,
    );
  }

  /// 拉取并合并远端自当前游标以来的全部变更。
  Future<SyncResult> pullOnce({
    bool createBackup = false,
    Set<String> dirtyContentIds = const <String>{},
    bool autoCopyBodyConflicts = true,
  }) async {
    final SyncKeyMaterial keys = await ensureUnlockedAndSeeded();
    final SyncCursor startCursor = stateStore.readCursor();
    final ({List<SyncDecodedOp> ops, SyncCursor nextCursor}) pulled =
        await _pullAllDecoded(keys, startCursor);
    final Map<String, String> pathToFileId = _buildPathToFileId();

    final List<SyncDecodedOp> toApply = <SyncDecodedOp>[];
    final Map<String, String> fileIdToLocalPath = <String, String>{};
    int downloadedBlobs = 0;
    int newConflicts = 0;

    for (final SyncDecodedOp op in pulled.ops) {
      if (op.hlc.isNotEmpty) {
        _clock.receive(op.hlc);
      }
      final SyncTableSpec? spec = syncTableSpecOf(op.tableName);
      if (spec == null || !enabledDomains.contains(spec.domain)) continue;
      if (op.deviceId == _deviceId) continue;

      final Map<String, Object?>? currentRow = _readNormalizedRow(
        op.tableName,
        op.rowKey,
        pathToFileId,
      );
      final SyncMergeAction action = _merger.decide(
        op: op,
        localVersion: stateStore.findVersion(op.tableName, op.rowKey),
        pendingOutbox: stateStore.findOutbox(op.tableName, op.rowKey),
        currentLocalRow: currentRow,
        dirtyContentIds: dirtyContentIds,
      );

      switch (action) {
        case ApplyRemoteAction(:final op):
          if (_attachmentsEnabled && op.tableName == 'file_objects' && op.row != null && !op.isDelete) {
            final ({String? localPath, bool downloaded}) blob =
                await _ensureLocalBlob(keys, op.row!);
            if (blob.localPath != null) {
              fileIdToLocalPath['${op.row!['id']}'] = blob.localPath!;
            }
            if (blob.downloaded) downloadedBlobs++;
          }
          toApply.add(op);
        case SkipRemoteAction(:final op, :final recordVersion):
          if (recordVersion) {
            stateStore.saveVersion(
              SyncRowVersion(
                tableName: op.tableName,
                rowKey: op.rowKey,
                hlc: op.hlc,
                rowHash: op.rowHash,
                deleted: op.isDelete,
              ),
            );
            final SyncOutboxEntry? outbox =
                stateStore.findOutbox(op.tableName, op.rowKey);
            if (outbox != null) {
              stateStore.removeOutboxIfMatches(
                op.tableName,
                op.rowKey,
                outbox.clientOpId,
              );
            }
          }
        case ConflictAction(
          :final op,
          :final kind,
          :final localHlc,
          :final localPayload,
          :final remotePayload,
        ):
          final bool canKeepCopy =
              autoCopyBodyConflicts &&
              bodyConflictPolicy == SyncConflictPolicy.keepCopy &&
              op.tableName == 'content_body_rows' &&
              kind == SyncConflictKind.updateUpdate &&
              op.row != null;
          if (canKeepCopy) {
            final String shortDevice = op.deviceId.length > 6
                ? op.deviceId.substring(0, 6)
                : op.deviceId;
            stateStore.setApplyGuardActive(false);
            applier.createContentConflictCopy(
              originalContentId: op.rowKey,
              remoteBodyRow: op.row!,
              fileIdToLocalPath: _buildFileIdToLocalPath(),
              copyId: _newId(),
              suffixLabel: '冲突副本-$shortDevice',
              nowMs: _nowMs(),
            );
            // 基线推进到远端版本，本地保留版本继续等待下次推送。
            stateStore.saveVersion(
              SyncRowVersion(
                tableName: op.tableName,
                rowKey: op.rowKey,
                hlc: op.hlc,
                rowHash: op.rowHash,
                deleted: false,
              ),
            );
            newConflicts++;
          } else {
            stateStore.recordConflict(
              SyncConflictRecord(
                id: _newId(),
                tableName: op.tableName,
                rowKey: op.rowKey,
                kind: kind,
                localHlc: localHlc,
                remoteHlc: op.hlc,
                localPayload: localPayload,
                remotePayload: remotePayload,
                createdMs: _nowMs(),
              ),
            );
            newConflicts++;
          }
      }
    }

    // 补充本地已有附件映射，供正文占位符还原。
    fileIdToLocalPath.addAll(_buildFileIdToLocalPath());

    final SyncApplyReport report = await applier.applyOps(
      toApply,
      fileIdToLocalPath: fileIdToLocalPath,
      createBackup: createBackup,
      nowMs: _nowMs(),
    );

    stateStore.writeCursor(pulled.nextCursor);
    stateStore.writeMeta(SyncStateStore.metaLastHlc, _clock.current);

    return SyncResult(
      pulledOps: pulled.ops.length,
      appliedChanges: report.appliedCount,
      pushedOps: 0,
      uploadedBlobs: 0,
      downloadedBlobs: downloadedBlobs,
      newConflicts: newConflicts,
      cursor: pulled.nextCursor,
      backupPath: report.backupPath,
      affectedTables: report.affectedTables,
      changedContentIds: report.changedContentIds,
      changedTodoIds: report.changedTodoIds,
      changedMemoryIds: report.changedMemoryIds,
    );
  }

  /// 推送本地 outbox 中的变更（先传缺失附件，再按乐观并发提交 ops）。
  Future<({int pushedOps, int uploadedBlobs, SyncCursor cursor})> pushPending({
    int batchSize = 100,
    int maxRetries = 3,
  }) async {
    final SyncKeyMaterial keys = await ensureUnlockedAndSeeded();
    final List<SyncOutboxEntry> pending = _filteredOutbox(limit: batchSize);
    if (pending.isEmpty) {
      return (
        pushedOps: 0,
        uploadedBlobs: 0,
        cursor: stateStore.readCursor(),
      );
    }

    int uploadedBlobs = 0;
    if (_attachmentsEnabled) {
      uploadedBlobs = await _uploadMissingBlobs(keys, pending);
    }

    final Map<String, String> pathToFileId = _buildPathToFileId();
    final List<SyncOpEnvelope> envelopes = <SyncOpEnvelope>[];
    final List<({SyncOutboxEntry entry, String hlc, String hash})> prepared =
        <({SyncOutboxEntry entry, String hlc, String hash})>[];

    final int maxOpBytes = transport.capabilities.maxOpBytes ?? (4 * 1024 * 1024);

    for (final SyncOutboxEntry entry in pending) {
      final String hlc = entry.hlc.isNotEmpty ? entry.hlc : _clock.next();
      if (entry.hlc.isEmpty) {
        stateStore.stampOutboxHlc(entry.tableName, entry.rowKey, hlc, entry.clientOpId);
      }
      final Map<String, Object?>? row = entry.isDelete
          ? null
          : _readNormalizedRow(entry.tableName, entry.rowKey, pathToFileId);
      final String opKind = (entry.isDelete || row == null) ? 'delete' : 'upsert';
      final String rowHash = opKind == 'delete' ? '' : SyncCodec.hashRow(entry.tableName, row);

      final List<String> blobRefs = <String>[];
      if (opKind == 'upsert' && entry.tableName == 'file_objects' && row != null) {
        final String? sha = row['sha256'] as String?;
        if (sha != null && sha.isNotEmpty) blobRefs.add(sha);
      }

      final SyncDecodedOp decoded = SyncDecodedOp(
        clientOpId: entry.clientOpId,
        deviceId: _deviceId,
        hlc: hlc,
        tableName: entry.tableName,
        rowKey: entry.rowKey,
        op: opKind,
        row: opKind == 'delete' ? null : row,
        rowHash: rowHash,
        blobRefs: blobRefs,
      );
      final List<int> compressed = SyncCodec.encodeOpBytes(decoded);
      final List<int> cipher = await _crypto.encrypt(
        keys: keys,
        kind: SyncEnvelopeKind.op,
        objectId: entry.clientOpId,
        plainBytes: compressed,
      );
      if (cipher.length > maxOpBytes) {
        throw SyncFailure(
          'sync_op_too_large',
          '单条变更超过服务端限制（${cipher.length} > $maxOpBytes 字节）：${entry.tableName}/${entry.rowKey}',
        );
      }
      envelopes.add(
        SyncOpEnvelope(
          clientOpId: entry.clientOpId,
          deviceId: _deviceId,
          hlc: hlc,
          cipherBytes: cipher,
          createdMs: _nowMs(),
        ),
      );
      prepared.add((entry: entry, hlc: hlc, hash: rowHash));
    }

    SyncCursor cursor = stateStore.readCursor();
    for (int attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final SyncPushResult result = await transport.pushChanges(
          scopeId,
          ops: envelopes,
          expectedCursor: cursor,
        );
        cursor = result.cursor;
        database.transaction(() {
          for (final item in prepared) {
            stateStore.saveVersion(
              SyncRowVersion(
                tableName: item.entry.tableName,
                rowKey: item.entry.rowKey,
                hlc: item.hlc,
                rowHash: item.hash,
                deleted: item.entry.isDelete,
              ),
            );
            stateStore.removeOutboxIfMatches(
              item.entry.tableName,
              item.entry.rowKey,
              item.entry.clientOpId,
            );
          }
          stateStore.writeCursor(cursor);
          stateStore.writeMeta(SyncStateStore.metaLastHlc, _clock.current);
        });
        return (
          pushedOps: result.acceptedCount + result.deduplicatedCount,
          uploadedBlobs: uploadedBlobs,
          cursor: cursor,
        );
      } on SyncVersionConflict {
        if (attempt >= maxRetries) rethrow;
        // 远端先行推进：先拉取合并最新远端，再重试推送。
        await pullOnce();
        cursor = stateStore.readCursor();
      }
    }
    return (pushedOps: 0, uploadedBlobs: uploadedBlobs, cursor: cursor);
  }

  /// 人工裁决一条待处理冲突。
  Future<void> resolveConflict(
    String conflictId,
    SyncConflictResolution resolution,
  ) async {
    final SyncConflictRecord? conflict = stateStore.findConflict(conflictId);
    if (conflict == null || conflict.isResolved) return;
    final int now = _nowMs();
    switch (resolution) {
      case SyncConflictResolution.keepLocal:
        // 确保本地行重新标记为待推送。
        stateStore.upsertOutbox(
          SyncOutboxEntry(
            tableName: conflict.tableName,
            rowKey: conflict.rowKey,
            op: conflict.localPayload == null ? 'delete' : 'upsert',
            hlc: _clock.next(),
            clientOpId: _newId(),
            localSeq: stateStore.nextLocalSeq(),
          ),
        );
      case SyncConflictResolution.useRemote:
        final Map<String, Object?>? remoteRow = conflict.remotePayload == null
            ? null
            : Map<String, Object?>.from(
                jsonDecode(conflict.remotePayload!) as Map,
              );
        final SyncDecodedOp op = SyncDecodedOp(
          clientOpId: _newId(),
          deviceId: 'remote',
          hlc: conflict.remoteHlc.isEmpty ? _clock.next() : conflict.remoteHlc,
          tableName: conflict.tableName,
          rowKey: conflict.rowKey,
          op: remoteRow == null ? 'delete' : 'upsert',
          row: remoteRow,
          rowHash: SyncCodec.hashRow(conflict.tableName, remoteRow),
        );
        await applier.applyOps(
          <SyncDecodedOp>[op],
          fileIdToLocalPath: _buildFileIdToLocalPath(),
          nowMs: now,
        );
        final SyncOutboxEntry? outbox =
            stateStore.findOutbox(conflict.tableName, conflict.rowKey);
        if (outbox != null) {
          stateStore.removeOutboxIfMatches(
            conflict.tableName,
            conflict.rowKey,
            outbox.clientOpId,
          );
        }
      case SyncConflictResolution.keepBothAsCopy:
        if (conflict.tableName == 'content_body_rows' &&
            conflict.remotePayload != null) {
          final Map<String, Object?> remoteBody = Map<String, Object?>.from(
            jsonDecode(conflict.remotePayload!) as Map,
          );
          applier.createContentConflictCopy(
            originalContentId: conflict.rowKey,
            remoteBodyRow: remoteBody,
            fileIdToLocalPath: _buildFileIdToLocalPath(),
            copyId: _newId(),
            suffixLabel: '冲突副本',
            nowMs: now,
          );
        } else {
          // 非正文表无法安全复制时退化为保留本地。
          stateStore.upsertOutbox(
            SyncOutboxEntry(
              tableName: conflict.tableName,
              rowKey: conflict.rowKey,
              op: conflict.localPayload == null ? 'delete' : 'upsert',
              hlc: _clock.next(),
              clientOpId: _newId(),
              localSeq: stateStore.nextLocalSeq(),
            ),
          );
        }
    }
    stateStore.markConflictResolved(conflictId, now);
  }

  /// 修改当前作用域的同步口令（仅重包 DEK，不重传历史数据）。
  Future<void> changePassphrase(String newPassphrase) async {
    final SyncKeyMaterial current = await ensureUnlockedAndSeeded();
    final List<int> nextMeta = await _crypto.rewrapPassphrase(
      currentKeys: current,
      scopeKind: SyncScopeKind.space.wireName,
      name: spaceDisplayName,
      newPassphrase: newPassphrase,
      updatedMs: _nowMs(),
    );
    await transport.initScopeMeta(scopeId, nextMeta);
  }

  Future<({List<SyncDecodedOp> ops, SyncCursor nextCursor})> _pullAllDecoded(
    SyncKeyMaterial keys,
    SyncCursor startCursor,
  ) async {
    SyncCursor cursor = startCursor;
    final List<SyncDecodedOp> all = <SyncDecodedOp>[];
    while (true) {
      final SyncPullResult page = await transport.pullChanges(
        scopeId,
        since: cursor,
      );
      for (final SyncOpEnvelope env in page.ops) {
        final List<int> plain = await _crypto.decrypt(
          keys: keys,
          expectedKind: SyncEnvelopeKind.op,
          objectId: env.clientOpId,
          cipherBytes: env.cipherBytes,
        );
        all.add(
          SyncCodec.decodeOpBytes(
            plain,
            clientOpId: env.clientOpId,
            deviceId: env.deviceId,
            hlc: env.hlc,
            serverSeq: env.serverSeq,
          ),
        );
      }
      cursor = page.nextCursor;
      if (!page.hasMore) break;
    }
    return (ops: all, nextCursor: cursor);
  }

  List<SyncOutboxEntry> _filteredOutbox({int limit = 500}) {
    final List<SyncOutboxEntry> all = stateStore.listOutbox(limit: limit);
    return all.where((SyncOutboxEntry entry) {
      final SyncTableSpec? spec = syncTableSpecOf(entry.tableName);
      return spec != null && enabledDomains.contains(spec.domain);
    }).toList();
  }

  Map<String, Object?>? _readNormalizedRow(
    String tableName,
    String rowKey,
    Map<String, String> pathToFileId,
  ) {
    final Map<String, Object?>? raw = applier.readLocalRow(tableName, rowKey);
    if (raw == null) return null;
    return SyncCodec.normalizeRowForOutbound(
      tableName: tableName,
      row: raw,
      pathToFileId: pathToFileId,
    );
  }

  Map<String, String> _buildPathToFileId() {
    if (!_tableExists('file_objects')) return const <String, String>{};
    final rows = database.select(
      'SELECT id, local_path FROM file_objects WHERE deleted_at IS NULL AND local_path IS NOT NULL',
    );
    return <String, String>{
      for (final Row row in rows)
        row['local_path'] as String: row['id'] as String,
    };
  }

  Map<String, String> _buildFileIdToLocalPath() {
    if (!_tableExists('file_objects')) return const <String, String>{};
    final rows = database.select(
      'SELECT id, local_path FROM file_objects WHERE deleted_at IS NULL AND local_path IS NOT NULL',
    );
    return <String, String>{
      for (final Row row in rows)
        row['id'] as String: row['local_path'] as String,
    };
  }

  String? _findLocalFileBySha(String sha256) {
    if (!_tableExists('file_objects')) return null;
    final rows = database.select(
      'SELECT local_path FROM file_objects WHERE sha256 = ? AND deleted_at IS NULL AND local_path IS NOT NULL',
      <Object?>[sha256],
    );
    for (final Row row in rows) {
      final String path = row['local_path'] as String;
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  List<String> _collectPendingUploadShas() {
    if (!_tableExists('file_objects')) return const <String>[];
    final rows = database.select(
      'SELECT DISTINCT sha256 FROM file_objects WHERE deleted_at IS NULL AND sha256 IS NOT NULL AND local_path IS NOT NULL',
    );
    return <String>[
      for (final Row row in rows)
        if ((row['sha256'] as String).isNotEmpty) row['sha256'] as String,
    ];
  }

  Future<int> _uploadMissingBlobs(
    SyncKeyMaterial keys,
    List<SyncOutboxEntry> pending,
  ) async {
    final Map<String, ({String fileId, String path})> candidates =
        <String, ({String fileId, String path})>{};
    for (final SyncOutboxEntry entry in pending) {
      if (entry.tableName != 'file_objects' || entry.isDelete) continue;
      final Map<String, Object?>? row =
          applier.readLocalRow('file_objects', entry.rowKey);
      if (row == null) continue;
      final String? sha = row['sha256'] as String?;
      final String? path = row['local_path'] as String?;
      if (sha == null || sha.isEmpty || path == null || !File(path).existsSync()) {
        continue;
      }
      candidates[sha] = (fileId: '${row['id']}', path: path);
    }
    if (candidates.isEmpty) return 0;

    final List<String> missing = await transport.missingBlobs(
      scopeId,
      candidates.keys.toList(),
    );
    int uploaded = 0;
    for (final String sha in missing) {
      final ({String fileId, String path})? info = candidates[sha];
      if (info == null) continue;
      final List<int> bytes = await File(info.path).readAsBytes();
      final int? maxBody = transport.capabilities.maxRequestBodyBytes;
      if (maxBody != null && bytes.length > maxBody) {
        stateStore.enqueueBlob(
          sha256: sha,
          fileId: info.fileId,
          direction: 'upload',
          nowMs: _nowMs(),
          state: 'failed',
          lastError: '附件超过服务端单文件上限（$maxBody 字节）',
        );
        continue;
      }
      final List<int> cipher = await _crypto.encrypt(
        keys: keys,
        kind: SyncEnvelopeKind.blob,
        objectId: sha,
        plainBytes: bytes,
      );
      await transport.putBlob(scopeId, sha, cipher);
      stateStore.enqueueBlob(
        sha256: sha,
        fileId: info.fileId,
        direction: 'upload',
        nowMs: _nowMs(),
        state: 'done',
      );
      uploaded++;
    }
    return uploaded;
  }

  Future<({String? localPath, bool downloaded})> _ensureLocalBlob(
    SyncKeyMaterial keys,
    Map<String, Object?> fileRow,
  ) async {
    final String? sha = fileRow['sha256'] as String?;
    final String fileId = '${fileRow['id'] ?? ''}';
    if (sha == null || sha.isEmpty) {
      return (localPath: null, downloaded: false);
    }
    final String? existing = _findLocalFileBySha(sha);
    if (existing != null) {
      return (localPath: existing, downloaded: false);
    }
    final String safeName = _extractFileName(fileRow);
    final Directory dir = Directory(attachmentsDir);
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final String target = p.join(dir.path, '$fileId-$safeName');
    try {
      final List<int> cipher = await transport.getBlob(scopeId, sha);
      final List<int> plain = await _crypto.decrypt(
        keys: keys,
        expectedKind: SyncEnvelopeKind.blob,
        objectId: sha,
        cipherBytes: cipher,
      );
      final String actualSha = SyncCrypto.sha256Hex(plain);
      if (actualSha != sha) {
        throw SyncCryptoFailure('附件 SHA-256 校验不匹配（期望 $sha，实际 $actualSha）');
      }
      await File(target).writeAsBytes(plain, flush: true);
      stateStore.enqueueBlob(
        sha256: sha,
        fileId: fileId,
        direction: 'download',
        nowMs: _nowMs(),
        state: 'done',
      );
      return (localPath: target, downloaded: true);
    } catch (error) {
      stateStore.enqueueBlob(
        sha256: sha,
        fileId: fileId,
        direction: 'download',
        nowMs: _nowMs(),
        state: 'failed',
        lastError: '$error',
      );
      return (localPath: null, downloaded: false);
    }
  }

  String _extractFileName(Map<String, Object?> row) {
    final Object? payloadRaw = row['payload'];
    if (payloadRaw is String && payloadRaw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(payloadRaw);
        if (decoded is Map && decoded['syncFileName'] is String) {
          final String cleaned = (decoded['syncFileName'] as String)
              .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
          if (cleaned.isNotEmpty) return cleaned;
        }
      } on FormatException {
        // 退回默认文件名。
      }
    }
    return 'attachment.bin';
  }

  bool _tableExists(String tableName) => database
      .select(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        <Object?>[tableName],
      )
      .isNotEmpty;
}
