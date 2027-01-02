import 'dart:math' as math;

import 'package:notemark_core/notemark_core.dart';

/// 桌面窗口前进/后退历史栈。
///
/// 统一规范化地址、跳过仅切换侧栏的枢纽路由、剔除已关闭标签对应的路径，
/// 并在过滤后合并相邻重复项，避免出现“后退重新打开已关闭标签”或“原地空跳”。
class DesktopNavigationHistory {
  DesktopNavigationHistory({
    String? initialLocation,
    this.maxEntries = 100,
    bool Function(String location)? shouldIgnore,
  }) : _shouldIgnore = shouldIgnore ?? _neverIgnore {
    if (initialLocation != null) {
      reset(initialLocation);
    }
  }

  final int maxEntries;
  final bool Function(String location) _shouldIgnore;
  final List<String> _entries = <String>[];
  int _index = -1;

  static bool _neverIgnore(String _) => false;

  /// 规范化路由地址：空路径归为 `/`，去掉非根路径末尾斜杠、空查询与片段。
  static String normalizeLocation(String location) {
    final String trimmed = location.trim();
    if (trimmed.isEmpty) return AppRoutes.dashboard;
    final Uri? uri = Uri.tryParse(trimmed);
    if (uri == null || !trimmed.startsWith('/')) {
      return AppRoutes.dashboard;
    }
    String path = uri.path.isEmpty ? AppRoutes.dashboard : uri.path;
    while (path.length > 1 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (!uri.hasQuery || uri.query.isEmpty) return path;
    return '$path?${uri.query}';
  }

  List<String> get entries => List<String>.unmodifiable(_entries);
  int get index => _index;
  String? get current =>
      _index >= 0 && _index < _entries.length ? _entries[_index] : null;
  bool get canGoBack => _index > 0;
  bool get canGoForward => _index >= 0 && _index + 1 < _entries.length;

  /// 重置历史栈到指定地址。
  void reset(String location) {
    _entries.clear();
    _index = -1;
    final String normalized = normalizeLocation(location);
    if (_shouldIgnore(normalized)) return;
    _entries.add(normalized);
    _index = 0;
  }

  /// 记录一次真实路由变化；返回是否修改了历史状态。
  bool record(String location) {
    final String normalized = normalizeLocation(location);
    if (_shouldIgnore(normalized)) return false;
    if (current == normalized) return false;
    if (_index >= 0 && _index + 1 < _entries.length) {
      _entries.removeRange(_index + 1, _entries.length);
    }
    _entries.add(normalized);
    _index = _entries.length - 1;
    _enforceLimit();
    return true;
  }

  /// 执行后退（offset < 0）或前进（offset > 0），返回目标地址；无法移动时返回 null。
  String? move(int offset) {
    if (_entries.isEmpty || offset == 0) return null;
    final int target = _index + offset;
    if (target < 0 || target >= _entries.length) return null;
    _index = target;
    return _entries[_index];
  }

  /// 从历史栈中剔除已关闭的路径集合 [removedLocations]。
  ///
  /// 若当前位置本身被关闭，会优先定位到仍在栈中的 [fallbackLocation]
  /// （选取距离原游标最近的一项）；若 [fallbackLocation] 不在剩余历史中，
  /// 则按原游标位置补入。最后合并相邻重复项，避免出现原地空跳。
  bool removePaths(
    Set<String> removedLocations, {
    String? fallbackLocation,
  }) {
    if (removedLocations.isEmpty || _entries.isEmpty) return false;
    final Set<String> normalizedRemoved = <String>{
      for (final String path in removedLocations) normalizeLocation(path),
    };
    final String? normalizedFallback = fallbackLocation == null
        ? null
        : normalizeLocation(fallbackLocation);

    final int oldIndex = _index;
    bool currentRemoved = false;
    final List<String> surviving = <String>[];
    int nextIndex = -1;
    bool changed = false;

    for (int i = 0; i < _entries.length; i++) {
      final String entry = _entries[i];
      if (normalizedRemoved.contains(entry)) {
        changed = true;
        if (i == oldIndex) {
          currentRemoved = true;
        }
        continue;
      }
      if (i == oldIndex) {
        nextIndex = surviving.length;
      }
      surviving.add(entry);
    }

    if (!changed) return false;

    if (currentRemoved || nextIndex < 0) {
      if (normalizedFallback != null && !_shouldIgnore(normalizedFallback)) {
        final int insertPos = oldIndex.clamp(0, surviving.length);
        final int closest = _findClosestIndex(
          surviving,
          normalizedFallback,
          insertPos,
        );
        if (closest >= 0) {
          nextIndex = closest;
        } else {
          surviving.insert(insertPos, normalizedFallback);
          nextIndex = insertPos;
        }
      } else {
        nextIndex = surviving.isEmpty
            ? -1
            : math.min(oldIndex.clamp(0, surviving.length - 1), surviving.length - 1);
      }
    }

    _entries
      ..clear()
      ..addAll(surviving);
    _index = nextIndex;
    _collapseAdjacentDuplicates();
    _enforceLimit();
    return true;
  }

  int _findClosestIndex(List<String> list, String target, int anchor) {
    int bestIndex = -1;
    int bestDistance = list.length + 1;
    for (int i = 0; i < list.length; i++) {
      if (list[i] != target) continue;
      final int distance = (i - anchor).abs();
      if (distance < bestDistance ||
          (distance == bestDistance && i < bestIndex)) {
        bestDistance = distance;
        bestIndex = i;
      }
    }
    return bestIndex;
  }

  void _collapseAdjacentDuplicates() {
    if (_entries.length <= 1) return;
    final int oldIndex = _index;
    final List<String> compact = <String>[];
    int nextIndex = -1;
    for (int i = 0; i < _entries.length; i++) {
      final String entry = _entries[i];
      if (compact.isNotEmpty && compact.last == entry) {
        if (i == oldIndex) {
          nextIndex = compact.length - 1;
        }
        continue;
      }
      if (i == oldIndex) {
        nextIndex = compact.length;
      }
      compact.add(entry);
    }
    _entries
      ..clear()
      ..addAll(compact);
    _index = _entries.isEmpty
        ? -1
        : (nextIndex >= 0 ? nextIndex : _entries.length - 1);
  }

  void _enforceLimit() {
    if (maxEntries <= 0 || _entries.length <= maxEntries) return;
    final int overflow = _entries.length - maxEntries;
    _entries.removeRange(0, overflow);
    _index = math.max(0, _index - overflow);
  }
}
