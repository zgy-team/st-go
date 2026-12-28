import assert from 'node:assert/strict';
import http from 'node:http';
import { test } from 'node:test';

import { SillyTavernWorker } from '../src/st-worker.mjs';

async function startFakeSt(pageHtml) {
  const server = http.createServer((request, response) => {
    if (request.url === '/') {
      response.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      response.end(pageHtml);
      return;
    }
    response.writeHead(404);
    response.end();
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  assert.ok(address && typeof address === 'object');
  return {
    baseUrl: `http://127.0.0.1:${address.port}/`,
    async close() {
      server.closeAllConnections?.();
      await new Promise((resolve) => server.close(resolve));
    },
  };
}

function workerOptions(baseUrl) {
  return {
    baseUrl,
    channel: process.env.STGO_BROWSER_CHANNEL || 'chrome',
    headless: true,
    connectTimeoutMs: 10000,
  };
}

test(
  'worker start waits until SillyTavern has removed its initialization loader',
  { timeout: 30000 },
  async () => {
    const fake = await startFakeSt(`<!doctype html>
      <textarea id="send_textarea"></textarea>
      <button id="send_but"></button>
      <div id="loader"></div>
      <script>
        window.SillyTavern = {
          getContext: () => ({
            characters: [{ avatar: 'fixture.png' }],
            mainApi: 'openai',
          }),
        };
        setTimeout(() => {
          document.getElementById('loader')?.remove();
          window.__stgoReady = true;
        }, 700);
      </script>`);
    const worker = new SillyTavernWorker(workerOptions(fake.baseUrl));
    try {
      await worker.start();
      const ready = await worker.page.evaluate(() => ({
        marker: window.__stgoReady === true,
        loaderPresent: Boolean(document.querySelector('#loader')),
      }));
      assert.deepEqual(ready, { marker: true, loaderPresent: false });
    } finally {
      await worker.stop();
      await fake.close();
    }
  },
);

test(
  'composer fill retries a transient overwrite before the Send side effect',
  { timeout: 30000 },
  async () => {
    const fake = await startFakeSt(`<!doctype html>
      <textarea id="send_textarea"></textarea>
      <button id="send_but"></button>
      <script>
        window.SillyTavern = {
          getContext: () => ({
            characters: [{ avatar: 'fixture.png' }],
            mainApi: 'openai',
          }),
        };
        let overwritten = false;
        document
          .getElementById('send_textarea')
          .addEventListener('input', () => {
            if (overwritten) return;
            overwritten = true;
            document.getElementById('send_textarea').value = '';
          });
      </script>`);
    const worker = new SillyTavernWorker(workerOptions(fake.baseUrl));
    try {
      await worker.start();
      await worker._fillComposer('STGO_RETRY_INPUT');
      assert.equal(
        await worker.page.locator('#send_textarea').inputValue(),
        'STGO_RETRY_INPUT',
      );
      assert.equal(
        await worker.page.evaluate(() => document.body.dataset.generating),
        undefined,
      );
    } finally {
      await worker.stop();
      await fake.close();
    }
  },
);
