import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  test('保留原环境中的 Path 键名并忽略大小写与尾随斜杠去重', () {
    final Map<String, String> result = withBundledPiCliPath(
      const <String, String>{'TERM': 'xterm-256color'},
      r'C:\App\notemark_pi_cli',
      const <String, String>{
        'Path': r'C:\Windows\System32;c:\app\notemark_pi_cli\;C:\Tools',
      },
    );

    expect(result.containsKey('Path'), isTrue);
    expect(result.containsKey('PATH'), isFalse);
    expect(
      result['Path'],
      r'C:\App\notemark_pi_cli;C:\Windows\System32;C:\Tools',
    );
    expect(result['TERM'], 'xterm-256color');
  });

  test('boxed 标记存在且释放目录就绪时优先返回真实磁盘目录', () {
    final Directory root = Directory.systemTemp.createTempSync('nm-pi-env-');
    try {
      final String sep = Platform.pathSeparator;
      final Directory exeDir = Directory('${root.path}${sep}app')
        ..createSync(recursive: true);
      final Directory bundledDir =
          Directory('${exeDir.path}${sep}notemark_pi_cli')
            ..createSync(recursive: true);
      File('${bundledDir.path}${sep}pi.exe').writeAsStringSync('stub');
      File('${bundledDir.path}$sep.boxed').writeAsStringSync('{}');

      final Directory localAppData = Directory('${root.path}${sep}local')
        ..createSync(recursive: true);
      final Directory extracted = Directory(
        '${localAppData.path}${sep}Notemark${sep}pi-cli',
      )..createSync(recursive: true);
      File('${extracted.path}${sep}pi.exe').writeAsStringSync('stub');

      final String? resolved = bundledPiCliDirectory(
        executablePath: '${exeDir.path}${sep}notemark_desktop.exe',
        environment: <String, String>{'LOCALAPPDATA': localAppData.path},
      );
      expect(resolved, extracted.path);
    } finally {
      root.deleteSync(recursive: true);
    }
  });
}
