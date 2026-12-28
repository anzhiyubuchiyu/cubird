// 把 Pi worker 与 Pi CLI 合打成随程序发布的单一可执行文件。
//
// 产物是一个 exe，内部同时包含 Node 运行时、worker/CLI 双入口 bundle、codemode 的
// 运行时资源、photon 图片缩放 wasm 与 Pi CLI 的运行静态资源；由 `NOTEMARK_PI_CLI_MODE=1`
// 切换到官方 Pi CLI 模式，共用同一份 Node 运行时与依赖代码。
// 流程：esbuild 打成自包含 ESM bundle（另出一份脚本沙箱入口）→ 打包 Pi CLI 静态资源清单
// → 异或混淆 → 作为 SEA 资源注入 Node 运行时。
//
// codemode 需要两份额外资源：QuickJS 的 wasm 与脚本沙箱的 worker 入口。两者都由
// `import.meta.url` 定位，而 SEA 里的 bundle 会还原到临时目录执行，因此启动器必须把
// 这个目录布置成可解析的形态：worker.mjs 旁边放 worker.js，并在
// node_modules/quickjs-wasi 下放 wasm。
//
// 图片缩放用的 photon 是 CommonJS 包，wasm 由 `__dirname` 拼接定位。bundle 是 ESM，
// 因此产物前缀要补出 `__dirname`，启动器也要把 photon 的 wasm 还原到 worker.mjs 旁边。
//
// 用法：node scripts/build-sea.mjs <输出 exe> [--node <运行时 node.exe>]
import { build } from 'esbuild';
import { inject } from 'postject';
import { spawnSync } from 'node:child_process';
import { mkdtemp, readFile, readdir, rm, writeFile, copyFile, mkdir } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const packageRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const workerPackage = JSON.parse(await readFile(join(packageRoot, 'package.json'), 'utf8'));
const expectedVersion = workerPackage.dependencies?.['@earendil-works/pi-coding-agent'];
if (!expectedVersion) {
  throw new Error('package.json 缺少 @earendil-works/pi-coding-agent 依赖。');
}

// photon 是 pi-coding-agent 的传递依赖，从它自身位置解析，不依赖安装器的扁平提升。
const piEntryPath = fileURLToPath(import.meta.resolve('@earendil-works/pi-coding-agent'));
let piPackageDir = dirname(piEntryPath);
while (piPackageDir !== dirname(piPackageDir) && !existsSync(join(piPackageDir, 'package.json'))) {
  piPackageDir = dirname(piPackageDir);
}
const piPackageJsonPath = join(piPackageDir, 'package.json');
if (!existsSync(piPackageJsonPath)) {
  throw new Error(`找不到 @earendil-works/pi-coding-agent 的 package.json（入口：${piEntryPath}）。`);
}
const piPackage = JSON.parse(await readFile(piPackageJsonPath, 'utf8'));
if (piPackage.version !== expectedVersion) {
  throw new Error(`Pi 运行时版本不一致：安装为 ${piPackage.version}，package.json 期望 ${expectedVersion}。`);
}
const piRequire = createRequire(import.meta.resolve('@earendil-works/pi-coding-agent'));

const ASSET_NAME = 'worker.mjs';
// codemode 的脚本沙箱入口。名字由 pi-codemode 决定：默认取与主模块同目录的
// `worker.js`（`new URL('./worker.js', import.meta.url)`），因此必须叫这个。
const CODEMODE_WORKER_ASSET = 'worker.js';
const QUICKJS_ASSET = 'quickjs.wasm';
// 图片缩放的 wasm。photon 以 `__dirname` 拼接这个文件名，因此必须与 worker.mjs 同目录。
const PHOTON_ASSET = 'photon_rs_bg.wasm';
// Pi CLI 运行静态资源清单（相对路径 -> base64）。
const PI_ASSETS_NAME = 'pi-assets.json';
const ASSET_KEY = 'notemark-pi-worker';
const SENTINEL = 'NODE_SEA_FUSE_fce680ab2cc467b6e072b8b5df1996b2';

const args = process.argv.slice(2);
const output = args[0];
if (!output) {
  throw new Error('用法：node scripts/build-sea.mjs <输出 exe> [--node <运行时 node.exe>]');
}
const nodeFlag = args.indexOf('--node');
const nodeRuntime = nodeFlag === -1 ? process.execPath : args[nodeFlag + 1];

/**
 * 与 scripts/bundle.mjs 共用的 ESM 产物前缀。
 *
 * `require` 供依赖里的 CommonJS 模块动态加载；`__filename` 与 `__dirname` 供按自身
 * 位置定位随包资源的模块（photon 的 wasm）使用。
 */
const esmBanner = [
  "import { createRequire as __notemarkCreateRequire } from 'node:module';",
  "import { fileURLToPath as __notemarkFileUrlToPath } from 'node:url';",
  "import { dirname as __notemarkDirname } from 'node:path';",
  'const require = __notemarkCreateRequire(import.meta.url);',
  'const __filename = __notemarkFileUrlToPath(import.meta.url);',
  'const __dirname = __notemarkDirname(__filename);',
].join('\n');

/** 混淆一个资源：把字节与固定密钥异或，挡住直接按文本阅读。 */
function mask(bytes) {
  const masked = Buffer.alloc(bytes.length);
  for (let index = 0; index < bytes.length; index += 1) {
    masked[index] = bytes[index] ^ ASSET_KEY.charCodeAt(index % ASSET_KEY.length);
  }
  return masked;
}

/** 收集 Pi CLI 运行所需的静态资源，键为包内相对 POSIX 路径，值为 base64。 */
async function collectPiAssets() {
  const manifest = {
    'package.json': Buffer.from(
      JSON.stringify({
        name: piPackage.name,
        version: piPackage.version,
        type: 'module',
        piConfig: piPackage.piConfig ?? { configDir: '.pi' },
      }),
      'utf8',
    ).toString('base64'),
  };

  async function addFile(relativePath) {
    const absolute = join(piPackageDir, relativePath);
    if (!existsSync(absolute)) { return; }
    manifest[relativePath.replaceAll('\\', '/')] = (await readFile(absolute)).toString('base64');
  }

  async function addDir(relativeDir, predicate) {
    const absoluteDir = join(piPackageDir, relativeDir);
    if (!existsSync(absoluteDir)) { return; }
    for (const entry of await readdir(absoluteDir, { withFileTypes: true })) {
      if (!entry.isFile()) { continue; }
      if (predicate && !predicate(entry.name)) { continue; }
      await addFile(join(relativeDir, entry.name));
    }
  }

  await addDir('dist/modes/interactive/theme', (name) => name.endsWith('.json'));
  await addDir('dist/modes/interactive/assets', (name) => name.endsWith('.png'));
  for (const name of ['template.html', 'template.css', 'template.js']) {
    await addFile(join('dist/core/export-html', name));
  }
  await addDir('dist/core/export-html/vendor', (name) => name.endsWith('.js'));
  return Buffer.from(JSON.stringify(manifest), 'utf8');
}

const workDir = await mkdtemp(join(tmpdir(), 'notemark-sea-'));
const bundlePath = join(workDir, 'worker.bundle.mjs');
const codemodeWorkerPath = join(workDir, 'worker.bundle.js');
const obfuscatedPath = join(workDir, 'worker.asset.mjs');
const obfuscatedCodemodeWorkerPath = join(workDir, 'worker.asset.js');
const obfuscatedQuickjsPath = join(workDir, 'quickjs.asset.wasm');
const obfuscatedPhotonPath = join(workDir, 'photon.asset.wasm');
const obfuscatedPiAssetsPath = join(workDir, 'pi-assets.asset.json');
const seaConfigPath = join(workDir, 'sea-config.json');
const blobPath = join(workDir, 'worker-payload.blob');
const stagedExe = join(workDir, 'worker.staged.exe');

try {
  // 1. 打成自包含 ESM bundle。依赖链里有 CommonJS 模块使用动态 require，
  //    ESM 产物需要显式提供 require；这一步也把 worker 与 CLI 的公共依赖合并压缩。
  await build({
    entryPoints: [join(packageRoot, 'src/sea_entry.mjs')],
    bundle: true,
    minify: true,
    platform: 'node',
    format: 'esm',
    target: 'node22',
    outfile: bundlePath,
    legalComments: 'none',
    sourcemap: false,
    banner: { js: esmBanner },
  });

  // 2. 单独打一份 codemode 的脚本沙箱入口。它以 worker thread 方式加载，
  //    不能与主 bundle 共用一个文件；打成自包含后放到主 bundle 旁边、命名为
  //    `worker.js` 即可被 `new URL('./worker.js', import.meta.url)` 解析到。
  //    该子路径只导出 `import` 条件，因此用 import.meta.resolve 定位。
  await build({
    entryPoints: [fileURLToPath(import.meta.resolve('@earendil-works/pi-codemode/worker'))],
    bundle: true,
    minify: true,
    platform: 'node',
    format: 'esm',
    target: 'node22',
    outfile: codemodeWorkerPath,
    legalComments: 'none',
    sourcemap: false,
    banner: { js: esmBanner },
  });

  // 3. 异或混淆。它挡住资源被直接提取后按文本阅读，配套启动器在启动时还原。
  await writeFile(obfuscatedPath, mask(await readFile(bundlePath)));
  await writeFile(obfuscatedCodemodeWorkerPath, mask(await readFile(codemodeWorkerPath)));
  await writeFile(
    obfuscatedQuickjsPath,
    mask(await readFile(createRequire(import.meta.url).resolve('quickjs-wasi/quickjs.wasm'))),
  );
  await writeFile(
    obfuscatedPhotonPath,
    mask(await readFile(piRequire.resolve('@silvia-odwyer/photon-node/photon_rs_bg.wasm'))),
  );
  await writeFile(obfuscatedPiAssetsPath, mask(await collectPiAssets()));

  // 4. 生成 SEA 预备 blob：CommonJS 启动器负责还原，bundle 与资源作为只读资产嵌入。
  await writeFile(
    seaConfigPath,
    JSON.stringify({
      main: join(packageRoot, 'scripts/sea-boot.cjs'),
      output: blobPath,
      disableExperimentalSEAWarning: true,
      useSnapshot: false,
      useCodeCache: false,
      assets: {
        [ASSET_NAME]: obfuscatedPath,
        [CODEMODE_WORKER_ASSET]: obfuscatedCodemodeWorkerPath,
        [QUICKJS_ASSET]: obfuscatedQuickjsPath,
        [PHOTON_ASSET]: obfuscatedPhotonPath,
        [PI_ASSETS_NAME]: obfuscatedPiAssetsPath,
      },
    }),
    'utf8',
  );

  const sea = spawnSync(nodeRuntime, [`--experimental-sea-config=${seaConfigPath}`], {
    stdio: 'inherit',
  });
  if (sea.status !== 0) {
    throw new Error(`生成 SEA blob 失败（退出码 ${sea.status}）。`);
  }

  // 5. 以 Node 运行时为基底注入 blob，得到单一可执行文件。
  await copyFile(nodeRuntime, stagedExe);
  await inject(stagedExe, 'NODE_SEA_BLOB', await readFile(blobPath), {
    sentinelFuse: SENTINEL,
  });

  await mkdir(resolve(output, '..'), { recursive: true });
  await copyFile(stagedExe, output);
  console.log(`Pi worker/CLI 单文件已生成：${output}（${piPackage.version}）`);
} finally {
  await rm(workDir, { recursive: true, force: true });
}
