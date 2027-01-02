import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:path/path.dart' as p;

import '../../features/remote_files/remote_connection.dart';
import '../../features/remote_files/remote_trust_store.dart';
import '../../features/remote_files/sftp_file_client.dart';
import 'object_store_sync_transport.dart';

/// A 类 SFTP 存储适配器（直接复用现有 [SftpFileClient] 与指纹信任库）。
class SftpObjectStoreAdapter implements RemoteObjectStoreAdapter {
  SftpObjectStoreAdapter({
    required this.profile,
    required this.username,
    required this.password,
    required this.trustStore,
    this.askTrust,
  });

  final SyncServerProfile profile;
  final String username;
  final String password;
  final RemoteTrustStore trustStore;
  final RemoteTrustPrompt? askTrust;

  SftpFileClient? _client;
  final Set<String> _ensuredDirs = <String>{};

  @override
  SyncServerCapabilities get capabilities => profile.capabilities;

  String get _host => '${profile.options['host'] ?? profile.endpoint}'.trim();
  int get _port => (profile.options['port'] as num?)?.toInt() ?? 22;
  String get _baseDir =>
      '${profile.options['baseDir'] ?? ''}'.trim().replaceAll(RegExp(r'/+$'), '');

  String _remotePath(String key) {
    final String cleanKey = key.replaceAll(RegExp(r'^/+'), '');
    if (_baseDir.isEmpty) return '/$cleanKey';
    return '$_baseDir/$cleanKey';
  }

  Future<SftpFileClient> _ensureClient() async {
    final SftpFileClient? existing = _client;
    if (existing != null) return existing;
    final RemoteConnection conn = RemoteConnection(
      id: 'sync-${profile.id}',
      name: profile.name,
      host: _host,
      port: _port,
      userName: username,
      protocol: RemoteProtocol.sftp,
      initialDirectory: _baseDir,
    );
    final SftpFileClient connected = await SftpFileClient.connect(
      SftpConnectOptions(
        connection: conn,
        password: password,
        trustStore: trustStore,
        askTrust: askTrust,
      ),
    );
    _client = connected;
    return connected;
  }

  Future<void> _ensureParentDirs(SftpFileClient client, String remoteFile) async {
    final String dirPath = p.posix.dirname(remoteFile);
    if (dirPath == '/' || dirPath == '.' || _ensuredDirs.contains(dirPath)) return;
    final List<String> segments = dirPath.split('/').where((String s) => s.isNotEmpty).toList();
    String current = '';
    for (final String seg in segments) {
      final String parent = current.isEmpty ? '/' : current;
      current = current.isEmpty ? '/$seg' : '$current/$seg';
      if (_ensuredDirs.contains(current)) continue;
      try {
        await client.createDirectory(parent, seg);
      } catch (_) {
        // 目录已存在时继续向下校验。
      }
      _ensuredDirs.add(current);
    }
  }

  @override
  Future<void> ping() async {
    final SftpFileClient client = await _ensureClient();
    await client.checkHealth();
  }

  @override
  Future<({List<int> bytes, String? etag})?> getObject(String key) async {
    final SftpFileClient client = await _ensureClient();
    final String remote = _remotePath(key);
    final Directory tmp = await Directory.systemTemp.createTemp('cubird-sftp-get-');
    final String local = p.join(tmp.path, 'obj');
    try {
      await client.download(remote, local);
      final List<int> bytes = await File(local).readAsBytes();
      final String etag = sha256.convert(bytes).toString().substring(0, 16);
      return (bytes: bytes, etag: etag);
    } catch (_) {
      return null;
    } finally {
      if (tmp.existsSync()) {
        await tmp.delete(recursive: true);
      }
    }
  }

  @override
  Future<String?> putObject(
    String key,
    List<int> bytes, {
    String? ifMatchEtag,
    bool exclusive = false,
  }) async {
    final SftpFileClient client = await _ensureClient();
    final String remote = _remotePath(key);
    await _ensureParentDirs(client, remote);

    if (ifMatchEtag != null && ifMatchEtag.isNotEmpty) {
      final existing = await getObject(key);
      if (existing != null && existing.etag != ifMatchEtag) {
        throw SyncVersionConflict(expected: ifMatchEtag, actual: existing.etag ?? '');
      }
    }

    final Directory tmp = await Directory.systemTemp.createTemp('cubird-sftp-put-');
    final String local = p.join(tmp.path, 'obj');
    try {
      await File(local).writeAsBytes(bytes, flush: true);
      if (exclusive) {
        try {
          await client.uploadNew(local, remote, onProgress: (_) {});
        } catch (error) {
          throw SyncVersionConflict(expected: 'none', actual: '$error');
        }
      } else {
        await client.upload(local, remote);
      }
      return sha256.convert(bytes).toString().substring(0, 16);
    } finally {
      if (tmp.existsSync()) {
        await tmp.delete(recursive: true);
      }
    }
  }

  @override
  Future<bool> exists(String key) async {
    final SftpFileClient client = await _ensureClient();
    final String remote = _remotePath(key);
    final String parent = p.posix.dirname(remote);
    final String name = p.posix.basename(remote);
    try {
      final List<RemoteEntry> entries = await client.list(parent);
      return entries.any((RemoteEntry e) => !e.isDirectory && e.name == name);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> close() async {
    final SftpFileClient? client = _client;
    _client = null;
    if (client != null) {
      await client.close();
    }
  }
}
