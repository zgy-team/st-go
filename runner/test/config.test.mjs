import assert from 'node:assert/strict';
import test from 'node:test';

import { loadConfig } from '../src/config.mjs';

const TOKEN = 'configuration-test-token-123456';

function env(overrides = {}) {
  return {
    RUNNER_TOKEN: TOKEN,
    ST_BASE_URL: 'http://127.0.0.1:18001',
    ...overrides,
  };
}

test('loadConfig applies loopback S1 defaults', () => {
  const config = loadConfig(env());
  assert.equal(config.host, '127.0.0.1');
  assert.equal(config.port, 18400);
  assert.equal(config.baseUrl, 'http://127.0.0.1:18001/');
  assert.equal(config.browserChannel, 'chrome');
  assert.equal(config.browserHeadless, true);
  assert.equal(config.generationTimeoutMs, 120000);
  assert.equal(config.persistTimeoutMs, 20000);
});

test('loadConfig rejects missing secrets, remote hosts and unsafe URLs without echoing values', () => {
  const cases = [
    [{ RUNNER_TOKEN: undefined }, 'RUNNER_TOKEN_invalid'],
    [{ RUNNER_TOKEN: 'short' }, 'RUNNER_TOKEN_invalid'],
    [{ RUNNER_TOKEN: 'contains whitespace 123456' }, 'RUNNER_TOKEN_invalid'],
    [{ RUNNER_HOST: '0.0.0.0' }, 'RUNNER_HOST_must_be_loopback'],
    [{ RUNNER_PORT: '70000' }, 'RUNNER_PORT_invalid'],
    [{ ST_BASE_URL: undefined }, 'ST_BASE_URL_required'],
    [{ ST_BASE_URL: 'ftp://127.0.0.1:1' }, 'ST_BASE_URL_invalid'],
    [{ ST_BASE_URL: 'http://user:pass@127.0.0.1:18001' }, 'ST_BASE_URL_invalid'],
    [{ ST_BROWSER_HEADLESS: 'perhaps' }, 'ST_BROWSER_HEADLESS_invalid'],
  ];
  for (const [overrides, message] of cases) {
    assert.throws(
      () => loadConfig(env(overrides)),
      (error) => {
        assert.equal(error.message, message);
        assert.equal(error.message.includes(TOKEN), false);
        assert.equal(error.message.includes('pass'), false);
        return true;
      },
    );
  }
});
