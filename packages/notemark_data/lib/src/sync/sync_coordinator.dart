import 'dart:async';
import 'dart:math';

import 'package:notemark_core/notemark_core.dart';

import 'sync_engine.dart';
import 'sync_state_store.dart';

/// 双模式同步调度器：在 `manual` / `polling` / `streaming` 间无缝热切换。
class SyncCoordinator {
  SyncCoordinator({
    required this.engine,
    required this.capabilities,
    this.eventStream,
    this.dirtyContentIdsProvider,
    SyncMode initialMode = SyncMode.manual,
    this.debounce = const Duration(milliseconds: 2000),
    this.pollInterval = const Duration(seconds: 60),
    this.onApplied,
  }) : _requestedMode = initialMode,
       _effectiveMode = capabilities.resolveMode(initialMode);

  final SpaceSyncEngine engine;
  final SyncServerCapabilities capabilities;
  final SyncEventStream? eventStream;
  final Set<String> Function()? dirtyContentIdsProvider;
  final Duration debounce;
  final Duration pollInterval;
  final void Function(SyncResult result)? onApplied;

  final StreamController<SyncStatusSnapshot> _statusController =
      StreamController<SyncStatusSnapshot>.broadcast();
  final StreamController<SyncResult> _appliedController =
      StreamController<SyncResult>.broadcast();

  SyncMode _requestedMode;
  SyncMode _effectiveMode;
  SyncPhase _phase = SyncPhase.disabled;
  String? _lastError;
  bool _running = false;
  bool _syncInFlight = false;
  bool _pendingFollowUp = false;
  bool _disposed = false;
  int _backoffAttempt = 0;

  StreamSubscription<SyncRemoteEvent>? _streamSub;
  Timer? _debounceTimer;
  Timer? _reconnectTimer;
  Timer? _pollTimer;

  SyncMode get requestedMode => _requestedMode;
  SyncMode get effectiveMode => _effectiveMode;
  SyncPhase get phase => _phase;

  Stream<SyncStatusSnapshot> get statusStream => _statusController.stream;
  Stream<SyncResult> get appliedStream => _appliedController.stream;

  SyncStatusSnapshot get currentStatus => SyncStatusSnapshot(
    phase: _phase,
    mode: _effectiveMode,
    pendingOutboxCount: engine.stateStore.countOutbox(),
    openConflictCount: engine.stateStore.countOpenConflicts(),
    lastSyncMs: int.tryParse(
      engine.stateStore.readMeta(SyncStateStore.metaLastSyncMs) ?? '',
    ),
    lastError: _lastError,
  );

  /// 启动调度器（按有效模式进入 manual / polling / streaming）。
  Future<void> start() async {
    if (_disposed) return;
    _running = true;
    await engine.ensureUnlockedAndSeeded();
    await _enterMode(_effectiveMode);
  }

  /// 热切换同步模式：不重建基线、不重传全量数据。
  Future<void> switchMode(SyncMode nextRequested) async {
    if (_disposed) return;
    _requestedMode = nextRequested;
    final SyncMode resolved = capabilities.resolveMode(nextRequested);
    if (resolved == _effectiveMode && _running) {
      _emitStatus();
      return;
    }
    await _stopActiveTransports();
    _effectiveMode = resolved;
    if (_running) {
      await _enterMode(resolved);
    } else {
      _emitStatus();
    }
  }

  /// 本地写入后唤醒防抖推送（仅在流式 / 轮询模式下自动触发）。
  void notifyLocalChange() {
    if (!_running || _disposed || _effectiveMode == SyncMode.manual) {
      _emitStatus();
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, () {
      unawaited(syncNow(createBackup: false));
    });
    _emitStatus();
  }

  /// 立即预览差异（Dry-run，不修改本地库）。
  Future<SyncPreview> preview() => engine.preview(
    dirtyContentIds: dirtyContentIdsProvider?.call() ?? const <String>{},
  );

  /// 立即执行一次完整同步。
  Future<SyncResult?> syncNow({bool createBackup = true}) async {
    if (_disposed) return null;
    if (_syncInFlight) {
      _pendingFollowUp = true;
      return null;
    }
    _syncInFlight = true;
    final SyncPhase previous = _phase;
    _phase = SyncPhase.syncing;
    _lastError = null;
    _emitStatus();

    SyncResult? lastResult;
    try {
      do {
        _pendingFollowUp = false;
        lastResult = await engine.syncOnce(
          createBackup: createBackup && _effectiveMode == SyncMode.manual,
          dirtyContentIds: dirtyContentIdsProvider?.call() ?? const <String>{},
        );
        if (lastResult.appliedChanges > 0) {
          onApplied?.call(lastResult);
          if (!_appliedController.isClosed) {
            _appliedController.add(lastResult);
          }
        }
      } while (_pendingFollowUp && !_disposed);

      _backoffAttempt = 0;
      _phase = _effectiveMode == SyncMode.streaming
          ? SyncPhase.connected
          : SyncPhase.manualIdle;
    } catch (error) {
      _lastError = '$error';
      _phase = _effectiveMode == SyncMode.streaming
          ? SyncPhase.backoff
          : SyncPhase.error;
      if (_effectiveMode == SyncMode.streaming && _running) {
        _scheduleReconnect();
      }
      if (_effectiveMode == SyncMode.manual) {
        rethrow;
      }
    } finally {
      _syncInFlight = false;
      if (_phase == SyncPhase.syncing) _phase = previous;
      _emitStatus();
    }
    return lastResult;
  }

  Future<void> _enterMode(SyncMode mode) async {
    _lastError = null;
    switch (mode) {
      case SyncMode.manual:
        _phase = SyncPhase.manualIdle;
        _emitStatus();
      case SyncMode.polling:
        _phase = SyncPhase.manualIdle;
        _emitStatus();
        final Duration safeInterval = Duration(
          seconds: max(
            capabilities.minPollIntervalSeconds,
            pollInterval.inSeconds,
          ),
        );
        _pollTimer = Timer.periodic(safeInterval, (_) {
          unawaited(syncNow(createBackup: false));
        });
      case SyncMode.streaming:
        _phase = SyncPhase.connecting;
        _emitStatus();
        // 先 flush 本地积压变更，保证手动 → 流式无缝衔接。
        await syncNow(createBackup: false);
        if (!_running || _disposed || _effectiveMode != SyncMode.streaming) {
          return;
        }
        _connectStream();
    }
  }

  void _connectStream() {
    final SyncEventStream? stream = eventStream;
    if (stream == null) {
      _phase = SyncPhase.error;
      _lastError = '当前传输后端未提供流式事件通道';
      _emitStatus();
      return;
    }
    _streamSub?.cancel();
    final SyncCursor since = engine.stateStore.readCursor();
    _streamSub = stream.watch(engine.scopeId, since: since).listen(
      (SyncRemoteEvent event) {
        if (_disposed || _effectiveMode != SyncMode.streaming) return;
        switch (event) {
          case SyncStreamStateEvent(:final connected, :final reason):
            if (connected) {
              _backoffAttempt = 0;
              _phase = SyncPhase.connected;
              _lastError = null;
            } else {
              _phase = SyncPhase.backoff;
              _lastError = reason;
              _scheduleReconnect();
            }
            _emitStatus();
          case SyncCursorAdvancedEvent(:final originDeviceId):
            if (originDeviceId != null && originDeviceId == engine.deviceId) {
              return;
            }
            unawaited(syncNow(createBackup: false));
          case SyncHeartbeatEvent():
            break;
        }
      },
      onError: (Object error) {
        if (_disposed || _effectiveMode != SyncMode.streaming) return;
        _lastError = '$error';
        _phase = SyncPhase.backoff;
        _emitStatus();
        _scheduleReconnect();
      },
      onDone: () {
        if (_disposed || !_running || _effectiveMode != SyncMode.streaming) {
          return;
        }
        _phase = SyncPhase.backoff;
        _emitStatus();
        _scheduleReconnect();
      },
    );
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final int delaySeconds = min(60, 1 << min(_backoffAttempt, 6));
    _backoffAttempt++;
    _reconnectTimer = Timer(Duration(seconds: delaySeconds), () {
      if (_disposed || !_running || _effectiveMode != SyncMode.streaming) {
        return;
      }
      _phase = SyncPhase.connecting;
      _emitStatus();
      _connectStream();
      unawaited(syncNow(createBackup: false));
    });
  }

  Future<void> _stopActiveTransports() async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _streamSub?.cancel();
    _streamSub = null;
    await eventStream?.close();
  }

  void _emitStatus() {
    if (!_statusController.isClosed) {
      _statusController.add(currentStatus);
    }
  }

  Future<void> stop() async {
    _running = false;
    await _stopActiveTransports();
    _phase = SyncPhase.disabled;
    _emitStatus();
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _statusController.close();
    await _appliedController.close();
  }
}
