import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'sqlite_test_env.dart';

/// 模拟 B 类专用流式服务端的内存测试替身。
class _InMemorySyncServer implements SyncTransport, SyncEventStream {
  final Map<String, List<int>> _metas = <String, List<int>>{};
  final Map<String, List<SyncOpEnvelope>> _ops = <String, List<SyncOpEnvelope>>{};
  final Map<String, Map<String, List<int>>> _blobs =
      <String, Map<String, List<int>>>{};
  final StreamController<SyncRemoteEvent> _events =
      StreamController<SyncRemoteEvent>.broadcast();

  @override
  SyncServerCapabilities get capabilities => SyncServerCapabilities.cubirdServer;

  @override
  Future<void> ping() async {}

  @override
  Future<List<int>?> readScopeMeta(String scopeId) async => _metas[scopeId];

  @override
  Future<void> initScopeMeta(String scopeId, List<int> metaCipherBytes) async {
    if (_metas.containsKey(scopeId)) {
      throw const SyncVersionConflict(expected: 'none', actual: 'exists');
    }
    _metas[scopeId] = List<int>.from(metaCipherBytes);
  }

  @override
  Future<SyncPullResult> pullChanges(
    String scopeId, {
    required SyncCursor since,
    int limit = 200,
  }) async {
    final List<SyncOpEnvelope> all = _ops[scopeId] ?? const <SyncOpEnvelope>[];
    final List<SyncOpEnvelope> filtered = all
        .where((SyncOpEnvelope o) => (o.serverSeq ?? 0) > since.serverSeq)
        .take(limit)
        .toList();
    final int nextSeq = filtered.isEmpty
        ? since.serverSeq
        : (filtered.last.serverSeq ?? since.serverSeq);
    final bool hasMore = all.any((SyncOpEnvelope o) => (o.serverSeq ?? 0) > nextSeq);
    return SyncPullResult(
      ops: filtered,
      nextCursor: SyncCursor(serverSeq: nextSeq),
      hasMore: hasMore,
    );
  }

  @override
  Future<SyncPushResult> pushChanges(
    String scopeId, {
    required List<SyncOpEnvelope> ops,
    required SyncCursor expectedCursor,
  }) async {
    final List<SyncOpEnvelope> list =
        _ops.putIfAbsent(scopeId, () => <SyncOpEnvelope>[]);
    if (expectedCursor.serverSeq != list.length) {
      throw SyncVersionConflict(
        expected: '${expectedCursor.serverSeq}',
        actual: '${list.length}',
      );
    }
    int accepted = 0;
    int dedup = 0;
    String? lastDevice;
    for (final SyncOpEnvelope env in ops) {
      if (list.any((SyncOpEnvelope e) => e.clientOpId == env.clientOpId)) {
        dedup++;
        continue;
      }
      final int seq = list.length + 1;
      list.add(
        SyncOpEnvelope(
          clientOpId: env.clientOpId,
          deviceId: env.deviceId,
          hlc: env.hlc,
          cipherBytes: List<int>.from(env.cipherBytes),
          serverSeq: seq,
          createdMs: env.createdMs,
        ),
      );
      lastDevice = env.deviceId;
      accepted++;
    }
    final SyncCursor next = SyncCursor(serverSeq: list.length);
    if (accepted > 0 && !_events.isClosed) {
      _events.add(SyncCursorAdvancedEvent(next, originDeviceId: lastDevice));
    }
    return SyncPushResult(
      cursor: next,
      acceptedCount: accepted,
      deduplicatedCount: dedup,
    );
  }

  @override
  Future<List<String>> missingBlobs(
    String scopeId,
    List<String> sha256List,
  ) async {
    final Map<String, List<int>> bucket =
        _blobs[scopeId] ?? const <String, List<int>>{};
    return sha256List.where((String s) => !bucket.containsKey(s)).toList();
  }

  @override
  Future<void> putBlob(
    String scopeId,
    String sha256,
    List<int> cipherBytes,
  ) async {
    _blobs.putIfAbsent(scopeId, () => <String, List<int>>{})[sha256] =
        List<int>.from(cipherBytes);
  }

  @override
  Future<List<int>> getBlob(String scopeId, String sha256) async {
    final List<int>? data = _blobs[scopeId]?[sha256];
    if (data == null) {
      throw SyncFailure('blob_not_found', '找不到附件：$sha256');
    }
    return List<int>.from(data);
  }

  @override
  Stream<SyncRemoteEvent> watch(String scopeId, {required SyncCursor since}) =>
      _events.stream;

  @override
  Future<void> close() async {}

  Future<void> dispose() => _events.close();
}

void main() {
  test('Schema v11 默认关闭同步捕获时零 outbox 写入', () {
    final Directory root = createTempDataRoot();
    addTearDown(() => root.deleteSync(recursive: true));
    final NotemarkDatabase db = NotemarkDatabase.openSpace(
      p.join(root.path, 'space.db'),
    );
    addTearDown(db.close);

    expect(db.select('PRAGMA user_version').first.columnAt(0), 11);
    db.execute(
      "INSERT INTO content_rows(id, kind, title, created_ms, updated_ms) "
      "VALUES ('c1', 'note', '未开启同步', 1, 1)",
    );
    expect(SyncStateStore(db).countOutbox(), 0);
  });

  test('HLC 因果单调且支持吸收远端时钟', () {
    final HlcClock a = HlcClock(deviceId: 'devA', nowMs: () => 1000);
    final HlcClock b = HlcClock(deviceId: 'devB', nowMs: () => 900);
    final String t1 = a.next();
    final String t2 = a.next();
    expect(HlcTimestamp.compareEncoded(t1, t2), lessThan(0));
    final String t3 = b.receive(t2);
    expect(HlcTimestamp.compareEncoded(t2, t3), lessThan(0));
  });

  test('E2EE 加解密、口令校验、篡改检测与改口令重包 DEK', () async {
    final SyncCrypto crypto = SyncCrypto(defaultIterations: 1000);
    final created = await crypto.createSpaceMeta(
      scopeId: 'sp-1',
      scopeKind: 'space',
      name: '测试',
      passphrase: 'secret-password',
      createdMs: 123,
    );
    final cipher = await crypto.encrypt(
      keys: created.keys,
      kind: SyncEnvelopeKind.op,
      objectId: 'op-1',
      plainBytes: utf8.encode('hello cubird'),
    );
    final plain = await crypto.decrypt(
      keys: created.keys,
      expectedKind: SyncEnvelopeKind.op,
      objectId: 'op-1',
      cipherBytes: cipher,
    );
    expect(utf8.decode(plain), 'hello cubird');

    // 错误口令拒绝解锁
    await expectLater(
      () => crypto.unlockSpaceMeta(
        scopeId: 'sp-1',
        metaBytes: created.metaBytes,
        passphrase: 'wrong',
      ),
      throwsA(isA<SyncCryptoFailure>()),
    );

    // 篡改密文被 GCM 拒绝
    final List<int> tampered = List<int>.from(cipher);
    tampered[tampered.length - 1] ^= 0xFF;
    await expectLater(
      () => crypto.decrypt(
        keys: created.keys,
        expectedKind: SyncEnvelopeKind.op,
        objectId: 'op-1',
        cipherBytes: tampered,
      ),
      throwsA(isA<SyncCryptoFailure>()),
    );

    // 改口令仅重包 DEK，原密文仍可解密
    final List<int> rewrapped = await crypto.rewrapPassphrase(
      currentKeys: created.keys,
      scopeKind: 'space',
      name: '测试',
      newPassphrase: 'new-password',
      updatedMs: 456,
    );
    final unlocked = await crypto.unlockSpaceMeta(
      scopeId: 'sp-1',
      metaBytes: rewrapped,
      passphrase: 'new-password',
    );
    final List<int> decryptedAfterRewrap = await crypto.decrypt(
      keys: unlocked.keys,
      expectedKind: SyncEnvelopeKind.op,
      objectId: 'op-1',
      cipherBytes: cipher,
    );
    expect(utf8.decode(decryptedAfterRewrap), 'hello cubird');
  });

  test('双端同步覆盖附件路径重写、删除传播、同名标签归并、待办触发器抑制、记忆自引用与冲突副本', () async {
    final Directory rootA = createTempDataRoot();
    final Directory rootB = createTempDataRoot();
    final _InMemorySyncServer server = _InMemorySyncServer();
    addTearDown(() async {
      await server.dispose();
      if (rootA.existsSync()) rootA.deleteSync(recursive: true);
      if (rootB.existsSync()) rootB.deleteSync(recursive: true);
    });

    final String attachDirA = p.join(rootA.path, 'attachments');
    final String attachDirB = p.join(rootB.path, 'attachments');
    Directory(attachDirA).createSync(recursive: true);
    Directory(attachDirB).createSync(recursive: true);

    final NotemarkDatabase dbA = NotemarkDatabase.openSpace(
      p.join(rootA.path, 'space.db'),
    );
    final NotemarkDatabase dbB = NotemarkDatabase.openSpace(
      p.join(rootB.path, 'space.db'),
    );
    addTearDown(dbA.close);
    addTearDown(dbB.close);

    final SyncCrypto crypto = SyncCrypto(defaultIterations: 1000);
    int idSeq = 0;
    String nextId() => 'id-${++idSeq}';
    int nowTick = 1000;
    int nextNow() => ++nowTick;

    final SpaceSyncEngine engineA = SpaceSyncEngine(
      database: dbA,
      scopeId: 'shared-space',
      attachmentsDir: attachDirA,
      transport: server,
      passphrase: 'pass',
      enabledDomains: SyncDomain.defaultSpaceDomains,
      backupDir: p.join(rootA.path, 'backups'),
      crypto: crypto,
      newId: nextId,
      nowMs: nextNow,
    );
    final SpaceSyncEngine engineB = SpaceSyncEngine(
      database: dbB,
      scopeId: 'shared-space',
      attachmentsDir: attachDirB,
      transport: server,
      passphrase: 'pass',
      enabledDomains: SyncDomain.defaultSpaceDomains,
      backupDir: p.join(rootB.path, 'backups'),
      crypto: crypto,
      newId: nextId,
      nowMs: nextNow,
    );

    // 准备 A 端附件、文档、待办、标签、记忆自引用、学习对象
    final String imagePathA = p.join(attachDirA, 'demo.png');
    final List<int> imageBytes = utf8.encode('fake-png-binary');
    File(imagePathA).writeAsBytesSync(imageBytes);
    final String imageSha = SyncCrypto.sha256Hex(imageBytes);

    dbA.execute(
      'INSERT INTO file_objects(id, created_at, local_path, mime_type, byte_size, sha256, payload) '
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      <Object?>['file-1', 100, imagePathA, 'image/png', imageBytes.length, imageSha, '{}'],
    );
    dbA.execute(
      'INSERT INTO content_rows(id, kind, title, created_ms, updated_ms, metadata_json) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      <Object?>['doc-1', 'document', '首页', 100, 100, jsonEncode(<String, String>{'cover': imagePathA})],
    );
    dbA.execute(
      "INSERT INTO document_rows(id, cover_file_id) VALUES ('doc-1', 'file-1')",
    );
    dbA.execute(
      'INSERT INTO content_body_rows(content_id, body, format, updated_ms) '
      'VALUES (?, ?, ?, ?)',
      <Object?>['doc-1', '![图]($imagePathA)\n原始正文', 'markdown', 100],
    );
    dbA.execute(
      "INSERT INTO tags(id, name, created_ms) VALUES ('tag-a', '工作', 100)",
    );
    dbA.execute(
      "INSERT INTO entity_tags(entity_id, tag_id, created_ms) VALUES ('doc-1', 'tag-a', 100)",
    );
    dbA.execute(
      "INSERT INTO todo_rows(id, project_id, title, completed, created_ms, updated_ms) "
      "VALUES ('todo-1', 'default', '整理文档', 0, 100, 100)",
    );
    dbA.execute('PRAGMA foreign_keys = OFF');
    dbA.execute(
      "INSERT INTO memories(id, scope, project_id, kind, title, body, valid_from_ms, origin, created_ms, updated_ms, supersedes_id) "
      "VALUES ('mem-2', 'project', 'proj-un-synced', 'decision', '新决定', '正文2', 100, 'manual_ui', 100, 100, 'mem-1')",
    );
    dbA.execute(
      "INSERT INTO memories(id, scope, project_id, kind, title, body, valid_from_ms, origin, created_ms, updated_ms, superseded_by_id) "
      "VALUES ('mem-1', 'project', 'proj-un-synced', 'decision', '旧决定', '正文1', 90, 'manual_ui', 90, 90, 'mem-2')",
    );
    dbA.execute('PRAGMA foreign_keys = ON');
    dbA.execute(
      "INSERT INTO learning_objects(kind, id, payload, content_type, title, updated_ms, deleted) "
      "VALUES ('content', 'learn-1', '{}', 'note', '学习条目', 100, 0)",
    );

    // B 端提前创建同名不同 ID 的标签 `"工作"` 与一条自己的笔记
    dbB.execute(
      "INSERT INTO tags(id, name, created_ms) VALUES ('tag-b', '工作', 50)",
    );
    dbB.execute(
      "INSERT INTO content_rows(id, kind, title, created_ms, updated_ms) "
      "VALUES ('doc-b', 'note', 'B端笔记', 50, 50)",
    );
    dbB.execute(
      "INSERT INTO entity_tags(entity_id, tag_id, created_ms) VALUES ('doc-b', 'tag-b', 50)",
    );

    // 1. A 推送 → B 拉取合并
    final SyncResult pushA = await engineA.syncOnce(createBackup: true);
    expect(pushA.pushedOps, greaterThan(0));
    expect(pushA.uploadedBlobs, 1);

    final SyncResult pullB = await engineB.syncOnce(createBackup: true);
    expect(pullB.downloadedBlobs, 1);
    expect(pullB.backupPath, isNotNull);
    expect(File(pullB.backupPath!).existsSync(), isTrue);

    // 回环抑制：应用远端变更后 B 端未产生多余回推（只有它自己原有的 seed 项已被同步）
    expect(engineB.stateStore.countOutbox(), 0);

    // 验证跨盘符附件路径已重写且文件内容校验一致
    final fileRowB = dbB.select("SELECT local_path FROM file_objects WHERE id = 'file-1'");
    final String restoredPathB = fileRowB.first['local_path'] as String;
    expect(restoredPathB, startsWith(attachDirB));
    expect(File(restoredPathB).readAsBytesSync(), imageBytes);

    final bodyRowB = dbB.select("SELECT body FROM content_body_rows WHERE content_id = 'doc-1'");
    expect(bodyRowB.first['body'] as String, contains(restoredPathB.replaceAll('\\', '/')));
    expect(bodyRowB.first['body'] as String, isNot(contains(attachDirA)));

    final metaRowB = dbB.select("SELECT metadata_json FROM content_rows WHERE id = 'doc-1'");
    expect(() => jsonDecode(metaRowB.first['metadata_json'] as String), returnsNormally);

    // 验证标签归并：不报 UNIQUE 错，且 doc-1 映射到 B 端已有的 tag-b
    final entityTagsB = dbB.select("SELECT tag_id FROM entity_tags WHERE entity_id = 'doc-1'");
    expect(entityTagsB.first['tag_id'], 'tag-b');

    // 验证待办合并未触发假活动流水
    final activityB = dbB.select('SELECT COUNT(*) FROM todo_activity_rows');
    expect(activityB.first.columnAt(0), 0);

    // 验证记忆自引用指针两阶段回填成功
    final mem2B = dbB.select("SELECT supersedes_id FROM memories WHERE id = 'mem-2'");
    expect(mem2B.first['supersedes_id'], 'mem-1');

    // 在删除前拍一份回滚点快照，用于后续验证恢复
    final String? beforeDeleteBackup = await engineB.applier.createBackupSnapshot(
      nowMs: nextNow(),
    );
    expect(beforeDeleteBackup, isNotNull);

    // 2. 删除传播测试：A 硬删学习条目，同步到 B 后消失不复活
    dbA.execute("DELETE FROM learning_objects WHERE kind = 'content' AND id = 'learn-1'");
    await engineA.syncOnce();
    await engineB.syncOnce();
    expect(
      dbB.select("SELECT 1 FROM learning_objects WHERE id = 'learn-1'"),
      isEmpty,
    );

    // 3. 正文冲突副本测试：A、B 同时改 doc-1 正文
    dbA.execute(
      "UPDATE content_body_rows SET body = 'A修改后的内容', updated_ms = 200 WHERE content_id = 'doc-1'",
    );
    dbB.execute(
      "UPDATE content_body_rows SET body = 'B修改后的内容', updated_ms = 201 WHERE content_id = 'doc-1'",
    );
    await engineA.syncOnce();
    final SyncResult conflictPullB = await engineB.syncOnce();
    expect(conflictPullB.newConflicts, 1);
    // B 本地保留原版本，同时生成了冲突副本保存 A 的版本
    expect(
      dbB.select("SELECT body FROM content_body_rows WHERE content_id = 'doc-1'").first['body'],
      'B修改后的内容',
    );
    final copies = dbB.select(
      "SELECT title FROM content_rows WHERE title LIKE '%冲突副本%'",
    );
    expect(copies, hasLength(1));

    // 4. 脏编辑器保护测试：A 再改 doc-1，B 标记 doc-1 正在编辑
    dbA.execute(
      "UPDATE content_body_rows SET body = 'A第三次修改', updated_ms = 300 WHERE content_id = 'doc-1'",
    );
    await engineA.syncOnce();
    final SyncResult dirtyPullB = await engineB.pullOnce(
      dirtyContentIds: <String>{'doc-1'},
    );
    expect(dirtyPullB.newConflicts, 1);
    expect(
      engineB.stateStore.listOpenConflicts().any((c) => c.kind == SyncConflictKind.dirtyEditor),
      isTrue,
    );

    // 5. 测试回滚快照恢复
    engineB.applier.restoreTablesFromBackup(beforeDeleteBackup!);
    expect(
      dbB.select("SELECT 1 FROM learning_objects WHERE id = 'learn-1'"),
      isNotEmpty,
    );
  });

  test('SyncCoordinator 支持 manual 与 streaming 无缝热切换', () async {
    final Directory rootA = createTempDataRoot();
    final Directory rootB = createTempDataRoot();
    final _InMemorySyncServer server = _InMemorySyncServer();
    addTearDown(() async {
      await server.dispose();
      if (rootA.existsSync()) rootA.deleteSync(recursive: true);
      if (rootB.existsSync()) rootB.deleteSync(recursive: true);
    });

    final NotemarkDatabase dbA = NotemarkDatabase.openSpace(p.join(rootA.path, 'space.db'));
    final NotemarkDatabase dbB = NotemarkDatabase.openSpace(p.join(rootB.path, 'space.db'));
    addTearDown(dbA.close);
    addTearDown(dbB.close);

    final SyncCrypto crypto = SyncCrypto(defaultIterations: 1000);
    final SpaceSyncEngine engineA = SpaceSyncEngine(
      database: dbA,
      scopeId: 'stream-space',
      attachmentsDir: p.join(rootA.path, 'att'),
      transport: server,
      passphrase: 'pass',
      enabledDomains: SyncDomain.defaultSpaceDomains,
      crypto: crypto,
    );
    final SpaceSyncEngine engineB = SpaceSyncEngine(
      database: dbB,
      scopeId: 'stream-space',
      attachmentsDir: p.join(rootB.path, 'att'),
      transport: server,
      passphrase: 'pass',
      enabledDomains: SyncDomain.defaultSpaceDomains,
      crypto: crypto,
    );

    final SyncCoordinator coordA = SyncCoordinator(
      engine: engineA,
      capabilities: server.capabilities,
      eventStream: server,
      initialMode: SyncMode.manual,
      debounce: const Duration(milliseconds: 50),
    );
    final SyncCoordinator coordB = SyncCoordinator(
      engine: engineB,
      capabilities: server.capabilities,
      eventStream: server,
      initialMode: SyncMode.streaming,
      debounce: const Duration(milliseconds: 50),
    );
    addTearDown(coordA.dispose);
    addTearDown(coordB.dispose);

    await coordA.start();
    await coordB.start();
    expect(coordA.effectiveMode, SyncMode.manual);
    expect(coordB.effectiveMode, SyncMode.streaming);

    // A 在手动模式下本地新建笔记（未推送）
    dbA.execute(
      "INSERT INTO content_rows(id, kind, title, created_ms, updated_ms) "
      "VALUES ('n-switch', 'note', '切换前创建的笔记', 1, 1)",
    );
    coordA.notifyLocalChange();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(dbB.select("SELECT 1 FROM content_rows WHERE id = 'n-switch'"), isEmpty);

    // A 热切换到流式 → 自动 flush 并通过 WS 游标通知推送到 B
    await coordA.switchMode(SyncMode.streaming);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(dbB.select("SELECT 1 FROM content_rows WHERE id = 'n-switch'"), isNotEmpty);

    // A 切回手动 → 继续本地修改不再自动推送
    await coordA.switchMode(SyncMode.manual);
    dbA.execute(
      "INSERT INTO content_rows(id, kind, title, created_ms, updated_ms) "
      "VALUES ('n-manual', 'note', '切回手动后新建', 2, 2)",
    );
    coordA.notifyLocalChange();
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(dbB.select("SELECT 1 FROM content_rows WHERE id = 'n-manual'"), isEmpty);
    expect(engineA.stateStore.countOutbox(), 1);
  });
}
