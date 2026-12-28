// Cubird Pi worker / CLI 共用的 SEA 启动器。
//
// 随程序发布的 worker 是单一可执行文件：Node 运行时、worker/CLI 双入口 bundle、
// codemode 与图片缩放资源以及 Pi CLI 的静态资源（package.json、主题、HTML 导出模板、
// 交互图片）都收在同一个 exe 内。启动时通过 `NOTEMARK_PI_CLI_MODE=1` 选择进入
// 官方 Pi CLI 模式，否则进入 worker stdio IPC 模式；标志读取后立即删除，避免泄漏
// 给子进程。
//
// SEA 的内置入口只能是 CommonJS，而 worker/CLI 及其依赖链是 ESM（依赖里用到了
// import.meta.url 解析相对资源，CJS 化会让这些路径失效）。因此这里做两件事：
//   1. 从 SEA 资源取出混淆过的 bundle 与静态资源，还原到当前进程私有的临时目录；
//   2. 把同一目录布置成依赖链能解析的形态——worker.js 与 worker.mjs 并列，
//      node_modules/quickjs-wasi/quickjs.wasm 位于其下，photon 的 wasm 与 worker.mjs
//      同目录，Pi CLI 的 package.json 与 dist/ 静态资源按官方包结构还原——再按真实
//      文件路径动态 import。
// 使用目录而不是 data: URL，是因为 data: URL 会让 import.meta.url 指向一段内联文本，
// 依赖链里的相对资源与包解析都会失败。
const { getAsset } = require('node:sea');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const ASSET_NAME = 'worker.mjs';
// codemode 的脚本沙箱入口。名字由 pi-codemode 决定：默认取与主模块同目录的
// `worker.js`（`new URL('./worker.js', import.meta.url)`），因此启动器必须还原成这个名字。
const CODEMODE_WORKER_ASSET = 'worker.js';
const QUICKJS_ASSET = 'quickjs.wasm';
// 图片缩放的 wasm。photon 以 `__dirname` 拼接这个文件名，因此必须与 worker.mjs 同目录。
const PHOTON_ASSET = 'photon_rs_bg.wasm';
// Pi CLI 运行所需静态资源清单（相对路径 -> base64）。
const PI_ASSETS_NAME = 'pi-assets.json';
const ASSET_KEY = 'notemark-pi-worker';

const isCliMode = process.env.NOTEMARK_PI_CLI_MODE === '1';
delete process.env.NOTEMARK_PI_CLI_MODE;
globalThis.__NOTEMARK_PI_CLI_MODE = isCliMode;

/** 取一个资源并还原异或混淆；资源缺失时返回 undefined。 */
function readAsset(name) {
  let encoded;
  try {
    encoded = getAsset(name);
  } catch {
    return undefined;
  }
  const bytes = Buffer.from(encoded);
  const keyLength = ASSET_KEY.length;
  for (let index = 0; index < bytes.length; index += 1) {
    bytes[index] ^= ASSET_KEY.charCodeAt(index % keyLength);
  }
  return bytes;
}

/**
 * 把嵌入的资源还原成运行目录，返回主 bundle 的路径。
 *
 * 目录按依赖链的解析规则布置：
 *   <dir>/worker.mjs                         双入口主 bundle
 *   <dir>/worker.js                          脚本沙箱入口（与主 bundle 同目录）
 *   <dir>/photon_rs_bg.wasm                  图片缩放 wasm（与主 bundle 同目录）
 *   <dir>/package.json                       Pi CLI 包元数据（含版本号）
 *   <dir>/dist/...                           Pi CLI 主题、导出模板与交互素材
 *   <dir>/node_modules/quickjs-wasi/         wasm 及其 package.json
 */
function materialize() {
  const dir = path.join(os.tmpdir(), `notemark-pi-${process.pid}-${Date.now()}`);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });

  const targets = [];
  const write = (relative, bytes) => {
    const target = path.join(dir, relative);
    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, bytes, { mode: 0o600 });
    bytes.fill(0);
    targets.push(target);
  };

  write(ASSET_NAME, readAsset(ASSET_NAME));
  write(CODEMODE_WORKER_ASSET, readAsset(CODEMODE_WORKER_ASSET));
  write(PHOTON_ASSET, readAsset(PHOTON_ASSET));
  write(path.join('node_modules', 'quickjs-wasi', QUICKJS_ASSET), readAsset(QUICKJS_ASSET));
  // 显式 exports 让 `quickjs-wasi/quickjs.wasm` 这个子路径可解析。
  write(
    path.join('node_modules', 'quickjs-wasi', 'package.json'),
    Buffer.from(
      JSON.stringify({
        name: 'quickjs-wasi',
        version: '0.0.0-embedded',
        exports: { './quickjs.wasm': './quickjs.wasm' },
      }),
    ),
  );

  const piAssetsBytes = readAsset(PI_ASSETS_NAME);
  if (piAssetsBytes) {
    const manifest = JSON.parse(piAssetsBytes.toString('utf8'));
    piAssetsBytes.fill(0);
    for (const [relativePath, base64] of Object.entries(manifest)) {
      const normalized = path.normalize(relativePath);
      if (path.isAbsolute(normalized) || normalized.startsWith('..')) {
        continue;
      }
      write(normalized, Buffer.from(base64, 'base64'));
    }
  }

  // 进程退出后不再需要这些明文；异常退出时由系统清理临时目录。
  process.on('exit', () => {
    for (const target of targets) {
      try {
        fs.unlinkSync(target);
      } catch {
        // 清理失败不影响已经结束的运行。
      }
    }
    try {
      fs.rmSync(dir, { recursive: true, force: true });
    } catch {
      // 同上：残留文件由系统清理。
    }
  });
  return path.join(dir, ASSET_NAME);
}

import(pathToFileURL(materialize()).href).catch((error) => {
  process.stderr.write(`${isCliMode ? 'pi boot failed' : 'worker boot failed'}: ${error && error.message}\n`);
  process.exit(1);
});

