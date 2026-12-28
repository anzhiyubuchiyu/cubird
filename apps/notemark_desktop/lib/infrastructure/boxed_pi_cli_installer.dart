import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

/// boxed 模式下释放出的 Pi CLI 文件清单与安装状态。
class BoxedPiCliManifest {
  const BoxedPiCliManifest({
    required this.appVersion,
    required this.piVersion,
    required this.files,
  });

  final String appVersion;
  final String piVersion;
  final Map<String, String> files;

  static BoxedPiCliManifest? tryParse(String raw) {
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return null;
      }
      final Object? filesRaw = decoded['files'];
      if (filesRaw is! Map) {
        return null;
      }
      final Map<String, String> files = <String, String>{};
      for (final MapEntry<Object?, Object?> entry in filesRaw.entries) {
        if (entry.key is String && entry.value is String) {
          final String key = (entry.key as String).trim();
          final String value = (entry.value as String).trim().toLowerCase();
          if (key.isNotEmpty && value.isNotEmpty) {
            files[key] = value;
          }
        }
      }
      if (files.isEmpty) {
        return null;
      }
      return BoxedPiCliManifest(
        appVersion: decoded['appVersion']?.toString() ?? '',
        piVersion: decoded['piVersion']?.toString() ?? '',
        files: files,
      );
    } on FormatException {
      return null;
    }
  }

  /// 判断两份清单是否完全等价（版本与文件 SHA-256 全部一致）。
  bool matches(BoxedPiCliManifest other) {
    if (appVersion != other.appVersion ||
        piVersion != other.piVersion ||
        files.length != other.files.length) {
      return false;
    }
    for (final MapEntry<String, String> entry in files.entries) {
      if (other.files[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }
}

/// 归一化 Windows PATH 条目用于判重：去掉首尾空白、尾随分隔符并转小写。
String normalizeWindowsPathEntry(String value) {
  String entry = value.trim();
  while (entry.length > 3 && (entry.endsWith(r'\') || entry.endsWith('/'))) {
    entry = entry.substring(0, entry.length - 1);
  }
  return entry.toLowerCase();
}

/// 幂等将 [entry] 追加到 Windows `PATH` 字符串末尾；已存在时返回 `null`。
///
/// 保持现有项原样（不展开 `%VAR%`），仅按大小写无关且忽略尾随分隔符去重。
String? appendWindowsPathEntry(String currentPath, String entry) {
  final String trimmedEntry = entry.trim();
  if (trimmedEntry.isEmpty) {
    return null;
  }
  final String normalizedTarget = normalizeWindowsPathEntry(trimmedEntry);
  final List<String> parts = currentPath
      .split(';')
      .map((String part) => part.trim())
      .where((String part) => part.isNotEmpty)
      .toList();
  for (final String part in parts) {
    if (normalizeWindowsPathEntry(part) == normalizedTarget) {
      return null;
    }
  }
  return <String>[...parts, trimmedEntry].join(';');
}

/// 从 Windows `PATH` 字符串中移除全部与 [entry] 匹配的条目；未命中时返回 `null`。
///
/// 保持其他项原样（不展开 `%VAR%`）；若全部项均被移除则返回空字符串 `''`。
String? removeWindowsPathEntry(String currentPath, String entry) {
  final String trimmedEntry = entry.trim();
  if (trimmedEntry.isEmpty || currentPath.isEmpty) {
    return null;
  }
  final String normalizedTarget = normalizeWindowsPathEntry(trimmedEntry);
  final List<String> kept = <String>[];
  bool removed = false;
  for (final String raw in currentPath.split(';')) {
    final String item = raw.trim();
    if (item.isEmpty) {
      continue;
    }
    if (normalizeWindowsPathEntry(item) == normalizedTarget) {
      removed = true;
    } else {
      kept.add(item);
    }
  }
  return removed ? kept.join(';') : null;
}

/// boxed 单文件运行时的 Pi CLI 首次释放与当前用户 PATH 同步器。
///
/// Enigma Virtual Box 将随包文件保存在虚拟文件系统里，外部独立网关（如 magpie）
/// 无法直接通过系统 PATH 执行其中的 `pi.exe`。当检测到虚拟文件系统内存在
/// `notemark_pi_cli\.boxed` 清单时，在后台把 `pi.exe`、`pi.cmd` 与
/// `notemark_pi_worker.exe` 释放到 `%LOCALAPPDATA%\Notemark\pi-cli`，
/// 并把该目录幂等追加到 `HKCU\Environment\Path`。
///
/// 普通安装版与开发态不存在 `.boxed` 标记，不会执行任何文件释放或注册表写入。
abstract final class BoxedPiCliInstaller {
  static const List<String> _requiredFiles = <String>[
    'pi.exe',
    'pi.cmd',
    'notemark_pi_worker.exe',
  ];

  static String? defaultTargetDirectory([Map<String, String>? environment]) {
    final String localAppData =
        (environment ?? Platform.environment)['LOCALAPPDATA']?.trim() ?? '';
    if (localAppData.isEmpty) {
      return null;
    }
    return p.join(localAppData, 'Notemark', 'pi-cli');
  }

  /// 检查当前是否为 boxed 单文件版；若是则按需释放 CLI 并同步当前用户 PATH。
  static Future<bool> ensureInstalledIfBoxed({
    String? executableDirectory,
    String? targetDirectory,
    bool updateUserPath = true,
    void Function(String message)? onDiagnostic,
  }) async {
    if (!Platform.isWindows) {
      return false;
    }
    final String exeDir =
        executableDirectory ?? p.dirname(Platform.resolvedExecutable);
    final File markerFile = File(p.join(exeDir, 'notemark_pi_cli', '.boxed'));
    if (!markerFile.existsSync()) {
      return false;
    }
    final String? targetDir = targetDirectory ?? defaultTargetDirectory();
    if (targetDir == null) {
      onDiagnostic?.call('boxed Pi CLI 释放跳过：缺少 LOCALAPPDATA。');
      return false;
    }
    try {
      final bool extracted = await extractFromDirectories(
        markerFile: markerFile,
        sourceFiles: <String, File>{
          'pi.exe': File(p.join(exeDir, 'notemark_pi_cli', 'pi.exe')),
          'pi.cmd': File(p.join(exeDir, 'notemark_pi_cli', 'pi.cmd')),
          'notemark_pi_worker.exe': File(
            p.join(exeDir, 'notemark_pi_worker', 'notemark_pi_worker.exe'),
          ),
        },
        targetDirectory: targetDir,
        onDiagnostic: onDiagnostic,
      );
      if (extracted && updateUserPath) {
        final bool updated = _ensureUserPathContains(targetDir);
        if (updated) {
          onDiagnostic?.call(
            'boxed Pi CLI 已加入当前用户 PATH：$targetDir（已运行的独立网关需重启生效）。',
          );
        }
      }
      return extracted;
    } catch (error) {
      onDiagnostic?.call('boxed Pi CLI 释放失败：$error');
      return false;
    }
  }

  /// 移除 boxed 单文件版释放的 Pi CLI 目录与对应用户 PATH 条目。
  ///
  /// 供 `--cleanup-pi-cli` 命令行参数调用；若父目录 `%LOCALAPPDATA%\Notemark`
  /// 清理后为空则一并删除，不触碰 `%APPDATA%` 中的用户笔记与配置。
  static Future<bool> removeInstalled({
    String? targetDirectory,
    bool updateUserPath = true,
    void Function(String message)? onDiagnostic,
  }) async {
    if (!Platform.isWindows) {
      return false;
    }
    final String? targetDir = targetDirectory ?? defaultTargetDirectory();
    if (targetDir == null) {
      return false;
    }
    bool ok = true;
    if (updateUserPath) {
      try {
        if (_removeUserPathEntry(targetDir)) {
          onDiagnostic?.call('已从当前用户 PATH 移除 boxed Pi CLI：$targetDir');
        }
      } catch (error) {
        ok = false;
        onDiagnostic?.call('移除 boxed Pi CLI PATH 失败：$error');
      }
    }
    try {
      await removeFromDirectory(targetDir, removeEmptyParent: true);
    } catch (error) {
      ok = false;
      onDiagnostic?.call('删除 boxed Pi CLI 目录失败：$error');
    }
    return ok;
  }

  /// 递归删除释放目录 [targetDirectory]；若 [removeEmptyParent] 为真且父目录为空则一并移除。
  static Future<void> removeFromDirectory(
    String targetDirectory, {
    bool removeEmptyParent = false,
  }) async {
    final Directory targetDir = Directory(targetDirectory);
    if (targetDir.existsSync()) {
      await targetDir.delete(recursive: true);
    }
    if (removeEmptyParent) {
      final Directory parentDir = targetDir.parent;
      if (parentDir.existsSync() && parentDir.listSync().isEmpty) {
        await parentDir.delete();
      }
    }
  }

  /// 将清单指定的源文件释放到 [targetDirectory]，内容已匹配时直接跳过拷贝。
  static Future<bool> extractFromDirectories({
    required File markerFile,
    required Map<String, File> sourceFiles,
    required String targetDirectory,
    void Function(String message)? onDiagnostic,
  }) async {
    final String rawMarker = await markerFile.readAsString();
    final BoxedPiCliManifest? expected = BoxedPiCliManifest.tryParse(rawMarker);
    if (expected == null) {
      onDiagnostic?.call('boxed Pi CLI 清单格式无效：${markerFile.path}');
      return false;
    }
    for (final String name in _requiredFiles) {
      if (!expected.files.containsKey(name) || sourceFiles[name] == null) {
        onDiagnostic?.call('boxed Pi CLI 清单缺少必需文件：$name');
        return false;
      }
    }

    final Directory targetDir = Directory(targetDirectory);
    if (!targetDir.existsSync()) {
      await targetDir.create(recursive: true);
    }
    _cleanupStaleTempFiles(targetDir);

    final File installedManifestFile = File(
      p.join(targetDir.path, '.manifest.json'),
    );
    if (await _isAlreadyCurrent(targetDir, installedManifestFile, expected)) {
      return true;
    }

    // 先全部写入临时文件并核对 SHA-256，全部通过后再替换正式文件，避免半成品。
    final String stamp = '${pid}_${DateTime.now().microsecondsSinceEpoch}';
    final Map<String, File> stagedFiles = <String, File>{};
    try {
      for (final String name in _requiredFiles) {
        final File source = sourceFiles[name]!;
        if (!source.existsSync()) {
          throw FileSystemException('缺少随包文件', source.path);
        }
        final File staged = File(p.join(targetDir.path, '$name.tmp-$stamp'));
        await source.copy(staged.path);
        final String actualHash = await _sha256File(staged);
        if (actualHash != expected.files[name]) {
          throw StateError('$name SHA-256 校验不一致');
        }
        stagedFiles[name] = staged;
      }

      for (final MapEntry<String, File> entry in stagedFiles.entries) {
        final File destination = File(p.join(targetDir.path, entry.key));
        final File backup = File('${destination.path}.old-$stamp');
        if (destination.existsSync()) {
          try {
            // Windows 允许重命名运行中的可执行文件，便于无缝升级替换。
            await destination.rename(backup.path);
          } on FileSystemException {
            await destination.delete();
          }
        }
        await entry.value.rename(destination.path);
        if (backup.existsSync()) {
          try {
            await backup.delete();
          } on FileSystemException {
            // 旧文件仍被外部进程占用，下次启动时由 _cleanupStaleTempFiles 回收。
          }
        }
      }

      final File manifestTemp = File(
        p.join(targetDir.path, '.manifest.json.tmp-$stamp'),
      );
      await manifestTemp.writeAsString(rawMarker, flush: true);
      if (installedManifestFile.existsSync()) {
        await installedManifestFile.delete();
      }
      await manifestTemp.rename(installedManifestFile.path);
      onDiagnostic?.call(
        'boxed Pi CLI 已释放到 ${targetDir.path}（Pi ${expected.piVersion}）。',
      );
      return true;
    } catch (_) {
      for (final File staged in stagedFiles.values) {
        if (staged.existsSync()) {
          try {
            staged.deleteSync();
          } on FileSystemException {
            // 忽略临时文件清理异常。
          }
        }
      }
      rethrow;
    }
  }

  static Future<bool> _isAlreadyCurrent(
    Directory targetDir,
    File manifestFile,
    BoxedPiCliManifest expected,
  ) async {
    if (!manifestFile.existsSync()) {
      return false;
    }
    final BoxedPiCliManifest? current = BoxedPiCliManifest.tryParse(
      await manifestFile.readAsString(),
    );
    if (current == null || !current.matches(expected)) {
      return false;
    }
    for (final String name in _requiredFiles) {
      final File file = File(p.join(targetDir.path, name));
      if (!file.existsSync() || file.lengthSync() <= 0) {
        return false;
      }
    }
    return true;
  }

  static void _cleanupStaleTempFiles(Directory targetDir) {
    try {
      for (final FileSystemEntity entity in targetDir.listSync()) {
        if (entity is! File) {
          continue;
        }
        final String name = p.basename(entity.path);
        if (name.contains('.tmp-') || name.contains('.old-')) {
          try {
            entity.deleteSync();
          } on FileSystemException {
            // 仍在被进程占用，留待后续清理。
          }
        }
      }
    } on FileSystemException {
      // 忽略枚举异常。
    }
  }

  static Future<String> _sha256File(File file) async {
    final Digest digest = await sha256.bind(file.openRead()).first;
    return digest.toString().toLowerCase();
  }

  // ──────────────────── Windows 注册表 PATH 更新与广播 ────────────────────

  static const int _hkeyCurrentUser = 0x80000001;
  static const int _keyReadWrite = 0x00020019 | 0x00020006;
  static const int _regSz = 1;
  static const int _regExpandSz = 2;
  static const int _errorSuccess = 0;
  static const int _errorFileNotFound = 2;
  static const int _hwndBroadcast = 0xFFFF;
  static const int _wmSettingChange = 0x001A;
  static const int _smtoAbortIfHung = 0x0002;

  static final DynamicLibrary _advapi32 = DynamicLibrary.open('advapi32.dll');
  static final DynamicLibrary _user32 = DynamicLibrary.open('user32.dll');

  static final int Function(
    int hKey,
    Pointer<Utf16> lpSubKey,
    int ulOptions,
    int samDesired,
    Pointer<IntPtr> phkResult,
  )
  _regOpenKeyEx = _advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr hKey,
          Pointer<Utf16> lpSubKey,
          Uint32 ulOptions,
          Uint32 samDesired,
          Pointer<IntPtr> phkResult,
        ),
        int Function(
          int hKey,
          Pointer<Utf16> lpSubKey,
          int ulOptions,
          int samDesired,
          Pointer<IntPtr> phkResult,
        )
      >('RegOpenKeyExW');

  static final int Function(
    int hKey,
    Pointer<Utf16> lpValueName,
    Pointer<Uint32> lpReserved,
    Pointer<Uint32> lpType,
    Pointer<Uint8> lpData,
    Pointer<Uint32> lpcbData,
  )
  _regQueryValueEx = _advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr hKey,
          Pointer<Utf16> lpValueName,
          Pointer<Uint32> lpReserved,
          Pointer<Uint32> lpType,
          Pointer<Uint8> lpData,
          Pointer<Uint32> lpcbData,
        ),
        int Function(
          int hKey,
          Pointer<Utf16> lpValueName,
          Pointer<Uint32> lpReserved,
          Pointer<Uint32> lpType,
          Pointer<Uint8> lpData,
          Pointer<Uint32> lpcbData,
        )
      >('RegQueryValueExW');

  static final int Function(
    int hKey,
    Pointer<Utf16> lpValueName,
    int reserved,
    int dwType,
    Pointer<Uint8> lpData,
    int cbData,
  )
  _regSetValueEx = _advapi32
      .lookupFunction<
        Int32 Function(
          IntPtr hKey,
          Pointer<Utf16> lpValueName,
          Uint32 reserved,
          Uint32 dwType,
          Pointer<Uint8> lpData,
          Uint32 cbData,
        ),
        int Function(
          int hKey,
          Pointer<Utf16> lpValueName,
          int reserved,
          int dwType,
          Pointer<Uint8> lpData,
          int cbData,
        )
      >('RegSetValueExW');

  static final int Function(int hKey, Pointer<Utf16> lpValueName)
  _regDeleteValue = _advapi32
      .lookupFunction<
        Int32 Function(IntPtr hKey, Pointer<Utf16> lpValueName),
        int Function(int hKey, Pointer<Utf16> lpValueName)
      >('RegDeleteValueW');

  static final int Function(int hKey) _regCloseKey = _advapi32
      .lookupFunction<Int32 Function(IntPtr hKey), int Function(int hKey)>(
        'RegCloseKey',
      );

  static final int Function(
    int hWnd,
    int msg,
    int wParam,
    Pointer<Utf16> lParam,
    int fuFlags,
    int uTimeout,
    Pointer<IntPtr> lpdwResult,
  )
  _sendMessageTimeout = _user32
      .lookupFunction<
        IntPtr Function(
          IntPtr hWnd,
          Uint32 msg,
          IntPtr wParam,
          Pointer<Utf16> lParam,
          Uint32 fuFlags,
          Uint32 uTimeout,
          Pointer<IntPtr> lpdwResult,
        ),
        int Function(
          int hWnd,
          int msg,
          int wParam,
          Pointer<Utf16> lParam,
          int fuFlags,
          int uTimeout,
          Pointer<IntPtr> lpdwResult,
        )
      >('SendMessageTimeoutW');

  /// 通过 Win32 注册表 API 读写 `HKCU\Environment\Path`，不启动外部控制台进程。
  static bool _ensureUserPathContains(String directory) => _mutateUserPath(
    (String current) => appendWindowsPathEntry(current, directory),
  );

  static bool _removeUserPathEntry(String directory) => _mutateUserPath(
    (String current) => removeWindowsPathEntry(current, directory),
  );

  static bool _mutateUserPath(String? Function(String current) transform) {
    final Pointer<Utf16> subKey = 'Environment'.toNativeUtf16();
    final Pointer<Utf16> valueName = 'Path'.toNativeUtf16();
    final Pointer<IntPtr> hKeyPtr = calloc<IntPtr>();
    try {
      if (_regOpenKeyEx(
            _hkeyCurrentUser,
            subKey,
            0,
            _keyReadWrite,
            hKeyPtr,
          ) !=
          _errorSuccess) {
        return false;
      }
      final int hKey = hKeyPtr.value;
      try {
        final Pointer<Uint32> typePtr = calloc<Uint32>();
        final Pointer<Uint32> sizePtr = calloc<Uint32>();
        try {
          int valueType = _regExpandSz;
          String current = '';
          final int queryResult = _regQueryValueEx(
            hKey,
            valueName,
            nullptr,
            typePtr,
            nullptr,
            sizePtr,
          );
          if (queryResult == _errorSuccess && sizePtr.value > 0) {
            final Pointer<Uint8> buffer = calloc<Uint8>(sizePtr.value);
            try {
              if (_regQueryValueEx(
                    hKey,
                    valueName,
                    nullptr,
                    typePtr,
                    buffer,
                    sizePtr,
                  ) ==
                  _errorSuccess) {
                valueType = typePtr.value == _regSz ? _regSz : _regExpandSz;
                current = buffer.cast<Utf16>().toDartString();
              }
            } finally {
              calloc.free(buffer);
            }
          } else if (queryResult != _errorFileNotFound &&
              queryResult != _errorSuccess) {
            return false;
          }

          final String? next = transform(current);
          if (next == null) {
            return false;
          }
          if (next.isEmpty) {
            if (_regDeleteValue(hKey, valueName) != _errorSuccess) {
              return false;
            }
          } else {
            final Pointer<Utf16> nextPtr = next.toNativeUtf16();
            try {
              final int byteLength = (next.length + 1) * 2;
              if (_regSetValueEx(
                    hKey,
                    valueName,
                    0,
                    valueType,
                    nextPtr.cast<Uint8>(),
                    byteLength,
                  ) !=
                  _errorSuccess) {
                return false;
              }
            } finally {
              calloc.free(nextPtr);
            }
          }
          _broadcastEnvironmentChange();
          return true;
        } finally {
          calloc.free(typePtr);
          calloc.free(sizePtr);
        }
      } finally {
        _regCloseKey(hKey);
      }
    } finally {
      calloc.free(subKey);
      calloc.free(valueName);
      calloc.free(hKeyPtr);
    }
  }

  static void _broadcastEnvironmentChange() {
    final Pointer<Utf16> envPtr = 'Environment'.toNativeUtf16();
    final Pointer<IntPtr> resultPtr = calloc<IntPtr>();
    try {
      _sendMessageTimeout(
        _hwndBroadcast,
        _wmSettingChange,
        0,
        envPtr,
        _smtoAbortIfHung,
        5000,
        resultPtr,
      );
    } finally {
      calloc.free(envPtr);
      calloc.free(resultPtr);
    }
  }
}
