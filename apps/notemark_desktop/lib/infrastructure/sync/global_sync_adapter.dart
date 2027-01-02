import 'dart:convert';
import 'dart:io';

import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:path/path.dart' as p;

/// 自定义字体在同步载荷中的逻辑占位前缀。
const String syncFontPlaceholderPrefix = 'notemark-sync://font/';

/// 全局级同步域的本地快照读写适配器。
///
/// 覆盖全部已确认全局域：
/// - `appSettings`：外观、字号、`saveMode`、通知、`extra.themeLibrary`（含自定义字体走 `blobs/`；可选 `closeToTray`）
/// - `aiConfig`：`assistant_preferences` 全部非密钥键、`skills/`、`prompts/`
/// - `piGlobalConfig`：`~/.pi/agent/models.json`、`~/.pi/agent/settings.json`
/// - `spaceRegistry`：`registry.db` 逻辑空间清单（剔除本机 `rootPath`）
/// - `aiCredentials`（默认关闭）：解密 `vault` 后明文键（由同步 DEK 重加密传输）与可选 `~/.pi/agent/auth.json`
/// - `remoteCredentials`（默认关闭）：`terminal/ssh-hosts.json`、`remote-files/connections.json` 及对应安全存储口令
class GlobalSyncAdapter {
  GlobalSyncAdapter({
    required this.paths,
    required this.aiPaths,
    required this.settingsRepository,
    required this.assistantPreferences,
    required this.registry,
    required this.secureStorage,
    this.aiSettingsDatabase,
    this.vault,
    this.piAgentDir,
    this.syncHostLocalPrefs = false,
  });

  final NotemarkV2Paths paths;
  final NotemarkAiPaths aiPaths;
  final AppSettingsRepository settingsRepository;
  final AssistantPreferencesPort? assistantPreferences;
  final NotemarkDatabase? aiSettingsDatabase;
  final SpaceRegistry registry;
  final SecureStoragePort secureStorage;
  final CredentialVault? vault;
  final String? piAgentDir;
  final bool syncHostLocalPrefs;

  String get _fontsDir => p.join(paths.root, 'fonts');

  /// 收集已启用全局域的归一化键值项（`key = '<domain>:<subKey>'`）。
  ///
  /// 同时在 `fontBlobsToUpload` 输出需要随 `blobs/` 上传的自定义字体文件映射 `sha256 -> localPath`。
  Future<({
    Map<String, Map<String, Object?>> items,
    Map<String, String> fontBlobsToUpload,
  })> collectItems(Set<SyncDomain> enabledDomains) async {
    final Map<String, Map<String, Object?>> out =
        <String, Map<String, Object?>>{};
    final Map<String, String> fontBlobs = <String, String>{};

    if (enabledDomains.contains(SyncDomain.appSettings)) {
      final AppSettings settings = await settingsRepository.load();
      final Map<String, dynamic> data = settings.toJson();
      if (!syncHostLocalPrefs) {
        data.remove('closeToTray');
      }
      _extractFontsFromSettings(data, fontBlobs);
      out['appSettings:settings'] = <String, Object?>{
        'domain': SyncDomain.appSettings.wireName,
        'payload': data,
        if (fontBlobs.isNotEmpty) 'fontShas': fontBlobs.keys.toList(),
      };
    }

    if (enabledDomains.contains(SyncDomain.spaceRegistry)) {
      final SpaceRegistryDocument doc = await registry.load();
      for (int i = 0; i < doc.spaces.length; i++) {
        final SpaceDescriptor space = doc.spaces[i];
        out['spaceRegistry:${space.id}'] = <String, Object?>{
          'domain': SyncDomain.spaceRegistry.wireName,
          'id': space.id,
          'name': space.name,
          'ordinal': i,
          'createdMs': space.createdMs,
        };
      }
    }

    if (enabledDomains.contains(SyncDomain.aiConfig)) {
      final Map<String, String> prefs = _readAllAssistantPreferences();
      for (final MapEntry<String, String> entry in prefs.entries) {
        out['aiConfig:pref:${entry.key}'] = <String, Object?>{
          'domain': SyncDomain.aiConfig.wireName,
          'kind': 'preference',
          'key': entry.key,
          'value': entry.value,
        };
      }
      await _collectDirectoryFiles(
        Directory(aiPaths.skillsDirectory),
        domain: SyncDomain.aiConfig,
        prefix: 'skills',
        out: out,
      );
      await _collectDirectoryFiles(
        Directory(aiPaths.promptsDirectory),
        domain: SyncDomain.aiConfig,
        prefix: 'prompts',
        out: out,
      );
    }

    if (enabledDomains.contains(SyncDomain.piGlobalConfig) && piAgentDir != null) {
      for (final String fileName in <String>['models.json', 'settings.json']) {
        final File file = File(p.join(piAgentDir!, fileName));
        if (!file.existsSync()) continue;
        final List<int> bytes = await file.readAsBytes();
        out['piGlobalConfig:$fileName'] = <String, Object?>{
          'domain': SyncDomain.piGlobalConfig.wireName,
          'fileName': fileName,
          'contentBase64': base64Encode(bytes),
          'sha256': SyncCrypto.sha256Hex(bytes),
        };
      }
    }

    if (enabledDomains.contains(SyncDomain.aiCredentials)) {
      if (vault != null) {
        final Map<String, String> secrets = await vault!.read();
        for (final MapEntry<String, String> entry in secrets.entries) {
          out['aiCredentials:vault:${entry.key}'] = <String, Object?>{
            'domain': SyncDomain.aiCredentials.wireName,
            'source': 'vault',
            'key': entry.key,
            'value': entry.value,
          };
        }
      }
      if (piAgentDir != null) {
        final File authFile = File(p.join(piAgentDir!, 'auth.json'));
        if (authFile.existsSync()) {
          final List<int> bytes = await authFile.readAsBytes();
          out['aiCredentials:pi:auth.json'] = <String, Object?>{
            'domain': SyncDomain.aiCredentials.wireName,
            'source': 'pi-auth',
            'contentBase64': base64Encode(bytes),
          };
        }
      }
    }

    if (enabledDomains.contains(SyncDomain.remoteCredentials)) {
      await _collectRemoteList(
        File(p.join(paths.root, 'terminal', 'ssh-hosts.json')),
        listKey: 'hosts',
        domainPrefix: 'remoteCredentials:ssh',
        passwordPrefix: 'notemark.terminal.ssh.password.',
        out: out,
      );
      await _collectRemoteList(
        File(p.join(paths.root, 'remote-files', 'connections.json')),
        listKey: 'connections',
        domainPrefix: 'remoteCredentials:remoteFile',
        passwordPrefix: 'notemark.remoteFiles.password.',
        out: out,
      );
    }

    return (items: out, fontBlobsToUpload: fontBlobs);
  }

  /// 将远端全局项按域/单键安全合并回本机。
  Future<void> applyItem(
    String itemKey,
    Map<String, Object?>? value, {
    required Set<SyncDomain> enabledDomains,
    Map<String, String> fontPathsBySha = const <String, String>{},
  }) async {
    if (value == null) return;
    final SyncDomain? domain = SyncDomain.tryFromWire(value['domain'] as String?);
    if (domain == null || !enabledDomains.contains(domain)) return;

    switch (domain) {
      case SyncDomain.appSettings:
        final Object? raw = value['payload'];
        if (raw is! Map) return;
        final AppSettings current = await settingsRepository.load();
        final Map<String, dynamic> merged = Map<String, dynamic>.from(raw);
        if (!syncHostLocalPrefs) {
          merged['closeToTray'] = current.closeToTray;
        }
        _restoreFontsInSettings(merged, fontPathsBySha);
        await settingsRepository.save(AppSettings.fromJson(merged));
      case SyncDomain.spaceRegistry:
        final String id = '${value['id'] ?? ''}';
        final String name = '${value['name'] ?? ''}';
        if (id.isEmpty || name.isEmpty) return;
        final SpaceRegistryDocument doc = await registry.load();
        if (doc.findById(id) == null) {
          await registry.register(
            SpaceDescriptor(
              id: id,
              name: name,
              rootPath: paths.spaceRoot(id),
              createdMs: (value['createdMs'] as num?)?.toInt() ??
                  DateTime.now().millisecondsSinceEpoch,
              lastOpenedMs: 0,
            ),
          );
        }
      case SyncDomain.aiConfig:
        if (value['kind'] == 'preference') {
          final String? prefKey = value['key'] as String?;
          final String? prefValue = value['value'] as String?;
          if (prefKey != null && prefValue != null && assistantPreferences != null) {
            await assistantPreferences!.write(prefKey, prefValue);
          }
          return;
        }
        final String? relPath = value['relPath'] as String?;
        final String? base64Content = value['contentBase64'] as String?;
        if (relPath == null || base64Content == null) return;
        final String targetRoot = relPath.startsWith('skills/')
            ? aiPaths.skillsDirectory
            : aiPaths.promptsDirectory;
        final String stripped = relPath.substring(relPath.indexOf('/') + 1);
        final File target = File(
          p.joinAll(<String>[targetRoot, ...stripped.split('/')]),
        );
        if (!p.isWithin(
          p.normalize(p.absolute(targetRoot)),
          p.normalize(p.absolute(target.path)),
        )) {
          return;
        }
        await target.parent.create(recursive: true);
        await target.writeAsBytes(base64Decode(base64Content), flush: true);
      case SyncDomain.piGlobalConfig:
        if (piAgentDir == null) return;
        final String? fileName = value['fileName'] as String?;
        final String? contentB64 = value['contentBase64'] as String?;
        if (fileName == null || contentB64 == null) return;
        if (fileName != 'models.json' && fileName != 'settings.json') return;
        final File target = File(p.join(piAgentDir!, fileName));
        await target.parent.create(recursive: true);
        await target.writeAsBytes(base64Decode(contentB64), flush: true);
      case SyncDomain.aiCredentials:
        if (value['source'] == 'vault' && vault != null) {
          final String? key = value['key'] as String?;
          final String? secret = value['value'] as String?;
          if (key != null && secret != null) {
            final Map<String, String> existing = Map<String, String>.from(
              await vault!.read(),
            );
            existing[key] = secret;
            await vault!.write(existing);
          }
        } else if (value['source'] == 'pi-auth' && piAgentDir != null) {
          final String? contentB64 = value['contentBase64'] as String?;
          if (contentB64 != null) {
            final File target = File(p.join(piAgentDir!, 'auth.json'));
            await target.parent.create(recursive: true);
            await target.writeAsBytes(base64Decode(contentB64), flush: true);
          }
        }
      case SyncDomain.remoteCredentials:
        final String? passwordPrefix = value['passwordPrefix'] as String?;
        final String? id = value['id'] as String?;
        final Object? entry = value['entry'];
        final String? listKey = value['listKey'] as String?;
        if (id == null || entry is! Map || listKey == null) return;
        final File targetFile = listKey == 'hosts'
            ? File(p.join(paths.root, 'terminal', 'ssh-hosts.json'))
            : File(p.join(paths.root, 'remote-files', 'connections.json'));
        await _mergeRemoteListEntry(
          targetFile,
          listKey: listKey,
          id: id,
          entry: Map<String, dynamic>.from(entry),
        );
        final String? password = value['password'] as String?;
        if (passwordPrefix != null && password != null && password.isNotEmpty) {
          await secureStorage.write('$passwordPrefix$id', password);
        }
      case SyncDomain.knowledge:
      case SyncDomain.todos:
      case SyncDomain.attachments:
      case SyncDomain.memories:
      case SyncDomain.learning:
        break;
    }
  }

  /// 删除已同步的全局项（仅对文件/偏好/凭据做安全按项删除，不误删空间目录）。
  Future<void> deleteItem(String itemKey, Set<SyncDomain> enabledDomains) async {
    if (itemKey.startsWith('aiConfig:pref:') &&
        enabledDomains.contains(SyncDomain.aiConfig) &&
        assistantPreferences != null) {
      await assistantPreferences!.delete(
        itemKey.substring('aiConfig:pref:'.length),
      );
      return;
    }
    if (itemKey.startsWith('aiConfig:skills/') &&
        enabledDomains.contains(SyncDomain.aiConfig)) {
      await _safeDeleteUnder(
        aiPaths.skillsDirectory,
        itemKey.substring('aiConfig:skills/'.length),
      );
      return;
    }
    if (itemKey.startsWith('aiConfig:prompts/') &&
        enabledDomains.contains(SyncDomain.aiConfig)) {
      await _safeDeleteUnder(
        aiPaths.promptsDirectory,
        itemKey.substring('aiConfig:prompts/'.length),
      );
      return;
    }
    if (itemKey.startsWith('aiCredentials:vault:') &&
        enabledDomains.contains(SyncDomain.aiCredentials) &&
        vault != null) {
      final String key = itemKey.substring('aiCredentials:vault:'.length);
      final Map<String, String> existing = Map<String, String>.from(
        await vault!.read(),
      );
      existing.remove(key);
      await vault!.write(existing);
    }
  }

  Map<String, String> _readAllAssistantPreferences() {
    final AssistantPreferencesPort? port = assistantPreferences;
    if (port is SqliteAssistantPreferencesRepository) {
      return port.readAll();
    }
    final NotemarkDatabase? db = aiSettingsDatabase;
    if (db == null) return const <String, String>{};
    return SqliteAssistantPreferencesRepository(db).readAll();
  }

  void _extractFontsFromSettings(
    Map<String, dynamic> data,
    Map<String, String> outBlobs,
  ) {
    final Object? extraRaw = data['extra'];
    if (extraRaw is! Map) return;
    final Map<String, dynamic> extra = Map<String, dynamic>.from(extraRaw);
    extra['customFontPath'] = _rewriteFontPathOutbound(
      extra['customFontPath'],
      outBlobs,
    );
    if (extra['themeLibrary'] is List) {
      final List<dynamic> themes = <dynamic>[];
      for (final Object? item in extra['themeLibrary'] as List<dynamic>) {
        if (item is! Map) {
          themes.add(item);
          continue;
        }
        final Map<String, dynamic> theme = Map<String, dynamic>.from(item);
        if (theme['typography'] is Map) {
          final Map<String, dynamic> typo = Map<String, dynamic>.from(
            theme['typography'] as Map,
          );
          typo['fontFilePath'] = _rewriteFontPathOutbound(
            typo['fontFilePath'],
            outBlobs,
          );
          theme['typography'] = typo;
        }
        themes.add(theme);
      }
      extra['themeLibrary'] = themes;
    }
    data['extra'] = extra;
  }

  Object? _rewriteFontPathOutbound(
    Object? rawPath,
    Map<String, String> outBlobs,
  ) {
    if (rawPath is! String || rawPath.isEmpty) return rawPath;
    if (rawPath.startsWith(syncFontPlaceholderPrefix)) return rawPath;
    final File file = File(rawPath);
    if (!file.existsSync()) return rawPath;
    final List<int> bytes = file.readAsBytesSync();
    final String sha = SyncCrypto.sha256Hex(bytes);
    final String ext = p.extension(rawPath).toLowerCase();
    outBlobs[sha] = rawPath;
    return '$syncFontPlaceholderPrefix$sha$ext';
  }

  void _restoreFontsInSettings(
    Map<String, dynamic> data,
    Map<String, String> fontPathsBySha,
  ) {
    final Object? extraRaw = data['extra'];
    if (extraRaw is! Map) return;
    final Map<String, dynamic> extra = Map<String, dynamic>.from(extraRaw);
    extra['customFontPath'] = _rewriteFontPathInbound(
      extra['customFontPath'],
      fontPathsBySha,
    );
    if (extra['themeLibrary'] is List) {
      final List<dynamic> themes = <dynamic>[];
      for (final Object? item in extra['themeLibrary'] as List<dynamic>) {
        if (item is! Map) {
          themes.add(item);
          continue;
        }
        final Map<String, dynamic> theme = Map<String, dynamic>.from(item);
        if (theme['typography'] is Map) {
          final Map<String, dynamic> typo = Map<String, dynamic>.from(
            theme['typography'] as Map,
          );
          typo['fontFilePath'] = _rewriteFontPathInbound(
            typo['fontFilePath'],
            fontPathsBySha,
          );
          theme['typography'] = typo;
        }
        themes.add(theme);
      }
      extra['themeLibrary'] = themes;
    }
    data['extra'] = extra;
  }

  Object? _rewriteFontPathInbound(
    Object? rawValue,
    Map<String, String> fontPathsBySha,
  ) {
    if (rawValue is! String || !rawValue.startsWith(syncFontPlaceholderPrefix)) {
      return rawValue;
    }
    final String suffix = rawValue.substring(syncFontPlaceholderPrefix.length);
    final String sha = suffix.split('.').first;
    final String? mapped = fontPathsBySha[sha];
    if (mapped != null) return mapped;
    final String candidate = p.join(_fontsDir, suffix);
    return File(candidate).existsSync() ? candidate : rawValue;
  }

  String localFontTargetPath(String sha256, String ext) =>
      p.join(_fontsDir, '$sha256${ext.isEmpty ? '.ttf' : ext}');

  Future<void> _safeDeleteUnder(String root, String rel) async {
    final File target = File(p.joinAll(<String>[root, ...rel.split('/')]));
    if (!p.isWithin(
      p.normalize(p.absolute(root)),
      p.normalize(p.absolute(target.path)),
    )) {
      return;
    }
    if (target.existsSync()) {
      await target.delete();
    }
  }

  Future<void> _collectDirectoryFiles(
    Directory dir, {
    required SyncDomain domain,
    required String prefix,
    required Map<String, Map<String, Object?>> out,
  }) async {
    if (!dir.existsSync()) return;
    await for (final FileSystemEntity entity in dir.list(recursive: true)) {
      if (entity is! File) continue;
      final String rel =
          p.relative(entity.path, from: dir.path).replaceAll('\\', '/');
      final List<int> bytes = await entity.readAsBytes();
      final String logicalPath = '$prefix/$rel';
      out['${domain.wireName}:$logicalPath'] = <String, Object?>{
        'domain': domain.wireName,
        'relPath': logicalPath,
        'contentBase64': base64Encode(bytes),
        'sha256': SyncCrypto.sha256Hex(bytes),
      };
    }
  }

  Future<void> _collectRemoteList(
    File file, {
    required String listKey,
    required String domainPrefix,
    required String passwordPrefix,
    required Map<String, Map<String, Object?>> out,
  }) async {
    if (!file.existsSync()) return;
    final Object? decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map || decoded[listKey] is! List) return;
    for (final Object? item in decoded[listKey] as List<dynamic>) {
      if (item is! Map) continue;
      final String id = '${item['id'] ?? ''}';
      if (id.isEmpty) continue;
      final String? password = await secureStorage.read('$passwordPrefix$id');
      out['$domainPrefix:$id'] = <String, Object?>{
        'domain': SyncDomain.remoteCredentials.wireName,
        'listKey': listKey,
        'id': id,
        'entry': Map<String, dynamic>.from(item),
        'passwordPrefix': passwordPrefix,
        if (password != null && password.isNotEmpty) 'password': password,
      };
    }
  }

  Future<void> _mergeRemoteListEntry(
    File targetFile, {
    required String listKey,
    required String id,
    required Map<String, dynamic> entry,
  }) async {
    List<dynamic> list = <dynamic>[];
    if (targetFile.existsSync()) {
      final Object? decoded = jsonDecode(await targetFile.readAsString());
      if (decoded is Map && decoded[listKey] is List) {
        list = List<dynamic>.from(decoded[listKey] as List<dynamic>);
      }
    }
    final int idx =
        list.indexWhere((Object? item) => item is Map && '${item['id']}' == id);
    if (idx >= 0) {
      list[idx] = entry;
    } else {
      list.add(entry);
    }
    await targetFile.parent.create(recursive: true);
    final File tmp = File('${targetFile.path}.tmp');
    await tmp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
        'version': 1,
        listKey: list,
      }),
      flush: true,
    );
    await tmp.rename(targetFile.path);
  }
}

/// 全局级端到端加密同步引擎：复用 [SyncTransport] 与 [SyncCrypto]，
/// 以独立 `<dataRoot>/sync/global-state.db` 维护基线版本与游标。
class GlobalSyncEngine {
  GlobalSyncEngine({
    required this.stateDatabase,
    required this.adapter,
    required this.scopeId,
    required this.transport,
    required this.passphrase,
    required this.enabledDomains,
    SyncCrypto? crypto,
    String Function()? newId,
    int Function()? nowMs,
  }) : stateStore = SyncStateStore(stateDatabase),
       _crypto = crypto ?? SyncCrypto(),
       _newId =
           newId ??
           (() =>
               'gsync-${DateTime.now().microsecondsSinceEpoch}-${SyncCrypto.sha256Hex(SyncCrypto.randomBytes(6)).substring(0, 6)}'),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _deviceId = stateStore.ensureDeviceId(_newId);
    _clock = HlcClock(
      deviceId: _deviceId,
      nowMs: _nowMs,
      initialHlc: stateStore.readMeta(SyncStateStore.metaLastHlc),
    );
  }

  static const String _globalTable = 'global_item';

  final NotemarkDatabase stateDatabase;
  final GlobalSyncAdapter adapter;
  final String scopeId;
  final SyncTransport transport;
  final String passphrase;
  final Set<SyncDomain> enabledDomains;
  final SyncStateStore stateStore;
  final SyncCrypto _crypto;
  final String Function() _newId;
  final int Function() _nowMs;

  late final String _deviceId;
  late final HlcClock _clock;
  SyncKeyMaterial? _keys;

  static NotemarkDatabase openStateDatabase(String dataRoot) =>
      NotemarkDatabase.open(
        p.join(dataRoot, 'sync', 'global-state.db'),
        schema: syncMetadataSchema,
        schemaVersion: 1,
      );

  Future<SyncKeyMaterial> _unlock() async {
    if (_keys != null) return _keys!;
    final List<int>? remoteMeta = await transport.readScopeMeta(scopeId);
    if (remoteMeta == null) {
      final created = await _crypto.createSpaceMeta(
        scopeId: scopeId,
        scopeKind: SyncScopeKind.global.wireName,
        name: 'Cubird Global',
        passphrase: passphrase,
        createdMs: _nowMs(),
      );
      try {
        await transport.initScopeMeta(scopeId, created.metaBytes);
        _keys = created.keys;
      } on SyncVersionConflict {
        final List<int>? raced = await transport.readScopeMeta(scopeId);
        if (raced == null) rethrow;
        _keys = (await _crypto.unlockSpaceMeta(
          scopeId: scopeId,
          metaBytes: raced,
          passphrase: passphrase,
        )).keys;
      }
    } else {
      _keys = (await _crypto.unlockSpaceMeta(
        scopeId: scopeId,
        metaBytes: remoteMeta,
        passphrase: passphrase,
      )).keys;
    }
    return _keys!;
  }

  /// 预览全局待推 / 待拉变化（不修改本机配置）。
  Future<({int localChanges, int remoteChanges, int fontUploads})> preview() async {
    final SyncKeyMaterial keys = await _unlock();
    final collected = await adapter.collectItems(enabledDomains);
    final int localChanges = _computeLocalChanges(collected.items).length;
    final pulled = await _pullAll(keys, stateStore.readCursor());
    final int remoteChanges =
        pulled.ops.where((SyncDecodedOp o) => o.deviceId != _deviceId).length;
    int fontUploads = 0;
    if (collected.fontBlobsToUpload.isNotEmpty) {
      fontUploads = (await transport.missingBlobs(
        scopeId,
        collected.fontBlobsToUpload.keys.toList(),
      )).length;
    }
    return (
      localChanges: localChanges,
      remoteChanges: remoteChanges,
      fontUploads: fontUploads,
    );
  }

  /// 执行一次完整的全局同步：拉取合入（含字体下载）→ 上传字体与本地变更。
  Future<SyncResult> syncOnce() async {
    final SyncKeyMaterial keys = await _unlock();
    final SyncCursor startCursor = stateStore.readCursor();
    final pulled = await _pullAll(keys, startCursor);

    int applied = 0;
    int downloadedBlobs = 0;
    for (final SyncDecodedOp op in pulled.ops) {
      if (op.hlc.isNotEmpty) _clock.receive(op.hlc);
      if (op.deviceId == _deviceId) continue;

      if (op.isDelete) {
        await adapter.deleteItem(op.rowKey, enabledDomains);
        stateStore.saveVersion(
          SyncRowVersion(
            tableName: _globalTable,
            rowKey: op.rowKey,
            hlc: op.hlc,
            rowHash: '',
            deleted: true,
          ),
        );
        applied++;
        continue;
      }

      if (op.row == null) continue;
      final Map<String, String> fontPaths = <String, String>{};
      final Object? fontShasRaw = op.row!['fontShas'];
      if (fontShasRaw is List) {
        for (final Object? shaObj in fontShasRaw) {
          final String sha = '$shaObj';
          if (sha.isEmpty) continue;
          final String ext = _findFontExtension(op.row!['payload'], sha);
          final String targetPath = adapter.localFontTargetPath(sha, ext);
          if (!File(targetPath).existsSync()) {
            try {
              final List<int> cipher = await transport.getBlob(scopeId, sha);
              final List<int> plain = await _crypto.decrypt(
                keys: keys,
                expectedKind: SyncEnvelopeKind.blob,
                objectId: sha,
                cipherBytes: cipher,
              );
              if (SyncCrypto.sha256Hex(plain) == sha) {
                await File(targetPath).parent.create(recursive: true);
                await File(targetPath).writeAsBytes(plain, flush: true);
                downloadedBlobs++;
              }
            } catch (_) {
              continue;
            }
          }
          fontPaths[sha] = targetPath;
        }
      }
      await adapter.applyItem(
        op.rowKey,
        op.row,
        enabledDomains: enabledDomains,
        fontPathsBySha: fontPaths,
      );
      stateStore.saveVersion(
        SyncRowVersion(
          tableName: _globalTable,
          rowKey: op.rowKey,
          hlc: op.hlc,
          rowHash: op.rowHash,
          deleted: false,
        ),
      );
      applied++;
    }
    stateStore.writeCursor(pulled.nextCursor);

    final collected = await adapter.collectItems(enabledDomains);
    int uploadedBlobs = 0;
    if (collected.fontBlobsToUpload.isNotEmpty) {
      final List<String> missing = await transport.missingBlobs(
        scopeId,
        collected.fontBlobsToUpload.keys.toList(),
      );
      for (final String sha in missing) {
        final String? localPath = collected.fontBlobsToUpload[sha];
        if (localPath == null || !File(localPath).existsSync()) continue;
        final List<int> cipher = await _crypto.encrypt(
          keys: keys,
          kind: SyncEnvelopeKind.blob,
          objectId: sha,
          plainBytes: await File(localPath).readAsBytes(),
        );
        await transport.putBlob(scopeId, sha, cipher);
        uploadedBlobs++;
      }
    }

    final List<({String key, Map<String, Object?>? value, String hash, bool deleted})>
        localChanges = _computeLocalChanges(collected.items);
    SyncCursor cursor = stateStore.readCursor();
    int pushed = 0;
    if (localChanges.isNotEmpty) {
      final List<SyncOpEnvelope> envelopes = <SyncOpEnvelope>[];
      final List<SyncRowVersion> nextVersions = <SyncRowVersion>[];
      for (final item in localChanges) {
        final String hlc = _clock.next();
        final String opId = _newId();
        final SyncDecodedOp decoded = SyncDecodedOp(
          clientOpId: opId,
          deviceId: _deviceId,
          hlc: hlc,
          tableName: _globalTable,
          rowKey: item.key,
          op: item.deleted ? 'delete' : 'upsert',
          row: item.value,
          rowHash: item.hash,
        );
        final List<int> cipher = await _crypto.encrypt(
          keys: keys,
          kind: SyncEnvelopeKind.op,
          objectId: opId,
          plainBytes: SyncCodec.encodeOpBytes(decoded),
        );
        envelopes.add(
          SyncOpEnvelope(
            clientOpId: opId,
            deviceId: _deviceId,
            hlc: hlc,
            cipherBytes: cipher,
            createdMs: _nowMs(),
          ),
        );
        nextVersions.add(
          SyncRowVersion(
            tableName: _globalTable,
            rowKey: item.key,
            hlc: hlc,
            rowHash: item.hash,
            deleted: item.deleted,
          ),
        );
      }
      final SyncPushResult pushRes = await transport.pushChanges(
        scopeId,
        ops: envelopes,
        expectedCursor: cursor,
      );
      cursor = pushRes.cursor;
      pushed = pushRes.acceptedCount + pushRes.deduplicatedCount;
      stateDatabase.transaction(() {
        for (final SyncRowVersion v in nextVersions) {
          stateStore.saveVersion(v);
        }
        stateStore.writeCursor(cursor);
      });
    }

    stateStore.writeMeta(SyncStateStore.metaLastHlc, _clock.current);
    stateStore.writeMeta(SyncStateStore.metaLastSyncMs, '${_nowMs()}');

    return SyncResult(
      pulledOps: pulled.ops.length,
      appliedChanges: applied,
      pushedOps: pushed,
      uploadedBlobs: uploadedBlobs,
      downloadedBlobs: downloadedBlobs,
      newConflicts: 0,
      cursor: cursor,
    );
  }

  String _findFontExtension(Object? payload, String sha) {
    final String encoded = jsonEncode(payload);
    final RegExp re = RegExp('$syncFontPlaceholderPrefix$sha(\\.[a-zA-Z0-9]+)');
    final Match? match = re.firstMatch(encoded);
    return match?.group(1) ?? '.ttf';
  }

  List<({String key, Map<String, Object?>? value, String hash, bool deleted})>
      _computeLocalChanges(Map<String, Map<String, Object?>> current) {
    final List<({String key, Map<String, Object?>? value, String hash, bool deleted})>
        changes = <({String key, Map<String, Object?>? value, String hash, bool deleted})>[];

    for (final MapEntry<String, Map<String, Object?>> entry in current.entries) {
      final String hash = SyncCodec.hashRow(_globalTable, entry.value);
      final SyncRowVersion? prev = stateStore.findVersion(_globalTable, entry.key);
      if (prev == null || prev.deleted || prev.rowHash != hash) {
        changes.add((key: entry.key, value: entry.value, hash: hash, deleted: false));
      }
    }

    final rows = stateDatabase.select(
      'SELECT row_key FROM sync_row_versions WHERE table_name = ? AND deleted = 0',
      <Object?>[_globalTable],
    );
    for (final row in rows) {
      final String key = row['row_key'] as String;
      if (!current.containsKey(key)) {
        changes.add((key: key, value: null, hash: '', deleted: true));
      }
    }
    return changes;
  }

  Future<({List<SyncDecodedOp> ops, SyncCursor nextCursor})> _pullAll(
    SyncKeyMaterial keys,
    SyncCursor startCursor,
  ) async {
    SyncCursor cursor = startCursor;
    final List<SyncDecodedOp> all = <SyncDecodedOp>[];
    while (true) {
      final SyncPullResult page = await transport.pullChanges(
        scopeId,
        since: cursor,
      );
      for (final SyncOpEnvelope env in page.ops) {
        final List<int> plain = await _crypto.decrypt(
          keys: keys,
          expectedKind: SyncEnvelopeKind.op,
          objectId: env.clientOpId,
          cipherBytes: env.cipherBytes,
        );
        all.add(
          SyncCodec.decodeOpBytes(
            plain,
            clientOpId: env.clientOpId,
            deviceId: env.deviceId,
            hlc: env.hlc,
            serverSeq: env.serverSeq,
          ),
        );
      }
      cursor = page.nextCursor;
      if (!page.hasMore) break;
    }
    return (ops: all, nextCursor: cursor);
  }
}
