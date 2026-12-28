import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_desktop/features/terminal/terminal_pty.dart';
import 'package:notemark_desktop/infrastructure/boxed_pi_cli_installer.dart';
import 'package:path/path.dart' as p;

String _sha256(String content) =>
    sha256.convert(utf8.encode(content)).toString().toLowerCase();

void main() {
  test('appendWindowsPathEntry 大小写无关判重并保留环境变量引用', () {
    expect(
      appendWindowsPathEntry(
        r'%USERPROFILE%\.local\bin;C:\Tools\',
        r'c:\tools',
      ),
      isNull,
    );
    expect(
      appendWindowsPathEntry(
        r'%USERPROFILE%\.local\bin;C:\Tools',
        r'C:\Users\demo\AppData\Local\Notemark\pi-cli',
      ),
      r'%USERPROFILE%\.local\bin;C:\Tools;C:\Users\demo\AppData\Local\Notemark\pi-cli',
    );
    expect(
      appendWindowsPathEntry('', r'C:\Pi'),
      r'C:\Pi',
    );
  });

  test('removeWindowsPathEntry 移除全部匹配项并保留其他环境变量引用', () {
    expect(
      removeWindowsPathEntry(
        r'%USERPROFILE%\.local\bin;c:\pi\;C:\Tools;C:\PI',
        r'C:\Pi',
      ),
      r'%USERPROFILE%\.local\bin;C:\Tools',
    );
    expect(removeWindowsPathEntry(r'C:\Pi\', r'c:\pi'), '');
    expect(
      removeWindowsPathEntry(r'%USERPROFILE%\.local\bin;C:\Tools', r'C:\Pi'),
      isNull,
    );
    expect(removeWindowsPathEntry('', r'C:\Pi'), isNull);
  });

  test('removeFromDirectory 删除释放目录并仅在父目录为空时清理父目录', () async {
    final Directory root = Directory.systemTemp.createTempSync('nm-rm-cli-');
    try {
      final Directory parentEmpty = Directory(p.join(root.path, 'emptyParent'));
      final Directory cliA = Directory(p.join(parentEmpty.path, 'pi-cli'))
        ..createSync(recursive: true);
      File(p.join(cliA.path, 'pi.exe')).writeAsStringSync('stub');
      await BoxedPiCliInstaller.removeFromDirectory(
        cliA.path,
        removeEmptyParent: true,
      );
      expect(cliA.existsSync(), isFalse);
      expect(parentEmpty.existsSync(), isFalse);

      final Directory parentKeep = Directory(p.join(root.path, 'keepParent'));
      final Directory cliB = Directory(p.join(parentKeep.path, 'pi-cli'))
        ..createSync(recursive: true);
      File(p.join(cliB.path, 'pi.exe')).writeAsStringSync('stub');
      final File sibling = File(p.join(parentKeep.path, 'keep.txt'))
        ..writeAsStringSync('data');
      await BoxedPiCliInstaller.removeFromDirectory(
        cliB.path,
        removeEmptyParent: true,
      );
      expect(cliB.existsSync(), isFalse);
      expect(parentKeep.existsSync(), isTrue);
      expect(sibling.existsSync(), isTrue);

      // 不存在时幂等返回。
      await BoxedPiCliInstaller.removeFromDirectory(
        cliB.path,
        removeEmptyParent: true,
      );
    } finally {
      root.deleteSync(recursive: true);
    }
  });

  test('mergeTerminalEnvironment 在大小写无关模式下不会产生重复键', () {
    final Map<String, String> merged = mergeTerminalEnvironment(
      <Map<String, String>>[
        <String, String>{'Path': r'C:\Windows', 'TERM': 'dumb'},
        <String, String>{'PATH': r'C:\Pi;C:\Windows', 'TERM': 'xterm-256color'},
      ],
      caseInsensitive: true,
    );
    expect(merged.length, 2);
    expect(merged['PATH'], r'C:\Pi;C:\Windows');
    expect(merged.containsKey('Path'), isFalse);
    expect(merged['TERM'], 'xterm-256color');
  });

  test('extractFromDirectories 支持首次释放、幂等跳过、升级覆盖与哈希校验', () async {
    final Directory root = Directory.systemTemp.createTempSync('nm-boxed-cli-');
    try {
      final Directory src = Directory(p.join(root.path, 'src'))..createSync();
      final Directory dst = Directory(p.join(root.path, 'dst'));

      Future<File> writeManifest(
        String appVersion,
        String piContent,
        String cmdContent,
        String workerContent, {
        bool corruptHash = false,
      }) async {
        final File piFile = File(p.join(src.path, 'pi.exe'))
          ..writeAsStringSync(piContent);
        final File cmdFile = File(p.join(src.path, 'pi.cmd'))
          ..writeAsStringSync(cmdContent);
        final File workerFile = File(
          p.join(src.path, 'notemark_pi_worker.exe'),
        )..writeAsStringSync(workerContent);
        final File marker = File(p.join(src.path, '.boxed'));
        await marker.writeAsString(
          jsonEncode(<String, Object?>{
            'appVersion': appVersion,
            'piVersion': '1.8.0',
            'files': <String, String>{
              'pi.exe': corruptHash ? '0' * 64 : _sha256(piContent),
              'pi.cmd': _sha256(cmdContent),
              'notemark_pi_worker.exe': _sha256(workerContent),
            },
          }),
        );
        expect(piFile.existsSync() && cmdFile.existsSync() && workerFile.existsSync(), isTrue);
        return marker;
      }

      Map<String, File> sourceMap() => <String, File>{
        'pi.exe': File(p.join(src.path, 'pi.exe')),
        'pi.cmd': File(p.join(src.path, 'pi.cmd')),
        'notemark_pi_worker.exe': File(
          p.join(src.path, 'notemark_pi_worker.exe'),
        ),
      };

      final File markerV1 = await writeManifest('1.0.0', 'pi-v1', 'cmd-v1', 'worker-v1');
      expect(
        await BoxedPiCliInstaller.extractFromDirectories(
          markerFile: markerV1,
          sourceFiles: sourceMap(),
          targetDirectory: dst.path,
        ),
        isTrue,
      );
      expect(File(p.join(dst.path, 'pi.exe')).readAsStringSync(), 'pi-v1');
      expect(File(p.join(dst.path, '.manifest.json')).existsSync(), isTrue);

      // 篡改内容但保留清单：哈希校验不通过时不得覆盖已安装文件。
      final File markerCorrupt = await writeManifest(
        '1.0.1',
        'pi-corrupt',
        'cmd-v2',
        'worker-v2',
        corruptHash: true,
      );
      await expectLater(
        BoxedPiCliInstaller.extractFromDirectories(
          markerFile: markerCorrupt,
          sourceFiles: sourceMap(),
          targetDirectory: dst.path,
        ),
        throwsA(isA<StateError>()),
      );
      expect(File(p.join(dst.path, 'pi.exe')).readAsStringSync(), 'pi-v1');

      // 合法新版本应原子覆盖。
      final File markerV2 = await writeManifest('1.0.1', 'pi-v2', 'cmd-v2', 'worker-v2');
      expect(
        await BoxedPiCliInstaller.extractFromDirectories(
          markerFile: markerV2,
          sourceFiles: sourceMap(),
          targetDirectory: dst.path,
        ),
        isTrue,
      );
      expect(File(p.join(dst.path, 'pi.exe')).readAsStringSync(), 'pi-v2');
      expect(
        File(p.join(dst.path, 'notemark_pi_worker.exe')).readAsStringSync(),
        'worker-v2',
      );
      // 再次调用应直接命中清单并保持文件完整。
      expect(
        await BoxedPiCliInstaller.extractFromDirectories(
          markerFile: markerV2,
          sourceFiles: sourceMap(),
          targetDirectory: dst.path,
        ),
        isTrue,
      );
    } finally {
      root.deleteSync(recursive: true);
    }
  });
}
