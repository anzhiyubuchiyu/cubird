import 'dart:io';

/// 定位与当前 `pi.exe` 配套的 `notemark_pi_worker` 单文件运行时。
///
/// 兼容三种目录布局：
///   1. 同目录：boxed 单文件版释放到 `%LOCALAPPDATA%\Notemark\pi-cli\` 时；
///   2. 兄弟目录：安装版与 Release 目录 `notemark_pi_cli\` / `notemark_pi_worker\`；
///   3. 上级目录：仓库构建产物 `packages/notemark_pi_worker/dist/notemark_pi_cli\`。
String? resolveWorkerExecutable(String baseDirectory) {
  final String sep = Platform.pathSeparator;
  final String exeName =
      Platform.isWindows ? 'notemark_pi_worker.exe' : 'notemark_pi_worker';
  final List<String> candidates = <String>[
    '$baseDirectory$sep$exeName',
    '$baseDirectory$sep..${sep}notemark_pi_worker$sep$exeName',
    '$baseDirectory$sep..$sep$exeName',
  ];
  for (final String candidate in candidates) {
    final File file = File(candidate);
    if (file.existsSync()) {
      return file.resolveSymbolicLinksSync();
    }
  }
  return null;
}

/// 启动内嵌在 `notemark_pi_worker` SEA 中的官方 Pi CLI。
///
/// 通过 `NOTEMARK_PI_CLI_MODE=1` 切换到 CLI 入口，不修改 `PI_CODING_AGENT_DIR`，
/// 参数、标准流与退出码原样透传，供 magpie 等独立网关与终端直接调用。
Future<void> main(List<String> arguments) async {
  final String base = File(Platform.resolvedExecutable).parent.path;
  final String? worker = resolveWorkerExecutable(base);
  if (worker == null) {
    stderr.writeln('Pi CLI 运行时缺少 notemark_pi_worker：$base');
    exit(2);
  }
  final Map<String, String> environment = Map<String, String>.of(
    Platform.environment,
  )..['NOTEMARK_PI_CLI_MODE'] = '1';
  final Process process = await Process.start(
    worker,
    arguments,
    environment: environment,
    mode: ProcessStartMode.inheritStdio,
    runInShell: false,
  );
  exit(await process.exitCode);
}
