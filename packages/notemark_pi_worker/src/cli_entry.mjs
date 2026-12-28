import { setupCli } from '../node_modules/@earendil-works/pi-coding-agent/dist/cli/setup.js';
import { main } from '../node_modules/@earendil-works/pi-coding-agent/dist/main.js';

/**
 * 以官方 Pi CLI 入口运行当前进程。
 *
 * `setupCli()` 会修改进程标题、环境变量并配置全局 HTTP dispatcher，
 * 因此必须在函数内按需调用，不能放到模块顶层，避免影响 worker 模式。
 */
export async function runPiCli(arguments_) {
  setupCli();
  await main(arguments_);
}
