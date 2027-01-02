import 'dart:async';

import 'package:notemark_core/notemark_core.dart';

/// A 类（S3 / SFTP）准实时轮询事件流包装器。
class PollingEventStream implements SyncEventStream {
  PollingEventStream({
    required this.transport,
    required this.readCurrentCursor,
    required this.interval,
  });

  final SyncTransport transport;
  final SyncCursor Function() readCurrentCursor;
  final Duration interval;

  Timer? _timer;
  StreamController<SyncRemoteEvent>? _controller;

  @override
  Stream<SyncRemoteEvent> watch(String scopeId, {required SyncCursor since}) {
    _timer?.cancel();
    final StreamController<SyncRemoteEvent> controller =
        StreamController<SyncRemoteEvent>.broadcast();
    _controller = controller;
    controller.add(const SyncStreamStateEvent(true));

    final int minSec = transport.capabilities.minPollIntervalSeconds;
    final Duration effective =
        interval.inSeconds < minSec ? Duration(seconds: minSec) : interval;

    _timer = Timer.periodic(effective, (_) async {
      if (controller.isClosed) return;
      try {
        final SyncCursor current = readCurrentCursor();
        final SyncPullResult probe = await transport.pullChanges(
          scopeId,
          since: current,
          limit: 1,
        );
        if (probe.nextCursor != current || probe.ops.isNotEmpty) {
          controller.add(SyncCursorAdvancedEvent(probe.nextCursor));
        } else {
          controller.add(
            SyncHeartbeatEvent(DateTime.now().millisecondsSinceEpoch),
          );
        }
      } catch (error) {
        if (!controller.isClosed) {
          controller.add(SyncStreamStateEvent(false, reason: '$error'));
        }
      }
    });
    return controller.stream;
  }

  @override
  Future<void> close() async {
    _timer?.cancel();
    _timer = null;
    final StreamController<SyncRemoteEvent>? c = _controller;
    _controller = null;
    if (c != null && !c.isClosed) {
      await c.close();
    }
  }
}
