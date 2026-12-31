import 'dart:convert';
import 'dart:io';

import 'package:notemark_ai/notemark_ai.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  const PiProviderStore store = PiProviderStore();

  setUp(() {
    dir = Directory.systemTemp.createTempSync('notemark_pi_provider_store_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('Pi 混合模型只列出聊天模型，保存时保留同名图像和分类模型', () async {
    final image = <String, dynamic>{
      'type': 'image',
      'id': 'shared',
      'api': 'openrouter-images',
      'output': <String>['image'],
    };
    final classifier = <String, dynamic>{
      'type': 'classifier',
      'id': 'decision',
      'api': 'typesafe-system-one',
      'contextWindow': 4096,
    };
    final file = File(PiProviderStore.modelsPathFor(dir.path));
    file.writeAsStringSync(
      jsonEncode({
        'providers': {
          'gateway': {
            'baseUrl': 'https://example.test/v1',
            'api': 'openai-completions',
            'models': [
              image,
              {'id': 'shared', 'type': 'chat'},
              classifier,
            ],
          },
        },
      }),
      encoding: utf8,
    );

    final snapshot = await store.load(dir.path);
    final provider = snapshot.providers['gateway']!;
    expect(provider.models.single.id, 'shared');
    expect(
      snapshot.toProviderProfiles().profiles.single.config.api,
      'openai-completions',
    );
    await store.saveProvider(dir.path, provider.copyWith(name: 'Gateway'));
    final saved = jsonDecode(file.readAsStringSync(encoding: utf8)) as Map;
    final models = saved['providers']['gateway']['models'] as List;
    expect(models.first, image);
    expect(models[1]['type'], 'chat');
    expect(models.last, classifier);
  });

  test('新建时拒绝重复 ID，读盘错误时保留原文件，并行保存各自合并最新内容', () async {
    final file = File(PiProviderStore.modelsPathFor(dir.path));
    const damaged = '{"providers":{"old":';
    file.writeAsStringSync(damaged, encoding: utf8);
    const first = PiProviderEntry(id: 'one');
    await expectLater(
      store.saveProvider(dir.path, first),
      throwsFormatException,
    );
    expect(file.readAsStringSync(encoding: utf8), damaged);
    file.writeAsStringSync('{"providers":{}}', encoding: utf8);
    await Future.wait([
      store.saveProvider(dir.path, first),
      store.saveProvider(dir.path, const PiProviderEntry(id: 'two')),
    ]);
    await expectLater(
      store.saveProvider(dir.path, first, createOnly: true),
      throwsStateError,
    );
    expect(
      (await store.load(dir.path)).providers.keys,
      containsAll(['one', 'two']),
    );
  });

  test('默认导出过滤多层鉴权请求头并保留非鉴权字段', () {
    final provider = PiProviderEntry.fromJson('demo', {
      'headers': {'Authorization': 'Bearer private', 'X-App': 'demo'},
      'models': [
        {
          'id': 'm',
          'headers': {'x-api-key': 'private'},
        },
      ],
      'modelOverrides': {
        'm': {
          'headers': {'Cookie': 'private'},
        },
      },
    });
    final snapshot = PiProviderConfigSnapshot(providers: {'demo': provider});
    final exported = jsonEncode(snapshot.toModelsJson());
    expect(exported, isNot(contains('private')));
    expect(exported, contains('X-App'));
    expect(
      jsonEncode(snapshot.toModelsJson(includeApiKeys: true)),
      contains('private'),
    );
  });

  test('读写 Pi models.json / auth.json / settings.json 并完整保留未知高级字段', () async {
    File(PiProviderStore.modelsPathFor(dir.path)).writeAsStringSync('''
{
  // JSONC 注释支持
  "\$schema": "https://example.test/models.schema.json",
  "providers": {
    "my-gateway": {
      "name": "My Gateway",
      "baseUrl": "https://gw.example.test/v1",
      "api": "openai-completions",
      "headers": { "X-Custom": "1" },
      "compat": { "supportsDeveloperRole": false },
      "models": [
        {
          "id": "gpt-4o",
          "name": "GPT 4o",
          "reasoning": true,
          "input": ["text", "image"],
          "contextWindow": 200000,
          "maxTokens": 16384,
          "thinkingLevelMap": { "off": null, "high": "high" },
          "cost": { "input": 1.0, "output": 2.0, "cacheRead": 0, "cacheWrite": 0 }
        }
      ]
    }
  }
}
''', encoding: utf8);
    File(PiProviderStore.authPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'my-gateway': <String, dynamic>{'type': 'api_key', 'key': 'sk-test-1'},
        'openai-codex': <String, dynamic>{
          'type': 'oauth',
          'access': 'tok-abc',
          'refresh': 'ref-xyz',
          'expires': 9999999999999,
        },
      }),
      encoding: utf8,
    );
    File(PiProviderStore.settingsPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'theme': 'dark',
        'defaultProvider': 'my-gateway',
        'defaultModel': 'gpt-4o',
      }),
      encoding: utf8,
    );

    final PiProviderConfigSnapshot loaded = await store.load(dir.path);
    expect(loaded.warnings, isEmpty);
    expect(loaded.providers['my-gateway']?.displayName, 'My Gateway');
    expect(loaded.authSourceFor('my-gateway'), PiAuthSource.authJsonApiKey);
    expect(loaded.rawApiKeyFor('my-gateway'), 'sk-test-1');
    expect(loaded.authSourceFor('openai-codex'), PiAuthSource.authJsonOAuth);
    expect(loaded.resolvedDefaultModel, (
      providerId: 'my-gateway',
      modelId: 'gpt-4o',
    ));

    // 修改后写回：不丢失 headers / compat / cost / $schema / theme / OAuth。
    final PiProviderEntry updated = loaded.providers['my-gateway']!.copyWith(
      models: <PiModelEntry>[
        loaded.providers['my-gateway']!.models.first,
        const PiModelEntry(id: 'o3-mini', name: 'o3 Mini', reasoning: true),
      ],
    );
    await store.saveProvider(dir.path, updated, apiKey: 'sk-test-2');

    final Map<String, dynamic> rawModels = jsonDecode(
      File(PiProviderStore.modelsPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(rawModels[r'$schema'], 'https://example.test/models.schema.json');
    final Map<String, dynamic> gw =
        (rawModels['providers'] as Map<String, dynamic>)['my-gateway']
            as Map<String, dynamic>;
    expect((gw['headers'] as Map)['X-Custom'], '1');
    expect((gw['compat'] as Map)['supportsDeveloperRole'], isFalse);
    final Map<String, dynamic> firstModel =
        (gw['models'] as List).first as Map<String, dynamic>;
    expect((firstModel['cost'] as Map)['input'], 1.0);

    final Map<String, dynamic> rawAuth = jsonDecode(
      File(PiProviderStore.authPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect((rawAuth['my-gateway'] as Map)['key'], 'sk-test-2');
    expect((rawAuth['openai-codex'] as Map)['refresh'], 'ref-xyz');

    await store.setDefaultModel(
      dir.path,
      providerId: 'my-gateway',
      modelId: 'o3-mini',
    );
    final Map<String, dynamic> rawSettings = jsonDecode(
      File(PiProviderStore.settingsPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(rawSettings['theme'], 'dark');
    expect(rawSettings['defaultProvider'], 'my-gateway');
    expect(rawSettings['defaultModel'], 'o3-mini');
  });

  test('\$ENV 与 !command 密钥原样保留在 models.json，不覆盖 OAuth', () async {
    await store.saveProvider(
      dir.path,
      const PiProviderEntry(
        id: 'openrouter',
        baseUrl: 'https://openrouter.ai/api/v1',
        api: 'openai-completions',
        models: <PiModelEntry>[PiModelEntry(id: 'anthropic/claude-sonnet-4')],
      ),
      apiKey: r'$OPENROUTER_API_KEY',
    );
    final PiProviderConfigSnapshot snap = await store.load(dir.path);
    expect(snap.authSourceFor('openrouter'), PiAuthSource.modelsJsonEnv);
    expect(snap.rawApiKeyFor('openrouter'), r'$OPENROUTER_API_KEY');
    expect(
      parsePiModelRef(
        'openrouter/anthropic/claude-sonnet-4',
        knownProviderIds: snap.providers.keys,
      ),
      (providerId: 'openrouter', modelId: 'anthropic/claude-sonnet-4'),
    );
  });

  test('auth.json 仅登录内置供应商、env 对象、!command 与环境变量均按 Pi 规范解析与保留', () async {
    File(PiProviderStore.authPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'anthropic': <String, dynamic>{
          'type': 'api_key',
          'key': '!security find-generic-password -ws anthropic',
        },
        'cloudflare-workers-ai': <String, dynamic>{
          'type': 'api_key',
          'key': 'cf-secret',
          'env': <String, String>{'CLOUDFLARE_ACCOUNT_ID': 'acct-123'},
        },
      }),
      encoding: utf8,
    );
    File(PiProviderStore.settingsPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'defaultProvider': 'anthropic',
        'defaultModel': 'claude-sonnet-4-5',
        'defaultThinkingLevel': 'medium',
      }),
      encoding: utf8,
    );

    final PiProviderConfigSnapshot snap = await store.load(
      dir.path,
      environment: const <String, String>{'DEEPSEEK_API_KEY': 'sk-from-env'},
    );
    expect(snap.warnings, isEmpty);
    expect(snap.configuredProviders.map((p) => p.id), <String>[
      'anthropic',
      'cloudflare-workers-ai',
    ]);
    expect(snap.envReadyProviders.map((p) => p.id), <String>['deepseek']);
    expect(snap.authSourceFor('anthropic'), PiAuthSource.authJsonCommand);
    expect(snap.authSourceFor('deepseek'), PiAuthSource.processEnv);
    expect(snap.authDetailFor('deepseek'), 'DEEPSEEK_API_KEY');
    expect(snap.rawApiKeyFor('deepseek'), isEmpty);
    expect(snap.resolvedDefaultModel, (
      providerId: 'anthropic',
      modelId: 'claude-sonnet-4-5',
    ));
    expect(
      snap.toProviderProfiles().activeProfile?.id,
      'anthropic/claude-sonnet-4-5',
    );
    expect(
      snap.toProviderProfiles().activeProfile?.config.api,
      'anthropic-messages',
    );

    // 在 auth.json 中更新 !command 时原地保留在 auth.json，不搬入 models.json。
    await store.saveProvider(
      dir.path,
      const PiProviderEntry(id: 'anthropic', baseUrl: 'https://proxy.test'),
      apiKey: '!new-cmd',
    );
    // 在 cloudflare-workers-ai 上更新密钥时保留 env 对象。
    await store.saveProvider(
      dir.path,
      const PiProviderEntry(id: 'cloudflare-workers-ai'),
      apiKey: 'cf-secret-2',
    );

    final Map<String, dynamic> authAfter = jsonDecode(
      File(PiProviderStore.authPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    final Map<String, dynamic> modelsAfter = jsonDecode(
      File(PiProviderStore.modelsPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect((authAfter['anthropic'] as Map)['key'], '!new-cmd');
    expect(
      ((modelsAfter['providers'] as Map)['anthropic'] as Map).containsKey(
        'apiKey',
      ),
      isFalse,
    );
    expect(
      ((authAfter['cloudflare-workers-ai'] as Map)['env']
          as Map)['CLOUDFLARE_ACCOUNT_ID'],
      'acct-123',
    );
    expect((authAfter['cloudflare-workers-ai'] as Map)['key'], 'cf-secret-2');
  });

  test('piThinkingLevelMapFromLevels 不主动写入 off: null 隐藏关闭档位', () {
    final Map<String, String?> map = piThinkingLevelMapFromLevels(
      const <AiReasoningLevel>[
        AiReasoningLevel(level: 'off', apiValue: ''),
        AiReasoningLevel(level: 'low', apiValue: ''),
        AiReasoningLevel(level: 'high', apiValue: 'high'),
        AiReasoningLevel(level: 'xhigh', apiValue: 'xhigh'),
      ],
    );
    expect(map.containsKey('off'), isFalse);
    expect(map.containsKey('low'), isFalse);
    expect(map, <String, String?>{'high': 'high', 'xhigh': 'xhigh'});
  });

  test('models.json 缺少 providers 或 auth.json OAuth 缺字段时给出警告', () async {
    File(PiProviderStore.modelsPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        r'$schema': 'https://pi.dev/schemas/models.schema.json',
      }),
      encoding: utf8,
    );
    File(PiProviderStore.authPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'openai-codex': <String, dynamic>{'type': 'oauth', 'access': 'tok'},
      }),
      encoding: utf8,
    );
    final PiProviderConfigSnapshot snap = await store.load(dir.path);
    expect(snap.warnings, hasLength(2));
  });

  test('compaction 压缩阈值读写 settings.json 并保留 modelOverrides', () async {
    File(PiProviderStore.settingsPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'theme': 'light',
        'compaction': <String, dynamic>{
          'enabled': true,
          'reserveTokens': 16384,
          'keepRecentTokens': 20000,
          'modelOverrides': <String, dynamic>{
            'anthropic/claude-sonnet-4-5': <String, dynamic>{
              'reserveTokens': 32768,
            },
          },
        },
      }),
      encoding: utf8,
    );
    final PiProviderConfigSnapshot loaded = await store.load(dir.path);
    final PiCompactionSettings initial = loaded.settings.effectiveCompaction;
    expect(initial.enabled, isTrue);
    expect(initial.reserveTokens, 16384);
    expect(initial.keepRecentTokens, 20000);
    expect(initial.modelOverrideCount, 1);
    expect(initial.resolveForModel('anthropic/claude-sonnet-4-5'), (
      enabled: true,
      reserveTokens: 32768,
      keepRecentTokens: 20000,
    ));
    expect(initial.resolveForModel('openai/gpt-5'), (
      enabled: true,
      reserveTokens: 16384,
      keepRecentTokens: 20000,
    ));

    await store.saveCompactionSettings(
      dir.path,
      initial.copyWith(
        enabled: false,
        reserveTokens: 12288,
        keepRecentTokens: 8192,
      ),
    );
    final Map<String, dynamic> raw = jsonDecode(
      File(PiProviderStore.settingsPathFor(dir.path)).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(raw['theme'], 'light');
    final Map<String, dynamic> compaction =
        raw['compaction'] as Map<String, dynamic>;
    expect(compaction['enabled'], isFalse);
    expect(compaction['reserveTokens'], 12288);
    expect(compaction['keepRecentTokens'], 8192);
    expect(
      ((compaction['modelOverrides'] as Map)['anthropic/claude-sonnet-4-5']
          as Map)['reserveTokens'],
      32768,
    );
  });

  test('混用协议的供应商按模型逐条解析真实 api 与 baseUrl', () async {
    final Directory dir = Directory.systemTemp.createTempSync(
      'pi_provider_mixed_api_',
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    File(PiProviderStore.modelsPathFor(dir.path)).writeAsStringSync(
      jsonEncode(<String, dynamic>{
        'providers': <String, dynamic>{
          'magpie': <String, dynamic>{
            'baseUrl': 'https://gw.example.test/v1',
            'api': 'openai-completions',
            'models': <Map<String, dynamic>>[
              <String, dynamic>{'id': 'deepseek-v4.1-flash'},
              <String, dynamic>{
                'id': 'gpt-6.3-astra',
                'api': 'openai-responses',
                'baseUrl': 'https://responses.example.test/v1',
              },
            ],
          },
        },
      }),
      encoding: utf8,
    );
    final PiProviderConfigSnapshot snap = await const PiProviderStore().load(
      dir.path,
    );
    final PiResolvedProvider magpie = snap.configuredProviders.single;
    expect(magpie.hasMixedApis, isTrue);
    expect(magpie.distinctEffectiveApis, <String>[
      'openai-completions',
      'openai-responses',
    ]);
    expect(magpie.effectiveApiFor(magpie.models[0]), 'openai-completions');
    expect(magpie.effectiveApiFor(magpie.models[1]), 'openai-responses');
    expect(
      magpie.effectiveBaseUrlFor(magpie.models[1]),
      'https://responses.example.test/v1',
    );
    expect(snap.effectiveApiOf('magpie', 'gpt-6.3-astra'), 'openai-responses');
    expect(piApiShortLabel('openai-completions'), 'completions');
    expect(piApiShortLabel('openai-responses'), 'responses');
    expect(piApiShortLabel('anthropic-messages'), 'messages');
  });
}
