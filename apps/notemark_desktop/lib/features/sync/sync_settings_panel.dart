import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_design_system/notemark_design_system.dart';
import 'package:path/path.dart' as p;

import '../remote_files/remote_trust_store.dart';
import 'sync_providers.dart';
import 'sync_runtime.dart';

/// 同步设置面板。
///
/// 沿用应用设置页的中性层级：顶部状态带呈现连接与待处理计数，
/// 下方依次排列同步服务、当前空间与跨空间配置。
class SyncSettingsPanel extends ConsumerStatefulWidget {
  const SyncSettingsPanel({super.key});

  @override
  ConsumerState<SyncSettingsPanel> createState() => _SyncSettingsPanelState();
}

class _SyncSettingsPanelState extends ConsumerState<SyncSettingsPanel> {
  bool _busy = false;
  String? _bannerText;
  NotemarkTone _bannerTone = NotemarkTone.neutral;

  final TextEditingController _syncSpaceIdController = TextEditingController();
  final TextEditingController _passphraseController = TextEditingController();
  final TextEditingController _globalScopeIdController = TextEditingController();
  final TextEditingController _globalPassphraseController =
      TextEditingController();

  String? _boundSpaceKey;
  String? _boundGlobalKey;
  bool _hasSpacePassphrase = false;
  bool _hasGlobalPassphrase = false;

  @override
  void dispose() {
    _syncSpaceIdController.dispose();
    _passphraseController.dispose();
    _globalScopeIdController.dispose();
    _globalPassphraseController.dispose();
    super.dispose();
  }

  void _notify(
    String text, {
    NotemarkTone tone = NotemarkTone.success,
    bool inline = true,
  }) {
    if (!mounted) return;
    if (inline) {
      setState(() {
        _bannerText = text;
        _bannerTone = tone;
      });
    }
    NotemarkToast.show(context, text, tone: tone);
  }

  void _syncControllers({
    required String spaceKey,
    required String spaceScopeId,
    required String globalKey,
    required String globalScopeId,
  }) {
    if (_boundSpaceKey != spaceKey) {
      _boundSpaceKey = spaceKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _syncSpaceIdController.text = spaceScopeId;
        _passphraseController.clear();
        _refreshPassphraseHint(spaceScopeId, isGlobal: false);
      });
    }
    if (_boundGlobalKey != globalKey) {
      _boundGlobalKey = globalKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _globalScopeIdController.text = globalScopeId;
        _globalPassphraseController.clear();
        _refreshPassphraseHint(globalScopeId, isGlobal: true);
      });
    }
  }

  Future<void> _refreshPassphraseHint(
    String scopeId, {
    required bool isGlobal,
  }) async {
    if (scopeId.isEmpty) return;
    final String? stored = await ref
        .read(syncSecureStorageProvider)
        .read(SyncSecretKeys.passphrase(scopeId));
    if (!mounted) return;
    setState(() {
      final bool exists = stored != null && stored.isNotEmpty;
      if (isGlobal) {
        _hasGlobalPassphrase = exists;
      } else {
        _hasSpacePassphrase = exists;
      }
    });
  }

  Future<void> _copyId(String value, String label) async {
    if (value.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: value.trim()));
    _notify('已复制$label', inline: false);
  }

  void _generateId(TextEditingController controller) {
    final String id = ref.read(appDependenciesProvider).ids.newId();
    setState(() => controller.text = id);
  }

  Future<void> _saveServerDialog([SyncServerProfile? existing]) async {
    final SyncServerProfile? saved = await showNotemarkDialog<SyncServerProfile>(
      context: context,
      builder: (BuildContext dialogContext) => _ServerEditorDialog(
        existing: existing,
        secureStorage: ref.read(syncSecureStorageProvider),
        idGenerator: ref.read(appDependenciesProvider).ids,
      ),
    );
    if (saved == null) return;
    await ref.read(syncProfileRepositoryProvider).saveServer(saved);
    ref.invalidate(syncServersProvider);
    _notify(existing == null ? '已添加服务「${saved.name}」' : '已保存服务「${saved.name}」');
  }

  Future<RemoteHostTrust?> _askSftpTrust(
    String host,
    RemoteHostTrust offered, {
    required RemoteHostTrust? known,
  }) async {
    if (!mounted) return null;
    final bool changed = known != null && known != offered;
    final bool? accepted = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        icon: LucideIcon(changed ? 'triangle-alert' : 'shield'),
        title: Text(changed ? '主机指纹已变化' : '确认主机指纹'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              changed
                  ? '返回的指纹与上次记录不一致。除非服务器更换过密钥，否则请取消连接。'
                  : '首次连接需要核验指纹。确认后本机会记住它，后续同步自动复用。',
            ),
            const SizedBox(height: AppSpacing.md),
            AppSelectableText(
              '$host\n${offered.type}\n${offered.fingerprint}',
              style: const TextStyle(
                fontFamily: NotemarkTheme.monoFont,
                fontFamilyFallback: NotemarkTheme.monoFallback,
                fontSize: AppTextSize.footnote,
                height: 1.6,
              ),
            ),
            if (changed) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              Text(
                '上次记录：${known.fingerprint}',
                style: TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontSize: AppTextSize.footnote,
                  color: Theme.of(dialogContext).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(changed ? '更新并信任' : '信任并保存'),
          ),
        ],
      ),
    );
    return accepted == true ? offered : null;
  }

  Future<void> _testServer(SyncServerProfile profile) async {
    setState(() {
      _busy = true;
      _bannerText = null;
    });
    try {
      final backend = await createSyncBackend(
        profile: profile,
        scopeKind: SyncScopeKind.space,
        deviceId: 'ping-probe',
        secureStorage: ref.read(syncSecureStorageProvider),
        dataRoot: ref.read(appDependenciesProvider).environment.dataRoot,
        readCurrentCursor: () => SyncCursor.initial,
        askTrust: _askSftpTrust,
      );
      try {
        await backend.transport.ping();
      } finally {
        await backend.transport.close();
      }
      _notify('「${profile.name}」连接正常');
    } catch (error) {
      _notify(_describeError('连接测试失败', error), tone: NotemarkTone.danger);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteServer(SyncServerProfile profile) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('删除服务'),
        content: Text('将移除「${profile.name}」及其在本机保存的访问凭据。远端数据不会被删除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref.read(syncProfileRepositoryProvider).deleteServer(profile.id);
    await ref
        .read(syncSecureStorageProvider)
        .delete(SyncSecretKeys.serverAuth(profile.id));
    ref.invalidate(syncServersProvider);
    _notify('已删除服务「${profile.name}」');
  }

  Future<void> _saveSpaceBinding(
    SyncSpaceBinding binding, {
    bool showToast = false,
  }) async {
    final String scopeId = _syncSpaceIdController.text.trim().isEmpty
        ? binding.syncSpaceId
        : _syncSpaceIdController.text.trim();
    final SyncSpaceBinding next = binding.copyWith(syncSpaceId: scopeId);
    await ref.read(syncProfileRepositoryProvider).saveSpaceBinding(next);
    final String passphrase = _passphraseController.text.trim();
    if (passphrase.isNotEmpty) {
      await ref
          .read(syncSecureStorageProvider)
          .write(SyncSecretKeys.passphrase(scopeId), passphrase);
      _passphraseController.clear();
      _hasSpacePassphrase = true;
    }
    ref.invalidate(activeSpaceSyncBindingProvider);
    ref.invalidate(activeSpaceSyncStatusProvider);
    if (showToast) {
      _notify('设置已保存');
    }
  }

  Future<void> _saveGlobalBinding(
    SyncGlobalBinding binding, {
    bool showToast = false,
  }) async {
    final String scopeId = _globalScopeIdController.text.trim().isEmpty
        ? binding.globalScopeId
        : _globalScopeIdController.text.trim();
    final SyncGlobalBinding next = binding.copyWith(globalScopeId: scopeId);
    await ref.read(syncProfileRepositoryProvider).saveGlobalBinding(next);
    final String passphrase = _globalPassphraseController.text.trim();
    if (passphrase.isNotEmpty) {
      await ref
          .read(syncSecureStorageProvider)
          .write(SyncSecretKeys.passphrase(scopeId), passphrase);
      _globalPassphraseController.clear();
      _hasGlobalPassphrase = true;
    }
    ref.invalidate(syncGlobalBindingProvider);
    if (showToast) {
      _notify('跨空间设置已保存');
    }
  }

  Future<void> _runSpaceAction({required bool previewOnly}) async {
    setState(() {
      _busy = true;
      _bannerText = null;
    });
    try {
      final SyncRuntimeController runtime = ref.read(syncRuntimeProvider.notifier);
      if (previewOnly) {
        final SyncPreview preview = await runtime.previewSpace();
        if (!preview.hasChanges &&
            preview.plannedUploadBlobs == 0 &&
            preview.plannedDownloadBlobs == 0) {
          _notify('当前空间已是最新，无需同步', tone: NotemarkTone.neutral);
        } else {
          _notify(
            '检查完成：待上传 ${preview.localPendingCount} 项，待接收 ${preview.remoteOpCount} 项，'
            '附件上传 ${preview.plannedUploadBlobs}、下载 ${preview.plannedDownloadBlobs}，'
            '冲突 ${preview.conflicts.length} 项',
            tone: preview.conflicts.isEmpty
                ? NotemarkTone.neutral
                : NotemarkTone.warning,
          );
        }
      } else {
        final SyncResult? result = await runtime.syncSpaceNow();
        if (result == null) {
          _notify('同步正在进行中，请稍候', tone: NotemarkTone.neutral);
        } else {
          _notify(
            '同步完成：接收 ${result.appliedChanges} 项，上传 ${result.pushedOps} 项'
            '${result.newConflicts > 0 ? '，产生 ${result.newConflicts} 项冲突' : ''}',
            tone: result.newConflicts > 0
                ? NotemarkTone.warning
                : NotemarkTone.success,
          );
        }
      }
    } catch (error) {
      _notify(
        _describeError(previewOnly ? '检查更新失败' : '同步失败', error),
        tone: NotemarkTone.danger,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runGlobalAction({required bool previewOnly}) async {
    setState(() {
      _busy = true;
      _bannerText = null;
    });
    try {
      final SyncRuntimeController runtime = ref.read(syncRuntimeProvider.notifier);
      if (previewOnly) {
        final preview = await runtime.previewGlobal();
        _notify(
          '检查完成：待上传 ${preview.localChanges} 项，待接收 ${preview.remoteChanges} 项，待上传字体 ${preview.fontUploads} 个',
          tone: NotemarkTone.neutral,
        );
      } else {
        final SyncResult result = await runtime.syncGlobalNow();
        _notify('跨空间同步完成：接收 ${result.appliedChanges} 项，上传 ${result.pushedOps} 项');
      }
    } catch (error) {
      _notify(
        _describeError(previewOnly ? '检查更新失败' : '跨空间同步失败', error),
        tone: NotemarkTone.danger,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openConflictsDialog(SyncSpaceBinding binding) async {
    final AppDependencies deps = ref.read(appDependenciesProvider);
    final NotemarkDatabase db = NotemarkDatabase.openSpace(
      deps.paths.databaseFile(binding.localSpaceId),
    );
    final List<SyncConflictRecord> open;
    try {
      open = SyncStateStore(db).listOpenConflicts();
    } finally {
      db.close();
    }
    if (!mounted) return;
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('待处理冲突'),
        content: SizedBox(
          width: 520,
          child: open.isEmpty
              ? const Text('当前没有需要处理的冲突。')
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: open.length,
                  separatorBuilder: (_, _) => const Divider(height: AppSpacing.lg),
                  itemBuilder: (BuildContext ctx, int idx) {
                    final SyncConflictRecord c = open[idx];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                _tableLabel(c.tableName),
                                style: Theme.of(ctx).textTheme.titleSmall,
                              ),
                            ),
                            NotemarkPill(
                              label: c.kind.label,
                              tone: Theme.of(ctx).colorScheme.error,
                              toned: true,
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          c.rowKey,
                          style: TextStyle(
                            fontFamily: NotemarkTheme.monoFont,
                            fontFamilyFallback: NotemarkTheme.monoFallback,
                            fontSize: AppTextSize.footnote,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.xs,
                          children: <Widget>[
                            OutlinedButton(
                              onPressed: () async {
                                await ref
                                    .read(syncRuntimeProvider.notifier)
                                    .resolveConflict(
                                      c.id,
                                      SyncConflictResolution.keepLocal,
                                    );
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                _notify('已保留本地版本');
                              },
                              child: const Text('保留本地'),
                            ),
                            OutlinedButton(
                              onPressed: () async {
                                await ref
                                    .read(syncRuntimeProvider.notifier)
                                    .resolveConflict(
                                      c.id,
                                      SyncConflictResolution.useRemote,
                                    );
                                if (dialogContext.mounted) {
                                  Navigator.of(dialogContext).pop();
                                }
                                _notify('已采用远端版本');
                              },
                              child: const Text('采用远端'),
                            ),
                            if (c.tableName == 'content_body_rows')
                              FilledButton.tonal(
                                onPressed: () async {
                                  await ref
                                      .read(syncRuntimeProvider.notifier)
                                      .resolveConflict(
                                        c.id,
                                        SyncConflictResolution.keepBothAsCopy,
                                      );
                                  if (dialogContext.mounted) {
                                    Navigator.of(dialogContext).pop();
                                  }
                                  _notify('已另存为冲突副本');
                                },
                                child: const Text('另存副本'),
                              ),
                          ],
                        ),
                      ],
                    );
                  },
                ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<void> _openRollbackDialog() async {
    final List<File> backups = ref.read(syncRuntimeProvider.notifier).listBackups();
    if (!mounted) return;
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('恢复同步前备份'),
        content: SizedBox(
          width: 480,
          child: backups.isEmpty
              ? const Text('还没有同步前自动生成的备份。执行手动同步后会自动保留最近 3 份。')
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: backups.length,
                  separatorBuilder: (_, _) => const Divider(height: AppSpacing.sm),
                  itemBuilder: (BuildContext ctx, int idx) {
                    final File file = backups[idx];
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        _formatBackupLabel(file.path),
                        style: const TextStyle(
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      subtitle: Text(
                        _formatBytes(file.lengthSync()),
                        style: const TextStyle(
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                      trailing: FilledButton.tonal(
                        onPressed: () async {
                          final bool? confirmed = await showNotemarkDialog<bool>(
                            context: dialogContext,
                            builder: (BuildContext confirmCtx) => AlertDialog(
                              title: const Text('确认恢复备份'),
                              content: const Text(
                                '恢复会覆盖当前空间的已同步数据，且不会删除备份文件本身。',
                              ),
                              actions: <Widget>[
                                TextButton(
                                  onPressed: () =>
                                      Navigator.of(confirmCtx).pop(false),
                                  child: const Text('取消'),
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      Navigator.of(confirmCtx).pop(true),
                                  child: const Text('恢复'),
                                ),
                              ],
                            ),
                          );
                          if (confirmed != true) return;
                          try {
                            await ref
                                .read(syncRuntimeProvider.notifier)
                                .rollbackToBackup(file.path);
                            if (dialogContext.mounted) {
                              Navigator.of(dialogContext).pop();
                            }
                            _notify('已恢复备份');
                          } catch (error) {
                            _notify(
                              _describeError('恢复失败', error),
                              tone: NotemarkTone.danger,
                            );
                          }
                        },
                        child: const Text('恢复'),
                      ),
                    );
                  },
                ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmSensitiveDomain(SyncDomain domain) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        icon: const LucideIcon('shield'),
        title: Text('开启「${domain.label}」'),
        content: const Text(
          '此项包含密钥或连接口令，传输前会使用你的加密口令在本机加密。'
          'SSH 私钥文件不会自动上传。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('开启'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  @override
  Widget build(BuildContext context) {
    final List<SyncServerProfile> servers =
        ref.watch(syncServersProvider).value ?? const <SyncServerProfile>[];
    final SpaceDescriptor? activeSpace = ref.watch(activeSpaceProvider);
    final SyncSpaceBinding? savedSpaceBinding =
        ref.watch(activeSpaceSyncBindingProvider).value;
    final SyncGlobalBinding? savedGlobalBinding =
        ref.watch(syncGlobalBindingProvider).value;
    final SyncStatusSnapshot status = ref.watch(syncRuntimeProvider);

    final SyncSpaceBinding? spaceBinding = activeSpace == null
        ? null
        : (savedSpaceBinding ??
              SyncSpaceBinding(
                localSpaceId: activeSpace.id,
                serverId: servers.isEmpty ? '' : servers.first.id,
                syncSpaceId: activeSpace.id,
                enabled: false,
              ));
    final SyncGlobalBinding globalBinding =
        savedGlobalBinding ??
        SyncGlobalBinding(
          serverId: servers.isEmpty ? '' : servers.first.id,
          globalScopeId: 'global-default',
        );

    if (spaceBinding != null) {
      _syncControllers(
        spaceKey: '${spaceBinding.localSpaceId}|${spaceBinding.syncSpaceId}',
        spaceScopeId: spaceBinding.syncSpaceId,
        globalKey: globalBinding.globalScopeId,
        globalScopeId: globalBinding.globalScopeId,
      );
    }

    final List<SyncServerProfile> realtimeServers = servers
        .where((SyncServerProfile s) => s.kind.isDedicatedServer)
        .toList();
    final List<SyncServerProfile> storageServers = servers
        .where((SyncServerProfile s) => !s.kind.isDedicatedServer)
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkAnimatedExpand(
          expanded: _busy || status.phase == SyncPhase.syncing,
          duration: AppDuration.fast,
          fade: false,
          child: const Padding(
            padding: EdgeInsets.only(bottom: AppSpacing.md),
            child: LinearProgressIndicator(),
          ),
        ),
        if (_bannerText != null) ...<Widget>[
          NotemarkBanner(
            tone: _bannerTone,
            icon: LucideIcon(
              _bannerTone == NotemarkTone.danger
                  ? 'circle-alert'
                  : _bannerTone == NotemarkTone.warning
                  ? 'triangle-alert'
                  : 'info',
            ),
            message: _bannerText!,
            onDismiss: () => setState(() => _bannerText = null),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (servers.isEmpty)
          _buildEmptyOnboarding(context)
        else ...<Widget>[
          if (activeSpace != null && spaceBinding != null) ...<Widget>[
            _buildStatusStrip(context, activeSpace, servers, spaceBinding, status),
            const SizedBox(height: AppSpacing.xl),
          ],
          _buildServersSection(context, realtimeServers, storageServers),
          if (activeSpace != null && spaceBinding != null) ...<Widget>[
            const SizedBox(height: AppSpacing.xl),
            _buildSpaceSection(context, activeSpace, servers, spaceBinding, status),
          ],
          const SizedBox(height: AppSpacing.xl),
          _buildGlobalSection(context, servers, globalBinding),
        ],
      ],
    );
  }

  Widget _buildEmptyOnboarding(BuildContext context) {
    return NotemarkPanel(
      children: <Widget>[
        NotemarkEmptyState(
          icon: const LucideIcon('cloud'),
          title: '尚未配置同步服务',
          message: '添加一个实时同步服务，或连接 S3、WebDAV、SFTP 存储开始跨设备同步。',
          action: FilledButton.icon(
            onPressed: _busy ? null : () => _saveServerDialog(),
            icon: const LucideIcon('plus', size: 15),
            label: const Text('添加服务'),
          ),
        ),
      ],
    );
  }

  /// 签名状态带：一屏呈现运行状态、等宽数字指标与主次动作。
  Widget _buildStatusStrip(
    BuildContext context,
    SpaceDescriptor activeSpace,
    List<SyncServerProfile> servers,
    SyncSpaceBinding binding,
    SyncStatusSnapshot status,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final Color dotColor = switch (status.phase) {
      SyncPhase.connected => const Color(0xFF2E9A62),
      SyncPhase.syncing || SyncPhase.connecting => scheme.primary,
      SyncPhase.backoff => const Color(0xFFC2820A),
      SyncPhase.error => scheme.error,
      SyncPhase.manualIdle => scheme.onSurfaceVariant,
      SyncPhase.disabled => scheme.outline,
    };
    final bool canSync = binding.enabled && servers.isNotEmpty && !_busy;

    return NotemarkPanel(
      divider: false,
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      NotemarkStatusDot(
                        color: dotColor,
                        size: 8,
                        glow: status.phase == SyncPhase.connected,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        status.phase.label,
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      NotemarkPill(
                        label: status.mode.label,
                        toned: status.mode == SyncMode.streaming,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    status.lastSyncMs == null
                        ? '${activeSpace.name} · 尚未完成同步'
                        : '${activeSpace.name} · 上次同步 ${_formatRelativeTime(status.lastSyncMs!)}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            OutlinedButton(
              onPressed: canSync ? () => _runSpaceAction(previewOnly: true) : null,
              child: const Text('检查更新'),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton(
              onPressed: canSync ? () => _runSpaceAction(previewOnly: false) : null,
              child: const Text('立即同步'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Row(
          children: <Widget>[
            Expanded(
              child: _metricCell(
                context,
                label: '待上传',
                value: '${status.pendingOutboxCount}',
              ),
            ),
            Expanded(
              child: _metricCell(
                context,
                label: '待处理冲突',
                value: '${status.openConflictCount}',
                alert: status.openConflictCount > 0,
              ),
            ),
            Expanded(
              child: _metricCell(
                context,
                label: '已启用域',
                value: '${binding.enabledDomains.length}',
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _metricCell(
    BuildContext context, {
    required String label,
    required String value,
    bool alert = false,
  }) {
    final ThemeData theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          value,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w600,
            color: alert ? theme.colorScheme.error : theme.colorScheme.onSurface,
            fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildServersSection(
    BuildContext context,
    List<SyncServerProfile> realtime,
    List<SyncServerProfile> storage,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '同步服务',
          subtitle: '实时同步服务支持即时更新，对象与文件存储适合手动或定时检查',
          trailing: OutlinedButton.icon(
            onPressed: _busy ? null : () => _saveServerDialog(),
            icon: const LucideIcon('plus', size: 14),
            label: const Text('添加服务'),
          ),
        ),
        if (realtime.isNotEmpty) ...<Widget>[
          const _GroupCaption('实时同步服务'),
          const SizedBox(height: AppSpacing.xs),
          NotemarkPanel(
            children: <Widget>[
              for (final SyncServerProfile s in realtime) _serverRow(context, s),
            ],
          ),
        ],
        if (realtime.isNotEmpty && storage.isNotEmpty)
          const SizedBox(height: AppSpacing.md),
        if (storage.isNotEmpty) ...<Widget>[
          const _GroupCaption('对象与文件存储'),
          const SizedBox(height: AppSpacing.xs),
          NotemarkPanel(
            children: <Widget>[
              for (final SyncServerProfile s in storage) _serverRow(context, s),
            ],
          ),
        ],
      ],
    );
  }

  Widget _serverRow(BuildContext context, SyncServerProfile server) {
    final ThemeData theme = Theme.of(context);
    final String capabilityLabel = server.capabilities.supportsRealtimeStream
        ? '实时'
        : server.capabilities.supportsPolling
        ? '定时检查'
        : '仅手动';
    final String iconName = switch (server.kind) {
      SyncServerKind.cubirdServer => 'cloud',
      SyncServerKind.s3 => 'database',
      SyncServerKind.webdav => 'folder',
      SyncServerKind.sftp => 'terminal',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        children: <Widget>[
          NotemarkIconTile(icon: LucideIcon(iconName), size: 28),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        server.name,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    NotemarkPill(
                      label: _serverKindShortLabel(server.kind),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    NotemarkPill(
                      label: capabilityLabel,
                      toned: server.capabilities.supportsRealtimeStream,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  server.endpoint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: NotemarkTheme.monoFont,
                    fontFamilyFallback: NotemarkTheme.monoFallback,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (server.capabilities.rateLimitHint != null) ...<Widget>[
                  const SizedBox(height: 2),
                  Text(
                    server.capabilities.rateLimitHint!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          TextButton(
            onPressed: _busy ? null : () => _testServer(server),
            child: const Text('测试'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _saveServerDialog(server),
            child: const Text('编辑'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _deleteServer(server),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  Widget _buildSpaceSection(
    BuildContext context,
    SpaceDescriptor activeSpace,
    List<SyncServerProfile> servers,
    SyncSpaceBinding binding,
    SyncStatusSnapshot status,
  ) {
    final SyncServerProfile? server = servers
        .where((SyncServerProfile s) => s.id == binding.serverId)
        .firstOrNull;
    final SyncServerCapabilities? caps = server?.capabilities;
    final SyncMode effectiveMode =
        caps == null ? binding.mode : caps.resolveMode(binding.mode);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '当前空间',
          subtitle: '会话记录与项目协作仅留在本机，以下设置只作用于「${activeSpace.name}」',
          trailing: Wrap(
            spacing: AppSpacing.xs,
            children: <Widget>[
              TextButton(
                onPressed: () => _openConflictsDialog(binding),
                child: Text(
                  status.openConflictCount > 0
                      ? '冲突（${status.openConflictCount}）'
                      : '冲突',
                ),
              ),
              TextButton(
                onPressed: _openRollbackDialog,
                child: const Text('恢复备份'),
              ),
            ],
          ),
        ),
        NotemarkPanel(
          children: <Widget>[
            NotemarkSettingRow(
              icon: const LucideIcon('link'),
              title: '连接服务',
              description: '切换服务会自动匹配可用的同步方式',
              trailing: SizedBox(
                width: 240,
                child: DropdownButtonFormField<String>(
                  key: ValueKey<String>('space-server-${binding.serverId}'),
                  initialValue: server?.id,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.sm,
                    ),
                  ),
                  items: <DropdownMenuItem<String>>[
                    for (final SyncServerProfile s in servers)
                      DropdownMenuItem<String>(
                        value: s.id,
                        child: Text(s.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (String? id) {
                    if (id == null) return;
                    final SyncServerProfile next =
                        servers.firstWhere((SyncServerProfile s) => s.id == id);
                    _saveSpaceBinding(
                      binding.copyWith(
                        serverId: id,
                        mode: next.capabilities.resolveMode(binding.mode),
                        enabled: true,
                      ),
                    );
                  },
                ),
              ),
            ),
            NotemarkSettingRow(
              icon: const LucideIcon('tag'),
              title: '同步标识',
              description: '多台设备填写相同标识即可关联同一空间',
              trailing: SizedBox(
                width: 300,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _syncSpaceIdController,
                        style: const TextStyle(
                          fontFamily: NotemarkTheme.monoFont,
                          fontFamilyFallback: NotemarkTheme.monoFallback,
                          fontSize: AppTextSize.footnote,
                        ),
                        decoration: const InputDecoration(isDense: true),
                      ),
                    ),
                    IconButton(
                      tooltip: '复制标识',
                      onPressed: () =>
                          _copyId(_syncSpaceIdController.text, '同步标识'),
                      icon: const LucideIcon('copy', size: 15),
                    ),
                    IconButton(
                      tooltip: '随机生成',
                      onPressed: () => _generateId(_syncSpaceIdController),
                      icon: const LucideIcon('refresh-cw', size: 15),
                    ),
                  ],
                ),
              ),
            ),
            NotemarkSettingRow(
              icon: const LucideIcon('lock'),
              title: '加密口令',
              description: '数据离开本机前使用此口令加密，服务端无法查看明文',
              trailing: SizedBox(
                width: 240,
                child: TextField(
                  controller: _passphraseController,
                  obscureText: true,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: _hasSpacePassphrase ? '已保存，留空保持不变' : '请输入强口令',
                  ),
                ),
              ),
            ),
            NotemarkSettingRow(
              icon: const LucideIcon('activity'),
              title: '同步方式',
              description: _modeDescription(effectiveMode, caps),
              trailing: SegmentedButton<SyncMode>(
                showSelectedIcon: false,
                segments: <ButtonSegment<SyncMode>>[
                  ButtonSegment<SyncMode>(
                    value: SyncMode.manual,
                    label: const Text('手动'),
                    enabled: caps?.supportsManual ?? true,
                  ),
                  ButtonSegment<SyncMode>(
                    value: SyncMode.polling,
                    label: const Text('定时'),
                    enabled: caps?.supportsPolling ?? false,
                  ),
                  ButtonSegment<SyncMode>(
                    value: SyncMode.streaming,
                    label: const Text('实时'),
                    enabled: caps?.supportsRealtimeStream ?? false,
                  ),
                ],
                selected: <SyncMode>{effectiveMode},
                onSelectionChanged: (Set<SyncMode> next) {
                  if (next.isEmpty) return;
                  _saveSpaceBinding(
                    binding.copyWith(mode: next.first, enabled: true),
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        const _GroupCaption('同步内容'),
        const SizedBox(height: AppSpacing.xs),
        NotemarkPanel(
          children: <Widget>[
            for (final SyncDomain domain in SyncDomain.values.where(
              (SyncDomain d) => d.scope == SyncScopeKind.space,
            ))
              NotemarkSettingRow(
                icon: LucideIcon(_domainIcon(domain)),
                title: domain.label,
                description: _domainHint(domain),
                trailing: Switch(
                  value: binding.enabledDomains.contains(domain),
                  onChanged: (bool selected) {
                    final Set<SyncDomain> next =
                        Set<SyncDomain>.from(binding.enabledDomains);
                    if (selected) {
                      next.add(domain);
                    } else {
                      next.remove(domain);
                    }
                    _saveSpaceBinding(
                      binding.copyWith(enabledDomains: next, enabled: true),
                    );
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton.tonal(
            onPressed: _busy || server == null
                ? null
                : () => _saveSpaceBinding(
                    binding.copyWith(enabled: true),
                    showToast: true,
                  ),
            child: const Text('保存设置'),
          ),
        ),
      ],
    );
  }

  Widget _buildGlobalSection(
    BuildContext context,
    List<SyncServerProfile> servers,
    SyncGlobalBinding binding,
  ) {
    final SyncServerProfile? server = servers
        .where((SyncServerProfile s) => s.id == binding.serverId)
        .firstOrNull;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NotemarkSectionHeader(
          title: '跨空间配置',
          subtitle: '在所有数据空间之间共用外观、AI 偏好与可选凭据',
          trailing: Switch(
            value: binding.enabled,
            onChanged: (bool value) =>
                _saveGlobalBinding(binding.copyWith(enabled: value)),
          ),
        ),
        NotemarkAnimatedExpand(
          expanded: binding.enabled,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              NotemarkPanel(
                children: <Widget>[
                  NotemarkSettingRow(
                    icon: const LucideIcon('link'),
                    title: '连接服务',
                    trailing: SizedBox(
                      width: 240,
                      child: DropdownButtonFormField<String>(
                        key: ValueKey<String>('global-server-${binding.serverId}'),
                        initialValue: server?.id,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: AppSpacing.sm,
                            vertical: AppSpacing.sm,
                          ),
                        ),
                        items: <DropdownMenuItem<String>>[
                          for (final SyncServerProfile s in servers)
                            DropdownMenuItem<String>(
                              value: s.id,
                              child: Text(s.name, overflow: TextOverflow.ellipsis),
                            ),
                        ],
                        onChanged: (String? id) {
                          if (id == null) return;
                          _saveGlobalBinding(binding.copyWith(serverId: id));
                        },
                      ),
                    ),
                  ),
                  NotemarkSettingRow(
                    icon: const LucideIcon('tag'),
                    title: '配置标识',
                    trailing: SizedBox(
                      width: 300,
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: TextField(
                              controller: _globalScopeIdController,
                              style: const TextStyle(
                                fontFamily: NotemarkTheme.monoFont,
                                fontFamilyFallback: NotemarkTheme.monoFallback,
                                fontSize: AppTextSize.footnote,
                              ),
                              decoration: const InputDecoration(isDense: true),
                            ),
                          ),
                          IconButton(
                            tooltip: '复制标识',
                            onPressed: () =>
                                _copyId(_globalScopeIdController.text, '配置标识'),
                            icon: const LucideIcon('copy', size: 15),
                          ),
                          IconButton(
                            tooltip: '随机生成',
                            onPressed: () =>
                                _generateId(_globalScopeIdController),
                            icon: const LucideIcon('refresh-cw', size: 15),
                          ),
                        ],
                      ),
                    ),
                  ),
                  NotemarkSettingRow(
                    icon: const LucideIcon('lock'),
                    title: '加密口令',
                    trailing: SizedBox(
                      width: 240,
                      child: TextField(
                        controller: _globalPassphraseController,
                        obscureText: true,
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: _hasGlobalPassphrase
                              ? '已保存，留空保持不变'
                              : '请输入强口令',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              NotemarkPanel(
                children: <Widget>[
                  for (final SyncDomain domain in SyncDomain.values.where(
                    (SyncDomain d) => d.scope == SyncScopeKind.global,
                  ))
                    NotemarkSettingRow(
                      icon: LucideIcon(_domainIcon(domain)),
                      title: domain.isSensitive
                          ? '${domain.label} · 敏感'
                          : domain.label,
                      description: _domainHint(domain),
                      trailing: Switch(
                        value: binding.enabledDomains.contains(domain),
                        onChanged: (bool selected) async {
                          if (selected && domain.isSensitive) {
                            final bool ok = await _confirmSensitiveDomain(domain);
                            if (!ok) return;
                          }
                          final Set<SyncDomain> next =
                              Set<SyncDomain>.from(binding.enabledDomains);
                          if (selected) {
                            next.add(domain);
                          } else {
                            next.remove(domain);
                          }
                          await _saveGlobalBinding(
                            binding.copyWith(enabledDomains: next),
                          );
                        },
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: <Widget>[
                  FilledButton.tonal(
                    onPressed: _busy
                        ? null
                        : () => _saveGlobalBinding(binding, showToast: true),
                    child: const Text('保存设置'),
                  ),
                  OutlinedButton(
                    onPressed: _busy
                        ? null
                        : () => _runGlobalAction(previewOnly: true),
                    child: const Text('检查更新'),
                  ),
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _runGlobalAction(previewOnly: false),
                    child: const Text('立即同步'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _modeDescription(SyncMode mode, SyncServerCapabilities? caps) {
    if (mode == SyncMode.streaming) {
      return '变更自动推送，远端更新即时抵达';
    }
    if (mode == SyncMode.polling) {
      return '每隔一段时间检查远端变化，适合对象与 SFTP 存储';
    }
    if (caps != null && !caps.supportsPolling && !caps.supportsRealtimeStream) {
      return caps.rateLimitHint ?? '当前服务仅支持手动同步';
    }
    return '仅在你点击「立即同步」时上传和接收';
  }

  String _describeError(String prefix, Object error) {
    if (error is SyncAuthFailure) return '$prefix：凭据无效，请检查 Token 或密码。';
    if (error is SyncCryptoFailure) return '$prefix：加密口令不匹配或数据已损坏。';
    if (error is SyncRateLimitedFailure) return '$prefix：请求过于频繁，请稍后再试。';
    if (error is SyncVersionConflict) return '$prefix：远端已有更新，请先检查更新。';
    return '$prefix：$error';
  }

  String _formatRelativeTime(int timestampMs) {
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final Duration diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.month}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  String _formatBackupLabel(String filePath) {
    final String name = p.basenameWithoutExtension(filePath);
    final String rawMs = name.replaceFirst('pre-sync-', '');
    final int? ms = int.tryParse(rawMs);
    if (ms == null) return name;
    final DateTime dt = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _tableLabel(String tableName) => switch (tableName) {
    'content_body_rows' => '正文内容',
    'content_rows' => '文档信息',
    'todo_rows' => '待办事项',
    'tags' => '标签',
    'memories' => 'AI 长期记忆',
    _ => tableName,
  };

  String _serverKindShortLabel(SyncServerKind kind) => switch (kind) {
    SyncServerKind.cubirdServer => 'Cloudflare',
    SyncServerKind.s3 => 'S3',
    SyncServerKind.webdav => 'WebDAV',
    SyncServerKind.sftp => 'SFTP',
  };

  String _domainIcon(SyncDomain domain) => switch (domain) {
    SyncDomain.knowledge => 'book-open',
    SyncDomain.todos => 'list-checks',
    SyncDomain.attachments => 'paperclip',
    SyncDomain.memories => 'brain',
    SyncDomain.learning => 'library',
    SyncDomain.appSettings => 'sun',
    SyncDomain.aiConfig => 'sliders-horizontal',
    SyncDomain.piGlobalConfig => 'terminal',
    SyncDomain.spaceRegistry => 'layout-grid',
    SyncDomain.aiCredentials => 'key-round',
    SyncDomain.remoteCredentials => 'shield',
  };

  String _domainHint(SyncDomain domain) => switch (domain) {
    SyncDomain.knowledge => '文档、笔记、标签与双链',
    SyncDomain.todos => '任务、子任务与关联资料',
    SyncDomain.attachments => '图片、PDF 与其他引用文件',
    SyncDomain.memories => '记忆条目、实体与知识页',
    SyncDomain.learning => '已收藏的学习条目',
    SyncDomain.appSettings => '主题、字号与自定义字体（窗口托盘保留本机）',
    SyncDomain.aiConfig => '非密钥偏好、技能与提示词',
    SyncDomain.piGlobalConfig => '外部 ~/.pi/agent 配置文件，可能影响独立 CLI',
    SyncDomain.spaceRegistry => '空间名称与顺序，不覆盖本机路径',
    SyncDomain.aiCredentials => '解密后重加密同步，不传本机保险箱主密钥',
    SyncDomain.remoteCredentials => '主机列表与保存口令，不含私钥文件',
  };
}

class _GroupCaption extends StatelessWidget {
  const _GroupCaption(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.xs),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

class _ServerEditorDialog extends StatefulWidget {
  const _ServerEditorDialog({
    required this.secureStorage,
    required this.idGenerator,
    this.existing,
  });

  final SyncServerProfile? existing;
  final SecureStoragePort secureStorage;
  final IdGeneratorPort idGenerator;

  @override
  State<_ServerEditorDialog> createState() => _ServerEditorDialogState();
}

class _ServerEditorDialogState extends State<_ServerEditorDialog> {
  late SyncServerKind _kind =
      widget.existing?.kind ?? SyncServerKind.cubirdServer;
  late final TextEditingController _name = TextEditingController(
    text: widget.existing?.name ?? '',
  );
  late final TextEditingController _endpoint = TextEditingController(
    text: widget.existing?.endpoint ?? '',
  );
  late final TextEditingController _bucket = TextEditingController(
    text: '${widget.existing?.options['bucket'] ?? ''}',
  );
  late final TextEditingController _region = TextEditingController(
    text: '${widget.existing?.options['region'] ?? 'auto'}',
  );
  late bool _pathStyle = widget.existing?.options['pathStyle'] != false;
  late final TextEditingController _sftpPort = TextEditingController(
    text: '${widget.existing?.options['port'] ?? 22}',
  );
  late final TextEditingController _sftpBaseDir = TextEditingController(
    text: '${widget.existing?.options['baseDir'] ?? ''}',
  );
  late final TextEditingController _authPrimary = TextEditingController();
  late final TextEditingController _authSecret = TextEditingController();
  String? _validationError;

  @override
  void dispose() {
    _name.dispose();
    _endpoint.dispose();
    _bucket.dispose();
    _region.dispose();
    _sftpPort.dispose();
    _sftpBaseDir.dispose();
    _authPrimary.dispose();
    _authSecret.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final String name = _name.text.trim();
    final String endpoint = _endpoint.text.trim();
    if (name.isEmpty || endpoint.isEmpty) {
      setState(() => _validationError = '请填写显示名称与服务地址。');
      return;
    }

    int sftpPort = 22;
    if (_kind == SyncServerKind.sftp) {
      final int? parsed = int.tryParse(_sftpPort.text.trim());
      if (parsed == null || parsed < 1 || parsed > 65535) {
        setState(() => _validationError = 'SSH 端口需在 1 至 65535 之间。');
        return;
      }
      sftpPort = parsed;
    }

    setState(() => _validationError = null);
    final String id = widget.existing?.id ?? widget.idGenerator.newId();
    final int now = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> options = <String, dynamic>{
      ...?widget.existing?.options,
      if (_kind == SyncServerKind.s3) ...<String, dynamic>{
        'bucket': _bucket.text.trim(),
        'region': _region.text.trim().isEmpty ? 'auto' : _region.text.trim(),
        'pathStyle': _pathStyle,
      },
      if (_kind == SyncServerKind.sftp) ...<String, dynamic>{
        'host': endpoint,
        'port': sftpPort,
        'baseDir': _sftpBaseDir.text.trim(),
      },
    };

    if (_authPrimary.text.trim().isNotEmpty ||
        _authSecret.text.trim().isNotEmpty) {
      final Map<String, String> secretMap = switch (_kind) {
        SyncServerKind.cubirdServer => <String, String>{
          'bearerToken': _authSecret.text.trim(),
        },
        SyncServerKind.s3 => <String, String>{
          'accessKey': _authPrimary.text.trim(),
          'secretKey': _authSecret.text.trim(),
        },
        SyncServerKind.webdav || SyncServerKind.sftp => <String, String>{
          'username': _authPrimary.text.trim(),
          'password': _authSecret.text.trim(),
        },
      };
      await widget.secureStorage.write(
        SyncSecretKeys.serverAuth(id),
        jsonEncode(secretMap),
      );
    }

    final SyncServerProfile profile = SyncServerProfile(
      id: id,
      name: name,
      kind: _kind,
      endpoint: endpoint,
      capabilities: SyncServerCapabilities.defaultsFor(
        _kind,
        endpoint: endpoint,
      ),
      options: options,
      createdMs: widget.existing?.createdMs ?? now,
      updatedMs: now,
    );
    if (mounted) Navigator.of(context).pop(profile);
  }

  String get _kindCapabilityNote => switch (_kind) {
    SyncServerKind.cubirdServer => '支持实时同步与手动同步，基于 Cloudflare Workers / DO / R2。',
    SyncServerKind.s3 => '支持手动与定时检查，兼容 R2、七牛、B2、RustFS 与 Garage。',
    SyncServerKind.webdav => '坚果云仅允许手动同步；其他 WebDAV 建议间隔不低于 5 分钟。',
    SyncServerKind.sftp => '保存后点击「测试」即可确认并记住主机指纹。',
  };

  @override
  Widget build(BuildContext context) {
    final bool isEdit = widget.existing != null;
    return AlertDialog(
      title: Text(isEdit ? '编辑服务' : '添加服务'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              DropdownButtonFormField<SyncServerKind>(
                key: ValueKey<String>('server-kind-${_kind.wireName}'),
                initialValue: _kind,
                decoration: const InputDecoration(labelText: '连接类型'),
                items: const <DropdownMenuItem<SyncServerKind>>[
                  DropdownMenuItem(
                    value: SyncServerKind.cubirdServer,
                    child: Text('Cloudflare 实时同步'),
                  ),
                  DropdownMenuItem(
                    value: SyncServerKind.s3,
                    child: Text('S3 兼容存储'),
                  ),
                  DropdownMenuItem(
                    value: SyncServerKind.webdav,
                    child: Text('WebDAV'),
                  ),
                  DropdownMenuItem(
                    value: SyncServerKind.sftp,
                    child: Text('SFTP'),
                  ),
                ],
                onChanged: (SyncServerKind? value) {
                  if (value != null) setState(() => _kind = value);
                },
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                _kindCapabilityNote,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: '显示名称'),
              ),
              const SizedBox(height: AppSpacing.sm),
              TextField(
                controller: _endpoint,
                style: const TextStyle(
                  fontFamily: NotemarkTheme.monoFont,
                  fontFamilyFallback: NotemarkTheme.monoFallback,
                  fontSize: AppTextSize.footnote,
                ),
                decoration: InputDecoration(
                  labelText: _kind == SyncServerKind.sftp ? '主机地址' : '服务地址',
                  hintText: switch (_kind) {
                    SyncServerKind.cubirdServer => 'https://sync.example.com',
                    SyncServerKind.s3 => 'https://<account>.r2.cloudflarestorage.com',
                    SyncServerKind.webdav => 'https://dav.jianguoyun.com/dav/Cubird',
                    SyncServerKind.sftp => '192.168.1.10',
                  },
                ),
              ),
              if (_kind == SyncServerKind.s3) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: <Widget>[
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _bucket,
                        decoration: const InputDecoration(labelText: '存储桶'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: TextField(
                        controller: _region,
                        decoration: const InputDecoration(labelText: '区域'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                SwitchListTile(
                  key: const ValueKey<String>('sync-s3-path-style'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('使用兼容路径地址'),
                  subtitle: const Text('R2、RustFS、Garage 保持开启；七牛云请关闭'),
                  value: _pathStyle,
                  onChanged: (bool value) => setState(() => _pathStyle = value),
                ),
              ],
              if (_kind == SyncServerKind.sftp) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: <Widget>[
                    SizedBox(
                      width: 112,
                      child: TextField(
                        key: const ValueKey<String>('sync-sftp-port'),
                        controller: _sftpPort,
                        keyboardType: TextInputType.number,
                        style: const TextStyle(
                          fontFeatures: <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                        decoration: const InputDecoration(labelText: '端口'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: TextField(
                        key: const ValueKey<String>('sync-sftp-base-dir'),
                        controller: _sftpBaseDir,
                        style: const TextStyle(
                          fontFamily: NotemarkTheme.monoFont,
                          fontFamilyFallback: NotemarkTheme.monoFallback,
                          fontSize: AppTextSize.footnote,
                        ),
                        decoration: const InputDecoration(
                          labelText: '远端目录（可选）',
                          hintText: '/srv/cubird-sync',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              if (_kind != SyncServerKind.cubirdServer) ...<Widget>[
                TextField(
                  controller: _authPrimary,
                  decoration: InputDecoration(
                    labelText: _kind == SyncServerKind.s3 ? 'Access Key' : '用户名',
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
              TextField(
                controller: _authSecret,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: switch (_kind) {
                    SyncServerKind.cubirdServer => '访问令牌',
                    SyncServerKind.s3 => 'Secret Key',
                    SyncServerKind.webdav => '应用密码',
                    SyncServerKind.sftp => '登录密码',
                  },
                  helperText: isEdit ? '留空保持已保存的凭据不变' : null,
                ),
              ),
              if (_validationError != null) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Text(
                  _validationError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(isEdit ? '保存' : '添加'),
        ),
      ],
    );
  }
}
