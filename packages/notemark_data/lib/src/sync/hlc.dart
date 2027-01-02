import 'dart:math';

/// 混合逻辑时钟（HLC）时间戳。
///
/// 字符串格式：`<13位UTC毫秒>-<4位小写hex计数>-<deviceId>`，
/// 可直接按字典序比较先后。
class HlcTimestamp implements Comparable<HlcTimestamp> {
  const HlcTimestamp({
    required this.wallMs,
    required this.counter,
    required this.deviceId,
  });

  final int wallMs;
  final int counter;
  final String deviceId;

  String encode() {
    final String ms = wallMs.clamp(0, 9999999999999).toString().padLeft(13, '0');
    final String cnt = counter.clamp(0, 0xFFFF).toRadixString(16).padLeft(4, '0');
    return '$ms-$cnt-$deviceId';
  }

  static HlcTimestamp? tryParse(String raw) {
    if (raw.isEmpty) return null;
    final int firstDash = raw.indexOf('-');
    if (firstDash <= 0) return null;
    final int secondDash = raw.indexOf('-', firstDash + 1);
    if (secondDash <= firstDash + 1 || secondDash >= raw.length - 1) {
      return null;
    }
    final int? wallMs = int.tryParse(raw.substring(0, firstDash));
    final int? counter = int.tryParse(
      raw.substring(firstDash + 1, secondDash),
      radix: 16,
    );
    if (wallMs == null || counter == null) return null;
    return HlcTimestamp(
      wallMs: wallMs,
      counter: counter,
      deviceId: raw.substring(secondDash + 1),
    );
  }

  static int compareEncoded(String a, String b) {
    final HlcTimestamp? ta = tryParse(a);
    final HlcTimestamp? tb = tryParse(b);
    if (ta == null && tb == null) return a.compareTo(b);
    if (ta == null) return -1;
    if (tb == null) return 1;
    return ta.compareTo(tb);
  }

  @override
  int compareTo(HlcTimestamp other) {
    final int byWall = wallMs.compareTo(other.wallMs);
    if (byWall != 0) return byWall;
    final int byCounter = counter.compareTo(other.counter);
    if (byCounter != 0) return byCounter;
    return deviceId.compareTo(other.deviceId);
  }

  @override
  String toString() => encode();
}

/// 线程/单隔离区内的单调 HLC 发生器。
class HlcClock {
  HlcClock({
    required this.deviceId,
    int Function()? nowMs,
    String? initialHlc,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    final HlcTimestamp? parsed =
        initialHlc == null ? null : HlcTimestamp.tryParse(initialHlc);
    if (parsed != null) {
      _lastWallMs = parsed.wallMs;
      _lastCounter = parsed.counter;
    }
  }

  final String deviceId;
  final int Function() _nowMs;
  int _lastWallMs = 0;
  int _lastCounter = 0;

  String get current => HlcTimestamp(
    wallMs: _lastWallMs,
    counter: _lastCounter,
    deviceId: deviceId,
  ).encode();

  /// 生成一个严格大于历史状态的本地事件时间戳。
  String next() {
    final int physical = _nowMs();
    if (physical > _lastWallMs) {
      _lastWallMs = physical;
      _lastCounter = 0;
    } else {
      _lastCounter++;
    }
    return current;
  }

  /// 吸收远端事件时间戳，确保后续本地事件因果序在其之后。
  String receive(String remoteEncoded) {
    final HlcTimestamp? remote = HlcTimestamp.tryParse(remoteEncoded);
    final int physical = _nowMs();
    if (remote == null) {
      return next();
    }
    final int maxWall = max(physical, max(_lastWallMs, remote.wallMs));
    if (maxWall == _lastWallMs && maxWall == remote.wallMs) {
      _lastCounter = max(_lastCounter, remote.counter) + 1;
    } else if (maxWall == _lastWallMs) {
      _lastCounter++;
    } else if (maxWall == remote.wallMs) {
      _lastCounter = remote.counter + 1;
    } else {
      _lastCounter = 0;
    }
    _lastWallMs = maxWall;
    return current;
  }
}
