import 'dart:convert';

import 'package:notemark_core/notemark_core.dart';

import 'hlc.dart';
import 'sync_codec.dart';
import 'sync_state_store.dart';

/// 单条远端 op 的合并决议。
sealed class SyncMergeAction {
  const SyncMergeAction();
}

final class ApplyRemoteAction extends SyncMergeAction {
  const ApplyRemoteAction(this.op);

  final SyncDecodedOp op;
}

final class SkipRemoteAction extends SyncMergeAction {
  const SkipRemoteAction(this.op, {this.recordVersion = false});

  final SyncDecodedOp op;
  final bool recordVersion;
}

final class ConflictAction extends SyncMergeAction {
  const ConflictAction({
    required this.op,
    required this.kind,
    required this.localHlc,
    required this.localPayload,
    required this.remotePayload,
  });

  final SyncDecodedOp op;
  final SyncConflictKind kind;
  final String localHlc;
  final String? localPayload;
  final String? remotePayload;
}

/// 三方合并决策器（无副作用，便于单测）。
class SyncMerger {
  const SyncMerger();

  /// 判断远端 [op] 应直接应用、跳过，还是进入冲突队列。
  ///
  /// - [localVersion]：本地 `sync_row_versions` 中记录的基线版本。
  /// - [pendingOutbox]：本地尚未推送的变更（存在说明本地有未提交改动）。
  /// - [currentLocalRow]：本地表里当前的归一化行（不存在或已硬删为 null）。
  /// - [dirtyContentIds]：当前编辑器中有未保存草稿的内容 ID 集合。
  SyncMergeAction decide({
    required SyncDecodedOp op,
    required SyncRowVersion? localVersion,
    required SyncOutboxEntry? pendingOutbox,
    required Map<String, Object?>? currentLocalRow,
    Set<String> dirtyContentIds = const <String>{},
  }) {
    final String remoteHash =
        op.rowHash.isNotEmpty ? op.rowHash : SyncCodec.hashRow(op.tableName, op.row);

    // 正在编辑器里修改且有未保存草稿的正文：不直接覆写控制器。
    if ((op.tableName == 'content_body_rows' || op.tableName == 'content_rows') &&
        dirtyContentIds.contains(op.rowKey)) {
      return ConflictAction(
        op: op,
        kind: SyncConflictKind.dirtyEditor,
        localHlc: pendingOutbox?.hlc ?? localVersion?.hlc ?? '',
        localPayload: currentLocalRow == null ? null : jsonEncode(currentLocalRow),
        remotePayload: op.row == null ? null : jsonEncode(op.row),
      );
    }

    // 远端版本与本地基线完全一致且无本地未推送改动：直接跳过。
    if (pendingOutbox == null && localVersion != null) {
      if (op.isDelete && localVersion.deleted) {
        return SkipRemoteAction(op);
      }
      if (!op.isDelete && !localVersion.deleted && localVersion.rowHash == remoteHash) {
        return SkipRemoteAction(op);
      }
    }

    // 无本地未推送改动：远端变化直接应用（若 HLC 严格更旧且基线存在则跳过）。
    if (pendingOutbox == null) {
      if (localVersion != null &&
          localVersion.hlc.isNotEmpty &&
          HlcTimestamp.compareEncoded(op.hlc, localVersion.hlc) < 0) {
        return SkipRemoteAction(op);
      }
      return ApplyRemoteAction(op);
    }

    // 双方都有改动：若内容已收敛（均删或哈希一致），自动收敛无冲突。
    final bool localDeleted = pendingOutbox.isDelete || currentLocalRow == null;
    if (localDeleted && op.isDelete) {
      return SkipRemoteAction(op, recordVersion: true);
    }
    final String localHash =
        localDeleted ? '' : SyncCodec.hashRow(op.tableName, currentLocalRow);
    if (!localDeleted && !op.isDelete && localHash == remoteHash) {
      return SkipRemoteAction(op, recordVersion: true);
    }

    // 判定真实冲突类型。
    final SyncConflictKind kind;
    if (localDeleted && !op.isDelete) {
      kind = SyncConflictKind.deleteUpdate;
    } else if (!localDeleted && op.isDelete) {
      kind = SyncConflictKind.updateDelete;
    } else {
      kind = SyncConflictKind.updateUpdate;
    }

    return ConflictAction(
      op: op,
      kind: kind,
      localHlc: pendingOutbox.hlc.isNotEmpty
          ? pendingOutbox.hlc
          : (localVersion?.hlc ?? ''),
      localPayload: localDeleted ? null : jsonEncode(currentLocalRow),
      remotePayload: op.row == null ? null : jsonEncode(op.row),
    );
  }
}
