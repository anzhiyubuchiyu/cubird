import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../shared/file_drop_target.dart';
import 'remote_connection.dart';
import 'remote_entry_table.dart';
import 'remote_files_launch.dart';
import 'remote_files_providers.dart';
import 'remote_files_workspace.dart';

/// 远程文件管理页：远端目录浏览。
///
/// 连接清单与新建入口由外壳的左侧导航面板承载，这里只负责浏览、上传、
/// 下载与删除。连接状态在工作区 provider 里，面板与页面共享同一份；
/// 连接不随标签创建销毁，由面板的「断开」或删除连接结束。
class RemoteFilesPage extends ConsumerStatefulWidget {
  const RemoteFilesPage({super.key});

  @override
  ConsumerState<RemoteFilesPage> createState() => _RemoteFilesPageState();
}

class _RemoteFilesPageState extends ConsumerState<RemoteFilesPage>
    with WidgetsBindingObserver {
  final GlobalKey _emptyStateAnchor = GlobalKey();

  /// 是否有外部文件正悬停在浏览器上：用一圈描边提示「松手即上传」。
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 页面重新打开时补一次探测：离开期间计时器可能被系统挂起，旧连接
    // 是否还有效不能等到用户下一次操作才确认。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(remoteFilesWorkspaceProvider.notifier).checkConnection(),
      );
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(
      ref.read(remoteFilesWorkspaceProvider.notifier).checkConnection(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final RemoteFilesWorkspaceState state = ref.watch(
      remoteFilesWorkspaceProvider,
    );
    final RemoteSession? session = state.session;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _TransferQueue(),
        Expanded(
          child: NotemarkFadeSwitcher(
            alignment: Alignment.topCenter,
            child: KeyedSubtree(
              key: ValueKey<String>(
                session == null ? 'remote-empty' : 'remote-browser',
              ),
              child: session == null
                  ? _buildEmptyState(context, state)
                  : _buildBrowser(context, session, state),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    RemoteFilesWorkspaceState state,
  ) {
    if (state.error != null) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: NotemarkFadeSwitcher(
            child: KeyedSubtree(
              key: ValueKey<String>(state.error!),
              child: NotemarkBanner(
                tone: NotemarkTone.danger,
                icon: const LucideIcon('circle-alert'),
                title: '连接失败',
                message: state.error!,
                onDismiss: () => ref
                    .read(remoteFilesWorkspaceProvider.notifier)
                    .clearError(),
              ),
            ),
          ),
        ),
      );
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    final Color hairline = scheme.onSurface.withValues(alpha: 0.07);
    final List<
      ({
        String icon,
        String label,
        String hint,
        RemoteProtocol? protocol,
      })
    >
    quickItems =
        const <
          ({
            String icon,
            String label,
            String hint,
            RemoteProtocol? protocol,
          })
        >[
          (
            icon: 'shield-check',
            label: 'SFTP',
            hint: 'SSH 加密传输',
            protocol: RemoteProtocol.sftp,
          ),
          (
            icon: 'globe',
            label: 'FTP',
            hint: '内网明文传输',
            protocol: RemoteProtocol.ftp,
          ),
          (
            icon: 'folder-open',
            label: 'SMB',
            hint: 'Windows 共享',
            protocol: RemoteProtocol.smb,
          ),
          (
            icon: 'sliders-horizontal',
            label: '连接管理',
            hint: '编辑与导入主机',
            protocol: null,
          ),
        ];
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: NotemarkReveal(
            child: NotemarkLiquidGlass(
              radius: AppRadius.lg,
              elevation: NotemarkGlassElevation.floating,
              blur: false,
              intensity: 0.92,
              padding: const EdgeInsets.all(AppSpacing.xxl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: NotemarkLiquidGlass(
                      radius: AppRadius.md,
                      elevation: NotemarkGlassElevation.control,
                      blur: false,
                      intensity: 0.92,
                      child: Center(
                        child: LucideIcon(
                          'network',
                          size: 20,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Text(
                    '还没有连接远程主机',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    '新建连接或直接按协议启动，\n即可浏览、上传与管理远端文件。',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.65,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: dark ? 0.28 : 0.12,
                          ),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                          spreadRadius: -2,
                        ),
                      ],
                    ),
                    child: FilledButton.icon(
                      key: _emptyStateAnchor,
                      onPressed: state.connecting
                          ? null
                          : () => unawaited(
                              RemoteFilesLaunch.openTypeMenu(
                                context,
                                ref,
                                anchorKey: _emptyStateAnchor,
                              ),
                            ),
                      style: FilledButton.styleFrom(
                        backgroundColor: scheme.onSurface,
                        foregroundColor: context.surfaces.canvas,
                        minimumSize: const Size(0, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: state.connecting
                          ? SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: context.surfaces.canvas,
                              ),
                            )
                          : const LucideIcon('plus', size: 15),
                      label: Text(state.connecting ? '正在连接…' : '新建连接'),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xl),
                  Divider(height: 1, color: hairline),
                  const SizedBox(height: AppSpacing.lg),
                  LayoutBuilder(
                    builder: (BuildContext context, BoxConstraints constraints) {
                      const double gap = AppSpacing.sm;
                      final int cols = constraints.maxWidth >= 340 ? 2 : 1;
                      final double tileWidth =
                          (constraints.maxWidth - gap * (cols - 1)) / cols;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: <Widget>[
                          for (final item in quickItems)
                            SizedBox(
                              width: tileWidth,
                              child: _QuickRemoteTile(
                                icon: item.icon,
                                label: item.label,
                                hint: item.hint,
                                onTap: state.connecting
                                    ? null
                                    : () => unawaited(
                                        RemoteFilesLaunch.openDialog(
                                          context,
                                          ref,
                                          initialProtocol: item.protocol,
                                        ),
                                      ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBrowser(
    BuildContext context,
    RemoteSession session,
    RemoteFilesWorkspaceState state,
  ) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    // 把本地文件拖进浏览器即上传到当前远端目录：与工具栏「上传」共用同一条
    // 传输队列，进度、失败提示与刷新行为一致。
    return NotemarkFileDropTarget(
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: () => setState(() => _dragging = false),
      onDragDone: (details) {
        setState(() => _dragging = false);
        unawaited(
          workspace.uploadPaths(
            context,
            details.files.map((NotemarkDroppedFile file) => file.path),
          ),
        );
      },
      child: Container(
        decoration: _dragging
            ? BoxDecoration(border: Border.all(color: scheme.primary, width: 2))
            : null,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (state.link != RemoteLinkState.connected)
              _linkBanner(context, state),
            _browserToolbar(context, session, state, theme, scheme),
            Divider(
              height: 1,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
              ),
            ),
            _breadcrumbs(context, session, state, theme, scheme),
            Divider(
              height: 1,
              color: scheme.onSurface.withValues(
                alpha: theme.brightness == Brightness.light ? 0.07 : 0.06,
              ),
            ),
            Expanded(
              // 链路失效期间保留已加载的目录内容，但阻断会打到旧客户端的操作。
              child: AbsorbPointer(
                absorbing: !state.linkUsable,
                child: Opacity(
                  opacity: state.linkUsable ? 1 : 0.55,
                  // 目录切换与刷新结果交叉淡入：数据到达才换内容，逐帧进度不参与切换。
                  child: NotemarkFadeSwitcher(
                    alignment: Alignment.topCenter,
                    child: KeyedSubtree(
                      key: ValueKey<String>(
                        '${session.path}|${state.loadingEntries || session.loading}|'
                        '${session.entries.length}',
                      ),
                      child: RemoteEntryTable(
                        entries: session.entries,
                        loading: state.loadingEntries || session.loading,
                        protocol: session.connection.protocol,
                        currentPath: session.path,
                        onOpenDirectory: (RemoteEntry entry) => unawaited(
                          workspace.openPath(
                            context,
                            RemotePath.join(
                              session.connection.protocol,
                              session.path,
                              entry.name,
                            ),
                          ),
                        ),
                        onDownload: (RemoteEntry entry) =>
                            unawaited(workspace.download(context, entry)),
                        onDelete: (RemoteEntry entry) =>
                            unawaited(workspace.delete(context, entry)),
                        onCopyPath: (RemoteEntry entry) =>
                            unawaited(workspace.copyPath(context, entry)),
                        onOpenFile: (RemoteEntry entry) =>
                            unawaited(workspace.download(context, entry)),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 链路失效横幅：展示掉线原因与自动重连进度，并提供手动重连接口。
  Widget _linkBanner(BuildContext context, RemoteFilesWorkspaceState state) {
    final bool reconnecting = state.link == RemoteLinkState.reconnecting;
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    final String message = reconnecting
        ? '${state.linkMessage ?? '正在重新连接…'}'
              '${state.reconnectAttempt > 0 ? '（第 ${state.reconnectAttempt} 次尝试）' : ''}'
        : '${state.linkMessage ?? '与远端的连接已失效。'}'
              '重新连接会保留当前目录与浏览记录。';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: NotemarkBanner(
        tone: reconnecting ? NotemarkTone.warning : NotemarkTone.danger,
        icon: LucideIcon(reconnecting ? 'loader-circle' : 'unlink', size: 15),
        title: reconnecting ? '连接已断开，正在自动重连' : '连接已断开',
        message: message,
        action: reconnecting
            ? null
            : TextButton(
                key: const ValueKey<String>('remote-link-reconnect'),
                onPressed: () => unawaited(workspace.reconnect(context)),
                child: const Text('重新连接'),
              ),
      ),
    );
  }

  Widget _browserToolbar(
    BuildContext context,
    RemoteSession session,
    RemoteFilesWorkspaceState state,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    final bool usable = state.linkUsable;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Row(
        children: <Widget>[
          NotemarkIconTile(
            icon: const LucideIcon('network'),
            tone: AppTone.gray,
            size: 24,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Text(
                  session.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  session.connection.summary,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          _RemoteLinkBadge(link: state.link, attempt: state.reconnectAttempt),
          const SizedBox(width: AppSpacing.sm),
          _toolbarButton(
            icon: 'arrow-up',
            tooltip: '上级目录',
            onPressed: usable
                ? () => unawaited(
                    workspace.openPath(
                      context,
                      RemotePath.parent(
                        session.connection.protocol,
                        session.path,
                      ),
                    ),
                  )
                : null,
          ),
          _toolbarButton(
            icon: 'refresh-cw',
            tooltip: '刷新',
            onPressed: usable
                ? () => unawaited(workspace.refresh(context))
                : null,
          ),
          _toolbarButton(
            icon: 'folder-plus',
            tooltip: '新建目录',
            onPressed: usable
                ? () => unawaited(workspace.createDirectory(context))
                : null,
          ),
          _toolbarButton(
            icon: 'upload',
            tooltip: '上传文件',
            onPressed: usable
                ? () => unawaited(workspace.upload(context))
                : null,
          ),
          const SizedBox(width: AppSpacing.sm),
          OutlinedButton(
            key: const ValueKey<String>('remote-disconnect-button'),
            onPressed: () => unawaited(
              ref.read(remoteFilesWorkspaceProvider.notifier).disconnect(),
            ),
            child: const Text('断开'),
          ),
        ],
      ),
    );
  }

  Widget _toolbarButton({
    required String icon,
    required String tooltip,
    required VoidCallback? onPressed,
  }) {
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
      onPressed: onPressed,
      icon: LucideIcon(icon, size: 16),
    );
  }

  /// 目录栏：返回按钮 + 逐级可点的面包屑，尾部固定显示当前目录本身。
  ///
  /// 「返回」按浏览历史回退，与「上级目录」互补：历史里可能是从另一棵子树
  /// 跳过来的目录，只看路径前缀无法回到那里。
  Widget _breadcrumbs(
    BuildContext context,
    RemoteSession session,
    RemoteFilesWorkspaceState state,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final RemoteFilesWorkspace workspace = ref.read(
      remoteFilesWorkspaceProvider.notifier,
    );
    final bool usable = state.linkUsable;
    final List<RemotePathSegment> segments = RemotePath.segmentsOf(
      session.connection.protocol,
      session.path,
    );
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      alignment: Alignment.centerLeft,
      child: Row(
        children: <Widget>[
          IconButton(
            key: const ValueKey<String>('remote-go-back'),
            tooltip: session.canGoBack ? '返回上一个目录' : '没有可返回的目录',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            padding: EdgeInsets.zero,
            onPressed: session.canGoBack && usable
                ? () => unawaited(workspace.goBack(context))
                : null,
            icon: const LucideIcon('arrow-left', size: 15),
          ),
          const SizedBox(width: AppSpacing.xxs),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  for (
                    int index = 0;
                    index < segments.length;
                    index += 1
                  ) ...<Widget>[
                    if (index > 0)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.xxs,
                        ),
                        child: LucideIcon(
                          'chevron-right',
                          size: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    _crumb(
                      context,
                      workspace,
                      label: segments[index].label,
                      path: segments[index].path,
                      current: index == segments.length - 1,
                      enabled: usable,
                      theme: theme,
                      scheme: scheme,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _crumb(
    BuildContext context,
    RemoteFilesWorkspace workspace, {
    required String label,
    required String path,
    required bool current,
    required bool enabled,
    required ThemeData theme,
    required ColorScheme scheme,
  }) {
    return InkWell(
      onTap: current || !enabled
          ? null
          : () => unawaited(workspace.openPath(context, path)),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: AppSpacing.xxs,
        ),
        child: Text(
          label,
          maxLines: 1,
          style: theme.textTheme.bodySmall?.copyWith(
            color: current ? scheme.onSurface : scheme.onSurfaceVariant,
            fontWeight: current ? FontWeight.w600 : FontWeight.w400,
            fontFamily: current ? null : NotemarkTheme.monoFont,
            fontFamilyFallback: current ? null : NotemarkTheme.monoFallback,
          ),
        ),
      ),
    );
  }
}

/// 工具栏上的链路状态：已连接 / 重连中 / 已断开。
class _RemoteLinkBadge extends StatelessWidget {
  const _RemoteLinkBadge({required this.link, required this.attempt});

  final RemoteLinkState link;
  final int attempt;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool light = theme.brightness == Brightness.light;
    final (Color color, String label) = switch (link) {
      RemoteLinkState.connected => (
        light ? AppPalette.lightSuccess : AppPalette.darkSuccess,
        '已连接',
      ),
      RemoteLinkState.reconnecting => (
        scheme.tertiary,
        attempt > 0 ? '重连中 · 第 $attempt 次' : '重连中',
      ),
      RemoteLinkState.interrupted => (scheme.error, '连接已断开'),
    };
    return Tooltip(
      message: switch (link) {
        RemoteLinkState.connected => '远端连接正常',
        RemoteLinkState.reconnecting => '远端连接已断开，正在自动重连',
        RemoteLinkState.interrupted => '远端连接已断开，可点击「重新连接」',
      },
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (link == RemoteLinkState.reconnecting)
            SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6, color: color),
            )
          else
            NotemarkStatusDot(color: color, size: 7),
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _TransferQueue extends ConsumerWidget {
  const _TransferQueue();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref
        .watch(remoteTransfersProvider)
        .where((task) => !task.done);
    if (active.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 140),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.md,
          0,
        ),
        children: [
          for (final task in active)
            _transferRow(task, theme, theme.colorScheme),
        ],
      ),
    );
  }

  Widget _transferRow(
    RemoteTransferTask task,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final String direction = switch (task.direction) {
      RemoteTransferDirection.upload => '上传',
      RemoteTransferDirection.download => '下载',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        children: <Widget>[
          LucideIcon('arrow-up-down', size: 14, color: scheme.primary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '$direction ${task.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurface,
                  ),
                ),
                const SizedBox(height: 3),
                LinearProgressIndicator(
                  value: task.totalBytes > 0 ? task.progress : null,
                  minHeight: 2,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            task.totalBytes > 0
                ? '${(task.progress * 100).round()}%'
                : RemoteFileFormat.bytes(task.transferred),
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _QuickRemoteTile extends StatelessWidget {
  const _QuickRemoteTile({
    required this.icon,
    required this.label,
    required this.hint,
    required this.onTap,
  });

  final String icon;
  final String label;
  final String hint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final bool dark = theme.brightness == Brightness.dark;
    return NotemarkInteractive(
      enabled: onTap != null,
      onTap: onTap,
      builder: (BuildContext context, NotemarkInteractionState state) {
        final double t = state.focused ? 1 : state.hover;
        return Transform.translate(
          offset: Offset(0, -1.0 * t),
          child: NotemarkLiquidGlass(
            radius: AppRadius.sm + 2,
            elevation: t > 0.2
                ? NotemarkGlassElevation.raised
                : NotemarkGlassElevation.control,
            blur: false,
            intensity: 0.72 + t * 0.35,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm + 2,
            ),
            child: Row(
              children: <Widget>[
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(
                      alpha: (dark ? 0.055 : 0.045) + t * 0.03,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.xs),
                  ),
                  alignment: Alignment.center,
                  child: LucideIcon(
                    icon,
                    size: 13,
                    color: Color.lerp(
                      scheme.onSurfaceVariant,
                      scheme.onSurface,
                      t,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm + 2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedOpacity(
                  opacity: t,
                  duration: AppMotion.of(context, AppDuration.fast),
                  child: LucideIcon(
                    'chevron-right',
                    size: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
