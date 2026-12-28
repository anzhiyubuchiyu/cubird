import { runPiCli } from './cli_entry.mjs';
import { createWorkerTransport } from './worker.mjs';

const cliMode =
  globalThis.__NOTEMARK_PI_CLI_MODE === true ||
  process.env.NOTEMARK_PI_CLI_MODE === '1';
delete globalThis.__NOTEMARK_PI_CLI_MODE;
delete process.env.NOTEMARK_PI_CLI_MODE;

if (cliMode) {
  runPiCli(process.argv.slice(2)).catch((error) => {
    process.stderr.write(`${error?.stack || error?.message || error}\n`);
    process.exit(1);
  });
} else {
  createWorkerTransport(process.stdin, process.stdout, {
    exitOnStdinClose: true,
  });
}
