/**
 * 组装随应用分发的轻量 Pi CLI 启动器目录。
 *
 * Pi CLI 运行时与 Node 均已合入 `notemark_pi_worker(.exe)` 的 SEA；本目录仅包含
 * `pi.exe`（轻量启动器）与 `pi.cmd`（供 cmd / where 查找）。不生成 `pi.ps1`，
 * 避免 PowerShell 优先命中脚本文件或受 ExecutionPolicy 拦截；PowerShell 会直接
 * 解析到 `pi.exe`。
 *
 * 用法：node scripts/build-pi-cli.mjs <输出目录> [--worker <notemark_pi_worker.exe>] [--dart <dart>]
 */
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { dirname, join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const packageRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const workerPackage = JSON.parse(readFileSync(join(packageRoot, 'package.json'), 'utf8'));
const expectedVersion = workerPackage.dependencies?.['@earendil-works/pi-coding-agent'];
if (!expectedVersion) {
  throw new Error('package.json 缺少 @earendil-works/pi-coding-agent 依赖。');
}

const packageDir = join(packageRoot, 'node_modules', '@earendil-works', 'pi-coding-agent');
if (!existsSync(packageDir)) {
  throw new Error(`找不到 Pi CLI 包：${packageDir}`);
}
const cliPackage = JSON.parse(readFileSync(join(packageDir, 'package.json'), 'utf8'));
if (cliPackage.version !== expectedVersion) {
  throw new Error(`Pi CLI 版本不一致：CLI ${cliPackage.version}，期望 ${expectedVersion}。`);
}

let output = join(packageRoot, 'dist', 'notemark_pi_cli');
let workerPath = '';

/** 优先使用 Flutter 自带的 dart.exe；否则让 Windows shell 解析 dart.bat。 */
function resolveDart() {
  if (process.env.DART) { return process.env.DART; }
  if (process.platform !== 'win32') { return 'dart'; }
  const located = spawnSync('where', ['dart.bat'], { encoding: 'utf8' }).stdout?.trim().split(/\r?\n/)[0];
  if (located) {
    const executable = join(dirname(located), 'cache', 'dart-sdk', 'bin', 'dart.exe');
    if (existsSync(executable)) { return executable; }
  }
  return 'dart.bat';
}

let dartCommand = resolveDart();
for (let index = 2; index < process.argv.length; index += 1) {
  const value = process.argv[index];
  if (value === '--worker') { workerPath = process.argv[++index]; continue; }
  if (value === '--dart') { dartCommand = process.argv[++index]; continue; }
  if (!value.startsWith('--')) { output = value; }
}
output = resolve(output);

/** 按 `pi_launcher.dart` 的同一顺序查找配套 worker。 */
function resolveWorker() {
  if (workerPath) {
    const resolved = resolve(workerPath);
    if (!existsSync(resolved)) {
      throw new Error(`找不到指定的 Pi worker 可执行文件：${resolved}`);
    }
    return resolved;
  }
  const exeName = process.platform === 'win32' ? 'notemark_pi_worker.exe' : 'notemark_pi_worker';
  const candidates = [
    join(output, exeName),
    join(output, '..', 'notemark_pi_worker', exeName),
    join(output, '..', exeName),
  ];
  return candidates.find((candidate) => existsSync(candidate)) ?? '';
}

function buildLauncher() {
  rmSync(output, { recursive: true, force: true });
  mkdirSync(output, { recursive: true });

  const launcher = join(packageRoot, 'scripts', 'pi_launcher.dart');
  const exeName = process.platform === 'win32' ? 'pi.exe' : 'pi';
  const compiled = spawnSync(dartCommand, ['compile', 'exe', launcher, '-o', join(output, exeName)], {
    cwd: packageRoot,
    stdio: 'inherit',
    shell: process.platform === 'win32' && dartCommand.toLowerCase().endsWith('.bat'),
  });
  if (compiled.error || compiled.status !== 0) {
    throw new Error(`pi.exe 启动器编译失败（${compiled.error?.message || `退出码 ${compiled.status}`}）。`);
  }

  if (process.platform === 'win32') {
    writeFileSync(join(output, 'pi.cmd'), [
      '@echo off',
      'setlocal',
      '"%~dp0pi.exe" %*',
      'exit /b %ERRORLEVEL%',
      '',
    ].join('\r\n'), 'utf8');
  }
}

/** 构造隔离了 PI_CODING_AGENT_DIR 的子进程环境，并仅保留目标 CLI 目录的 PATH 测试入口。 */
function buildSmokeEnv(agentDir, pathOnly) {
  const env = { ...process.env, PI_CODING_AGENT_DIR: agentDir };
  if (pathOnly) {
    for (const key of Object.keys(env)) {
      if (key.toUpperCase() === 'PATH') {
        delete env[key];
      }
    }
    env.PATH = process.platform === 'win32'
      ? `${output};${process.env.SystemRoot || 'C:\\Windows'}\\System32`
      : `${output}:/usr/bin:/bin`;
  }
  return env;
}

function assertOk(result, label) {
  if (result.error || result.status !== 0) {
    throw new Error(`${label} 失败（退出码 ${result.status ?? '无'}）：${result.error?.message || result.stderr || result.stdout}`);
  }
}

/** 用临时配置目录做完整冒烟，不读取开发机的 ~/.pi 配置。 */
function smokeTest() {
  const worker = resolveWorker();
  if (!worker) {
    throw new Error(`找不到配套的 notemark_pi_worker，请先运行 build-sea.mjs 或通过 --worker 指定路径。`);
  }

  const agentDir = mkdtempSync(join(tmpdir(), 'notemark-pi-cli-'));
  const piExe = join(output, process.platform === 'win32' ? 'pi.exe' : 'pi');
  const env = buildSmokeEnv(agentDir, false);
  try {
    const startMs = Date.now();
    const version = spawnSync(piExe, ['--version'], {
      cwd: output, encoding: 'utf8', env, timeout: 30_000,
    });
    const elapsedMs = Date.now() - startMs;
    assertOk(version, 'pi.exe --version');
    if (version.stdout.trim() !== expectedVersion) {
      throw new Error(`pi.exe --version 输出 ${version.stdout.trim()}，期望 ${expectedVersion}。`);
    }
    console.log(`  pi.exe --version = ${version.stdout.trim()}（${elapsedMs} ms）`);

    const help = spawnSync(piExe, ['--help'], {
      cwd: output, encoding: 'utf8', env, timeout: 30_000,
    });
    assertOk(help, 'pi.exe --help');

    const rpc = spawnSync(piExe, ['--mode', 'rpc', '--no-session'], {
      cwd: output,
      input: '{"type":"get_state"}\n',
      encoding: 'utf8',
      env,
      timeout: 30_000,
    });
    assertOk(rpc, 'pi.exe --mode rpc --no-session');
    const rpcLine = (rpc.stdout || '').split(/\r?\n/).find((line) => line.includes('"get_state"'));
    if (!rpcLine || !rpcLine.includes('"success":true')) {
      throw new Error(`pi.exe RPC get_state 响应异常：${rpc.stdout}\n${rpc.stderr}`);
    }

    writeFileSync(
      join(agentDir, 'models.json'),
      JSON.stringify({
        providers: {
          'smoke-local': {
            baseUrl: 'http://127.0.0.1:9999/v1',
            api: 'openai-completions',
            apiKey: 'dummy',
            models: [{ id: 'smoke-demo-model', name: 'Smoke Demo Model' }],
          },
        },
      }),
      'utf8',
    );
    const listModels = spawnSync(piExe, ['--list-models'], {
      cwd: output, encoding: 'utf8', env, timeout: 30_000,
    });
    assertOk(listModels, 'pi.exe --list-models');
    if (!listModels.stdout.includes('smoke-demo-model')) {
      throw new Error(`pi.exe --list-models 未读取到测试 models.json：${listModels.stdout}`);
    }

    if (process.platform === 'win32') {
      const pathEnv = buildSmokeEnv(agentDir, true);
      const cmdVersion = spawnSync('cmd.exe', ['/d', '/c', `"${join(output, 'pi.cmd')}" --version`], {
        cwd: output, encoding: 'utf8', env: pathEnv, windowsVerbatimArguments: true, timeout: 30_000,
      });
      assertOk(cmdVersion, 'pi.cmd --version');
      if (cmdVersion.stdout.trim() !== expectedVersion) {
        throw new Error(`pi.cmd --version 输出 ${cmdVersion.stdout.trim()}，期望 ${expectedVersion}。`);
      }

      const wherePi = spawnSync('where.exe', ['pi'], {
        cwd: output, encoding: 'utf8', env: pathEnv, timeout: 15_000,
      });
      assertOk(wherePi, 'where pi');
      if (!wherePi.stdout.toLowerCase().includes(output.toLowerCase())) {
        throw new Error(`where pi 未命中 ${output}：${wherePi.stdout}`);
      }

      const directSpawn = spawnSync('pi', ['--version'], {
        cwd: output, encoding: 'utf8', env: pathEnv, shell: false, timeout: 30_000,
      });
      assertOk(directSpawn, 'spawnSync("pi", shell:false)');
      if (directSpawn.stdout.trim() !== expectedVersion) {
        throw new Error(`spawnSync("pi") 输出 ${directSpawn.stdout.trim()}，期望 ${expectedVersion}。`);
      }

      const locatedPwsh = spawnSync('where.exe', ['pwsh.exe'], { encoding: 'utf8' }).stdout?.trim().split(/\r?\n/)[0];
      const psExe = locatedPwsh && existsSync(locatedPwsh)
        ? locatedPwsh
        : join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe');
      const psVersion = spawnSync(psExe, ['-NoProfile', '-Command', '& pi --version'], {
        cwd: output, encoding: 'utf8', env: pathEnv, timeout: 30_000,
      });
      assertOk(psVersion, 'PowerShell pi --version');
      if (psVersion.stdout.trim() !== expectedVersion) {
        throw new Error(`PowerShell pi --version 输出 ${psVersion.stdout.trim()}，期望 ${expectedVersion}。`);
      }
    }
  } finally {
    rmSync(agentDir, { recursive: true, force: true });
  }
}

buildLauncher();
smokeTest();
console.log(`Pi CLI 启动器已生成：${output}（${expectedVersion}）`);
