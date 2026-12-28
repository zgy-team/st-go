import { chromium } from 'playwright';

import { WorkerBlockedError, WorkerUnknownError } from './errors.mjs';

const sleep = (milliseconds) =>
  new Promise((resolve) => setTimeout(resolve, milliseconds));

/**
 * Drives an isolated SillyTavern instance through its ordinary same-origin UI
 * (native character selection, composer, Send button and native Generate).
 * It does not call a model endpoint or rewrite prompts on ST's behalf.
 *
 * S1 scope: one browser, one page, one serialized job at a time, OpenAI-
 * compatible main API, no login flow. A missing connection is established by
 * pressing ST's own OpenAI connect button; any failure before Send is
 * `blocked`, while any failure after the click attempt is `unknown`.
 */
export class SillyTavernWorker {
  constructor({
    baseUrl,
    channel = 'chrome',
    headless = true,
    connectTimeoutMs = 60000,
    generationTimeoutMs = 120000,
    persistTimeoutMs = 20000,
    viewport = { width: 1280, height: 900 },
  }) {
    let parsed;
    try {
      parsed = new URL(baseUrl);
    } catch {
      throw new TypeError('ST base URL is invalid');
    }
    if (
      !['http:', 'https:'].includes(parsed.protocol) ||
      parsed.username ||
      parsed.password
    ) {
      throw new TypeError('ST base URL must be http(s) without credentials');
    }
    if (!parsed.pathname.endsWith('/')) parsed.pathname += '/';
    this.baseUrl = parsed.toString();
    this.channel = channel;
    this.headless = headless;
    this.connectTimeoutMs = connectTimeoutMs;
    this.generationTimeoutMs = generationTimeoutMs;
    this.persistTimeoutMs = persistTimeoutMs;
    this.viewport = viewport;
    this.browser = null;
    this.context = null;
    this.page = null;
  }

  async start() {
    if (this.page) return;
    let browser;
    try {
      browser = await chromium.launch({
        channel: this.channel,
        headless: this.headless,
      });
      const context = await browser.newContext({
        viewport: this.viewport,
        locale: 'en-US',
      });
      const page = await context.newPage();
      page.setDefaultTimeout(Math.min(this.connectTimeoutMs, 15000));
      await page.goto(this.baseUrl, {
        waitUntil: 'domcontentloaded',
        timeout: this.connectTimeoutMs,
      });
      try {
        await page.waitForFunction(
          () => {
            const context = window.SillyTavern?.getContext?.();
            const loader = document.querySelector('#loader');
            const loaderReady =
              !loader ||
              loader.hidden ||
              getComputedStyle(loader).display === 'none' ||
              getComputedStyle(loader).visibility === 'hidden';
            return (
              Boolean(context) &&
              Array.isArray(context.characters) &&
              context.characters.length > 0 &&
              typeof context.mainApi === 'string' &&
              context.mainApi.length > 0 &&
              Boolean(document.querySelector('#send_textarea')) &&
              loaderReady
            );
          },
          null,
          { timeout: this.connectTimeoutMs },
        );
      } catch {
        throw new WorkerBlockedError('st_login_required_or_not_ready');
      }
      this.browser = browser;
      this.context = context;
      this.page = page;
    } catch (error) {
      await browser?.close().catch(() => undefined);
      if (error instanceof WorkerBlockedError) throw error;
      throw new WorkerBlockedError('st_browser_start_failed');
    }
  }

  async stop() {
    const browser = this.browser;
    this.browser = null;
    this.context = null;
    this.page = null;
    await browser?.close().catch(() => undefined);
  }

  async _inspect() {
    return this.page.evaluate(() => {
      const context = window.SillyTavern.getContext();
      const index = Number(context.characterId);
      const chat = Array.isArray(context.chat)
        ? context.chat.filter(
            (message) => message && typeof message.is_user === 'boolean',
          )
        : null;
      const button = document.querySelector('#send_but');
      const buttonStyle = button ? getComputedStyle(button) : null;
      return {
        index: Number.isInteger(index) && index >= 0 ? index : -1,
        chatId:
          typeof context.getCurrentChatId === 'function'
            ? context.getCurrentChatId()
            : null,
        messageCount: chat ? chat.length : -1,
        generating: document.body.dataset.generating === 'true',
        mainApi: typeof context.mainApi === 'string' ? context.mainApi : '',
        sendVisible: Boolean(
          button &&
            !button.classList.contains('displayNone') &&
            buttonStyle.display !== 'none' &&
            buttonStyle.visibility !== 'hidden',
        ),
      };
    });
  }

  async _ensureConnected() {
    const state = await this._inspect();
    if (state.generating) throw new WorkerBlockedError('st_busy');
    if (state.mainApi !== 'openai') {
      throw new WorkerBlockedError('st_unsupported_api');
    }
    if (state.sendVisible) return;
    const clicked = await this.page.evaluate(() => {
      const button = document.querySelector('#api_button_openai');
      if (!button) return false;
      button.click();
      return true;
    });
    if (!clicked) throw new WorkerBlockedError('st_not_connected');
    try {
      await this.page.waitForFunction(
        () => {
          const button = document.querySelector('#send_but');
          if (!button || button.classList.contains('displayNone')) return false;
          const style = getComputedStyle(button);
          return style.display !== 'none' && style.visibility !== 'hidden';
        },
        null,
        { timeout: Math.min(this.connectTimeoutMs, 30000) },
      );
    } catch {
      throw new WorkerBlockedError('st_not_connected');
    }
  }

  async _fetchPersisted(avatar, chat) {
    const headers = await this.page.evaluate(() =>
      window.SillyTavern.getContext().getRequestHeaders(),
    );
    const url = new URL('api/chats/get', this.baseUrl).toString();
    const response = await this.context.request.post(url, {
      headers,
      data: { avatar_url: avatar, file_name: chat },
      timeout: Math.min(this.connectTimeoutMs, 15000),
    });
    if (!response.ok()) return null;
    let value;
    try {
      value = await response.json();
    } catch {
      return null;
    }
    if (!Array.isArray(value)) return null;
    return value.filter(
      (message) =>
        message &&
        typeof message === 'object' &&
        typeof message.is_user === 'boolean',
    );
  }

  async _waitPersistedCount(avatar, chat, expected, timeoutMs) {
    const deadline = Date.now() + timeoutMs;
    while (Date.now() < deadline) {
      try {
        const messages = await this._fetchPersisted(avatar, chat);
        if (messages && messages.length === expected) return messages;
      } catch {
        // Read-only polling is retried until the deadline. A final timeout is
        // a pre-effect blocked result, not a duplicate send.
      }
      await sleep(100);
    }
    return null;
  }

  async _loadTarget(job) {
    const { avatar, chat } = job.target;
    const existing = await this._fetchPersisted(avatar, chat);
    if (!existing || existing.length === 0) {
      throw new WorkerBlockedError('st_target_not_found');
    }
    const index = await this.page.evaluate((wanted) => {
      const characters = window.SillyTavern.getContext().characters;
      return characters.findIndex(
        (character) => character && character.avatar === wanted,
      );
    }, avatar);
    if (index < 0) throw new WorkerBlockedError('st_target_not_found');

    let state = await this._inspect();
    if (state.generating) throw new WorkerBlockedError('st_busy');
    if (state.index !== index) {
      await this.page.evaluate(async (nextIndex) => {
        await window.SillyTavern.getContext().selectCharacterById(nextIndex);
      }, index);
      try {
        await this.page.waitForFunction(
          (wanted) => {
            const context = window.SillyTavern.getContext();
            return (
              Number(context.characterId) === wanted &&
              Array.isArray(context.chat)
            );
          },
          index,
          { timeout: this.connectTimeoutMs },
        );
      } catch {
        throw new WorkerBlockedError('st_character_open_failed');
      }
    }
    state = await this._inspect();
    if (state.generating) throw new WorkerBlockedError('st_busy');
    if (state.chatId !== chat) {
      try {
        await this.page.evaluate(async (name) => {
          await window.SillyTavern.getContext().openCharacterChat(name);
        }, chat);
      } catch {
        throw new WorkerBlockedError('st_chat_open_failed');
      }
    }
    try {
      await this.page.waitForFunction(
        ({ wantedIndex, wantedChat }) => {
          const context = window.SillyTavern.getContext();
          const messages = Array.isArray(context.chat)
            ? context.chat.filter(
                (message) => message && typeof message.is_user === 'boolean',
              )
            : [];
          return (
            Number(context.characterId) === wantedIndex &&
            context.getCurrentChatId() === wantedChat &&
            messages.length > 0 &&
            document.body.dataset.generating !== 'true'
          );
        },
        { wantedIndex: index, wantedChat: chat },
        { timeout: this.connectTimeoutMs },
      );
    } catch {
      throw new WorkerBlockedError('st_chat_open_failed');
    }
    return index;
  }

  async _fillComposer(text) {
    const input = this.page.locator('#send_textarea');
    for (let attempt = 0; attempt < 3; attempt += 1) {
      try {
        await input.fill(text);
        await sleep(50);
        if ((await input.inputValue()) === text) return;
      } catch {
        // Filling the composer has no chat side effect. A bounded retry lets a
        // late ST initialization overwrite settle; Send is never clicked here.
      }
      await sleep(50);
    }
    throw new WorkerBlockedError('st_input_failed');
  }

  async execute(job) {
    if (
      !job ||
      job.action !== 'send' ||
      job.executionRoute !== 'cloud' ||
      typeof job.target?.avatar !== 'string' ||
      typeof job.target?.chat !== 'string' ||
      typeof job.payload?.text !== 'string'
    ) {
      throw new WorkerBlockedError('unsupported_request');
    }
    if (!this.page) await this.start();
    const { avatar, chat } = job.target;
    const text = job.payload.text;

    await this._ensureConnected();
    const index = await this._loadTarget(job);
    const state = await this._inspect();
    if (state.generating) throw new WorkerBlockedError('st_busy');
    if (state.index !== index || state.chatId !== chat) {
      throw new WorkerBlockedError('st_target_changed');
    }
    const before = await this._waitPersistedCount(
      avatar,
      chat,
      state.messageCount,
      this.persistTimeoutMs,
    );
    if (!before) throw new WorkerBlockedError('st_chat_not_persisted');

    // Fill is still read-only with respect to the chat. Re-check the target
    // immediately before the one side-effecting action.
    await this._fillComposer(text);
    const beforeClick = await this._inspect();
    if (beforeClick.generating) throw new WorkerBlockedError('st_busy');
    if (!beforeClick.sendVisible) {
      throw new WorkerBlockedError('st_send_unavailable');
    }
    if (beforeClick.chatId !== chat || beforeClick.index !== index) {
      throw new WorkerBlockedError('st_target_changed');
    }
    if (
      (await this.page.locator('#send_textarea').inputValue()) !== text
    ) {
      throw new WorkerBlockedError('st_input_failed');
    }

    // From here on the outcome is unknown on any failure. Never retry a send
    // automatically; a client must inspect ST state using the original id.
    try {
      await this.page.locator('#send_but').click({
        timeout: Math.min(this.connectTimeoutMs, 15000),
      });
    } catch {
      throw new WorkerUnknownError('st_send_click_unknown');
    }

    const expectedCount = before.length + 2;
    try {
      await this.page.waitForFunction(
        ({ wantedIndex, wantedChat, wantedCount }) => {
          const context = window.SillyTavern.getContext();
          const messages = Array.isArray(context.chat)
            ? context.chat.filter(
                (message) =>
                  message && typeof message.is_user === 'boolean',
              )
            : [];
          const last = messages[messages.length - 1];
          return (
            Number(context.characterId) === wantedIndex &&
            context.getCurrentChatId() === wantedChat &&
            document.body.dataset.generating !== 'true' &&
            messages.length >= wantedCount &&
            last?.is_user === false
          );
        },
        {
          wantedIndex: index,
          wantedChat: chat,
          wantedCount: expectedCount,
        },
        { timeout: this.generationTimeoutMs, polling: 200 },
      );
    } catch {
      throw new WorkerUnknownError('st_generation_timeout');
    }

    const deadline = Date.now() + this.persistTimeoutMs;
    let verified = null;
    while (Date.now() < deadline) {
      let messages = null;
      try {
        messages = await this._fetchPersisted(avatar, chat);
      } catch {
        messages = null;
      }
      if (messages && messages.length > expectedCount) {
        throw new WorkerUnknownError('st_chat_changed_during_generation');
      }
      if (messages && messages.length === expectedCount) {
        const userMessage = messages[before.length];
        const assistantMessage = messages[messages.length - 1];
        if (
          userMessage?.is_user === true &&
          userMessage.mes === text &&
          assistantMessage?.is_user === false &&
          typeof assistantMessage.mes === 'string' &&
          assistantMessage.mes.trim().length > 0
        ) {
          verified = messages;
          break;
        }
      }
      await sleep(100);
    }
    if (!verified) throw new WorkerUnknownError('st_persist_timeout');
    return {
      chatCount: verified.length,
      assistantIndex: verified.length - 1,
    };
  }
}
