import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import fsp from 'node:fs/promises';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

import { chromium } from 'playwright';

import { startMockOpenAi } from './mock-openai.mjs';

const sleep = (milliseconds) =>
  new Promise((resolve) => setTimeout(resolve, milliseconds));

async function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const address = server.address();
      const port = typeof address === 'object' && address ? address.port : null;
      server.close(() => {
        if (typeof port === 'number') resolve(port);
        else reject(new Error('could not reserve a local port'));
      });
    });
  });
}

async function waitFor(check, timeoutMs, label) {
  const deadline = Date.now() + timeoutMs;
  let lastError = null;
  while (Date.now() < deadline) {
    try {
      const result = await check();
      if (result) return result;
    } catch (error) {
      lastError = error;
    }
    await sleep(250);
  }
  const suffix = lastError instanceof Error ? `: ${lastError.message}` : '';
  throw new Error(`${label} timed out${suffix}`);
}

async function terminate(child) {
  if (!child || child.exitCode !== null) return;
  if (process.platform === 'win32') {
    spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F'], {
      stdio: 'ignore',
      windowsHide: true,
    });
    await Promise.race([once(child, 'exit'), sleep(5000)]).catch(
      () => undefined,
    );
    return;
  }
  child.kill('SIGTERM');
  await Promise.race([once(child, 'exit'), sleep(5000)]).catch(() => undefined);
  if (child.exitCode === null) child.kill('SIGKILL');
}

/**
 * Starts an isolated SillyTavern 1.19.0 data root on a temporary port with a
 * deterministic OpenAI-compatible mock. It creates one synthetic character and
 * lets ST itself create and persist the greeting chat through its normal UI.
 *
 * Requires a local SillyTavern checkout with node_modules and a Chromium
 * channel (Chrome by default). No real account, chat, API key or server is
 * touched; all generated state lives in a unique temporary directory.
 */
export async function startIsolatedSt({
  sourceDir = process.env.STGO_ST_SOURCE,
  channel = process.env.STGO_BROWSER_CHANNEL || 'chrome',
  startupTimeoutMs = 120000,
  replyParts,
} = {}) {
  if (typeof sourceDir !== 'string' || sourceDir.length === 0) {
    throw new Error('STGO_ST_SOURCE must point at an isolated ST checkout');
  }
  const root = await fsp.mkdtemp(path.join(os.tmpdir(), 'stgo-cloud-fixture-'));
  const dataRoot = path.join(root, 'data');
  const configPath = path.join(root, 'config.yaml');
  const mock = await startMockOpenAi({ replyParts });
  const port = await freePort();
  const baseUrl = `http://127.0.0.1:${port}/`;
  let child = null;
  let setupBrowser = null;
  try {
    await fsp.copyFile(
      path.join(sourceDir, 'default', 'config.yaml'),
      configPath,
    );
    child = spawn(
      process.execPath,
      [
        'server.js',
        '--configPath',
        configPath,
        '--dataRoot',
        dataRoot,
        '--port',
        String(port),
        '--listen',
        'false',
        '--browserLaunchEnabled',
        'false',
        '--enableServerPlugins',
        'false',
      ],
      {
        cwd: sourceDir,
        env: { ...process.env, NODE_ENV: 'production' },
        stdio: 'ignore',
        windowsHide: true,
      },
    );
    child.once('error', () => undefined);
    const settingsPath = path.join(dataRoot, 'default-user', 'settings.json');
    await waitFor(
      async () => {
        if (child.exitCode !== null) {
          throw new Error('fixture SillyTavern exited during startup');
        }
        const [page, settingsExists] = await Promise.all([
          fetch(baseUrl).then((response) => response.ok).catch(() => false),
          fsp
            .access(settingsPath)
            .then(() => true)
            .catch(() => false),
        ]);
        return page && settingsExists;
      },
      startupTimeoutMs,
      'fixture SillyTavern startup',
    );
    const settings = JSON.parse(await fsp.readFile(settingsPath, 'utf8'));
    settings.firstRun = false;
    settings.username = 'STGoFixture';
    settings.main_api = 'openai';
    settings.oai_settings = {
      ...settings.oai_settings,
      chat_completion_source: 'custom',
      custom_url: mock.baseUrl,
      custom_model: 'stgo-fixture-model',
      stream_openai: true,
    };
    settings.power_user = {
      ...settings.power_user,
      auto_connect: false,
      auto_load_chat: false,
      continue_on_send: false,
      auto_continue: { ...settings.power_user?.auto_continue, enabled: false },
    };
    const pendingSettings = `${settingsPath}.stgo.tmp`;
    await fsp.writeFile(pendingSettings, JSON.stringify(settings, null, 4));
    await fsp.rename(pendingSettings, settingsPath);

    setupBrowser = await chromium.launch({
      channel,
      headless: true,
    });
    const context = await setupBrowser.newContext({
      viewport: { width: 1280, height: 900 },
      locale: 'en-US',
    });
    const page = await context.newPage();
    await page.goto(baseUrl, {
      waitUntil: 'domcontentloaded',
      timeout: startupTimeoutMs,
    });
    await page.waitForFunction(
      () => {
        const st = window.SillyTavern?.getContext?.();
        return (
          Boolean(st) &&
          Array.isArray(st.characters) &&
          st.characters.length > 0 &&
          typeof st.mainApi === 'string' &&
          st.mainApi.length > 0 &&
          Boolean(document.querySelector('#send_textarea'))
        );
      },
      null,
      { timeout: startupTimeoutMs },
    );
    const headers = await page.evaluate(() =>
      window.SillyTavern.getContext().getRequestHeaders(),
    );
    const createResponse = await context.request.post(
      new URL('api/characters/create', baseUrl).toString(),
      {
        headers,
        data: {
          ch_name: 'STGo Fixture',
          description: 'Synthetic character for isolated ST-Go tests.',
          first_mes: 'Synthetic greeting.',
          file_name: 'stgo_fixture',
        },
        timeout: 30000,
      },
    );
    if (!createResponse.ok()) {
      throw new Error(
        `fixture character creation failed (${createResponse.status()})`,
      );
    }
    const avatar = (await createResponse.text()).trim();
    if (!/^[A-Za-z0-9][A-Za-z0-9 ._-]{0,198}\.png$/u.test(avatar)) {
      throw new Error('fixture character returned an unexpected avatar');
    }
    await page.reload({
      waitUntil: 'domcontentloaded',
      timeout: startupTimeoutMs,
    });
    await page.waitForFunction(
      (wanted) => {
        const st = window.SillyTavern?.getContext?.();
        return (
          Boolean(st) &&
          Array.isArray(st.characters) &&
          st.characters.some(
            (character) => character && character.avatar === wanted,
          ) &&
          Boolean(document.querySelector('#send_textarea'))
        );
      },
      avatar,
      { timeout: startupTimeoutMs },
    );
    const characterIndex = await page.evaluate((wanted) => {
      const st = window.SillyTavern.getContext();
      return st.characters.findIndex(
        (character) => character && character.avatar === wanted,
      );
    }, avatar);
    if (characterIndex < 0) throw new Error('fixture character not found');
    await page.evaluate(async (index) => {
      await window.SillyTavern.getContext().selectCharacterById(index);
    }, characterIndex);
    await page.waitForFunction(
      () => {
        const st = window.SillyTavern.getContext();
        const id =
          typeof st.getCurrentChatId === 'function'
            ? st.getCurrentChatId()
            : null;
        return typeof id === 'string' && id.length > 0;
      },
      null,
      { timeout: startupTimeoutMs },
    );
    const chat = await page.evaluate(() =>
      window.SillyTavern.getContext().getCurrentChatId(),
    );
    const persistedMessages = await waitFor(
      async () => {
        const requestHeaders = await page.evaluate(() =>
          window.SillyTavern.getContext().getRequestHeaders(),
        );
        const response = await context.request.post(
          new URL('api/chats/get', baseUrl).toString(),
          {
            headers: requestHeaders,
            data: { avatar_url: avatar, file_name: chat },
            timeout: 15000,
          },
        );
        if (!response.ok()) return null;
        const list = await response.json();
        if (!Array.isArray(list)) return null;
        const messages = list.filter(
          (message) =>
            message && typeof message === 'object' && 'is_user' in message,
        );
        return messages.length >= 1 ? messages : null;
      },
      30000,
      'fixture greeting persistence',
    );
    await setupBrowser.close();
    setupBrowser = null;
    const chatFile = path.join(
      dataRoot,
      'default-user',
      'chats',
      path.parse(avatar).name,
      `${chat}.jsonl`,
    );
    return {
      baseUrl,
      avatar,
      chat,
      chatFile,
      baselineCount: persistedMessages.length,
      mock,
      dataRoot,
      root,
      async readMessages() {
        const raw = await fsp.readFile(chatFile, 'utf8');
        return raw
          .split('\n')
          .filter((line) => line.trim().length > 0)
          .map((line) => JSON.parse(line))
          .filter(
            (message) =>
              message &&
              typeof message === 'object' &&
              typeof message.is_user === 'boolean',
          );
      },
      async stop() {
        await setupBrowser?.close().catch(() => undefined);
        setupBrowser = null;
        await terminate(child);
        child = null;
        await mock.close().catch(() => undefined);
        await fsp.rm(root, {
          recursive: true,
          force: true,
          maxRetries: 6,
          retryDelay: 200,
        });
      },
    };
  } catch (error) {
    await setupBrowser?.close().catch(() => undefined);
    await terminate(child);
    await mock.close().catch(() => undefined);
    await fsp.rm(root, {
      recursive: true,
      force: true,
      maxRetries: 6,
      retryDelay: 200,
    });
    throw error;
  }
}
