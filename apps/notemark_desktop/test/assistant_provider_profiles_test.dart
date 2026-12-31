import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:notemark_ai/notemark_ai.dart';
import 'package:notemark_core/notemark_core.dart';
import 'package:notemark_data/notemark_data.dart';
import 'package:notemark_desktop/features/assistant/assistant_service.dart';
import 'package:path/path.dart' as p;

class _MemorySecureStorage implements SecureStoragePort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

class _MemoryPreferences implements AssistantPreferencesPort {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

AiProviderConfig _config({
  String providerId = 'custom',
  String baseUrl = 'https://example.test/v1',
  String model = 'traebuddy-large',
  String apiKey = '',
  int contextBudget = 1000000,
}) => AiProviderConfig(
  providerId: providerId,
  protocol: AiProtocol.chatCompletions,
  baseUrl: baseUrl,
  model: model,
  apiKey: apiKey,
  contextBudget: contextBudget,
);

Map<String, dynamic> _readJson(String filePath) {
  final File file = File(filePath);
  if (!file.existsSync()) return <String, dynamic>{};
  return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  ({Directory root, NotemarkV2PathsImpl paths}) createSpace() {
    final Directory root = Directory.systemTemp.createTempSync(
      'notemark_profiles_',
    );
    addTearDown(() => root.deleteSync(recursive: true));
    return (root: root, paths: NotemarkV2PathsImpl(root.path));
  }

  /// 每个服务一份独立的 Pi 全局目录，避免读写用户真实主目录。
  String createPiAgentDir() {
    final Directory directory = Directory.systemTemp.createTempSync(
      'notemark_profiles_pi_',
    );
    addTearDown(() {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    });
    return directory.path;
  }

  test('saveConfig 写入 Pi models.json 与 auth.json，不再写旧偏好或安全存储', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: piDir,
    );

    await service.saveConfig(
      _config(apiKey: 'sk-secret', contextBudget: 64000),
    );
    final AiProviderConfig loaded = await service.loadConfig();
    expect(loaded.baseUrl, 'https://example.test/v1');
    expect(loaded.model, 'traebuddy-large');
    expect(loaded.apiKey, 'sk-secret');
    expect(loaded.contextBudget, 64000);

    // 不再向旧偏好库与安全存储写入供应商和密钥。
    expect(preferences.values.containsKey('ai.providers'), isFalse);
    expect(secure.values.containsKey('ai.apiKey.custom'), isFalse);
    expect(secure.values.containsKey('ai.provider.baseUrl.custom'), isFalse);

    final Map<String, dynamic> modelsDoc = _readJson(
      PiProviderStore.modelsPathFor(piDir),
    );
    final String modelsText = jsonEncode(modelsDoc);
    expect(modelsText, isNot(contains('sk-secret')));
    expect(modelsText, contains('https://example.test/v1'));
    expect(modelsText, contains('traebuddy-large'));

    final Map<String, dynamic> authDoc = _readJson(
      PiProviderStore.authPathFor(piDir),
    );
    expect(authDoc['custom'], <String, dynamic>{
      'type': 'api_key',
      'key': 'sk-secret',
    });

    // 系统提示词以 Pi 全局规则文件为唯一来源。
    await service.saveInstructions('新提示词');
    expect(await service.loadInstructions(), '新提示词');
    expect(preferences.values.containsKey('ai.system.prompt'), isFalse);
    expect(secure.values.containsKey('ai.system.prompt'), isFalse);
    await service.resetInstructions();
    expect(
      await service.loadInstructions(),
      AssistantService.defaultSystemPrompt,
    );
    expect(preferences.values.containsKey('ai.system.prompt'), isFalse);
    expect(secure.values.containsKey('ai.system.prompt'), isFalse);
  });

  test('切换默认模型写 settings.json，各供应商独立保存 auth.json 密钥', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: piDir,
    );

    final AiProviderProfile traebuddy = await service.createProviderProfile(
      name: 'traebuddy',
      config: _config(
        providerId: 'traebuddy',
        baseUrl: 'https://traebuddy.test/v1',
        model: 'traebuddy-large',
        apiKey: 'key-traebuddy',
      ),
    );
    final AiProviderProfile claude = await service.createProviderProfile(
      name: 'claude',
      config: _config(
        providerId: 'claude',
        baseUrl: 'https://claude.test/v1',
        model: 'claude-sonnet-4',
        apiKey: 'key-claude',
      ),
    );
    expect(
      await service.activeProviderId(),
      'traebuddy/traebuddy-large',
      reason: '首次写入时默认指向第一个模型，后续新建不切换',
    );
    expect(await service.loadProviderApiKey('traebuddy'), 'key-traebuddy');
    expect(await service.loadProviderApiKey('claude'), 'key-claude');

    await service.setActiveProvider(claude.id);
    final AiProviderConfig active = await service.loadConfig();
    expect(active.model, 'claude-sonnet-4');
    expect(active.baseUrl, 'https://claude.test/v1');
    expect(active.apiKey, 'key-claude');

    final Map<String, dynamic> settingsDoc = _readJson(
      PiProviderStore.settingsPathFor(piDir),
    );
    expect(settingsDoc['defaultProvider'], 'claude');
    expect(settingsDoc['defaultModel'], 'claude-sonnet-4');

    await service.setActiveProvider(traebuddy.id);
    expect((await service.loadConfig()).model, 'traebuddy-large');
    await service.saveConfig(
      (await service.loadConfig()).copyWith(model: 'traebuddy-2'),
    );

    final List<AiProviderProfile> profiles = await service
        .loadProviderProfiles();
    expect(
      profiles.any(
        (AiProviderProfile p) =>
            p.config.providerId == 'traebuddy' &&
            p.config.model == 'traebuddy-2',
      ),
      isTrue,
    );
    expect(
      profiles
          .firstWhere((AiProviderProfile p) => p.id == claude.id)
          .config
          .model,
      'claude-sonnet-4',
      reason: '切换后 saveConfig 只更新当前默认供应商',
    );
    expect(
      profiles
          .firstWhere((AiProviderProfile p) => p.id == claude.id)
          .config
          .apiKey,
      'key-claude',
    );

    expect(
      () => service.setActiveProvider('missing'),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('删除当前默认供应商回落到下一个，删空后列表为空且清理 auth.json', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      piGlobalAgentDir: piDir,
    );

    final AiProviderProfile first = await service.createProviderProfile(
      name: 'first',
      config: _config(
        providerId: 'first',
        baseUrl: 'https://first.test/v1',
        model: 'first-model',
        apiKey: 'key-first',
      ),
      makeActive: true,
    );
    final AiProviderProfile added = await service.createProviderProfile(
      name: 'gpt',
      config: _config(
        providerId: 'gpt',
        baseUrl: 'https://gpt.test/v1',
        model: 'gpt-5',
        apiKey: 'key-gpt',
      ),
      makeActive: true,
    );
    expect(await service.activeProviderId(), added.id);

    await service.deleteProviderProfile(added.id);
    expect(await service.activeProviderId(), first.id);
    final Map<String, dynamic> authAfter = _readJson(
      PiProviderStore.authPathFor(piDir),
    );
    expect(authAfter.containsKey('gpt'), isFalse);
    expect(authAfter.containsKey('first'), isTrue);

    await service.deleteProviderProfile(first.id);
    final List<AiProviderProfile> profiles = await service
        .loadProviderProfiles();
    expect(profiles, isEmpty, reason: '删空后不伪造默认档案');
    expect(await service.activeProviderId(), isEmpty);
  });

  test('导出为 Pi models.json 且省略密钥，导入按 providerId 合并并保留本机密钥', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      piGlobalAgentDir: piDir,
    );

    await service.createProviderProfile(
      name: 'gpt',
      config: _config(
        providerId: 'gpt',
        baseUrl: 'https://gpt.test/v1',
        model: 'gpt-5',
        apiKey: 'sk-local-gpt',
      ),
      makeActive: true,
    );
    await service.createProviderProfile(
      name: 'claude',
      config: _config(
        providerId: 'claude',
        baseUrl: 'https://claude.test/v1',
        model: 'claude-sonnet-4',
      ),
    );

    final Map<String, dynamic> exported = await service.exportProfilesJson();
    expect(exported.containsKey('providers'), isTrue);
    final String exportedText = jsonEncode(exported);
    expect(exportedText, isNot(contains('sk-local-gpt')));
    expect(exportedText, contains('https://gpt.test/v1'));

    final Map<String, dynamic> imported = <String, dynamic>{
      'providers': <String, dynamic>{
        'gpt': <String, dynamic>{
          'name': 'gpt 订阅',
          'baseUrl': 'https://gpt.test/v2',
          'api': 'openai-completions',
          'models': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'gpt-5-codex'},
          ],
        },
        'deepseek': <String, dynamic>{
          'name': 'deepseek',
          'baseUrl': 'https://deepseek.test/v1',
          'api': 'openai-completions',
          'models': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'deepseek-chat'},
          ],
        },
      },
    };
    final AiProviderProfilesImportResult result = await service
        .importProfilesJson(imported);
    expect(result.mergedCount, 1);
    expect(result.addedCount, 1);

    final PiProviderConfigSnapshot snap = await service
        .reloadPiProviderSnapshot();
    expect(snap.providers['gpt']?.baseUrl, 'https://gpt.test/v2');
    expect(snap.providers['gpt']?.models.single.id, 'gpt-5-codex');
    expect(snap.rawApiKeyFor('gpt'), 'sk-local-gpt', reason: '本机 auth.json 保留');
    expect(snap.providers['deepseek']?.baseUrl, 'https://deepseek.test/v1');
  });

  test('跨实例共用同一 Pi 全局目录持久化配置与提示词', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemorySecureStorage secure = _MemorySecureStorage();
    final String settingsFile = p.join(space.root.path, 'user-settings.db');
    final NotemarkDatabase database = NotemarkDatabase.openSettings(
      settingsFile,
    );
    addTearDown(database.close);
    final SqliteAssistantPreferencesRepository preferences =
        SqliteAssistantPreferencesRepository(database);
    final String piAgentDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: preferences,
      piGlobalAgentDir: piAgentDir,
    );
    await service.saveConfig(_config(apiKey: 'persisted-key'));
    await service.saveInstructions('持久化提示词');

    final AssistantService restarted = AssistantService(
      paths: space.paths,
      secureStorage: secure,
      preferences: SqliteAssistantPreferencesRepository(database),
      piGlobalAgentDir: piAgentDir,
    );
    final AiProviderConfig config = await restarted.loadConfig();
    expect(config.model, 'traebuddy-large');
    expect(config.apiKey, 'persisted-key');
    expect(await restarted.loadInstructions(), '持久化提示词');
    final Map<String, dynamic> exported = await restarted.exportProfilesJson();
    expect(jsonEncode(exported), isNot(contains('persisted-key')));
  });

  test('Pi 登录凭据与默认推理档位在修改应用偏好后仍生效', () async {
    final space = createSpace();
    final dir = createPiAgentDir();
    final service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      piGlobalAgentDir: dir,
    );
    addTearDown(service.dispose);
    await service.saveChatGptToken(const ChatGptAuthResult(
      accessToken: 'mock-access',
      refreshToken: 'mock-refresh',
      expiresAtMs: 9999999999999,
    ));
    await service.setPiDefaultModel(
      providerId: 'openai-codex',
      modelId: 'fixture',
      thinkingLevel: 'low',
    );
    final current = await service.loadConfig();
    expect(current.reasoningEffort, 'low');
    await service.saveConfig(current.copyWith(runtimeMemoryEnabled: false));
    final snapshot = await service.reloadPiProviderSnapshot();
    expect(snapshot.warnings, isEmpty);
    expect(snapshot.auth['openai-codex']?.raw, {
      'type': 'oauth',
      'access': 'mock-access',
      'refresh': 'mock-refresh',
      'expires': 9999999999999,
    });
    expect(snapshot.providers, isEmpty);
    expect((await service.loadConfig()).runtimeMemoryEnabled, isFalse);
  });

  test('openai-codex 登录供应商保存时留空密钥不覆盖已有凭据', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: _MemoryPreferences(),
      piGlobalAgentDir: piDir,
    );
    const AiProviderConfig chatgpt = AiProviderConfig(
      providerId: 'openai-codex',
      protocol: AiProtocol.responses,
      baseUrl: 'https://chatgpt.com/backend-api',
      model: 'gpt-5-codex',
      apiKey: 'login-token',
    );

    final AiProviderProfile profile = await service.createProviderProfile(
      name: 'ChatGPT 登录',
      config: chatgpt,
      makeActive: true,
    );
    expect(await service.loadProviderApiKey('openai-codex'), 'login-token');

    // 表单保存时把密钥留空：已有令牌不被删除。
    await service.saveProviderProfile(
      profile.copyWith(config: chatgpt.copyWith(apiKey: '')),
    );
    expect(await service.loadProviderApiKey('openai-codex'), 'login-token');

    // 新的令牌仍可覆盖写入。
    await service.saveProviderProfile(
      profile.copyWith(config: chatgpt.copyWith(apiKey: 'new-token')),
    );
    expect(await service.loadProviderApiKey('openai-codex'), 'new-token');
  });

  test('全局 AI 设置与 Pi models.json 分开存储，切换供应商时保持不变', () async {
    final ({Directory root, NotemarkV2PathsImpl paths}) space = createSpace();
    final _MemoryPreferences preferences = _MemoryPreferences();
    final String piDir = createPiAgentDir();
    final AssistantService service = AssistantService(
      paths: space.paths,
      secureStorage: _MemorySecureStorage(),
      preferences: preferences,
      piGlobalAgentDir: piDir,
    );

    final AiProviderProfile a = await service.createProviderProfile(
      name: 'A',
      config: _config(
        providerId: 'provider-a',
        baseUrl: 'https://a.test/v1',
        model: 'model-a',
        apiKey: 'key-a',
      ),
      makeActive: true,
    );
    await service.saveConfig(
      (await service.loadConfig()).copyWith(
        model: 'model-a2',
        codemodeEnabled: true,
        toolSearchEnabled: true,
        runtimeMemoryEnabled: false,
        dataPermissions: const AssistantDataPermissions(remote: false),
      ),
    );

    final String modelsText = jsonEncode(
      _readJson(PiProviderStore.modelsPathFor(piDir)),
    );
    expect(modelsText, isNot(contains('codemodeEnabled')));
    expect(modelsText, isNot(contains('dataPermissions')));
    expect(modelsText, isNot(contains('runtimeMemoryEnabled')));
    expect(preferences.values.containsKey('ai.assistantSettings'), isTrue);
    expect(
      preferences.values['ai.assistantSettings'],
      contains('codemodeEnabled'),
    );

    await service.createProviderProfile(
      name: 'B',
      config: _config(
        providerId: 'provider-b',
        baseUrl: 'https://b.test/v1',
        model: 'model-b',
        apiKey: 'key-b',
      ),
      makeActive: true,
    );
    final AiProviderConfig b = await service.loadConfig();
    expect(b.model, 'model-b');
    expect(b.baseUrl, 'https://b.test/v1');
    expect(b.apiKey, 'key-b');
    expect(b.codemodeEnabled, isTrue, reason: '全局设置不随供应商变化');
    expect(b.toolSearchEnabled, isTrue);
    expect(b.runtimeMemoryEnabled, isFalse);
    expect(b.dataPermissions.remote, isFalse);

    await service.setActiveProvider(a.id);
    final AiProviderConfig back = await service.loadConfig();
    expect(back.model, 'model-a2');
    expect(back.codemodeEnabled, isTrue);
    expect(back.dataPermissions.remote, isFalse);
  });
}
