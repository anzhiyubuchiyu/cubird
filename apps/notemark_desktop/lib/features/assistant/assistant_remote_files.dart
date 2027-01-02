import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../remote_files/remote_files_providers.dart';
import '../remote_files/remote_transfer_service.dart';
import '../remote_mcp/ssh_remote_file_service.dart';
import '../terminal/ssh_hosts.dart';
import '../terminal/terminal_providers.dart';

/// 工具调用仅持有自己的文件客户端。不得切换用户页面中的当前连接或目录。
///
/// 应用内助手把「远程」许可与主机配置变化转成 [SshRemoteFileService] 的
/// `allowed` 回调，具体 SFTP 行为与外部 MCP Server 完全一致。
Future<Map<String, dynamic>> runAssistantRemoteFile(
  Ref ref,
  Map<String, dynamic> args, {
  required String workspace,
  required bool Function() allowed,
}) async {
  if (!allowed()) {
    return <String, dynamic>{
      'ok': false,
      'code': 'feature_disabled',
      'error': SshRemoteFileService.deniedMessage,
      'retriable': false,
    };
  }
  final SshHostRepository repository = ref.read(sshHostRepositoryProvider);
  final String hostId = '${args['hostId'] ?? ''}'.trim();
  SshHost? watchedHost;
  for (final SshHost host in await repository.loadHosts()) {
    if (host.id == hostId) {
      watchedHost = host;
      break;
    }
  }
  var revoked = false;
  final subscription = ref.listen(sshHostsProvider, (_, next) {
    if (next.hasError) {
      revoked = true;
      return;
    }
    if (!next.hasValue) return;
    if (watchedHost == null) return;
    if (!next.requireValue.any(watchedHost.sameConfiguration)) {
      revoked = true;
    }
  });
  try {
    final SshRemoteFileService service = SshRemoteFileService(
      repository: repository,
      clientFactory: ref.read(remoteFileClientFactoryProvider),
      transfers: ref.read(remoteTransferServiceProvider),
    );
    return await service.run(
      args,
      workspace: workspace,
      allowed: () => !revoked && ref.mounted && allowed(),
      sourceLabel: (SshHost host) => 'AI · ${host.displayName}',
    );
  } finally {
    subscription.close();
  }
}
