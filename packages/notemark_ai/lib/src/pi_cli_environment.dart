import 'dart:io';

/// 归一化 Windows PATH 条目用于判重：去掉首尾空白与尾随分隔符并转小写。
String _normalizePathEntry(String entry) {
  String value = entry.trim();
  while (value.length > 3 && (value.endsWith(r'\') || value.endsWith('/'))) {
    value = value.substring(0, value.length - 1);
  }
  return value.toLowerCase();
}

/// 随应用发布的 Pi CLI 目录。
///
/// 发布态优先使用可执行文件同级的 `notemark_pi_cli`；若处于 boxed 单文件模式
/// （存在 `notemark_pi_cli\.boxed` 标记）且 `%LOCALAPPDATA%\Notemark\pi-cli`
/// 已释放完成，则优先返回该真实磁盘目录，以便外部与终端子进程均可直接调用。
/// 开发态回退到仓库内 `packages/notemark_pi_worker/dist/notemark_pi_cli`。
/// 环境变量 `NOTEMARK_PI_CLI_DIR` 可覆盖路径，供测试和自定义安装布局使用。
String? bundledPiCliDirectory({
  String? executablePath,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final String configured = env['NOTEMARK_PI_CLI_DIR']?.trim() ?? '';
  if (configured.isNotEmpty && _looksLikePiCli(configured)) {
    return configured;
  }

  final String sep = Platform.pathSeparator;
  final String exeDir = File(executablePath ?? Platform.resolvedExecutable)
      .parent
      .path;
  final String siblingCliDir = '$exeDir${sep}notemark_pi_cli';
  if (File('$siblingCliDir$sep.boxed').existsSync()) {
    final String localAppData = env['LOCALAPPDATA']?.trim() ?? '';
    if (localAppData.isNotEmpty) {
      final String extracted = '$localAppData${sep}Notemark${sep}pi-cli';
      if (_looksLikePiCli(extracted)) {
        return extracted;
      }
    }
  }

  final List<String> candidates = <String>[siblingCliDir];
  var directory = Directory.current.absolute;
  for (var depth = 0; depth < 6; depth += 1) {
    candidates.add(
      '${directory.path}${sep}packages'
      '${sep}notemark_pi_worker${sep}dist'
      '${sep}notemark_pi_cli',
    );
    final Directory parent = directory.parent;
    if (parent.path == directory.path) {
      break;
    }
    directory = parent;
  }
  for (final String candidate in candidates) {
    if (_looksLikePiCli(candidate)) {
      return candidate;
    }
  }
  return null;
}

bool _looksLikePiCli(String directory) {
  final String separator = Platform.pathSeparator;
  return File('$directory${separator}pi.exe').existsSync() ||
      File('$directory${separator}pi.cmd').existsSync();
}

/// 查找映射中与 [target] 大小写无关匹配的键名。
String? _findKeyIgnoreCase(Map<String, String> map, String target) {
  final String lower = target.toLowerCase();
  for (final String key in map.keys) {
    if (key.toLowerCase() == lower) {
      return key;
    }
  }
  return null;
}

/// 在现有环境上把随包 Pi CLI 目录放到 PATH 最前。
///
/// 未找到随包 CLI 时原样返回环境。保留原环境中 `PATH`/`Path` 的真实键名，
/// 并按大小写无关且忽略尾随分隔符的方式去重，避免 Windows 环境块出现重复键。
Map<String, String> withBundledPiCliPath([
  Map<String, String> environment = const <String, String>{},
  String? overrideDirectory,
  Map<String, String>? baseEnvironment,
]) {
  final String? directory =
      overrideDirectory ?? bundledPiCliDirectory(environment: baseEnvironment);
  if (directory == null) {
    return environment;
  }
  final Map<String, String> base = baseEnvironment ?? Platform.environment;
  final String? envPathKey = _findKeyIgnoreCase(environment, 'PATH');
  final String? basePathKey = _findKeyIgnoreCase(base, 'PATH');
  final String pathKey = envPathKey ?? basePathKey ?? 'PATH';
  final String current = envPathKey != null
      ? environment[envPathKey] ?? ''
      : (basePathKey != null ? base[basePathKey] ?? '' : '');
  final String normalizedTarget = _normalizePathEntry(directory);
  final List<String> entries = current
      .split(';')
      .map((String entry) => entry.trim())
      .where(
        (String entry) =>
            entry.isNotEmpty && _normalizePathEntry(entry) != normalizedTarget,
      )
      .toList();
  return <String, String>{
    ...environment,
    pathKey: <String>[directory, ...entries].join(';'),
  };
}
