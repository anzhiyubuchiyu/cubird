import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../remote_files/remote_connection.dart';
import '../remote_files/remote_file_client.dart';
import '../remote_files/remote_files_providers.dart';
import '../remote_files/remote_transfer_service.dart';
import '../terminal/ssh_hosts.dart';
import 'remote_mcp_types.dart';

/// SSH 派生 SFTP 共享服务：主机核验、配置变更检查、本地根目录边界与传输。
///
/// 不依赖 Riverpod `Ref`，应用内助手与外部 MCP Server 复用同一份行为；
/// 调用方负责通过 [allowed] 把各自的权限开关与撤权状态传进来。
class SshRemoteFileService {
  SshRemoteFileService({
    required this.repository,
    required this.clientFactory,
    required this.transfers,
  });

  final SshHostRepository repository;
  final RemoteFileClientFactory clientFactory;
  final RemoteTransferService transfers;

  static const String deniedMessage = '远程操作已取消、主机配置已变更或未授权。';

  Future<Map<String, dynamic>> run(
    Map<String, dynamic> args, {
    required String workspace,
    required bool Function() allowed,
    required String Function(SshHost host) sourceLabel,
    bool requireTrust = false,
    bool restrictToWorkspace = true,
  }) async {
    final String id = '${args['hostId'] ?? ''}'.trim();
    final Object? action = args['action'];
    final String remotePath = '${args['remotePath'] ?? ''}';
    final String localPath = '${args['localPath'] ?? ''}';
    final String expectedHash = '${args['sha256'] ?? ''}'.trim().toLowerCase();
    if (id.isEmpty ||
        !const <String>{'list', 'upload', 'download'}.contains(action)) {
      return _failure('invalid_arguments', '需要有效的 hostId 和 action。');
    }
    if (action != 'list' &&
        (remotePath.trim().isEmpty || remotePath.endsWith('/'))) {
      return _failure('invalid_arguments', 'remotePath 必须包含远端文件名。');
    }
    if (expectedHash.isNotEmpty &&
        (action != 'download' ||
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedHash))) {
      return _failure('invalid_arguments', 'sha256 仅用于下载校验，须为 64 位十六进制字符串。');
    }
    if (!allowed()) return _failure('feature_disabled', deniedMessage);

    final SshHost? host = (await repository.loadHosts())
        .where((SshHost item) => item.id == id)
        .firstOrNull;
    if (host == null || !host.allowAiAccess || !allowed()) {
      return _failure('host_not_allowed', deniedMessage);
    }
    if (requireTrust && !await repository.isHostTrusted(host)) {
      return _failure(
        'host_not_trusted',
        '主机「${host.displayName}」尚未在 Cubird 中完成指纹核验，请先在终端或远程文件中连接并核验。',
      );
    }

    Future<void> checkHost() async {
      if (!allowed() ||
          !(await repository.loadHosts()).any(host.sameConfiguration) ||
          !allowed()) {
        throw const RemoteMcpToolException('host_not_allowed', deniedMessage);
      }
    }

    RemoteFileClient? client;
    File? created;
    try {
      final File? local = action == 'list'
          ? null
          : restrictToWorkspace
          ? await resolveLocalFile(
              workspace,
              localPath,
              upload: action == 'upload',
            )
          : await _resolveDirectLocalFile(localPath, upload: action == 'upload');
      if (!allowed()) return _failure('feature_disabled', deniedMessage);
      final RemoteConnectRequest request = await sshFileRequest(
        repository,
        host,
        allowed: allowed,
      );
      await checkHost();
      final RemoteFileClient connected = await clientFactory(request);
      client = connected;
      await checkHost();
      final String path = RemotePath.join(
        RemoteProtocol.sftp,
        connected.homePath,
        remotePath,
      );
      final Map<String, dynamic> result = <String, dynamic>{
        'ok': true,
        'host_id': id,
        'remote_path': path,
      };
      if (action == 'list') {
        final List<RemoteEntry> entries = await connected.list(path);
        await checkHost();
        final int offset = ((args['offset'] as num?)?.toInt() ?? 0).clamp(
          0,
          entries.length,
        );
        final int count = ((args['count'] as num?)?.toInt() ?? 100).clamp(
          1,
          200,
        );
        final int end = (offset + count).clamp(0, entries.length);
        return <String, dynamic>{
          ...result,
          'entries': <Map<String, dynamic>>[
            for (final RemoteEntry entry in entries.getRange(offset, end))
              <String, dynamic>{
                'name': entry.name,
                'is_directory': entry.isDirectory,
                'size': ?entry.size,
                'modified_ms': ?entry.modifiedMs,
              },
          ],
          if (end < entries.length) 'next_offset': end,
        };
      }

      final bool download = action == 'download';
      if (!download && connected is RemoteTransferResume) {
        final int? remoteSize = await (connected as RemoteTransferResume)
            .remoteSize(path);
        if (remoteSize != null) {
          throw const RemoteMcpToolException(
            'overwrite_refused',
            '远端目标文件已存在，不会覆盖。',
          );
        }
      }
      if (download) {
        try {
          created = await local!.create(exclusive: true);
        } on FileSystemException {
          throw const RemoteMcpToolException(
            'overwrite_refused',
            '本地目标文件已存在，不会覆盖。',
          );
        }
      }
      final List<int> progress = <int>[];
      final int bytes = await transfers.transfer(
        client: connected,
        localPath: local!.path,
        remotePath: path,
        direction: download
            ? RemoteTransferDirection.download
            : RemoteTransferDirection.upload,
        sourceLabel: sourceLabel(host),
        exclusiveUpload: !download,
        allowed: allowed,
        onProgress: (int value) {
          if (progress.length < 64) {
            progress.add(value);
          } else {
            progress.last = value;
          }
        },
        verifyDownload: () async {
          final String hash = (await sha256.bind(local.openRead()).single)
              .toString();
          if (expectedHash.isNotEmpty && hash != expectedHash) {
            throw const RemoteFileException('文件 SHA-256 校验失败。');
          }
          result['sha256'] = hash;
          await checkHost();
        },
      );
      created = null;
      return <String, dynamic>{
        ...result,
        'local_path': localPath,
        'bytes': bytes,
        'progress_bytes': progress,
      };
    } on RemoteMcpToolException catch (error) {
      return error.toJson();
    } on RemoteFileException catch (error) {
      final String code =
          error.message.contains('已存在') ||
              error.message.toLowerCase().contains('exist')
          ? 'overwrite_refused'
          : error.message.contains('SHA-256')
          ? 'checksum_mismatch'
          : 'transfer_failed';
      return _failure(code, error.message);
    } on FileSystemException {
      return _failure('file_system_error', '请检查工作目录、源文件和目标路径，已有文件不会覆盖。');
    } catch (_) {
      return _failure('transfer_failed', '远程文件操作未完成，请核对主机信任、登录方式和文件路径。');
    } finally {
      try {
        if (created != null && await created.exists()) await created.delete();
      } finally {
        await client?.close();
      }
    }
  }

  /// 直接解析外部调用传入的本地绝对文件路径；上传要求源为已存在文件。
  Future<File> _resolveDirectLocalFile(
    String path, {
    required bool upload,
  }) async {
    final String trimmed = path.trim();
    if (trimmed.isEmpty || !p.isAbsolute(trimmed)) {
      throw const RemoteMcpToolException(
        'invalid_arguments',
        'localPath 必须是有效的本地绝对文件路径。',
      );
    }
    final File file = File(p.normalize(trimmed));
    if (!upload) {
      if (!await file.parent.exists()) {
        throw const RemoteMcpToolException(
          'file_system_error',
          '本地目标目录不存在。',
        );
      }
      return file;
    }
    if (await FileSystemEntity.type(file.path) != FileSystemEntityType.file) {
      throw const RemoteMcpToolException(
        'file_system_error',
        '本地源文件不存在或不是普通文件。',
      );
    }
    return file;
  }

  /// 把授权根目录下的相对路径解析成真实文件；上传要求目标已存在。
  Future<File> resolveLocalFile(
    String rootPath,
    String path, {
    required bool upload,
  }) async {
    const RemoteMcpToolException invalid = RemoteMcpToolException(
      'path_outside_root',
      '本地路径必须指向授权根目录内的文件。',
    );
    if (rootPath.trim().isEmpty ||
        path.trim().isEmpty ||
        p.isAbsolute(path) ||
        path.contains(':') ||
        p.split(path).contains('..') ||
        p.basename(path) == '.') {
      throw invalid;
    }
    final Directory rootDirectory = Directory(rootPath);
    if (!await rootDirectory.exists()) throw invalid;
    final String root = await rootDirectory.resolveSymbolicLinks();
    final String parent = await Directory(p.join(root, p.dirname(path)))
        .resolveSymbolicLinks();
    final File file = File(p.join(parent, p.basename(path)));
    if (!p.isWithin(root, file.path)) throw invalid;
    if (!upload) return file;
    final String real = await file.resolveSymbolicLinks();
    if (!p.isWithin(root, real) ||
        await FileSystemEntity.type(real) != FileSystemEntityType.file) {
      throw invalid;
    }
    return File(real);
  }

  static Map<String, dynamic> _failure(
    String code,
    String message, {
    bool retriable = false,
  }) => <String, dynamic>{
    'ok': false,
    'code': code,
    'error': message,
    'retriable': retriable,
  };
}
