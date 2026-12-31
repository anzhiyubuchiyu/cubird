import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { chatModelsFor, remoteModelsFor, SessionModelRuntime } from '../src/model_runtime.mjs';
import { scenario } from './fixtures/session_scenario.mjs';

test('Pi 聊天目录读取内置模型和本地覆盖，只返回公开的模型参数', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'notemark-catalog-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const modelsPath = join(dir, 'models.json');
  const providerId = 'anthropic';
  const modelId = 'claude-sonnet-4-6';
  await writeFile(modelsPath, JSON.stringify({
    providers: {
      anthropic: {
        modelOverrides: { [modelId]: { contextWindow: 64000, headers: { 'X-Private': 'test' } } },
      },
    },
  }), 'utf8');
  const catalog = await chatModelsFor({ providerId, modelsPath });
  const model = catalog.find(item => item.id === modelId);
  assert.equal(model.contextWindow, 64000);
  assert.ok(model.input.includes('image'));
  assert.equal(model.reasoning, true);
  assert.ok(!('headers' in model));
  assert.deepEqual(await chatModelsFor({ providerId, modelsPath, modelId }), [model]);
});

test('会话复用时重新读取 Pi 供应商请求头，未修改配置时沿用会话', async t => {
  const { payload, run, requests, host } = await scenario(t);
  payload.config.providerId = 'gateway';
  payload.modelsPath = join(payload.agentDir, 'models.json');
  payload.authPath = join(payload.agentDir, 'auth.json');
  await writeFile(payload.authPath, JSON.stringify({
    gateway: { type: 'api_key', key: 'local-test' },
  }), 'utf8');
  const gateway = {
    api: 'openai-completions',
    baseUrl: payload.config.baseUrl,
    models: [{ id: 'fixture' }],
    headers: { 'X-Profile': 'first' },
  };
  const save = () => writeFile(payload.modelsPath, JSON.stringify({ providers: { gateway } }), 'utf8');
  await save();
  await run('第一轮');
  const runtime = host.conversations.get(payload.conversationId);
  const first = runtime.session;
  await run('第二轮');
  assert.equal(runtime.session, first);
  gateway.headers['X-Profile'] = 'updated';
  await save();
  await run('第三轮');
  assert.deepEqual(requests.map(request => request.headers['x-profile']), ['first', 'first', 'updated']);
});

test('SessionModelRuntime 直接读取 models.json 与 auth.json 并保留原生 compat', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'notemark-model-runtime-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const modelsPath = join(dir, 'models.json');
  const authPath = join(dir, 'auth.json');
  await writeFile(modelsPath, JSON.stringify({
    providers: {
      'my-gw': {
        name: 'My GW',
        baseUrl: 'https://gw.example.test/v1',
        api: 'openai-completions',
        compat: { supportsDeveloperRole: true, maxTokensField: 'max_completion_tokens' },
        models: [
          {
            id: 'custom-r1',
            name: 'Custom R1',
            reasoning: true,
            input: ['text'],
            contextWindow: 64000,
            maxTokens: 4096,
          },
        ],
      },
    },
  }), 'utf8');
  await writeFile(authPath, JSON.stringify({
    'my-gw': { type: 'api_key', key: 'sk-from-auth-json' },
  }), 'utf8');

  const runtime = new SessionModelRuntime(async () => 'should-not-override');
  const model = await runtime.apply(
    { providerId: 'my-gw', model: 'custom-r1' },
    { model: 'custom-r1' },
    { modelsPath, authPath },
  );
  assert.equal(model.provider, 'my-gw');
  assert.equal(model.id, 'custom-r1');
  assert.equal(model.contextWindow, 64000);
  assert.equal(model.maxTokens, 4096);
  assert.equal(model.compat?.supportsDeveloperRole, true);
  assert.equal(model.compat?.maxTokensField, 'max_completion_tokens');
  const auth = await runtime.runtime.getAuth('my-gw');
  assert.equal(auth?.auth?.apiKey, 'sk-from-auth-json');
  assert.equal(auth?.source, 'stored credential');
  await runtime.dispose();
});

test('remoteModelsFor 通过 Pi 原生解析环境变量、命令密钥、请求头与覆盖值', async t => {
  const dir = await mkdtemp(join(tmpdir(), 'notemark-remote-models-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const requests = [];
  let nextStatus = 200;
  let nextBody = JSON.stringify({ data: [{ id: 'm-1' }, { id: 'm-2' }, { id: 'm-1' }] });
  const server = createServer((req, res) => {
    requests.push({ url: req.url, headers: req.headers });
    res.statusCode = nextStatus;
    res.setHeader('Content-Type', 'application/json');
    res.end(nextBody);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const address = server.address();
  const baseUrl = `http://127.0.0.1:${address.port}/v1`;

  const prevKey = process.env.NOTEMARK_TEST_MODELS_KEY;
  const prevTenant = process.env.NOTEMARK_TEST_MODELS_TENANT;
  process.env.NOTEMARK_TEST_MODELS_KEY = 'env-secret-123';
  process.env.NOTEMARK_TEST_MODELS_TENANT = 'tenant-alpha';
  t.after(() => {
    if (prevKey === undefined) delete process.env.NOTEMARK_TEST_MODELS_KEY;
    else process.env.NOTEMARK_TEST_MODELS_KEY = prevKey;
    if (prevTenant === undefined) delete process.env.NOTEMARK_TEST_MODELS_TENANT;
    else process.env.NOTEMARK_TEST_MODELS_TENANT = prevTenant;
  });

  const modelsPath = join(dir, 'models.json');
  const authPath = join(dir, 'auth.json');
  await writeFile(modelsPath, JSON.stringify({
    providers: {
      'env-gw': {
        baseUrl,
        api: 'openai-completions',
        apiKey: '${NOTEMARK_TEST_MODELS_KEY}',
        headers: { 'X-Tenant': 'NOTEMARK_TEST_MODELS_TENANT_FALLBACK', 'X-Env': '${NOTEMARK_TEST_MODELS_TENANT}' },
        models: [{ id: 'seed' }],
      },
      'cmd-gw': {
        baseUrl,
        api: 'openai-completions',
        models: [{ id: 'seed' }],
      },
      'anthropic-gw': {
        baseUrl,
        api: 'anthropic-messages',
        apiKey: '$NOTEMARK_TEST_MODELS_KEY',
        models: [{ id: 'seed' }],
      },
    },
  }), 'utf8');
  await writeFile(authPath, JSON.stringify({
    'cmd-gw': {
      type: 'api_key',
      key: `!node -e "process.stdout.write('cmd-secret-456')"`,
    },
  }), 'utf8');

  const envModels = await remoteModelsFor({ providerId: 'env-gw', modelsPath, authPath });
  assert.deepEqual(envModels, ['m-1', 'm-2']);
  assert.equal(requests.at(-1).url, '/v1/models');
  assert.equal(requests.at(-1).headers.authorization, 'Bearer env-secret-123');
  assert.equal(requests.at(-1).headers['x-env'], 'tenant-alpha');

  const cmdModels = await remoteModelsFor({ providerId: 'cmd-gw', modelsPath, authPath });
  assert.deepEqual(cmdModels, ['m-1', 'm-2']);
  assert.equal(requests.at(-1).headers.authorization, 'Bearer cmd-secret-456');

  const anthropicModels = await remoteModelsFor({ providerId: 'anthropic-gw', modelsPath, authPath });
  assert.deepEqual(anthropicModels, ['m-1', 'm-2']);
  assert.equal(requests.at(-1).url, '/v1/models');
  assert.equal(requests.at(-1).headers['x-api-key'], 'env-secret-123');
  assert.equal(requests.at(-1).headers['anthropic-version'], '2023-06-01');

  await remoteModelsFor({
    providerId: 'env-gw',
    api: 'openai-completions',
    baseUrl,
    apiKey: '$NOTEMARK_TEST_MODELS_KEY',
    modelsPath,
    authPath,
  });
  assert.equal(requests.at(-1).headers.authorization, 'Bearer env-secret-123');

  await remoteModelsFor({
    providerId: 'env-gw',
    api: 'openai-completions',
    baseUrl,
    apiKey: `!node -e "process.stdout.write('override-cmd-789')"`,
    modelsPath,
    authPath,
  });
  assert.equal(requests.at(-1).headers.authorization, 'Bearer override-cmd-789');

  await remoteModelsFor({
    providerId: 'env-gw',
    api: 'openai-completions',
    baseUrl,
    apiKey: '',
    modelsPath,
    authPath,
  });
  assert.equal(requests.at(-1).headers.authorization, undefined);

  nextStatus = 401;
  nextBody = JSON.stringify({ error: { message: 'unauthorized' } });
  await assert.rejects(
    () => remoteModelsFor({ providerId: 'cmd-gw', modelsPath, authPath }),
    err => {
      assert.match(err.message, /401/);
      assert.ok(!err.message.includes('cmd-secret-456'));
      return true;
    },
  );

  nextStatus = 404;
  await assert.rejects(
    () => remoteModelsFor({ providerId: 'cmd-gw', modelsPath, authPath }),
    /404/,
  );

  nextStatus = 200;
  nextBody = JSON.stringify({ data: [] });
  await assert.rejects(
    () => remoteModelsFor({ providerId: 'cmd-gw', modelsPath, authPath }),
    /为空/,
  );

  const badModelsPath = join(dir, 'bad-models.json');
  await writeFile(badModelsPath, '{not json', 'utf8');
  await assert.rejects(
    () => remoteModelsFor({ providerId: 'cmd-gw', modelsPath: badModelsPath, authPath }),
    /JSON|parse|models/i,
  );
});
