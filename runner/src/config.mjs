import path from 'node:path';

const LOOPBACK_HOSTS = new Set(['127.0.0.1', 'localhost', '::1', '[::1]']);

function positiveInteger(env, name, fallback, maximum) {
  const raw = env[name];
  if (raw === undefined || raw === '') return fallback;
  if (!/^[0-9]+$/.test(raw)) throw new Error(`${name}_invalid`);
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value < 1 || value > maximum) {
    throw new Error(`${name}_invalid`);
  }
  return value;
}

function booleanValue(env, name, fallback) {
  const raw = env[name];
  if (raw === undefined || raw === '') return fallback;
  if (['1', 'true'].includes(raw.toLowerCase())) return true;
  if (['0', 'false'].includes(raw.toLowerCase())) return false;
  throw new Error(`${name}_invalid`);
}

/**
 * Reads deployment configuration without ever including values in errors.
 * The S1 gateway is intentionally loopback-only because it serves plain HTTP
 * and has no account system yet.
 */
export function loadConfig(env = process.env) {
  const token = env.RUNNER_TOKEN;
  if (
    typeof token !== 'string' ||
    token.length < 16 ||
    token.length > 512 ||
    /\s/.test(token)
  ) {
    throw new Error('RUNNER_TOKEN_invalid');
  }
  const host = env.RUNNER_HOST || '127.0.0.1';
  if (!LOOPBACK_HOSTS.has(host)) {
    throw new Error('RUNNER_HOST_must_be_loopback');
  }
  const port = positiveInteger(env, 'RUNNER_PORT', 18400, 65535);
  const rawBaseUrl = env.ST_BASE_URL;
  if (typeof rawBaseUrl !== 'string' || rawBaseUrl.length === 0) {
    throw new Error('ST_BASE_URL_required');
  }
  let parsedBase;
  try {
    parsedBase = new URL(rawBaseUrl);
  } catch {
    throw new Error('ST_BASE_URL_invalid');
  }
  if (
    !['http:', 'https:'].includes(parsedBase.protocol) ||
    parsedBase.username ||
    parsedBase.password
  ) {
    throw new Error('ST_BASE_URL_invalid');
  }
  if (!parsedBase.pathname.endsWith('/')) parsedBase.pathname += '/';
  const journalDirectory = path.resolve(
    env.RUNNER_JOURNAL_DIR || '.runtime/journal',
  );
  const browserChannel = env.STGO_BROWSER_CHANNEL || 'chrome';
  if (!/^[A-Za-z0-9._-]+$/.test(browserChannel)) {
    throw new Error('STGO_BROWSER_CHANNEL_invalid');
  }
  return {
    host,
    port,
    token,
    journalDirectory,
    baseUrl: parsedBase.toString(),
    browserChannel,
    browserHeadless: booleanValue(env, 'ST_BROWSER_HEADLESS', true),
    connectTimeoutMs: positiveInteger(
      env,
      'ST_CONNECT_TIMEOUT_MS',
      60000,
      600000,
    ),
    generationTimeoutMs: positiveInteger(
      env,
      'ST_GENERATION_TIMEOUT_MS',
      120000,
      600000,
    ),
    persistTimeoutMs: positiveInteger(
      env,
      'ST_PERSIST_TIMEOUT_MS',
      20000,
      600000,
    ),
  };
}
