import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:notemark_design_system/notemark_design_system.dart';

import '../../app/router.dart';
import '../../infrastructure/notification_service.dart';
import 'remote_mcp_types.dart';

const Duration remoteMcpConfirmationTimeout = Duration(seconds: 60);

enum _RemoteMcpConfirmDecision { allow, deny, timeout }

Future<void> _confirmTail = Future<void>.value();

/// 串行弹出外部操作确认，避免并发请求叠加对话框。
///
/// 应用在后台（最小化或隐藏到托盘）时同时发送系统通知提醒用户；
/// 超时抛出 [TimeoutException]，由调用方返回 `confirmation_timeout`。
Future<bool> showRemoteMcpConfirmationDialog(
  RemoteMcpConfirmationRequest request, {
  BuildContext? context,
  Duration timeout = remoteMcpConfirmationTimeout,
}) {
  final Future<void> previous = _confirmTail;
  final Completer<void> gate = Completer<void>();
  _confirmTail = gate.future;
  return previous.then((_) async {
    try {
      final BuildContext? hostContext =
          context ?? appRouter.routerDelegate.navigatorKey.currentContext;
      if (hostContext == null || !hostContext.mounted) return false;
      unawaited(
        NotificationService.instance.show(
          title: 'Cubird 外部访问确认',
          body: '「${request.clientName}」请求执行 ${request.tool}，请回到应用确认。',
        ),
      );
      final _RemoteMcpConfirmDecision? decision =
          await showNotemarkDialog<_RemoteMcpConfirmDecision>(
            context: hostContext,
            barrierDismissible: false,
            builder: (BuildContext dialogContext) =>
                _RemoteMcpConfirmDialog(request: request, timeout: timeout),
          );
      if (decision == _RemoteMcpConfirmDecision.timeout) {
        throw TimeoutException('外部操作确认超时。');
      }
      return decision == _RemoteMcpConfirmDecision.allow;
    } finally {
      gate.complete();
    }
  });
}

class _RemoteMcpConfirmDialog extends StatefulWidget {
  const _RemoteMcpConfirmDialog({required this.request, required this.timeout});

  final RemoteMcpConfirmationRequest request;
  final Duration timeout;

  @override
  State<_RemoteMcpConfirmDialog> createState() =>
      _RemoteMcpConfirmDialogState();
}

class _RemoteMcpConfirmDialogState extends State<_RemoteMcpConfirmDialog> {
  Timer? _deadlineTimer;
  Timer? _tickTimer;
  late int _remainingSeconds;

  @override
  void initState() {
    super.initState();
    _remainingSeconds = (widget.timeout.inMilliseconds + 999) ~/ 1000;
    _deadlineTimer = Timer(widget.timeout, () {
      if (mounted) {
        Navigator.of(context).pop(_RemoteMcpConfirmDecision.timeout);
      }
    });
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _remainingSeconds <= 0) return;
      setState(() => _remainingSeconds -= 1);
    });
  }

  @override
  void dispose() {
    _deadlineTimer?.cancel();
    _tickTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return AlertDialog(
      title: const Text('外部访问确认'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 360),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '客户端「${widget.request.clientName}」请求执行 ${widget.request.tool}。',
                style: theme.textTheme.bodyMedium,
              ),
              if (widget.request.summary.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    border: Border.all(
                      color: scheme.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                  child: SelectableText(
                    widget.request.summary,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurface,
                      fontFamily: NotemarkTheme.monoFont,
                      fontFamilyFallback: NotemarkTheme.monoFallback,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Text(
                '该请求将在 $_remainingSeconds 秒后自动拒绝。',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: _remainingSeconds <= 10
                      ? scheme.error
                      : scheme.onSurfaceVariant,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(_RemoteMcpConfirmDecision.deny),
          child: const Text('拒绝'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(_RemoteMcpConfirmDecision.allow),
          child: const Text('允许'),
        ),
      ],
    );
  }
}
