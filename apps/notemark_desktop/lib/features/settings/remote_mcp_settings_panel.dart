import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:notemark_application/notemark_application.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../remote_mcp/remote_mcp_controller.dart';
import '../remote_mcp/remote_mcp_settings.dart';
import '../remote_mcp/remote_mcp_types.dart';
import '../terminal/terminal_providers.dart';
import '../terminal/terminal_session.dart';

/// 设置页「外部访问」面板：开关、客户端 Token、能力策略、本地根目录与审计。
class RemoteMcpSettingsPanel extends ConsumerStatefulWidget {
  const RemoteMcpSettingsPanel({super.key});

  @override
  ConsumerState<RemoteMcpSettingsPanel> createState() =>
      _RemoteMcpSettingsPanelState();
}

class _RemoteMcpSettingsPanelState
    extends ConsumerState<RemoteMcpSettingsPanel> {
  static const int _initialAuditCount = 20;
  static const double _compactWidth = 540;

  late final TextEditingController _portController = TextEditingController();
  final FocusNode _portFocus = FocusNode();
  bool _portDirty = false;
  bool _showAllAudit = false;

  @override
  void dispose() {
    _portController.dispose();
    _portFocus.dispose();
    super.dispose();
  }

  RemoteMcpSettings _settingsOf(AppSettings settings) =>
      RemoteMcpSettings.fromAppSettings(settings);

  Future<void> _save(RemoteMcpSettings next) =>
      ref.read(remoteMcpControllerProvider.notifier).saveSettings(next);

  Future<void> _applyPort(RemoteMcpSettings current) async {
    final int? port = int.tryParse(_portController.text.trim());
    if (port == null ||
        port < RemoteMcpSettings.minPort ||
        port > RemoteMcpSettings.maxPort) {
      NotemarkToast.show(
        context,
        '端口必须在 ${RemoteMcpSettings.minPort}–${RemoteMcpSettings.maxPort} 之间。',
        tone: NotemarkTone.warning,
      );
      return;
    }
    try {
      await _save(current.copyWith(port: port));
      _portDirty = false;
      if (mounted) {
        NotemarkToast.show(context, '监听端口已保存', tone: NotemarkTone.success);
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '保存端口失败：$error', tone: NotemarkTone.danger);
      }
    }
  }

  Future<String?> _askClientName() async {
    final String? name = await showNotemarkDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => const _ClientNameDialog(),
    );
    return name == null || name.isEmpty ? null : name;
  }

  Future<void> _createClient() async {
    final String? name = await _askClientName();
    if (name == null) return;
    try {
      final String token = await ref
          .read(remoteMcpControllerProvider.notifier)
          .createClient(name);
      if (!mounted) return;
      await _showTokenDialog(name, token);
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(context, '$error', tone: NotemarkTone.danger);
      }
    }
  }

  Future<void> _showTokenDialog(String clientName, String token) async {
    final RemoteMcpSettings current = _settingsOf(
      ref.read(appSettingsProvider).requireValue,
    );
    final RemoteMcpState serviceState = ref.read(remoteMcpControllerProvider);
    final int port = current.port;
    final bool listening = serviceState.running && serviceState.port == port;
    final String config = const JsonEncoder.withIndent('  ')
        .convert(<String, dynamic>{
          'mcpServers': <String, dynamic>{
            'cubird': <String, dynamic>{
              'type': 'http',
              'url': 'http://127.0.0.1:$port/mcp',
              'headers': <String, dynamic>{'Authorization': 'Bearer $token'},
            },
          },
        });
    if (!mounted) return;
    await showNotemarkDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: Text(
          '$clientName 的 MCP 配置',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const Text(
                  '复制下面的配置到外部客户端的 MCP 设置中。Token 保存在系统安全存储，可随时在这里重新查看。',
                ),
                if (!listening) ...<Widget>[
                  const SizedBox(height: AppSpacing.sm),
                  NotemarkBanner(
                    tone: NotemarkTone.warning,
                    icon: const LucideIcon('triangle-alert'),
                    message: serviceState.error != null
                        ? '外部远程访问服务启动失败，当前无法连接。'
                        : '外部远程访问服务当前未监听 127.0.0.1:$port，请先开启总开关再连接。',
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: Theme.of(dialogContext)
                        .colorScheme
                        .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: SelectableText(
                    config,
                    style: const TextStyle(
                      fontFamily: NotemarkTheme.monoFont,
                      fontFamilyFallback: NotemarkTheme.monoFallback,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: config));
              if (dialogContext.mounted) {
                NotemarkToast.show(
                  dialogContext,
                  '配置已复制',
                  tone: NotemarkTone.success,
                );
              }
            },
            child: const Text('复制配置'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Future<void> _rotateClient(RemoteMcpClient client) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) => AlertDialog(
        title: const Text('轮换 Token'),
        content: Text('轮换后「${client.name}」的旧 Token 立即失效，需要在客户端重新配置。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('轮换'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final String token = await ref
          .read(remoteMcpControllerProvider.notifier)
          .rotateClientToken(client.id);
      if (!mounted) return;
      await _showTokenDialog(client.name, token);
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(
          context,
          '轮换 Token 失败：$error',
          tone: NotemarkTone.danger,
        );
      }
    }
  }

  Future<void> _revokeClient(RemoteMcpClient client) async {
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final ColorScheme scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('吊销客户端'),
          content: Text('吊销「${client.name}」后它的 Token 立即失效，并关闭它打开的未接管 SSH 会话。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('吊销'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    try {
      await ref
          .read(remoteMcpControllerProvider.notifier)
          .revokeClient(client.id);
      if (mounted) {
        NotemarkToast.show(context, '客户端已吊销', tone: NotemarkTone.success);
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(
          context,
          '吊销客户端失败：$error',
          tone: NotemarkTone.danger,
        );
      }
    }
  }

  Future<void> _disconnectAllExternalSessions() async {
    final int count = _externalSessionCount();
    if (count == 0) return;
    try {
      await ref
          .read(remoteMcpControllerProvider.notifier)
          .closeAllExternalSessions();
      if (mounted) {
        NotemarkToast.show(
          context,
          '已断开 $count 个外部会话',
          tone: NotemarkTone.success,
        );
      }
    } catch (error) {
      if (mounted) {
        NotemarkToast.show(
          context,
          '断开外部会话失败：$error',
          tone: NotemarkTone.danger,
        );
      }
    }
  }

  Future<void> _clearAudit(int count) async {
    if (count == 0) return;
    final bool? confirmed = await showNotemarkDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        final ColorScheme scheme = Theme.of(dialogContext).colorScheme;
        return AlertDialog(
          title: const Text('清空调用记录'),
          content: Text('确定删除全部 $count 条外部调用记录吗？删除后无法恢复。'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: scheme.error,
                foregroundColor: scheme.onError,
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('清空'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    ref.read(remoteMcpControllerProvider.notifier).clearAudit();
    if (mounted) {
      setState(() => _showAllAudit = false);
      NotemarkToast.show(context, '已清空调用记录', tone: NotemarkTone.success);
    }
  }

  void _deleteAuditEntry(RemoteMcpAuditEntry entry) {
    final RemoteMcpController controller = ref.read(
      remoteMcpControllerProvider.notifier,
    );
    controller.deleteAuditEntry(entry);
    final int remaining = ref.read(remoteMcpControllerProvider).audit.length;
    if (_showAllAudit && remaining <= _initialAuditCount && mounted) {
      setState(() => _showAllAudit = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AsyncValue<AppSettings> settingsValue = ref.watch(
      appSettingsProvider,
    );
    final RemoteMcpState state = ref.watch(remoteMcpControllerProvider);
    final AppSettings? settings = settingsValue.value;
    if (settings == null) {
      return const SizedBox.shrink();
    }
    final RemoteMcpSettings current = _settingsOf(settings);
    if (!_portDirty &&
        _portController.text != '${current.port}' &&
        !_portFocus.hasFocus) {
      _portController.text = '${current.port}';
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final int externalCount = _externalSessionCount();
    final List<RemoteMcpAuditEntry> reversedAudit = state.audit.reversed
        .toList(growable: false);
    final List<RemoteMcpAuditEntry> visibleAudit = _showAllAudit
        ? reversedAudit
        : reversedAudit.take(_initialAuditCount).toList(growable: false);
    final String serviceDescription = state.running
        ? '正在监听 127.0.0.1:${state.port}'
        : state.error != null
        ? '服务未启动，请查看下方错误提示'
        : current.enabled
        ? '正在启动 127.0.0.1:${current.port}…'
        : '关闭时所有外部调用都会被拒绝';

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < _compactWidth;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _sectionTitle(context, '外部远程访问'),
            _sectionHint(context, '开启后，外部 Agent 可访问已授权的 SSH 主机与 SFTP。'),
            const SizedBox(height: AppSpacing.md),
            NotemarkPanel(
              children: <Widget>[
                NotemarkSettingRow(
                  icon: const LucideIcon('network'),
                  title: '启用外部远程访问',
                  description: serviceDescription,
                  trailing: Switch(
                    value: current.enabled,
                    onChanged: (bool value) {
                      _save(current.copyWith(enabled: value));
                    },
                  ),
                ),
                _portRow(context, current, compact: compact),
              ],
            ),
            if (state.error != null) ...<Widget>[
              const SizedBox(height: AppSpacing.sm),
              NotemarkBanner(
                tone: NotemarkTone.danger,
                icon: const LucideIcon('circle-alert'),
                message: state.error!,
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            _sectionTitle(context, '客户端 Token'),
            _sectionHint(context, '各客户端独立鉴权，Token 仅存系统安全存储。'),
            const SizedBox(height: AppSpacing.md),
            NotemarkPanel(
              children: <Widget>[
                for (final RemoteMcpClient client in current.clients)
                  _clientRow(context, client, compact: compact),
                if (current.clients.isEmpty)
                  _emptyRow(
                    context,
                    icon: const LucideIcon('key-round'),
                    title: '还没有客户端',
                    description: '创建客户端后可复制 MCP 配置。',
                  ),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _createClient,
                      icon: const LucideIcon('plus', size: 14),
                      label: const Text('新建客户端'),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            _sectionTitle(context, '能力策略'),
            _sectionHint(context, '分别控制各项能力的执行方式。'),
            const SizedBox(height: AppSpacing.md),
            NotemarkPanel(
              children: <Widget>[
                _policyRow(
                  context,
                  title: '只读能力',
                  description: '查看主机、终端画面与远端目录',
                  value: current.readPolicy,
                  onChanged: (RemoteMcpPolicy value) =>
                      _save(current.copyWith(readPolicy: value)),
                ),
                _policyRow(
                  context,
                  title: 'SSH 交互',
                  description: '打开、输入和关闭 SSH 终端',
                  value: current.terminalPolicy,
                  onChanged: (RemoteMcpPolicy value) =>
                      _save(current.copyWith(terminalPolicy: value)),
                ),
                _policyRow(
                  context,
                  title: 'SFTP 上传下载',
                  description: '上传和下载文件，不覆盖已有文件',
                  value: current.transferPolicy,
                  onChanged: (RemoteMcpPolicy value) =>
                      _save(current.copyWith(transferPolicy: value)),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xl),
            _sectionTitle(context, '最近外部调用'),
            _sectionHint(
              context,
              '保留最近 ${RemoteMcpSettings.auditLimit} 条，不保存终端输入内容。',
            ),
            const SizedBox(height: AppSpacing.md),
            NotemarkPanel(
              children: <Widget>[
                if (state.audit.isEmpty)
                  _emptyRow(
                    context,
                    icon: const LucideIcon('scroll-text'),
                    title: '暂无调用记录',
                    description: '外部调用后会显示在这里。',
                  )
                else ...<Widget>[
                  for (final RemoteMcpAuditEntry entry in visibleAudit)
                    _auditRow(context, entry),
                  if (reversedAudit.length > _initialAuditCount)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.xs,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          onPressed: () =>
                              setState(() => _showAllAudit = !_showAllAudit),
                          child: Text(
                            _showAllAudit
                                ? '收起记录'
                                : '展开全部（共 ${reversedAudit.length} 条）',
                          ),
                        ),
                      ),
                    ),
                ],
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    alignment: WrapAlignment.spaceBetween,
                    children: <Widget>[
                      Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.sm,
                        children: <Widget>[
                          OutlinedButton.icon(
                            onPressed: externalCount == 0
                                ? null
                                : _disconnectAllExternalSessions,
                            icon: const LucideIcon('unlink', size: 14),
                            label: const Text('断开全部外部会话'),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: reversedAudit.isEmpty
                                  ? null
                                  : scheme.error,
                            ),
                            onPressed: reversedAudit.isEmpty
                                ? null
                                : () => _clearAudit(reversedAudit.length),
                            icon: const LucideIcon('trash-2', size: 14),
                            label: const Text('清空记录'),
                          ),
                        ],
                      ),
                      Text(
                        '${current.clients.length} 个客户端 · $externalCount 个外部会话',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _portRow(
    BuildContext context,
    RemoteMcpSettings current, {
    required bool compact,
  }) {
    final Widget input = Row(
      mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
      children: <Widget>[
        Expanded(
          child: TextField(
            controller: _portController,
            focusNode: _portFocus,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(5),
            ],
            onChanged: (_) => _portDirty = true,
            onSubmitted: (_) => _applyPort(current),
            decoration: const InputDecoration(isDense: true, hintText: '17321'),
          ),
        ),
        const SizedBox(width: AppSpacing.xs),
        OutlinedButton(
          onPressed: () => _applyPort(current),
          child: const Text('应用'),
        ),
      ],
    );
    if (compact) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                const NotemarkIconTile(
                  icon: LucideIcon('router'),
                  tone: AppTone.gray,
                  size: 28,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '监听端口',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '仅监听 127.0.0.1，修改后自动重启。',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            input,
          ],
        ),
      );
    }
    return NotemarkSettingRow(
      icon: const LucideIcon('router'),
      title: '监听端口',
      description: '仅监听 127.0.0.1，修改后自动重启。',
      trailing: SizedBox(width: 180, child: input),
    );
  }

  Widget _clientRow(
    BuildContext context,
    RemoteMcpClient client, {
    required bool compact,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final String description =
        '创建于 ${_formatTime(client.createdMs, includeYear: true)} · ${_clientSessionCount(client)} 个活动会话';
    final List<Widget> actions = <Widget>[
      TextButton(
        onPressed: () async {
          final String? token = await ref
              .read(remoteMcpControllerProvider.notifier)
              .readClientToken(client.id);
          if (!context.mounted) return;
          if (token == null) {
            NotemarkToast.show(
              context,
              'Token 不存在，请轮换后重新配置。',
              tone: NotemarkTone.danger,
            );
            return;
          }
          await _showTokenDialog(client.name, token);
        },
        child: const Text('查看配置'),
      ),
      TextButton(
        onPressed: () => _rotateClient(client),
        child: const Text('轮换'),
      ),
      TextButton(
        style: TextButton.styleFrom(foregroundColor: scheme.error),
        onPressed: () => _revokeClient(client),
        child: const Text('吊销'),
      ),
    ];
    if (compact) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                const NotemarkIconTile(
                  icon: LucideIcon('key-round'),
                  tone: AppTone.gray,
                  size: 28,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        client.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(spacing: AppSpacing.xs, children: actions),
          ],
        ),
      );
    }
    return NotemarkSettingRow(
      icon: const LucideIcon('key-round'),
      title: client.name,
      description: description,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
    );
  }

  Widget _emptyRow(
    BuildContext context, {
    required Widget icon,
    required String title,
    required String description,
  }) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
      child: Row(
        children: <Widget>[
          NotemarkIconTile(icon: icon, tone: AppTone.gray, size: 28),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w500,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  int _clientSessionCount(RemoteMcpClient client) {
    final String conversationId = 'ext:${client.id}';
    return ref
        .watch(terminalSessionsProvider)
        .sessions
        .where(
          (TerminalSession session) =>
              session.isAgentOwned &&
              session.ownerSpaceId == externalTerminalOwnerSpaceId &&
              session.ownerConversationId == conversationId,
        )
        .length;
  }

  int _externalSessionCount() => ref
      .watch(terminalSessionsProvider)
      .sessions
      .where(
        (TerminalSession session) =>
            session.isAgentOwned &&
            session.ownerSpaceId == externalTerminalOwnerSpaceId,
      )
      .length;

  Widget _policyRow(
    BuildContext context, {
    required String title,
    required String description,
    required RemoteMcpPolicy value,
    required ValueChanged<RemoteMcpPolicy> onChanged,
  }) {
    return NotemarkSettingRow(
      icon: const LucideIcon('shield'),
      title: title,
      description: description,
      trailing: DropdownButton<RemoteMcpPolicy>(
        value: value,
        underline: const SizedBox.shrink(),
        items: <DropdownMenuItem<RemoteMcpPolicy>>[
          for (final RemoteMcpPolicy policy in RemoteMcpPolicy.values)
            DropdownMenuItem<RemoteMcpPolicy>(
              value: policy,
              child: Text(policy.label),
            ),
        ],
        onChanged: (RemoteMcpPolicy? next) {
          if (next != null) onChanged(next);
        },
      ),
    );
  }

  Widget _auditRow(BuildContext context, RemoteMcpAuditEntry entry) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final List<String> meta = <String>[
      _formatTime(entry.atMs, includeYear: true),
      '${entry.durationMs} ms',
      if (entry.hostId.isNotEmpty) '主机 ${entry.hostId}',
      if (entry.path.isNotEmpty) entry.path,
    ];
    return NotemarkSettingRow(
      icon: const LucideIcon('scroll-text'),
      title:
          '${entry.clientName} · ${entry.tool}${entry.action != entry.tool ? '(${entry.action})' : ''}',
      description: meta.join(' · '),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Tooltip(
            message: entry.resultCode,
            child: NotemarkPill(
              label: _resultLabel(entry.resultCode),
              toned: entry.resultCode != 'ok',
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          IconButton(
            tooltip: '删除记录',
            visualDensity: VisualDensity.compact,
            onPressed: () => _deleteAuditEntry(entry),
            icon: LucideIcon(
              'trash-2',
              size: 15,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  static String _resultLabel(String code) => switch (code) {
    'ok' => '成功',
    'unauthorized' => '未授权',
    'feature_disabled' => '已禁用',
    'host_not_allowed' => '主机未授权',
    'host_not_trusted' => '指纹未核验',
    'user_controlled' => '已由用户接管',
    'quota_exceeded' => '超出配额',
    'overwrite_refused' => '拒绝覆盖',
    'confirmation_denied' => '已拒绝',
    'confirmation_timeout' => '确认超时',
    'invalid_arguments' => '参数错误',
    'session_not_found' => '会话不存在',
    'input_rejected' => '输入被拒',
    'checksum_mismatch' => '校验失败',
    'transfer_failed' => '传输失败',
    'terminal_failed' => '启动失败',
    'file_system_error' => '文件错误',
    'ssh_unavailable' => '缺少 ssh',
    'internal_error' => '内部错误',
    _ => code,
  };

  Widget _sectionTitle(BuildContext context, String text) => Text(
    text,
    style: Theme.of(context).textTheme.titleMedium?.copyWith(
      fontSize: AppTextSize.cardTitle,
      fontWeight: FontWeight.w600,
      color: Theme.of(context).colorScheme.onSurface,
    ),
  );

  Widget _sectionHint(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Text(
      text,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  String _formatTime(int ms, {bool includeYear = false}) {
    final DateTime time = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int value) => value.toString().padLeft(2, '0');
    final String date = includeYear
        ? '${time.year}-${two(time.month)}-${two(time.day)}'
        : '${two(time.month)}-${two(time.day)}';
    return '$date ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}

/// 新建客户端时输入名称；输入控制器随对话框一起释放，避免退场动画期间被提前销毁。
class _ClientNameDialog extends StatefulWidget {
  const _ClientNameDialog();

  @override
  State<_ClientNameDialog> createState() => _ClientNameDialogState();
}

class _ClientNameDialogState extends State<_ClientNameDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String value = _controller.text.trim();
    if (value.isEmpty) {
      setState(() => _error = '客户端名称不能为空');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('新建客户端'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLength: 32,
        decoration: InputDecoration(
          labelText: '客户端名称',
          hintText: '例如 Claude Code、Cursor',
          errorText: _error,
        ),
        onChanged: (_) {
          if (_error != null) setState(() => _error = null);
        },
        onSubmitted: (String _) => _submit(),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('创建')),
      ],
    );
  }
}
