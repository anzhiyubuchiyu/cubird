import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_core/notemark_core.dart';

/// A 类无状态对象/文件存储适配器接口（S3 / WebDAV / SFTP 共用静态包协议）。
abstract interface class RemoteObjectStoreAdapter {
  SyncServerCapabilities get capabilities;

  Future<void> ping();

  /// 读取对象字节与 ETag；不存在返回 null。
  Future<({List<int> bytes, String? etag})?> getObject(String key);

  /// 写入对象；[ifMatchEtag] 非空时要求远端 ETag 一致，[exclusive] 要求不存在。
  Future<String?> putObject(
    String key,
    List<int> bytes, {
    String? ifMatchEtag,
    bool exclusive = false,
  });

  Future<bool> exists(String key);

  Future<void> close();
}

/// 基于静态不可变包协议的 A 类 [SyncTransport] 实现。
///
/// 目录结构：
/// `cubird-sync/v1/<scopeKind>/<scopeId>/`
/// - `meta.json.enc`
/// - `heads/current.json`
/// - `commits/<rev>-<commitId>.json`
/// - `packs/<packSha256>.json.gz`
/// - `blobs/<sha256前2位>/<sha256>.enc`
class ObjectStoreSyncTransport implements SyncTransport {
  ObjectStoreSyncTransport({
    required this.adapter,
    required this.scopeKind,
  });

  final RemoteObjectStoreAdapter adapter;
  final SyncScopeKind scopeKind;

  @override
  SyncServerCapabilities get capabilities => adapter.capabilities;

  String _prefix(String scopeId) =>
      'cubird-sync/v1/${scopeKind.wireName}/${Uri.encodeComponent(scopeId)}';

  String _metaKey(String scopeId) => '${_prefix(scopeId)}/meta.json.enc';

  String _headKey(String scopeId) => '${_prefix(scopeId)}/heads/current.json';

  String _commitKey(String scopeId, int rev, String commitId) =>
      '${_prefix(scopeId)}/commits/${rev.toString().padLeft(10, '0')}-$commitId.json';

  String _packKey(String scopeId, String packSha) =>
      '${_prefix(scopeId)}/packs/$packSha.json.gz';

  String _blobKey(String scopeId, String sha256) =>
      '${_prefix(scopeId)}/blobs/${sha256.substring(0, 2)}/$sha256.enc';

  @override
  Future<void> ping() => adapter.ping();

  @override
  Future<List<int>?> readScopeMeta(String scopeId) async {
    final obj = await adapter.getObject(_metaKey(scopeId));
    return obj?.bytes;
  }

  @override
  Future<void> initScopeMeta(String scopeId, List<int> metaCipherBytes) async {
    await adapter.putObject(
      _metaKey(scopeId),
      metaCipherBytes,
      exclusive: true,
    );
  }

  @override
  Future<SyncPullResult> pullChanges(
    String scopeId, {
    required SyncCursor since,
    int limit = 200,
  }) async {
    final headObj = await adapter.getObject(_headKey(scopeId));
    if (headObj == null) {
      return SyncPullResult(
        ops: const <SyncOpEnvelope>[],
        nextCursor: since,
        hasMore: false,
      );
    }
    final Map<String, dynamic> head =
        jsonDecode(utf8.decode(headObj.bytes)) as Map<String, dynamic>;
    final String? latestCommitId = head['commitId'] as String?;
    final int latestRev = (head['revision'] as num?)?.toInt() ?? 0;

    if (latestCommitId == null ||
        (since.commitId == latestCommitId && since.serverSeq == latestRev)) {
      return SyncPullResult(
        ops: const <SyncOpEnvelope>[],
        nextCursor: SyncCursor(
          serverSeq: latestRev,
          commitId: latestCommitId,
          etag: headObj.etag,
        ),
        hasMore: false,
      );
    }

    // 沿 parentCommitId 回溯到 since.commitId。
    final List<Map<String, dynamic>> commits = <Map<String, dynamic>>[];
    String? curId = latestCommitId;
    int curRev = latestRev;
    while (curId != null && curId != since.commitId && curRev > 0) {
      final commitObj = await adapter.getObject(_commitKey(scopeId, curRev, curId));
      if (commitObj == null) break;
      final Map<String, dynamic> commit =
          jsonDecode(utf8.decode(commitObj.bytes)) as Map<String, dynamic>;
      commits.add(commit);
      curId = commit['parentCommitId'] as String?;
      curRev = (commit['parentRevision'] as num?)?.toInt() ?? 0;
    }

    final List<SyncOpEnvelope> ops = <SyncOpEnvelope>[];
    for (final Map<String, dynamic> commit in commits.reversed) {
      final String? packSha = commit['packSha256'] as String?;
      if (packSha == null || packSha.isEmpty) continue;
      final packObj = await adapter.getObject(_packKey(scopeId, packSha));
      if (packObj == null) continue;
      final String decodedPack = utf8.decode(gzip.decode(packObj.bytes));
      final List<dynamic> items = jsonDecode(decodedPack) as List<dynamic>;
      for (final Object? item in items) {
        if (item is Map) {
          ops.add(
            SyncOpEnvelope(
              clientOpId: '${item['clientOpId'] ?? ''}',
              deviceId: '${item['deviceId'] ?? ''}',
              hlc: '${item['hlc'] ?? ''}',
              cipherBytes: base64Decode('${item['cipherBase64'] ?? ''}'),
              serverSeq: (commit['revision'] as num?)?.toInt(),
              createdMs: (item['createdMs'] as num?)?.toInt() ?? 0,
            ),
          );
        }
      }
    }

    return SyncPullResult(
      ops: ops,
      nextCursor: SyncCursor(
        serverSeq: latestRev,
        commitId: latestCommitId,
        etag: headObj.etag,
      ),
      hasMore: false,
    );
  }

  @override
  Future<SyncPushResult> pushChanges(
    String scopeId, {
    required List<SyncOpEnvelope> ops,
    required SyncCursor expectedCursor,
  }) async {
    final headObj = await adapter.getObject(_headKey(scopeId));
    String? actualCommitId;
    int actualRev = 0;
    if (headObj != null) {
      final Map<String, dynamic> head =
          jsonDecode(utf8.decode(headObj.bytes)) as Map<String, dynamic>;
      actualCommitId = head['commitId'] as String?;
      actualRev = (head['revision'] as num?)?.toInt() ?? 0;
    }
    if (actualCommitId != expectedCursor.commitId ||
        actualRev != expectedCursor.serverSeq) {
      throw SyncVersionConflict(
        expected: expectedCursor.displayToken,
        actual: actualCommitId ?? '$actualRev',
      );
    }

    // 1. 先上传打包后的不可变 pack。
    final List<int> packBytes = gzip.encode(
      utf8.encode(
        jsonEncode(<Map<String, dynamic>>[
          for (final SyncOpEnvelope env in ops)
            <String, dynamic>{
              'clientOpId': env.clientOpId,
              'deviceId': env.deviceId,
              'hlc': env.hlc,
              'cipherBase64': base64Encode(env.cipherBytes),
              'createdMs': env.createdMs,
            },
        ]),
      ),
    );
    final String packSha = sha256.convert(packBytes).toString();
    await adapter.putObject(_packKey(scopeId, packSha), packBytes);

    // 2. 上传不可变 commit 清单。
    final int nextRev = actualRev + 1;
    final String commitId = sha256
        .convert(utf8.encode('$nextRev|$actualCommitId|$packSha|${DateTime.now().microsecondsSinceEpoch}'))
        .toString()
        .substring(0, 16);
    final Map<String, dynamic> commit = <String, dynamic>{
      'version': 1,
      'commitId': commitId,
      'revision': nextRev,
      'parentCommitId': actualCommitId,
      'parentRevision': actualRev,
      'packSha256': packSha,
      'opCount': ops.length,
      'deviceId': ops.isEmpty ? '' : ops.first.deviceId,
      'createdMs': DateTime.now().millisecondsSinceEpoch,
    };
    await adapter.putObject(
      _commitKey(scopeId, nextRev, commitId),
      utf8.encode(jsonEncode(commit)),
    );

    // 3. 最后原子更新 heads/current.json。
    final Map<String, dynamic> nextHead = <String, dynamic>{
      'commitId': commitId,
      'revision': nextRev,
      'parentCommitId': actualCommitId,
      'packSha256': packSha,
      'createdMs': commit['createdMs'],
    };
    final String? nextEtag = await adapter.putObject(
      _headKey(scopeId),
      utf8.encode(jsonEncode(nextHead)),
      ifMatchEtag: headObj?.etag,
    );

    return SyncPushResult(
      cursor: SyncCursor(
        serverSeq: nextRev,
        commitId: commitId,
        etag: nextEtag,
      ),
      acceptedCount: ops.length,
      deduplicatedCount: 0,
    );
  }

  @override
  Future<List<String>> missingBlobs(
    String scopeId,
    List<String> sha256List,
  ) async {
    final List<String> missing = <String>[];
    for (final String sha in sha256List) {
      if (!await adapter.exists(_blobKey(scopeId, sha))) {
        missing.add(sha);
      }
    }
    return missing;
  }

  @override
  Future<void> putBlob(
    String scopeId,
    String sha256,
    List<int> cipherBytes,
  ) async {
    await adapter.putObject(_blobKey(scopeId, sha256), cipherBytes);
  }

  @override
  Future<List<int>> getBlob(String scopeId, String sha256) async {
    final obj = await adapter.getObject(_blobKey(scopeId, sha256));
    if (obj == null) {
      throw SyncFailure('blob_not_found', '远端不存在附件：$sha256');
    }
    return obj.bytes;
  }

  @override
  Future<void> close() => adapter.close();
}
