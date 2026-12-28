import { loadConfig } from './config.mjs';
import { Journal } from './journal.mjs';
import { startGateway } from './gateway.mjs';
import { RunnerService } from './service.mjs';
import { SillyTavernWorker } from './st-worker.mjs';

function writeLog(entry) {
  process.stdout.write(`${JSON.stringify(entry)}\n`);
}

async function run() {
  let config;
  try {
    config = loadConfig();
  } catch (error) {
    process.stderr.write(
      `configuration_error: ${error instanceof Error ? error.message : 'invalid'}\n`,
    );
    process.exitCode = 1;
    return;
  }

  const journal = new Journal({ directory: config.journalDirectory });
  try {
    await journal.init();
  } catch (error) {
    process.stderr.write(
      `runner_start_failed: ${error?.code ?? 'journal_init_failed'}\n`,
    );
    process.exitCode = 1;
    return;
  }

  const worker = new SillyTavernWorker({
    baseUrl: config.baseUrl,
    channel: config.browserChannel,
    headless: config.browserHeadless,
    connectTimeoutMs: config.connectTimeoutMs,
    generationTimeoutMs: config.generationTimeoutMs,
    persistTimeoutMs: config.persistTimeoutMs,
  });
  try {
    await worker.start();
  } catch (error) {
    await worker.stop();
    process.stderr.write(
      `runner_start_failed: ${error?.reason ?? 'worker_start_failed'}\n`,
    );
    process.exitCode = 1;
    return;
  }

  const service = new RunnerService({
    journal,
    worker,
    onLog: writeLog,
  });
  let gateway;
  try {
    gateway = await startGateway({
      host: config.host,
      port: config.port,
      token: config.token,
      journal,
      onJobQueued: () => service.notifyJobQueued(),
      onInternalError: () => writeLog({ event: 'internal_error' }),
    });
  } catch (error) {
    await worker.stop();
    process.stderr.write(
      `runner_start_failed: ${error?.code ?? 'gateway_start_failed'}\n`,
    );
    process.exitCode = 1;
    return;
  }

  service.start();
  writeLog({ event: 'runner_started', host: gateway.host, port: gateway.port });

  let closing = false;
  const shutdown = async (signal) => {
    if (closing) return;
    closing = true;
    writeLog({ event: 'runner_stopping', signal });
    await gateway.close().catch(() => undefined);
    await service.stop().catch(() => undefined);
    await worker.stop();
  };
  process.once('SIGINT', () => void shutdown('SIGINT'));
  process.once('SIGTERM', () => void shutdown('SIGTERM'));
}

await run();
