import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'provider_profiles.dart';
import 'providers.dart';

/// Pi `api` 字符串与 Cubird [AiProtocol] 枚举之间的双向映射。
AiProtocol aiProtocolFromPiApi(String? api) => switch ((api ?? '').trim()) {
  'openai-responses' || 'openai-codex-responses' => AiProtocol.responses,
  'anthropic-messages' => AiProtocol.messages,
  _ => AiProtocol.chatCompletions,
};

String piApiFromAiProtocol(AiProtocol protocol, {String providerId = ''}) {
  if (providerId == 'openai-codex' || providerId == 'chatgpt') {
    return 'openai-codex-responses';
  }
  return switch (protocol) {
    AiProtocol.responses => 'openai-responses',
    AiProtocol.messages => 'anthropic-messages',
    AiProtocol.chatCompletions => 'openai-completions',
  };
}

/// 常见的 Pi 协议选项，UI 下拉可选择，也允许保留其他 Pi 原生 api 字符串。
const List<({String value, String label})> piApiOptions =
    <({String value, String label})>[
      (value: 'openai-completions', label: 'OpenAI Completions'),
      (value: 'openai-responses', label: 'OpenAI Responses'),
      (value: 'anthropic-messages', label: 'Anthropic Messages'),
      (value: 'google-generative-ai', label: 'Google Generative AI'),
      (value: 'openai-codex-responses', label: 'OpenAI Codex Responses'),
    ];

/// 协议短标签：在表格、筛选条与模型切换弹层里保持单行可扫读；完整值放在 tooltip。
String piApiShortLabel(String? api) => switch ((api ?? '').trim()) {
  'openai-completions' => 'completions',
  'openai-responses' => 'responses',
  'openai-codex-responses' => 'codex-responses',
  'azure-openai-responses' => 'azure-responses',
  'anthropic-messages' => 'messages',
  'google-generative-ai' => 'gemini',
  'google-interactions' => 'interactions',
  'google-vertex' => 'vertex',
  'mistral-conversations' => 'mistral',
  'bedrock-converse-stream' => 'bedrock',
  final String other => other,
};

/// 把 `thinkingLevelMap` 转换为 UI 编辑用的 [AiReasoningLevel] 列表。
List<AiReasoningLevel> reasoningLevelsFromPiMap(
  Map<String, String?>? thinkingLevelMap,
) {
  if (thinkingLevelMap == null || thinkingLevelMap.isEmpty) {
    return aiDefaultReasoningLevels;
  }
  final List<AiReasoningLevel> levels = <AiReasoningLevel>[];
  for (final MapEntry<String, String?> entry in thinkingLevelMap.entries) {
    final String key = entry.key.trim();
    if (key.isEmpty) continue;
    levels.add(
      AiReasoningLevel(level: key, apiValue: entry.value?.trim() ?? ''),
    );
  }
  return levels.isEmpty ? aiDefaultReasoningLevels : levels;
}

/// Pi 内置供应商的公开元数据（来源：`@earendil-works/pi-coding-agent` 1.12.0 目录与 `docs/providers.md`）。
class PiBuiltinProvider {
  const PiBuiltinProvider({
    required this.id,
    required this.name,
    this.defaultApi = '',
    this.defaultBaseUrl = '',
    this.envVars = const <String>[],
  });

  final String id;
  final String name;
  final String defaultApi;
  final String defaultBaseUrl;
  final List<String> envVars;
}

const Map<String, PiBuiltinProvider> piBuiltinProviders =
    <String, PiBuiltinProvider>{
      'amazon-bedrock': PiBuiltinProvider(
        id: 'amazon-bedrock',
        name: 'Amazon Bedrock',
        defaultApi: 'bedrock-converse-stream',
        defaultBaseUrl: 'https://bedrock-runtime.us-east-1.amazonaws.com',
        envVars: <String>[
          'AWS_BEARER_TOKEN_BEDROCK',
          'AWS_PROFILE',
          'AWS_ACCESS_KEY_ID',
        ],
      ),
      'ant-ling': PiBuiltinProvider(
        id: 'ant-ling',
        name: 'Ant Ling',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.ant-ling.com/v1',
        envVars: <String>['ANT_LING_API_KEY'],
      ),
      'anthropic': PiBuiltinProvider(
        id: 'anthropic',
        name: 'Anthropic',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://api.anthropic.com',
        envVars: <String>[
          'ANTHROPIC_API_KEY',
          'ANTHROPIC_OAUTH_TOKEN',
          'ANTHROPIC_AUTH_TOKEN',
        ],
      ),
      'azure': PiBuiltinProvider(
        id: 'azure',
        name: 'Azure',
        defaultApi: 'azure-openai-responses',
        envVars: <String>['AZURE_OPENAI_API_KEY'],
      ),
      'baseten': PiBuiltinProvider(
        id: 'baseten',
        name: 'Baseten',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://inference.baseten.co/v1',
        envVars: <String>['BASETEN_API_KEY'],
      ),
      'cerebras': PiBuiltinProvider(
        id: 'cerebras',
        name: 'Cerebras',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.cerebras.ai/v1',
        envVars: <String>['CEREBRAS_API_KEY'],
      ),
      'cloudflare-ai-gateway': PiBuiltinProvider(
        id: 'cloudflare-ai-gateway',
        name: 'Cloudflare AI Gateway',
        defaultApi: 'anthropic-messages',
        envVars: <String>['CLOUDFLARE_API_KEY'],
      ),
      'cloudflare-workers-ai': PiBuiltinProvider(
        id: 'cloudflare-workers-ai',
        name: 'Cloudflare Workers AI',
        defaultApi: 'openai-completions',
        envVars: <String>['CLOUDFLARE_API_KEY'],
      ),
      'deepseek': PiBuiltinProvider(
        id: 'deepseek',
        name: 'DeepSeek',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.deepseek.com',
        envVars: <String>['DEEPSEEK_API_KEY'],
      ),
      'fireworks': PiBuiltinProvider(
        id: 'fireworks',
        name: 'Fireworks',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://api.fireworks.ai/inference',
        envVars: <String>['FIREWORKS_API_KEY'],
      ),
      'github-copilot': PiBuiltinProvider(
        id: 'github-copilot',
        name: 'GitHub Copilot',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://api.individual.githubcopilot.com',
        envVars: <String>['COPILOT_GITHUB_TOKEN'],
      ),
      'google': PiBuiltinProvider(
        id: 'google',
        name: 'Google',
        defaultApi: 'google-generative-ai',
        defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
        envVars: <String>['GEMINI_API_KEY'],
      ),
      'google-ai-ultra': PiBuiltinProvider(
        id: 'google-ai-ultra',
        name: 'Google AI Ultra plan',
        defaultApi: 'google-interactions',
        defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
      ),
      'google-vertex': PiBuiltinProvider(
        id: 'google-vertex',
        name: 'Google Vertex AI',
        defaultApi: 'google-vertex',
        envVars: <String>['GOOGLE_CLOUD_API_KEY'],
      ),
      'groq': PiBuiltinProvider(
        id: 'groq',
        name: 'Groq',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.groq.com/openai/v1',
        envVars: <String>['GROQ_API_KEY'],
      ),
      'huggingface': PiBuiltinProvider(
        id: 'huggingface',
        name: 'Hugging Face',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://router.huggingface.co/v1',
        envVars: <String>['HF_TOKEN'],
      ),
      'kimi-coding': PiBuiltinProvider(
        id: 'kimi-coding',
        name: 'Kimi For Coding',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.kimi.com/coding/v1',
        envVars: <String>['KIMI_API_KEY'],
      ),
      'meta': PiBuiltinProvider(
        id: 'meta',
        name: 'Meta',
        defaultApi: 'openai-responses',
        defaultBaseUrl: 'https://api.meta.ai/v1',
        envVars: <String>['META_API_KEY'],
      ),
      'minimax': PiBuiltinProvider(
        id: 'minimax',
        name: 'MiniMax',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://api.minimax.io/anthropic',
        envVars: <String>['MINIMAX_API_KEY'],
      ),
      'minimax-cn': PiBuiltinProvider(
        id: 'minimax-cn',
        name: 'MiniMax CN',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://api.minimaxi.com/anthropic',
        envVars: <String>['MINIMAX_CN_API_KEY'],
      ),
      'mistral': PiBuiltinProvider(
        id: 'mistral',
        name: 'Mistral',
        defaultApi: 'mistral-conversations',
        defaultBaseUrl: 'https://api.mistral.ai',
        envVars: <String>['MISTRAL_API_KEY'],
      ),
      'moonshotai': PiBuiltinProvider(
        id: 'moonshotai',
        name: 'Moonshot AI',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.moonshot.ai/v1',
        envVars: <String>['MOONSHOT_API_KEY'],
      ),
      'moonshotai-cn': PiBuiltinProvider(
        id: 'moonshotai-cn',
        name: 'Moonshot AI CN',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.moonshot.cn/v1',
        envVars: <String>['MOONSHOT_API_KEY'],
      ),
      'nvidia': PiBuiltinProvider(
        id: 'nvidia',
        name: 'NVIDIA',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://integrate.api.nvidia.com/v1',
        envVars: <String>['NVIDIA_API_KEY'],
      ),
      'openai': PiBuiltinProvider(
        id: 'openai',
        name: 'OpenAI',
        defaultApi: 'openai-responses',
        defaultBaseUrl: 'https://api.openai.com/v1',
        envVars: <String>['OPENAI_API_KEY'],
      ),
      'openai-codex': PiBuiltinProvider(
        id: 'openai-codex',
        name: 'OpenAI Codex',
        defaultApi: 'openai-codex-responses',
        defaultBaseUrl: 'https://chatgpt.com/backend-api',
      ),
      'opencode': PiBuiltinProvider(
        id: 'opencode',
        name: 'OpenCode Zen',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://opencode.ai/inference/anthropic',
        envVars: <String>['OPENCODE_API_KEY'],
      ),
      'opencode-go': PiBuiltinProvider(
        id: 'opencode-go',
        name: 'OpenCode Go',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://opencode.ai/inference/go/anthropic',
        envVars: <String>['OPENCODE_API_KEY'],
      ),
      'openrouter': PiBuiltinProvider(
        id: 'openrouter',
        name: 'OpenRouter',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://openrouter.ai/api',
        envVars: <String>['OPENROUTER_API_KEY'],
      ),
      'qwen-token-plan': PiBuiltinProvider(
        id: 'qwen-token-plan',
        name: 'Qwen Token Plan Team',
        defaultApi: 'openai-completions',
        defaultBaseUrl:
            'https://token-plan.maas.qwencloudapi.com/compatible-mode/v1',
        envVars: <String>['QWEN_TOKEN_PLAN_TEAM_API_KEY'],
      ),
      'qwen-token-plan-cn': PiBuiltinProvider(
        id: 'qwen-token-plan-cn',
        name: 'Qwen Token Plan Team CN',
        defaultApi: 'openai-completions',
        defaultBaseUrl:
            'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1',
        envVars: <String>['QWEN_TOKEN_PLAN_TEAM_CN_API_KEY'],
      ),
      'qwen-token-plan-individual': PiBuiltinProvider(
        id: 'qwen-token-plan-individual',
        name: 'Qwen Token Plan Individual',
        defaultApi: 'openai-completions',
        defaultBaseUrl:
            'https://token-plan.maas.qwencloudapi.com/compatible-mode/v1',
        envVars: <String>['QWEN_TOKEN_PLAN_INDIVIDUAL_API_KEY'],
      ),
      'qwen-token-plan-individual-cn': PiBuiltinProvider(
        id: 'qwen-token-plan-individual-cn',
        name: 'Qwen Token Plan Individual CN',
        defaultApi: 'openai-completions',
        defaultBaseUrl:
            'https://token-plan.maas.qianwenaiapi.com/compatible-mode/v1',
        envVars: <String>['QWEN_TOKEN_PLAN_INDIVIDUAL_CN_API_KEY'],
      ),
      'radius': PiBuiltinProvider(
        id: 'radius',
        name: 'Radius',
        defaultApi: 'pi-messages',
        defaultBaseUrl: 'https://radius.pi.dev/v1',
        envVars: <String>['RADIUS_API_KEY'],
      ),
      'together': PiBuiltinProvider(
        id: 'together',
        name: 'Together',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.together.ai/v1',
        envVars: <String>['TOGETHER_API_KEY'],
      ),
      'typesafe': PiBuiltinProvider(
        id: 'typesafe',
        name: 'TypeSafe',
        envVars: <String>['TYPESAFE_API_KEY'],
      ),
      'vercel-ai-gateway': PiBuiltinProvider(
        id: 'vercel-ai-gateway',
        name: 'Vercel AI Gateway',
        defaultApi: 'anthropic-messages',
        defaultBaseUrl: 'https://ai-gateway.vercel.sh',
        envVars: <String>['AI_GATEWAY_API_KEY'],
      ),
      'xai': PiBuiltinProvider(
        id: 'xai',
        name: 'xAI',
        defaultApi: 'openai-responses',
        defaultBaseUrl: 'https://api.x.ai/v1',
        envVars: <String>['XAI_API_KEY'],
      ),
      'xiaomi': PiBuiltinProvider(
        id: 'xiaomi',
        name: 'Xiaomi',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.xiaomimimo.com/v1',
        envVars: <String>['XIAOMI_API_KEY'],
      ),
      'xiaomi-token-plan-ams': PiBuiltinProvider(
        id: 'xiaomi-token-plan-ams',
        name: 'Xiaomi Token Plan AMS',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://token-plan-ams.xiaomimimo.com/v1',
        envVars: <String>['XIAOMI_TOKEN_PLAN_AMS_API_KEY'],
      ),
      'xiaomi-token-plan-cn': PiBuiltinProvider(
        id: 'xiaomi-token-plan-cn',
        name: 'Xiaomi Token Plan CN',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://token-plan-cn.xiaomimimo.com/v1',
        envVars: <String>['XIAOMI_TOKEN_PLAN_CN_API_KEY'],
      ),
      'xiaomi-token-plan-sgp': PiBuiltinProvider(
        id: 'xiaomi-token-plan-sgp',
        name: 'Xiaomi Token Plan SGP',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://token-plan-sgp.xiaomimimo.com/v1',
        envVars: <String>['XIAOMI_TOKEN_PLAN_SGP_API_KEY'],
      ),
      'zai': PiBuiltinProvider(
        id: 'zai',
        name: 'Z.AI',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://api.z.ai/api/coding/paas/v4',
        envVars: <String>['ZAI_API_KEY'],
      ),
      'zai-coding-cn': PiBuiltinProvider(
        id: 'zai-coding-cn',
        name: 'Z.AI Coding CN',
        defaultApi: 'openai-completions',
        defaultBaseUrl: 'https://open.bigmodel.cn/api/coding/paas/v4',
        envVars: <String>['ZAI_CODING_CN_API_KEY'],
      ),
    };

PiBuiltinProvider? lookupPiBuiltinProvider(String providerId) =>
    piBuiltinProviders[providerId.trim()];

/// 判断配置值是否是 Pi 环境变量引用（`$NAME` / `${NAME}`）或命令引用（`!command`）。
bool _isEnvRef(String value) =>
    value.startsWith(r'$') &&
    !value.startsWith(r'$$') &&
    !value.startsWith(r'$!');

/// 把 UI 的 [AiReasoningLevel] 列表转换为 Pi `thinkingLevelMap`。
///
/// Pi 规范中 `null` 会**隐藏**该档位，省略键才保留默认行为；因此不主动写入
/// `'off': null` 或空字符串映射。
Map<String, String?> piThinkingLevelMapFromLevels(
  List<AiReasoningLevel> levels,
) {
  final Map<String, String?> map = <String, String?>{};
  for (final AiReasoningLevel level in levels) {
    final String key = level.level.trim();
    if (key.isEmpty || key == 'off') continue;
    final String value = level.apiValue.trim();
    if (value.isEmpty) continue;
    map[key] = value;
  }
  return map;
}

/// 构造 `providerId/modelId` 格式的 Pi 模型引用。
String formatPiModelRef(String providerId, String modelId) =>
    '${providerId.trim()}/${modelId.trim()}';

/// 解析 `providerId/modelId` 引用；优先匹配 [knownProviderIds]（模型 id 本身可能含 `/`）。
({String providerId, String modelId})? parsePiModelRef(
  String raw, {
  Iterable<String> knownProviderIds = const <String>[],
}) {
  final String text = raw.trim();
  if (text.isEmpty) return null;
  final List<String> ordered =
      knownProviderIds.where((String id) => id.isNotEmpty).toList()
        ..sort((String a, String b) => b.length.compareTo(a.length));
  for (final String providerId in ordered) {
    final String prefix = '$providerId/';
    if (text.startsWith(prefix) && text.length > prefix.length) {
      return (providerId: providerId, modelId: text.substring(prefix.length));
    }
  }
  final int slash = text.indexOf('/');
  if (slash <= 0 || slash >= text.length - 1) return null;
  return (
    providerId: text.substring(0, slash),
    modelId: text.substring(slash + 1),
  );
}

/// `models.json` 中的单个模型条目，完整保留未由界面编辑的高级字段（`compat`/`cost`/`headers` 等）。
class PiModelEntry {
  const PiModelEntry({
    required this.id,
    this.name,
    this.api,
    this.baseUrl,
    this.reasoning = false,
    this.thinkingLevelMap,
    this.input = const <String>[aiInputTypeText],
    this.contextWindow = 128000,
    this.maxTokens = 16384,
    this.extra = const <String, dynamic>{},
  });

  final String id;
  final String? name;
  final String? api;
  final String? baseUrl;
  final bool reasoning;
  final Map<String, String?>? thinkingLevelMap;
  final List<String> input;
  final int contextWindow;
  final int maxTokens;
  final Map<String, dynamic> extra;

  static const Set<String> _knownKeys = <String>{
    'id',
    'name',
    'api',
    'baseUrl',
    'reasoning',
    'thinkingLevelMap',
    'input',
    'contextWindow',
    'maxTokens',
  };

  String get displayName =>
      (name != null && name!.trim().isNotEmpty) ? name!.trim() : id;

  bool get supportsImage => input.contains(aiInputTypeImage);

  PiModelEntry copyWith({
    String? id,
    String? name,
    bool clearName = false,
    String? api,
    bool clearApi = false,
    String? baseUrl,
    bool clearBaseUrl = false,
    bool? reasoning,
    Map<String, String?>? thinkingLevelMap,
    bool clearThinkingLevelMap = false,
    List<String>? input,
    int? contextWindow,
    int? maxTokens,
    Map<String, dynamic>? extra,
  }) => PiModelEntry(
    id: id ?? this.id,
    name: clearName ? null : (name ?? this.name),
    api: clearApi ? null : (api ?? this.api),
    baseUrl: clearBaseUrl ? null : (baseUrl ?? this.baseUrl),
    reasoning: reasoning ?? this.reasoning,
    thinkingLevelMap: clearThinkingLevelMap
        ? null
        : (thinkingLevelMap ?? this.thinkingLevelMap),
    input: input ?? this.input,
    contextWindow: contextWindow ?? this.contextWindow,
    maxTokens: maxTokens ?? this.maxTokens,
    extra: extra ?? this.extra,
  );

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> out = Map<String, dynamic>.of(extra);
    out['id'] = id;
    if (name != null && name!.trim().isNotEmpty) {
      out['name'] = name!.trim();
    } else {
      out.remove('name');
    }
    if (api != null && api!.trim().isNotEmpty) {
      out['api'] = api!.trim();
    } else {
      out.remove('api');
    }
    if (baseUrl != null && baseUrl!.trim().isNotEmpty) {
      out['baseUrl'] = baseUrl!.trim();
    } else {
      out.remove('baseUrl');
    }
    out['reasoning'] = reasoning;
    if (thinkingLevelMap != null && thinkingLevelMap!.isNotEmpty) {
      out['thinkingLevelMap'] = <String, String?>{...thinkingLevelMap!};
    } else {
      out.remove('thinkingLevelMap');
    }
    out['input'] = input.isEmpty ? <String>[aiInputTypeText] : input;
    out['contextWindow'] = contextWindow > 0 ? contextWindow : 128000;
    out['maxTokens'] = maxTokens > 0 ? maxTokens : 16384;
    return out;
  }

  factory PiModelEntry.fromJson(Map<String, dynamic> json) {
    final Map<String, dynamic> extra = <String, dynamic>{
      for (final MapEntry<String, dynamic> entry in json.entries)
        if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
    };
    final Object? rawMap = json['thinkingLevelMap'];
    Map<String, String?>? thinkingMap;
    if (rawMap is Map) {
      thinkingMap = <String, String?>{};
      for (final MapEntry<Object?, Object?> entry in rawMap.entries) {
        final String key = '${entry.key}'.trim();
        if (key.isEmpty) continue;
        final Object? val = entry.value;
        thinkingMap[key] = val is String ? val : null;
      }
    }
    final Object? rawInput = json['input'];
    final List<String> input = rawInput is List
        ? <String>[
            for (final Object? item in rawInput)
              if (item is String && item.trim().isNotEmpty) item.trim(),
          ]
        : <String>[aiInputTypeText];
    return PiModelEntry(
      id: (json['id'] as String?)?.trim() ?? '',
      name: (json['name'] as String?)?.trim(),
      api: (json['api'] as String?)?.trim(),
      baseUrl: (json['baseUrl'] as String?)?.trim(),
      reasoning: json['reasoning'] == true,
      thinkingLevelMap: thinkingMap,
      input: input.isEmpty ? const <String>[aiInputTypeText] : input,
      contextWindow: (json['contextWindow'] as num?)?.toInt() ?? 128000,
      maxTokens: (json['maxTokens'] as num?)?.toInt() ?? 16384,
      extra: extra,
    );
  }
}

/// `models.json` 中的单个供应商条目，完整保留未编辑的高级字段（`compat`/`headers`/`modelOverrides` 等）。
class PiProviderEntry {
  const PiProviderEntry({
    required this.id,
    this.name,
    this.baseUrl,
    this.apiKey,
    this.api,
    this.authHeader,
    this.models = const <PiModelEntry>[],
    this.nonChatModels = const <int, Map<String, dynamic>>{},
    this.extra = const <String, dynamic>{},
  });

  final String id;
  final String? name;
  final String? baseUrl;

  /// `models.json` 原始 `apiKey` 字段（可能是 `$ENV`、`!command` 或明文）。
  final String? apiKey;
  final String? api;
  final bool? authHeader;

  /// 聊天模型与图像、分类模型可共用 ID。只有聊天模型参与会话选择和编辑。
  final List<PiModelEntry> models;

  /// 按 models 数组的原始下标保存其他类型的定义，避免写入聊天专用字段。
  final Map<int, Map<String, dynamic>> nonChatModels;
  final Map<String, dynamic> extra;

  static const Set<String> _knownKeys = <String>{
    'name',
    'baseUrl',
    'apiKey',
    'api',
    'authHeader',
    'models',
  };

  String get displayName =>
      (name != null && name!.trim().isNotEmpty) ? name!.trim() : id;

  PiModelEntry? modelById(String modelId) {
    for (final PiModelEntry model in models) {
      if (model.id == modelId) return model;
    }
    return null;
  }

  PiProviderEntry copyWith({
    String? id,
    String? name,
    bool clearName = false,
    String? baseUrl,
    bool clearBaseUrl = false,
    String? apiKey,
    bool clearApiKey = false,
    String? api,
    bool clearApi = false,
    bool? authHeader,
    bool clearAuthHeader = false,
    List<PiModelEntry>? models,
    Map<String, dynamic>? extra,
  }) => PiProviderEntry(
    id: id ?? this.id,
    name: clearName ? null : (name ?? this.name),
    baseUrl: clearBaseUrl ? null : (baseUrl ?? this.baseUrl),
    apiKey: clearApiKey ? null : (apiKey ?? this.apiKey),
    api: clearApi ? null : (api ?? this.api),
    authHeader: clearAuthHeader ? null : (authHeader ?? this.authHeader),
    models: models ?? this.models,
    nonChatModels: nonChatModels,
    extra: extra ?? this.extra,
  );

  Map<String, dynamic> toJson({bool includeApiKey = true}) {
    final Map<String, dynamic> out = Map<String, dynamic>.of(extra);
    if (name != null && name!.trim().isNotEmpty) {
      out['name'] = name!.trim();
    } else {
      out.remove('name');
    }
    if (baseUrl != null && baseUrl!.trim().isNotEmpty) {
      out['baseUrl'] = baseUrl!.trim();
    } else {
      out.remove('baseUrl');
    }
    if (includeApiKey && apiKey != null && apiKey!.trim().isNotEmpty) {
      out['apiKey'] = apiKey!.trim();
    } else {
      out.remove('apiKey');
    }
    if (api != null && api!.trim().isNotEmpty) {
      out['api'] = api!.trim();
    } else {
      out.remove('api');
    }
    if (authHeader != null) {
      out['authHeader'] = authHeader;
    } else {
      out.remove('authHeader');
    }
    if (models.isNotEmpty || nonChatModels.isNotEmpty) {
      final entries = <Map<String, dynamic>>[
        for (final PiModelEntry model in models) model.toJson(),
      ];
      for (final item in nonChatModels.entries) {
        entries.insert(item.key.clamp(0, entries.length), item.value);
      }
      out['models'] = entries;
    } else {
      out.remove('models');
    }
    return out;
  }

  factory PiProviderEntry.fromJson(String id, Map<String, dynamic> json) {
    final Map<String, dynamic> extra = <String, dynamic>{
      for (final MapEntry<String, dynamic> entry in json.entries)
        if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
    };
    final List<PiModelEntry> models = <PiModelEntry>[];
    final nonChatModels = <int, Map<String, dynamic>>{};
    final Object? rawModels = json['models'];
    if (rawModels is List) {
      for (final (index, item) in rawModels.indexed) {
        if (item is! Map) continue;
        final raw = _toStringMap(item);
        if (raw.containsKey('type') && raw['type'] != 'chat') {
          nonChatModels[index] = raw;
          continue;
        }
        final PiModelEntry entry = PiModelEntry.fromJson(raw);
        if (entry.id.isNotEmpty) models.add(entry);
      }
    }
    return PiProviderEntry(
      id: id.trim(),
      name: (json['name'] as String?)?.trim(),
      baseUrl: (json['baseUrl'] as String?)?.trim(),
      apiKey: (json['apiKey'] as String?)?.trim(),
      api: (json['api'] as String?)?.trim(),
      authHeader: json['authHeader'] is bool
          ? json['authHeader'] as bool
          : null,
      models: models,
      nonChatModels: nonChatModels,
      extra: extra,
    );
  }
}

/// `auth.json` 中的单个凭据条目；OAuth 与未知类型原样保留。
class PiAuthEntry {
  const PiAuthEntry({required this.type, this.key = '', required this.raw});

  final String type;
  final String key;
  final Map<String, dynamic> raw;

  bool get isApiKey => type == 'api_key';
  bool get isOAuth => type == 'oauth';

  /// `auth.json` 中 `api_key` 条目可选的 `env` 字典。
  Map<String, String> get env {
    final Object? rawEnv = raw['env'];
    if (rawEnv is! Map) return const <String, String>{};
    return <String, String>{
      for (final MapEntry<Object?, Object?> item in rawEnv.entries)
        if ('${item.key}'.trim().isNotEmpty && item.value is String)
          '${item.key}'.trim(): item.value as String,
    };
  }

  bool get hasEnv => env.isNotEmpty;

  factory PiAuthEntry.apiKey(
    String key, {
    Map<String, dynamic>? existingRaw,
    bool removeKey = false,
  }) {
    final Map<String, dynamic> next = existingRaw != null
        ? Map<String, dynamic>.of(existingRaw)
        : <String, dynamic>{};
    next['type'] = 'api_key';
    if (removeKey || key.isEmpty) {
      next.remove('key');
    } else {
      next['key'] = key;
    }
    return PiAuthEntry(
      type: 'api_key',
      key: (removeKey || key.isEmpty) ? '' : key,
      raw: next,
    );
  }

  factory PiAuthEntry.fromJson(Map<String, dynamic> json) {
    final String type = (json['type'] as String?)?.trim() ?? '';
    final String key = (json['key'] as String?)?.trim() ?? '';
    return PiAuthEntry(
      type: type,
      key: key,
      raw: Map<String, dynamic>.of(json),
    );
  }

  Map<String, dynamic> toJson() => Map<String, dynamic>.of(raw);
}

/// `settings.json` 中的 `compaction` 配置（对齐 Pi 官方默认与 `modelOverrides` 结构）。
class PiCompactionSettings {
  const PiCompactionSettings({
    this.enabled = true,
    this.reserveTokens = defaultReserveTokens,
    this.keepRecentTokens = defaultKeepRecentTokens,
    this.extra = const <String, dynamic>{},
  });

  static const int defaultReserveTokens = 16384;
  static const int defaultKeepRecentTokens = 20000;

  final bool enabled;
  final int reserveTokens;
  final int keepRecentTokens;

  /// 保留 `modelOverrides` 等未由弹窗编辑的原生字段。
  final Map<String, dynamic> extra;

  static const Set<String> _knownKeys = <String>{
    'enabled',
    'reserveTokens',
    'keepRecentTokens',
  };

  int get modelOverrideCount {
    final Object? raw = extra['modelOverrides'];
    return raw is Map ? raw.length : 0;
  }

  /// 按 Pi 规范解析某个 `provider/modelId` 的生效压缩参数（模型覆盖 → 全局 → 默认）。
  ({bool enabled, int reserveTokens, int keepRecentTokens}) resolveForModel(
    String modelRef,
  ) {
    int reserve = reserveTokens >= 0 ? reserveTokens : defaultReserveTokens;
    int keep = keepRecentTokens >= 0
        ? keepRecentTokens
        : defaultKeepRecentTokens;
    final Object? rawOverrides = extra['modelOverrides'];
    if (rawOverrides is Map && modelRef.trim().isNotEmpty) {
      final Object? entry = rawOverrides[modelRef.trim()];
      if (entry is Map) {
        final Object? overrideReserve = entry['reserveTokens'];
        final Object? overrideKeep = entry['keepRecentTokens'];
        if (overrideReserve is num && overrideReserve.toInt() >= 0) {
          reserve = overrideReserve.toInt();
        }
        if (overrideKeep is num && overrideKeep.toInt() >= 0) {
          keep = overrideKeep.toInt();
        }
      }
    }
    return (enabled: enabled, reserveTokens: reserve, keepRecentTokens: keep);
  }

  PiCompactionSettings copyWith({
    bool? enabled,
    int? reserveTokens,
    int? keepRecentTokens,
    Map<String, dynamic>? extra,
  }) => PiCompactionSettings(
    enabled: enabled ?? this.enabled,
    reserveTokens: reserveTokens ?? this.reserveTokens,
    keepRecentTokens: keepRecentTokens ?? this.keepRecentTokens,
    extra: extra ?? this.extra,
  );

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> out = Map<String, dynamic>.of(extra);
    out['enabled'] = enabled;
    out['reserveTokens'] = reserveTokens >= 0
        ? reserveTokens
        : defaultReserveTokens;
    out['keepRecentTokens'] = keepRecentTokens >= 0
        ? keepRecentTokens
        : defaultKeepRecentTokens;
    return out;
  }

  factory PiCompactionSettings.fromJson(Map<String, dynamic> json) {
    final Object? rawReserve = json['reserveTokens'];
    final Object? rawKeep = json['keepRecentTokens'];
    return PiCompactionSettings(
      enabled: json['enabled'] is bool ? json['enabled'] as bool : true,
      reserveTokens: (rawReserve is num && rawReserve.toInt() >= 0)
          ? rawReserve.toInt()
          : defaultReserveTokens,
      keepRecentTokens: (rawKeep is num && rawKeep.toInt() >= 0)
          ? rawKeep.toInt()
          : defaultKeepRecentTokens,
      extra: <String, dynamic>{
        for (final MapEntry<String, dynamic> entry in json.entries)
          if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
      },
    );
  }
}

/// `settings.json` 中与模型选择和压缩相关的字段，完整保留其他 Pi 原生设置。
class PiGlobalSettings {
  const PiGlobalSettings({
    this.defaultProvider = '',
    this.defaultModel = '',
    this.defaultThinkingLevel = '',
    this.compaction,
    this.extra = const <String, dynamic>{},
  });

  final String defaultProvider;
  final String defaultModel;
  final String defaultThinkingLevel;
  final PiCompactionSettings? compaction;
  final Map<String, dynamic> extra;

  PiCompactionSettings get effectiveCompaction =>
      compaction ?? const PiCompactionSettings();

  static const Set<String> _knownKeys = <String>{
    'defaultProvider',
    'defaultModel',
    'defaultThinkingLevel',
    'compaction',
  };

  PiGlobalSettings copyWith({
    String? defaultProvider,
    String? defaultModel,
    String? defaultThinkingLevel,
    PiCompactionSettings? compaction,
    Map<String, dynamic>? extra,
  }) => PiGlobalSettings(
    defaultProvider: defaultProvider ?? this.defaultProvider,
    defaultModel: defaultModel ?? this.defaultModel,
    defaultThinkingLevel: defaultThinkingLevel ?? this.defaultThinkingLevel,
    compaction: compaction ?? this.compaction,
    extra: extra ?? this.extra,
  );

  Map<String, dynamic> toJson() {
    final Map<String, dynamic> out = Map<String, dynamic>.of(extra);
    if (defaultProvider.trim().isNotEmpty) {
      out['defaultProvider'] = defaultProvider.trim();
    } else {
      out.remove('defaultProvider');
    }
    if (defaultModel.trim().isNotEmpty) {
      out['defaultModel'] = defaultModel.trim();
    } else {
      out.remove('defaultModel');
    }
    if (defaultThinkingLevel.trim().isNotEmpty) {
      out['defaultThinkingLevel'] = defaultThinkingLevel.trim();
    } else {
      out.remove('defaultThinkingLevel');
    }
    if (compaction != null) {
      out['compaction'] = compaction!.toJson();
    }
    return out;
  }

  factory PiGlobalSettings.fromJson(Map<String, dynamic> json) {
    final Object? rawCompaction = json['compaction'];
    return PiGlobalSettings(
      defaultProvider: (json['defaultProvider'] as String?)?.trim() ?? '',
      defaultModel: (json['defaultModel'] as String?)?.trim() ?? '',
      defaultThinkingLevel:
          (json['defaultThinkingLevel'] as String?)?.trim() ?? '',
      compaction: rawCompaction is Map
          ? PiCompactionSettings.fromJson(_toStringMap(rawCompaction))
          : null,
      extra: <String, dynamic>{
        for (final MapEntry<String, dynamic> entry in json.entries)
          if (!_knownKeys.contains(entry.key)) entry.key: entry.value,
      },
    );
  }
}

/// 供应商鉴权来源摘要，供界面展示。
enum PiAuthSource {
  none('未配置'),
  authJsonApiKey('auth.json'),
  authJsonEnv('auth.json · 变量'),
  authJsonCommand('auth.json · 命令'),
  authJsonEnvOnly('auth.json · 环境'),
  authJsonOAuth('OAuth'),
  modelsJsonEnv('models.json · 变量'),
  modelsJsonCommand('models.json · 命令'),
  modelsJsonLiteral('models.json'),
  processEnv('环境变量');

  const PiAuthSource(this.label);
  final String label;

  bool get isConfigured => this != PiAuthSource.none;
}

/// 合并 `models.json`、`auth.json`、`settings.json` 与内置目录后的供应商视图。
class PiResolvedProvider {
  const PiResolvedProvider({
    required this.id,
    this.entry,
    this.builtin,
    required this.authSource,
    required this.authDetail,
    required this.effectiveApi,
    required this.effectiveBaseUrl,
    required this.inModelsJson,
    required this.inAuthJson,
    required this.isDefaultProvider,
  });

  final String id;
  final PiProviderEntry? entry;
  final PiBuiltinProvider? builtin;
  final PiAuthSource authSource;
  final String authDetail;
  final String effectiveApi;
  final String effectiveBaseUrl;
  final bool inModelsJson;
  final bool inAuthJson;
  final bool isDefaultProvider;

  String get displayName {
    final String fromEntry = entry?.name?.trim() ?? '';
    if (fromEntry.isNotEmpty) return fromEntry;
    final String fromBuiltin = builtin?.name ?? '';
    if (fromBuiltin.isNotEmpty) return fromBuiltin;
    return id;
  }

  bool get isBuiltin => builtin != null;

  List<PiModelEntry> get models => entry?.models ?? const <PiModelEntry>[];

  /// 解析单个模型的实际协议：`model.api` → `provider.api` → 内置默认协议。
  String effectiveApiFor(PiModelEntry model) {
    final String own = model.api?.trim() ?? '';
    if (own.isNotEmpty) return own;
    return effectiveApi;
  }

  /// 解析单个模型的实际服务地址：`model.baseUrl` → `provider.baseUrl` → 内置默认地址。
  String effectiveBaseUrlFor(PiModelEntry model) {
    final String own = model.baseUrl?.trim() ?? '';
    if (own.isNotEmpty) return own;
    return effectiveBaseUrl;
  }

  /// 供应商下全部聊天模型实际使用的去重协议列表（按出现顺序）。
  List<String> get distinctEffectiveApis {
    final List<String> result = <String>[];
    final Set<String> seen = <String>{};
    for (final PiModelEntry model in models) {
      final String api = effectiveApiFor(model);
      if (api.isNotEmpty && seen.add(api)) result.add(api);
    }
    if (result.isEmpty && effectiveApi.isNotEmpty) {
      result.add(effectiveApi);
    }
    return result;
  }

  /// 同一供应商下的聊天模型是否混用了多种接口协议。
  bool get hasMixedApis => distinctEffectiveApis.length > 1;

  int get modelOverrideCount {
    final Object? overrides = entry?.extra['modelOverrides'];
    return overrides is Map ? overrides.length : 0;
  }

  /// 是否仅通过进程环境变量就绪（既未写入 `models.json` 也未写入 `auth.json` 且非默认供应商）。
  bool get isEnvOnly =>
      !inModelsJson &&
      !inAuthJson &&
      !isDefaultProvider &&
      authSource == PiAuthSource.processEnv;
}

/// `~/.pi/agent/{models.json, auth.json, settings.json}` 的统一内存快照。
class PiProviderConfigSnapshot {
  const PiProviderConfigSnapshot({
    this.agentDirectory = '',
    this.providers = const <String, PiProviderEntry>{},
    this.auth = const <String, PiAuthEntry>{},
    this.settings = const PiGlobalSettings(),
    this.rawModelsTopLevel = const <String, dynamic>{},
    this.detectedEnvVars = const <String, String>{},
    this.warnings = const <String>[],
  });

  final String agentDirectory;
  final Map<String, PiProviderEntry> providers;
  final Map<String, PiAuthEntry> auth;
  final PiGlobalSettings settings;

  /// `models.json` 顶层除 `providers` 外的字段（如 `$schema`）。
  final Map<String, dynamic> rawModelsTopLevel;

  /// 内置供应商命中的进程环境变量名（仅记录变量名，不记录密钥值）。
  final Map<String, String> detectedEnvVars;
  final List<String> warnings;

  /// 所有出现过的供应商 ID（按 `models.json` → `auth.json` → `settings.defaultProvider` → 环境变量顺序）。
  List<String> get allKnownProviderIds {
    final Set<String> ordered = <String>{
      ...providers.keys,
      ...auth.keys,
      if (settings.defaultProvider.trim().isNotEmpty)
        settings.defaultProvider.trim(),
      ...detectedEnvVars.keys,
    };
    return ordered.toList(growable: false);
  }

  List<PiResolvedProvider> get resolvedProviders => <PiResolvedProvider>[
    for (final String id in allKnownProviderIds) _resolveProvider(id),
  ];

  /// 仅含 `models.json`、`auth.json` 或 `settings.defaultProvider` 的主列表供应商。
  List<PiResolvedProvider> get configuredProviders => <PiResolvedProvider>[
    for (final PiResolvedProvider item in resolvedProviders)
      if (!item.isEnvOnly) item,
  ];

  /// 仅通过进程环境变量就绪的内置供应商。
  List<PiResolvedProvider> get envReadyProviders => <PiResolvedProvider>[
    for (final PiResolvedProvider item in resolvedProviders)
      if (item.isEnvOnly) item,
  ];

  PiResolvedProvider _resolveProvider(String providerId) {
    final PiProviderEntry? entry = providers[providerId];
    final PiBuiltinProvider? builtin = lookupPiBuiltinProvider(providerId);
    final PiAuthSource source = authSourceFor(providerId);
    final String api = (entry?.api?.trim().isNotEmpty == true)
        ? entry!.api!.trim()
        : (builtin?.defaultApi ?? '');
    final String baseUrl = (entry?.baseUrl?.trim().isNotEmpty == true)
        ? entry!.baseUrl!.trim()
        : (builtin?.defaultBaseUrl ?? '');
    return PiResolvedProvider(
      id: providerId,
      entry: entry,
      builtin: builtin,
      authSource: source,
      authDetail: authDetailFor(providerId),
      effectiveApi: api,
      effectiveBaseUrl: baseUrl,
      inModelsJson: entry != null,
      inAuthJson: auth.containsKey(providerId),
      isDefaultProvider: settings.defaultProvider.trim() == providerId,
    );
  }

  PiAuthSource authSourceFor(String providerId) {
    final PiAuthEntry? authEntry = auth[providerId];
    if (authEntry != null) {
      if (authEntry.isOAuth) return PiAuthSource.authJsonOAuth;
      if (authEntry.isApiKey) {
        final String key = authEntry.key.trim();
        if (key.isNotEmpty) {
          if (key.startsWith('!')) return PiAuthSource.authJsonCommand;
          if (_isEnvRef(key)) return PiAuthSource.authJsonEnv;
          return PiAuthSource.authJsonApiKey;
        }
        if (authEntry.hasEnv) return PiAuthSource.authJsonEnvOnly;
      }
    }
    final String rawKey = providers[providerId]?.apiKey?.trim() ?? '';
    if (rawKey.isNotEmpty) {
      if (rawKey.startsWith('!')) return PiAuthSource.modelsJsonCommand;
      if (_isEnvRef(rawKey)) return PiAuthSource.modelsJsonEnv;
      return PiAuthSource.modelsJsonLiteral;
    }
    if (detectedEnvVars.containsKey(providerId)) {
      return PiAuthSource.processEnv;
    }
    return PiAuthSource.none;
  }

  /// 简洁的鉴权详情文本（不泄露明文密钥）。
  String authDetailFor(String providerId) {
    final PiAuthSource source = authSourceFor(providerId);
    final PiAuthEntry? authEntry = auth[providerId];
    switch (source) {
      case PiAuthSource.none:
        return '未配置凭据';
      case PiAuthSource.authJsonOAuth:
        return 'OAuth';
      case PiAuthSource.authJsonApiKey:
        return authEntry?.hasEnv == true ? 'auth.json · 含环境' : 'auth.json';
      case PiAuthSource.authJsonEnv:
        return authEntry!.key.trim();
      case PiAuthSource.authJsonCommand:
        return 'auth.json · 命令';
      case PiAuthSource.authJsonEnvOnly:
        return 'env: ${authEntry!.env.keys.join(', ')}';
      case PiAuthSource.modelsJsonEnv:
        return providers[providerId]!.apiKey!.trim();
      case PiAuthSource.modelsJsonCommand:
        return 'models.json · 命令';
      case PiAuthSource.modelsJsonLiteral:
        return 'models.json';
      case PiAuthSource.processEnv:
        return detectedEnvVars[providerId] ?? '环境变量';
    }
  }

  /// 读取界面编辑/运行用 API Key；`$ENV`/`!command` 返回原字符串，OAuth 返回 access token，
  /// 环境变量仅在进程内由 Pi 自行解析，不在此处回显明文。
  String rawApiKeyFor(String providerId) {
    final PiAuthEntry? authEntry = auth[providerId];
    if (authEntry != null) {
      if (authEntry.isApiKey && authEntry.key.isNotEmpty) return authEntry.key;
      if (authEntry.isOAuth) {
        final Object? access = authEntry.raw['access'];
        return access is String ? access : '';
      }
    }
    return providers[providerId]?.apiKey?.trim() ?? '';
  }

  /// 解析指定模型的原始条目（仅限 `models.json` 聊天模型）。
  PiModelEntry? modelEntryOf(String providerId, String modelId) =>
      providers[providerId.trim()]?.modelById(modelId.trim());

  /// 解析指定模型的实际接口协议：`model.api` → `provider.api` → 内置默认协议。
  String effectiveApiOf(String providerId, String modelId) {
    final String pid = providerId.trim();
    final PiProviderEntry? entry = providers[pid];
    final PiModelEntry? model = entry?.modelById(modelId.trim());
    final String own = model?.api?.trim() ?? '';
    if (own.isNotEmpty) return own;
    final String providerApi = entry?.api?.trim() ?? '';
    if (providerApi.isNotEmpty) return providerApi;
    return lookupPiBuiltinProvider(pid)?.defaultApi ?? '';
  }

  /// 解析当前默认 `(providerId, modelId)`；未设置或失效时回落到首个可用模型。
  ({String providerId, String modelId})? get resolvedDefaultModel {
    final String dp = settings.defaultProvider.trim();
    final String dm = settings.defaultModel.trim();
    if (dp.isNotEmpty && dm.isNotEmpty) {
      final PiProviderEntry? entry = providers[dp];
      if (entry != null && entry.modelById(dm) != null) {
        return (providerId: dp, modelId: dm);
      }
      // 允许 settings.json 指向 Pi 内置供应商模型（即使 models.json 仅覆盖 baseUrl/headers）。
      if (entry == null || lookupPiBuiltinProvider(dp) != null) {
        return (providerId: dp, modelId: dm);
      }
    }
    for (final PiProviderEntry provider in providers.values) {
      if (provider.models.isNotEmpty) {
        return (providerId: provider.id, modelId: provider.models.first.id);
      }
    }
    return null;
  }

  /// 扁平化导出为 [AiProviderProfiles] 视图，供对话输入区、蒸馏器等复用。
  AiProviderProfiles toProviderProfiles({AiAssistantSettings? globalSettings}) {
    final List<AiProviderProfile> list = <AiProviderProfile>[];
    final Set<String> seenIds = <String>{};
    for (final PiProviderEntry provider in providers.values) {
      for (final PiModelEntry model in provider.models) {
        final AiProviderProfile profile = profileFor(
          provider,
          model,
          globalSettings: globalSettings,
        );
        if (seenIds.add(profile.id)) list.add(profile);
      }
    }
    // settings.json 默认模型指向内置目录（未写入 models.json）时也纳入派生列表。
    final ({String providerId, String modelId})? def = resolvedDefaultModel;
    if (def != null) {
      final String defId = formatPiModelRef(def.providerId, def.modelId);
      if (seenIds.add(defId)) {
        final PiProviderEntry? existing = providers[def.providerId];
        final PiBuiltinProvider? builtin = lookupPiBuiltinProvider(
          def.providerId,
        );
        final PiProviderEntry synthetic =
            existing ??
            PiProviderEntry(
              id: def.providerId,
              name: builtin?.name,
              api: builtin?.defaultApi,
              baseUrl: builtin?.defaultBaseUrl,
            );
        list.add(
          profileFor(
            synthetic,
            PiModelEntry(id: def.modelId),
            globalSettings: globalSettings,
          ),
        );
      }
    }
    final String activeId = def != null
        ? formatPiModelRef(def.providerId, def.modelId)
        : (list.isNotEmpty ? list.first.id : '');
    return AiProviderProfiles(profiles: list, activeId: activeId);
  }

  AiProviderProfile profileFor(
    PiProviderEntry provider,
    PiModelEntry model, {
    AiAssistantSettings? globalSettings,
  }) {
    final PiBuiltinProvider? builtin = lookupPiBuiltinProvider(provider.id);
    final String api =
        (model.api?.isNotEmpty == true
                ? model.api!
                : (provider.api?.isNotEmpty == true
                      ? provider.api!
                      : (builtin?.defaultApi ?? '')))
            .trim();
    final String baseUrl =
        (model.baseUrl?.isNotEmpty == true
                ? model.baseUrl!
                : (provider.baseUrl?.isNotEmpty == true
                      ? provider.baseUrl!
                      : (builtin?.defaultBaseUrl ?? '')))
            .trim();
    final String effort = settings.defaultThinkingLevel.trim();
    final String displayName = provider.name?.trim().isNotEmpty == true
        ? provider.name!.trim()
        : (builtin?.name ?? provider.id);
    final AiProviderConfig base = AiProviderConfig(
      providerId: provider.id,
      providerName: displayName,
      api: api,
      protocol: aiProtocolFromPiApi(api),
      baseUrl: baseUrl,
      model: model.id,
      apiKey: rawApiKeyFor(provider.id),
      contextBudget: model.contextWindow > 0 ? model.contextWindow : 128000,
      maxTokens: model.maxTokens > 0 ? model.maxTokens : 16384,
      reasoningEnabled: model.reasoning,
      reasoningEffort: effort.isEmpty ? aiDefaultReasoningEffort : effort,
      reasoningLevels: reasoningLevelsFromPiMap(model.thinkingLevelMap),
      inputTypes: model.input.isEmpty
          ? const <String>{aiInputTypeText}
          : model.input.toSet(),
    );
    return AiProviderProfile(
      id: formatPiModelRef(provider.id, model.id),
      name: '$displayName / ${model.displayName}',
      config: globalSettings == null
          ? base
          : base.applyAssistantSettings(globalSettings),
    );
  }

  Map<String, dynamic> toModelsJson({bool includeApiKeys = false}) {
    final Map<String, dynamic> out = Map<String, dynamic>.of(rawModelsTopLevel);
    out['providers'] = <String, dynamic>{
      for (final MapEntry<String, PiProviderEntry> entry in providers.entries)
        entry.key: includeApiKeys
            ? entry.value.toJson()
            : _withoutAuthHeaders(entry.value.toJson(includeApiKey: false)),
    };
    return out;
  }

  /// Pi 允许在供应商、模型及各类模型覆盖项中分别声明请求头。
  static Object? _withoutAuthHeaders(Object? value) {
    if (value is List) return value.map(_withoutAuthHeaders).toList();
    if (value is! Map) return value;
    final result = <String, dynamic>{};
    for (final entry in value.entries) {
      final field = entry.key as String;
      final data = entry.value;
      if (field == 'headers' && data is Map) {
        final headers = Map<String, dynamic>.from(data)
          ..removeWhere((name, _) => _credentialHeader.hasMatch(name));
        if (headers.isNotEmpty) result[field] = headers;
      } else {
        result[field] = _withoutAuthHeaders(data);
      }
    }
    return result;
  }

  static final _credentialHeader = RegExp(
    'authorization|cookie|api[-_]?key|token|secret|signature',
    caseSensitive: false,
  );
}

/// 直接读写 Pi 全局目录 `{models.json, auth.json, settings.json}` 的单一事实源仓储。
class PiProviderStore {
  const PiProviderStore();

  static const String modelsFileName = 'models.json';
  static const String authFileName = 'auth.json';
  static const String settingsFileName = 'settings.json';

  static String modelsPathFor(String agentDirectory) =>
      _join(agentDirectory.trim(), modelsFileName);

  static String authPathFor(String agentDirectory) =>
      _join(agentDirectory.trim(), authFileName);

  static String settingsPathFor(String agentDirectory) =>
      _join(agentDirectory.trim(), settingsFileName);

  /// 读取 Pi 全局配置快照；缺失文件视为空对象，格式错误记录在 [PiProviderConfigSnapshot.warnings]。
  ///
  /// [environment] 用于探测内置供应商的环境变量凭据（仅记录变量名，不读取或回显密钥值）；
  /// 默认为 `Platform.environment`。
  Future<PiProviderConfigSnapshot> load(
    String agentDirectory, {
    Map<String, String>? environment,
  }) async => _readSnapshot(agentDirectory, environment: environment);

  /// 写入时连续完成读取、合并与落盘，避免同一实例的并行保存复用过期快照。
  PiProviderConfigSnapshot _readSnapshot(
    String agentDirectory, {
    Map<String, String>? environment,
    Set<String> writing = const {},
  }) {
    final String root = agentDirectory.trim();
    if (root.isEmpty) return const PiProviderConfigSnapshot();
    final List<String> warnings = <String>[];

    final Map<String, dynamic> modelsDoc = _readJsonObject(
      modelsPathFor(root),
      label: modelsFileName,
      warnings: warnings,
      forWrite: writing.contains(modelsFileName),
    );
    final Map<String, dynamic> rawTop = <String, dynamic>{
      for (final MapEntry<String, dynamic> entry in modelsDoc.entries)
        if (entry.key != 'providers') entry.key: entry.value,
    };
    final Map<String, PiProviderEntry> providers = <String, PiProviderEntry>{};
    final Object? rawProviders = modelsDoc['providers'];
    if (modelsDoc.isNotEmpty && rawProviders is! Map) {
      if (writing.contains(modelsFileName)) {
        throw const FormatException('models.json 缺少有效的 providers 对象');
      }
      warnings.add('$modelsFileName 缺少有效的 providers 对象');
    } else if (rawProviders is Map) {
      for (final MapEntry<Object?, Object?> entry in rawProviders.entries) {
        final String id = '${entry.key}'.trim();
        if (id.isEmpty || entry.value is! Map) {
          final error = '$modelsFileName 中 "$id" 条目格式无效';
          if (writing.contains(modelsFileName)) throw FormatException(error);
          warnings.add(error);
          continue;
        }
        providers[id] = PiProviderEntry.fromJson(
          id,
          _toStringMap(entry.value as Map),
        );
      }
    }

    final Map<String, dynamic> authDoc = _readJsonObject(
      authPathFor(root),
      label: authFileName,
      warnings: warnings,
      forWrite: writing.contains(authFileName),
    );
    final Map<String, PiAuthEntry> auth = <String, PiAuthEntry>{};
    for (final MapEntry<String, dynamic> entry in authDoc.entries) {
      final String id = entry.key.trim();
      if (id.isEmpty || entry.value is! Map) {
        final error = '$authFileName 中 "$id" 条目格式无效';
        if (writing.contains(authFileName)) throw FormatException(error);
        warnings.add(error);
        continue;
      }
      final Map<String, dynamic> raw = _toStringMap(entry.value as Map);
      final PiAuthEntry parsed = PiAuthEntry.fromJson(raw);
      final bool validApiKey =
          parsed.isApiKey &&
          (raw['key'] == null || raw['key'] is String) &&
          (raw['env'] == null || raw['env'] is Map);
      final bool validOAuth =
          parsed.isOAuth &&
          raw['access'] is String &&
          raw['refresh'] is String &&
          raw['expires'] is num;
      if (!validApiKey && !validOAuth && parsed.type.isNotEmpty) {
        warnings.add('$authFileName 中 "$id" 条目缺少必要字段');
      }
      auth[id] = parsed;
    }

    final Map<String, dynamic> settingsDoc = _readJsonObject(
      settingsPathFor(root),
      label: settingsFileName,
      warnings: warnings,
      forWrite: writing.contains(settingsFileName),
    );
    final Map<String, String> env = environment ?? Platform.environment;
    final Map<String, String> detectedEnvVars = <String, String>{};
    for (final PiBuiltinProvider builtin in piBuiltinProviders.values) {
      for (final String envName in builtin.envVars) {
        final String val = env[envName]?.trim() ?? '';
        if (val.isNotEmpty) {
          detectedEnvVars[builtin.id] = envName;
          break;
        }
      }
    }
    return PiProviderConfigSnapshot(
      agentDirectory: root,
      providers: providers,
      auth: auth,
      settings: PiGlobalSettings.fromJson(settingsDoc),
      rawModelsTopLevel: rawTop,
      detectedEnvVars: detectedEnvVars,
      warnings: warnings,
    );
  }

  /// 保存单个供应商至 `models.json`；严格保留 `auth.json` 中的 `env` 与 `!command` / `$ENV` 语义。
  ///
  /// - `apiKey == null`：不改动现有凭据（`models.json` 与 `auth.json` 均保持原样）。
  /// - `apiKey == ''`：清空 `models.json.apiKey` 与 `auth.json` 的 `key`（保留 `env` 与 OAuth）。
  /// - `apiKey` 为 `$ENV`/`${ENV}`/`!command`：
  ///   - 若 `auth.json` 已有 `api_key` 条目，原地留在 `auth.json`（保留 `env` 与进程内缓存语义）；
  ///   - 否则写入 `models.json.apiKey`。
  /// - `apiKey` 为普通明文：写入 `auth.json`（保留已有 `env`）并清理 `models.json.apiKey`。
  Future<PiProviderConfigSnapshot> saveProvider(
    String agentDirectory,
    PiProviderEntry entry, {
    String? apiKey,
    bool deleteApiKey = false,
    bool createOnly = false,
  }) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      throw const FileSystemException('未找到 Pi 全局目录，无法保存 models.json');
    }
    final snapshot = _readSnapshot(
      root,
      writing: {
        modelsFileName,
        if (apiKey != null || deleteApiKey || createOnly) authFileName,
      },
    );
    final String id = entry.id.trim();
    if (id.isEmpty) throw ArgumentError('供应商 ID 不能为空');
    if (createOnly &&
        (snapshot.providers.containsKey(id) || snapshot.auth.containsKey(id))) {
      throw StateError('供应商 ID「$id」已存在，请返回列表编辑。');
    }

    final PiAuthEntry? existingAuth = snapshot.auth[id];
    final existingProvider = snapshot.providers[id];
    PiProviderEntry nextEntry = apiKey == null && existingProvider != null
        ? entry.copyWith(
            apiKey: existingProvider.apiKey,
            clearApiKey: existingProvider.apiKey == null,
          )
        : entry;
    bool updateAuth = false;
    PiAuthEntry? nextAuthEntry;
    bool removeAuth = deleteApiKey;

    if (apiKey != null) {
      final String trimmed = apiKey.trim();
      if (trimmed.isEmpty) {
        nextEntry = entry.copyWith(clearApiKey: true);
        if (existingAuth != null && existingAuth.isApiKey) {
          if (existingAuth.hasEnv) {
            nextAuthEntry = PiAuthEntry.apiKey(
              '',
              existingRaw: existingAuth.raw,
              removeKey: true,
            );
            updateAuth = true;
          } else {
            removeAuth = true;
          }
        }
      } else if (_isEnvRef(trimmed) || trimmed.startsWith('!')) {
        if (existingAuth != null && existingAuth.isApiKey) {
          // 保留在 auth.json：维持其 env 字段与进程级缓存语义。
          nextEntry = entry.copyWith(clearApiKey: true);
          nextAuthEntry = PiAuthEntry.apiKey(
            trimmed,
            existingRaw: existingAuth.raw,
          );
          updateAuth = true;
        } else {
          nextEntry = entry.copyWith(apiKey: trimmed);
        }
      } else {
        nextEntry = entry.copyWith(clearApiKey: true);
        nextAuthEntry = PiAuthEntry.apiKey(
          trimmed,
          existingRaw: (existingAuth != null && existingAuth.isApiKey)
              ? existingAuth.raw
              : null,
        );
        updateAuth = true;
      }
    }

    final Map<String, PiProviderEntry> nextProviders =
        Map<String, PiProviderEntry>.of(snapshot.providers);
    nextProviders[id] = nextEntry;

    final Map<String, dynamic> modelsDoc = <String, dynamic>{
      ...snapshot.rawModelsTopLevel,
      'providers': <String, dynamic>{
        for (final MapEntry<String, PiProviderEntry> item
            in nextProviders.entries)
          item.key: item.value.toJson(includeApiKey: true),
      },
    };
    _writeJsonAtomic(modelsPathFor(root), modelsDoc);

    final Map<String, PiAuthEntry> nextAuth = Map<String, PiAuthEntry>.of(
      snapshot.auth,
    );
    bool authChanged = false;
    if (updateAuth && nextAuthEntry != null) {
      nextAuth[id] = nextAuthEntry;
      authChanged = true;
    } else if (removeAuth) {
      if (existingAuth != null && existingAuth.isApiKey) {
        nextAuth.remove(id);
        authChanged = true;
      }
    }
    if (authChanged) {
      _writeJsonAtomic(authPathFor(root), <String, dynamic>{
        for (final MapEntry<String, PiAuthEntry> item in nextAuth.entries)
          item.key: item.value.toJson(),
      });
    }

    return PiProviderConfigSnapshot(
      agentDirectory: root,
      providers: nextProviders,
      auth: nextAuth,
      settings: snapshot.settings,
      rawModelsTopLevel: snapshot.rawModelsTopLevel,
      detectedEnvVars: snapshot.detectedEnvVars,
    );
  }

  /// 删除供应商；同步清除 `auth.json` 中该供应商的 `api_key`（保留 OAuth）。
  Future<PiProviderConfigSnapshot> deleteProvider(
    String agentDirectory,
    String providerId,
  ) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) return const PiProviderConfigSnapshot();
    final snapshot = _readSnapshot(
      root,
      writing: const {modelsFileName, authFileName, settingsFileName},
    );
    final Map<String, PiProviderEntry> nextProviders =
        Map<String, PiProviderEntry>.of(snapshot.providers)..remove(providerId);
    _writeJsonAtomic(modelsPathFor(root), <String, dynamic>{
      ...snapshot.rawModelsTopLevel,
      'providers': <String, dynamic>{
        for (final MapEntry<String, PiProviderEntry> item
            in nextProviders.entries)
          item.key: item.value.toJson(includeApiKey: true),
      },
    });
    final Map<String, PiAuthEntry> nextAuth = Map<String, PiAuthEntry>.of(
      snapshot.auth,
    );
    final PiAuthEntry? existing = nextAuth[providerId];
    if (existing != null && existing.isApiKey) {
      nextAuth.remove(providerId);
      _writeJsonAtomic(authPathFor(root), <String, dynamic>{
        for (final MapEntry<String, PiAuthEntry> item in nextAuth.entries)
          item.key: item.value.toJson(),
      });
    }
    PiGlobalSettings nextSettings = snapshot.settings;
    if (nextSettings.defaultProvider == providerId) {
      final PiProviderEntry? first = nextProviders.values
          .where((provider) => provider.models.isNotEmpty)
          .firstOrNull;
      nextSettings = nextSettings.copyWith(
        defaultProvider: first?.id ?? '',
        defaultModel: first?.models.first.id ?? '',
      );
      _writeJsonAtomic(settingsPathFor(root), nextSettings.toJson());
    }
    return PiProviderConfigSnapshot(
      agentDirectory: root,
      providers: nextProviders,
      auth: nextAuth,
      settings: nextSettings,
      rawModelsTopLevel: snapshot.rawModelsTopLevel,
      detectedEnvVars: snapshot.detectedEnvVars,
    );
  }

  /// 仅更新 `auth.json` 中的凭据（保留其余条目与 OAuth 令牌）。
  Future<void> saveAuthEntry(
    String agentDirectory,
    String providerId,
    PiAuthEntry entry,
  ) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      throw const FileSystemException('未找到 Pi 全局目录，无法保存 auth.json');
    }
    final snapshot = _readSnapshot(root, writing: const {authFileName});
    final Map<String, PiAuthEntry> nextAuth = Map<String, PiAuthEntry>.of(
      snapshot.auth,
    )..[providerId] = entry;
    _writeJsonAtomic(authPathFor(root), <String, dynamic>{
      for (final MapEntry<String, PiAuthEntry> item in nextAuth.entries)
        item.key: item.value.toJson(),
    });
  }

  /// 写入 `settings.json` 中的默认供应商、默认模型（及可选默认思考档位），保留其他 Pi 设置。
  Future<PiProviderConfigSnapshot> setDefaultModel(
    String agentDirectory, {
    required String providerId,
    required String modelId,
    String? thinkingLevel,
  }) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      throw const FileSystemException('未找到 Pi 全局目录，无法保存 settings.json');
    }
    final snapshot = _readSnapshot(root, writing: const {settingsFileName});
    final PiGlobalSettings nextSettings = snapshot.settings.copyWith(
      defaultProvider: providerId.trim(),
      defaultModel: modelId.trim(),
      defaultThinkingLevel: thinkingLevel?.trim(),
    );
    _writeJsonAtomic(settingsPathFor(root), nextSettings.toJson());
    return PiProviderConfigSnapshot(
      agentDirectory: root,
      providers: snapshot.providers,
      auth: snapshot.auth,
      settings: nextSettings,
      rawModelsTopLevel: snapshot.rawModelsTopLevel,
      detectedEnvVars: snapshot.detectedEnvVars,
    );
  }

  /// 写入 `settings.json` 中的 `compaction` 配置，保留 `modelOverrides` 与其他 Pi 设置。
  Future<PiProviderConfigSnapshot> saveCompactionSettings(
    String agentDirectory,
    PiCompactionSettings compaction,
  ) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      throw const FileSystemException('未找到 Pi 全局目录，无法保存 settings.json');
    }
    final snapshot = _readSnapshot(root, writing: const {settingsFileName});
    final PiGlobalSettings nextSettings = snapshot.settings.copyWith(
      compaction: compaction,
    );
    _writeJsonAtomic(settingsPathFor(root), nextSettings.toJson());
    return PiProviderConfigSnapshot(
      agentDirectory: root,
      providers: snapshot.providers,
      auth: snapshot.auth,
      settings: nextSettings,
      rawModelsTopLevel: snapshot.rawModelsTopLevel,
      detectedEnvVars: snapshot.detectedEnvVars,
    );
  }

  /// 合并导入 Pi `models.json` 格式对象；保留本机已有 `apiKey`/`auth.json`。
  Future<({PiProviderConfigSnapshot snapshot, int added, int merged})>
  importModelsJson(String agentDirectory, Map<String, dynamic> json) async {
    final String root = agentDirectory.trim();
    if (root.isEmpty) {
      throw const FileSystemException('未找到 Pi 全局目录，无法导入 models.json');
    }
    final current = _readSnapshot(root, writing: const {modelsFileName});
    final Map<String, PiProviderEntry> nextProviders =
        Map<String, PiProviderEntry>.of(current.providers);
    int added = 0;
    int merged = 0;
    final Object? rawProviders = json['providers'];
    if (rawProviders is! Map) {
      throw const FormatException('请选择包含 providers 的 Pi models.json 文件');
    }
    for (final item in rawProviders.entries) {
      final id = '${item.key}'.trim();
      if (id.isEmpty || item.value is! Map) {
        throw FormatException('供应商 "$id" 格式无效');
      }
      final incoming = PiProviderEntry.fromJson(
        id,
        _toStringMap(item.value as Map),
      );
      final existing = nextProviders[id];
      if (existing != null) {
        nextProviders[id] = incoming.copyWith(apiKey: existing.apiKey);
        merged++;
      } else {
        nextProviders[id] = incoming;
        added++;
      }
    }
    _writeJsonAtomic(modelsPathFor(root), <String, dynamic>{
      ...current.rawModelsTopLevel,
      'providers': <String, dynamic>{
        for (final MapEntry<String, PiProviderEntry> entry
            in nextProviders.entries)
          entry.key: entry.value.toJson(includeApiKey: true),
      },
    });
    return (
      snapshot: PiProviderConfigSnapshot(
        agentDirectory: root,
        providers: nextProviders,
        auth: current.auth,
        settings: current.settings,
        rawModelsTopLevel: current.rawModelsTopLevel,
      ),
      added: added,
      merged: merged,
    );
  }

  static Map<String, dynamic> _readJsonObject(
    String path, {
    required String label,
    required List<String> warnings,
    required bool forWrite,
  }) {
    final File file = File(path);
    try {
      if (!file.existsSync()) return <String, dynamic>{};
      final String raw = utf8.decode(file.readAsBytesSync());
      final Object? decoded = jsonDecode(_stripJsonComments(raw));
      if (decoded is Map) return _toStringMap(decoded);
      throw const FormatException('根节点不是 JSON 对象');
    } on FileSystemException catch (error) {
      if (forWrite) rethrow;
      warnings.add('读取 $label 失败：${error.message}');
    } on FormatException catch (error) {
      if (forWrite) throw FormatException('请先修复 $label：${error.message}');
      warnings.add('$label 不是合法 JSON：${error.message}');
    }
    return <String, dynamic>{};
  }

  static void _writeJsonAtomic(String path, Map<String, dynamic> data) {
    final File target = File(path);
    target.parent.createSync(recursive: true);
    final temp = File(
      '$path.$pid.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    final encoded = '${const JsonEncoder.withIndent('  ').convert(data)}\n';
    try {
      temp.writeAsStringSync(encoded, encoding: utf8, flush: true);
      temp.renameSync(target.path);
    } finally {
      if (temp.existsSync()) temp.deleteSync();
    }
  }

  /// 剥离 JSONC `//` 与 `/* */` 注释（保留字符串字面量内的斜杠）。
  static String _stripJsonComments(String source) {
    final StringBuffer out = StringBuffer();
    bool inString = false;
    bool escaped = false;
    for (int i = 0; i < source.length; i++) {
      final String ch = source[i];
      if (inString) {
        out.write(ch);
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
        out.write(ch);
        continue;
      }
      if (ch == '/' && i + 1 < source.length) {
        final String next = source[i + 1];
        if (next == '/') {
          i += 2;
          while (i < source.length && source[i] != '\n') {
            i++;
          }
          if (i < source.length) out.write('\n');
          continue;
        }
        if (next == '*') {
          i += 2;
          while (i + 1 < source.length &&
              !(source[i] == '*' && source[i + 1] == '/')) {
            i++;
          }
          i++;
          continue;
        }
      }
      out.write(ch);
    }
    return out.toString();
  }

  static String _join(String base, String name) =>
      '$base${Platform.isWindows ? '\\' : '/'}$name';
}

Map<String, dynamic> _toStringMap(Map<Object?, Object?> raw) =>
    <String, dynamic>{
      for (final MapEntry<Object?, Object?> entry in raw.entries)
        '${entry.key}': entry.value,
    };
