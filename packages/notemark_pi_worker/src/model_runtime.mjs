/**
 * Cubird Pi 运行时使用的模型与凭据装配。
 *
 * 优先直接读取 Pi 全局 `models.json` 与 `auth.json`（由宿主下发路径），
 * 完整保留原生 compat、headers、samplingParams、cost、modelOverrides 与 OAuth 刷新。
 * 未提供文件路径或测试内联配置时回退到内存注册与宿主凭据回调。
 */

import { stat } from 'node:fs/promises';
import { ModelRuntime } from '@earendil-works/pi-coding-agent';
import { providerFor } from './protocols.mjs';

/**
 * 内存凭据存储：仅在未提供 `authPath`（纯内存测试/临时请求）时回退宿主回调。
 */
class HostCredentialStore {
  constructor(resolve) {
    this.resolve = resolve;
  }

  async read(providerId, options) {
    const key = await this.resolve(providerId, options?.signal);
    return key ? { type: 'api_key', key, providerId } : undefined;
  }

  async list() {
    return [];
  }

  async modify(_providerId, fn) {
    return fn(undefined);
  }

  async delete() { /* worker 不保存凭据，无需删除动作。 */ }
}

async function fileSignature(path) {
  if (!path) return '';
  try {
    const info = await stat(path, { bigint: true });
    return `${info.mtimeNs}:${info.ctimeNs}:${info.size}`;
  } catch {
    return 'missing';
  }
}

async function sourceSignature(modelsPath, authPath) {
  const revisions = await Promise.all([fileSignature(modelsPath), fileSignature(authPath)]);
  return JSON.stringify([modelsPath, authPath, ...revisions]);
}

/** 只返回聊天模型的公开能力，供设置页选取模型和宿主组装消息使用。 */
export async function chatModelsFor({ providerId, modelId, modelsPath }) {
  if (!providerId) throw new Error('缺少供应商 ID。');
  const runtime = await ModelRuntime.create({
    modelsPath: modelsPath || null,
    credentials: new HostCredentialStore(async () => undefined),
    refreshOnCreate: false,
    allowModelNetwork: false,
  });
  try {
    if (runtime.getError()) throw new Error(runtime.getError());
    const models = modelId
      ? [runtime.getModel(providerId, modelId)].filter(Boolean)
      : runtime.getModels(providerId);
    return models.map(({ id, name, api, input, reasoning, thinkingLevelMap, contextWindow, maxTokens }) =>
      ({ id, name, api, input, reasoning, thinkingLevelMap, contextWindow, maxTokens }));
  } finally {
    await runtime.dispose();
  }
}

const ANTHROPIC_VERSION = '2023-06-01';

function normalizeCatalogBaseUrl(baseUrl, api) {
  let value = String(baseUrl || '').trim();
  while (value.endsWith('/')) value = value.slice(0, -1);
  const stripSuffix = (text, suffix) => (text.endsWith(suffix) ? text.slice(0, -suffix.length) : text);
  if (api === 'anthropic-messages') {
    return stripSuffix(stripSuffix(value, '/messages'), '/v1');
  }
  if (api === 'openai-responses' || api === 'openai-codex-responses') {
    return stripSuffix(value, '/responses');
  }
  return stripSuffix(value, '/chat/completions');
}

function parseRemoteModelIds(body) {
  let decoded;
  try {
    decoded = JSON.parse(body);
  } catch {
    throw new Error('供应商返回的模型列表无法解析。');
  }
  const rawList = Array.isArray(decoded)
    ? decoded
    : (decoded && typeof decoded === 'object' ? (decoded.data ?? decoded.models) : undefined);
  if (!Array.isArray(rawList)) {
    throw new Error('供应商返回的模型列表格式无法识别。');
  }
  const models = [];
  const seen = new Set();
  for (const item of rawList) {
    let id = '';
    if (typeof item === 'string') {
      id = item.trim();
    } else if (item && typeof item === 'object') {
      for (const key of ['id', 'name', 'model']) {
        if (typeof item[key] === 'string' && item[key].trim()) {
          id = item[key].trim();
          break;
        }
      }
    }
    if (!id || seen.has(id)) continue;
    seen.add(id);
    models.push(id);
  }
  return models;
}

function hasHeader(headers, targetLower) {
  return Object.keys(headers).some(key => key.toLowerCase() === targetLower);
}

/**
 * 通过 Pi 原生 `ModelRuntime` 解析凭据（`auth.json`、`models.json`、`env`、`$ENV`、`!command`、`headers` 与 OAuth），
 * 再向兼容端点请求远程模型清单，避免宿主侧另写一套密钥解析逻辑。
 *
 * 传入字符串 `apiKey` 表示表单里的未保存覆盖值（`''` 表示显式无密钥；非空仍交由 Pi 统一解析 `$ENV`/`!command`）。
 * 省略或传 `null` 时直接使用 `auth.json` → `models.json` → 环境变量优先级。
 */
export async function remoteModelsFor({
  providerId,
  api,
  baseUrl,
  apiKey,
  modelsPath,
  authPath,
  timeoutMs = 20000,
}) {
  const hasOverride = typeof apiKey === 'string';
  const trimmedOverride = hasOverride ? apiKey.trim() : '';
  const trimmedProvider = String(providerId || '').trim();
  const resolvedModelsPath = typeof modelsPath === 'string' && modelsPath.trim() ? modelsPath.trim() : null;
  const resolvedAuthPath = typeof authPath === 'string' && authPath.trim() ? authPath.trim() : undefined;

  const runtime = await ModelRuntime.create({
    ...(resolvedAuthPath && !hasOverride
      ? { authPath: resolvedAuthPath }
      : { credentials: new HostCredentialStore(async () => undefined) }),
    modelsPath: hasOverride ? null : resolvedModelsPath,
    allowModelNetwork: false,
    refreshOnCreate: false,
  });

  let effectiveApi = String(api || '').trim();
  let effectiveBase = String(baseUrl || '').trim();
  let resolvedKey = '';
  let resolvedHeaders = {};
  try {
    if (!hasOverride && runtime.getError()) throw new Error(runtime.getError());
    if (trimmedProvider) {
      const firstModel = runtime.getModels(trimmedProvider)[0];
      if (!effectiveApi && firstModel?.api) effectiveApi = firstModel.api;
      if (!effectiveBase && firstModel?.baseUrl) effectiveBase = firstModel.baseUrl;
    }
    if (!effectiveApi) effectiveApi = 'openai-completions';
    const base = normalizeCatalogBaseUrl(effectiveBase, effectiveApi);
    if (!base) throw new Error('请先填写有效的服务地址。');
    const url = effectiveApi === 'anthropic-messages' ? `${base}/v1/models` : `${base}/models`;
    let parsedUrl;
    try {
      parsedUrl = new URL(url);
    } catch {
      throw new Error('请先填写有效的服务地址。');
    }

    if (hasOverride) {
      if (trimmedOverride) {
        const probeId = '__notemark_remote_models_probe__';
        runtime.registerProvider(probeId, {
          baseUrl: base,
          api: effectiveApi,
          apiKey: trimmedOverride,
          models: [{
            id: '__probe__',
            name: '__probe__',
            api: effectiveApi,
            provider: probeId,
            baseUrl: base,
            reasoning: false,
            input: ['text'],
            cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
            contextWindow: 128000,
            maxTokens: 16384,
          }],
        });
        const auth = await runtime.getAuth(probeId);
        resolvedKey = String(auth?.auth?.apiKey || '').trim();
        if (!resolvedKey) {
          throw new Error('API Key 无法解析，请检查环境变量或命令引用。');
        }
      }
    } else if (trimmedProvider && runtime.getProvider(trimmedProvider)) {
      const auth = await runtime.getAuth(trimmedProvider);
      if (auth?.auth?.apiKey) resolvedKey = String(auth.auth.apiKey).trim();
      if (auth?.auth?.headers && typeof auth.auth.headers === 'object') {
        resolvedHeaders = { ...auth.auth.headers };
      }
    }

    const headers = { ...resolvedHeaders };
    if (!hasHeader(headers, 'accept')) headers.Accept = 'application/json';
    if (effectiveApi === 'anthropic-messages') {
      if (!hasHeader(headers, 'anthropic-version')) {
        headers['anthropic-version'] = ANTHROPIC_VERSION;
      }
      if (resolvedKey && !hasHeader(headers, 'x-api-key') && !hasHeader(headers, 'authorization')) {
        headers['x-api-key'] = resolvedKey;
      }
    } else if (resolvedKey && !hasHeader(headers, 'authorization')) {
      headers.Authorization = `Bearer ${resolvedKey}`;
    }

    let response;
    try {
      response = await fetch(parsedUrl, {
        headers,
        signal: AbortSignal.timeout(Math.max(1000, Number(timeoutMs) || 20000)),
      });
    } catch (error) {
      if (error?.name === 'TimeoutError' || error?.name === 'AbortError') {
        throw new Error('获取模型列表超时，请检查服务地址与网络。');
      }
      throw new Error(`获取模型列表失败：${error instanceof Error ? error.message : String(error)}`);
    }

    if (response.status === 401 || response.status === 403) {
      throw new Error(`认证失败（HTTP ${response.status}），请检查 API Key。`);
    }
    if (response.status === 404) {
      throw new Error('该供应商没有模型列表接口（HTTP 404），请手动填写模型名。');
    }
    if (!response.ok) {
      throw new Error(`获取模型列表失败（HTTP ${response.status}）。`);
    }
    const models = parseRemoteModelIds(await response.text());
    if (models.length === 0) {
      throw new Error('供应商返回的模型列表为空。');
    }
    return models;
  } finally {
    await runtime.dispose();
  }
}

/**
 * 一个会话独立的模型运行时。
 *
 * `modelsPath` / `authPath` 指向 Pi 全局文件且内容变更时自动重建 `ModelRuntime`，
 * 确保 Cubird UI 或 Pi CLI 修改后的配置在下一轮即时生效。
 */
export class SessionModelRuntime {
  constructor(resolveCredential) {
    this.credentials = new HostCredentialStore(resolveCredential);
    this.runtime = undefined;
    this.sourceSignature = '';
    this.modelsPath = undefined;
    this.authPath = undefined;
  }

  async isCurrent({ modelsPath, authPath }) {
    return this.sourceSignature === await sourceSignature(modelsPath, authPath);
  }

  async ready(options = {}) {
    const modelsPath = typeof options.modelsPath === 'string' && options.modelsPath.trim()
      ? options.modelsPath.trim()
      : undefined;
    const authPath = typeof options.authPath === 'string' && options.authPath.trim()
      ? options.authPath.trim()
      : undefined;
    const nextSig = await sourceSignature(modelsPath, authPath);
    if (!this.runtime || this.sourceSignature !== nextSig) {
      await this.dispose();
      this.modelsPath = modelsPath;
      this.authPath = authPath;
      this.runtime = await ModelRuntime.create({
        ...(authPath ? { authPath } : { credentials: this.credentials }),
        modelsPath: modelsPath ?? null,
        allowModelNetwork: false,
        refreshOnCreate: false,
      });
      this.sourceSignature = nextSig;
    }
    return this.runtime;
  }

  /** 解析或注册本次运行使用的 Pi 模型。 */
  async apply(config, request, options = {}) {
    const runtime = await this.ready(options);
    const modelId = String(request.model || config.model || '').trim();
    if (!modelId) { throw new Error('缺少模型标识。'); }

    // 优先使用 Pi models.json / 内置目录中的原生模型定义（不覆写用户 compat 等字段），
    // 且允许只传 providerId + modelId 而无需宿主额外传 protocol（含仅在 auth.json 登录的内置供应商）。
    if (this.modelsPath || this.authPath) {
      const rawProvider = String(config.providerId || '').trim();
      const candidateProviders = rawProvider === 'chatgpt'
        ? ['openai-codex', 'chatgpt']
        : rawProvider
          ? [rawProvider]
          : [];
      for (const candidate of candidateProviders) {
        const native = runtime.getModel(candidate, modelId);
        if (native) return native;
      }
    }

    const { api, providerId, baseUrl } = providerFor(config);
    if (this.modelsPath || this.authPath) {
      const native = runtime.getModel(providerId, modelId);
      if (native) return native;
    }

    const model = {
      id: modelId,
      name: modelId,
      api,
      provider: providerId,
      baseUrl,
      reasoning: config.reasoningEnabled !== false,
      thinkingLevelMap: { xhigh: 'xhigh', max: 'max' },
      input: ['text', 'image'],
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
      contextWindow: Math.max(1, Number(config.contextBudget || 128000)),
      maxTokens: Math.max(1, Number(request.maxTokens || config.maxTokens || 8192)),
      ...(api === 'openai-completions'
        ? {
          compat: {
            maxTokensField: 'max_tokens',
            supportsDeveloperRole: false,
            supportsThinkingTokenBudget: true,
            thinkingTokenBudgetField: 'thinking_token_budget',
          },
        }
        : {}),
    };
    runtime.registerProvider(providerId, {
      name: config.providerName || 'Cubird',
      baseUrl,
      api,
      models: [model],
    });
    const registered = runtime.getModel(providerId, modelId);
    return registered ? { ...registered, maxTokens: model.maxTokens, contextWindow: model.contextWindow } : model;
  }

  async dispose() {
    const retiring = this.runtime;
    this.runtime = undefined;
    this.sourceSignature = '';
    await retiring?.dispose();
  }
}
