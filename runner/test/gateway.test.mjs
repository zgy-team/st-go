import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

import { Journal } from '../src/journal.mjs';
import { startGateway } from '../src/gateway.mjs';

const TOKEN = 'runner-test-token-0123456789';
const ID_A = 'c'.repeat(32);
const ID_B = 'd'.repeat(32);

function request(id = ID_A) {
  return {
    requestId: id,
    executionRoute: 'cloud',
    action: 'send',
    target: { avatar: 'stgo_fixture.png', chat: 'Synthetic chat' },
    payload: { text: 'Synthetic message' },
  };
}

async function setup(t) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'stgo-runner-gateway-'));
  const journal = await new Journal({ directory }).init();
  const queued = [];
  const internal = [];
  const gateway = await startGateway({
    port: 0,
    token: TOKEN,
    journal,
    onJobQueued: (id) => queued.push(id),
    onInternalError: () => internal.push(true),
  });
  t.after(async () => {
    await gateway.close();
    await rm(directory, { recursive: true, force: true });
  });
  return { gateway, journal, queued, internal };
}

function post(gateway, body, token = TOKEN) {
  const headers = { 'content-type': 'application/json' };
  if (token !== null) headers.authorization = `Bearer ${token}`;
  return fetch(`${gateway.url}/v1/jobs`, {
    method: 'POST',
    headers,
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

function get(gateway, pathName, token = TOKEN) {
  const headers = {};
  if (token !== null) headers.authorization = `Bearer ${token}`;
  return fetch(`${gateway.url}${pathName}`, { headers });
}

test('health is public and every v1 route requires the bearer token', async (t) => {
  const { gateway } = await setup(t);
  const health = await fetch(`${gateway.url}/healthz`);
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { ok: true });

  const missing = await post(gateway, request(), null);
  assert.equal(missing.status, 401);
  assert.deepEqual(await missing.json(), { error: { code: 'unauthorized' } });
  assert.equal(missing.headers.get('www-authenticate'), 'Bearer');

  const wrong = await get(gateway, `/v1/jobs/${ID_A}`, 'wrong-token-0123456789');
  assert.equal(wrong.status, 401);
  const unknown = await get(gateway, '/v1/unknown', null);
  assert.equal(unknown.status, 401);
});

test('POST creates, deduplicates and rejects conflicts without duplicate wakeups', async (t) => {
  const { gateway, journal, queued } = await setup(t);
  const first = await post(gateway, request());
  assert.equal(first.status, 202);
  const firstBody = await first.json();
  assert.equal(firstBody.job.id, ID_A);
  assert.equal(firstBody.job.state, 'queued');
  assert.equal(queued.length, 1);

  const duplicate = await post(gateway, request());
  assert.equal(duplicate.status, 200);
  const duplicateBody = await duplicate.json();
  assert.deepEqual(duplicateBody.job, firstBody.job);
  assert.equal(queued.length, 1);

  const conflict = await post(gateway, {
    ...request(),
    payload: { text: 'Different synthetic message' },
  });
  assert.equal(conflict.status, 409);
  assert.deepEqual(await conflict.json(), {
    error: { code: 'request_conflict' },
  });
  assert.equal(journal.list().length, 1);
});

test('GET returns jobs, validates ids and limits, and methods are bounded', async (t) => {
  const { gateway } = await setup(t);
  await post(gateway, request(ID_A));
  await post(gateway, request(ID_B));

  const one = await get(gateway, `/v1/jobs/${ID_A}`);
  assert.equal(one.status, 200);
  assert.equal((await one.json()).job.id, ID_A);
  const missing = await get(gateway, `/v1/jobs/${'e'.repeat(32)}`);
  assert.equal(missing.status, 404);
  assert.deepEqual(await missing.json(), {
    error: { code: 'job_not_found' },
  });
  const invalid = await get(gateway, '/v1/jobs/not-an-id');
  assert.equal(invalid.status, 400);

  const list = await get(gateway, '/v1/jobs?limit=1');
  assert.equal(list.status, 200);
  assert.equal((await list.json()).jobs.length, 1);
  const badLimit = await get(gateway, '/v1/jobs?limit=0');
  assert.equal(badLimit.status, 400);
  assert.deepEqual(await badLimit.json(), {
    error: { code: 'invalid_limit' },
  });

  const method = await fetch(`${gateway.url}/v1/jobs/${ID_A}`, {
    method: 'DELETE',
    headers: { authorization: `Bearer ${TOKEN}` },
  });
  assert.equal(method.status, 405);
  assert.equal(method.headers.get('allow'), 'GET');
});

test('body parsing errors are explicit and never echo the request or token', async (t) => {
  const { gateway, internal } = await setup(t);
  const invalidJson = await post(gateway, '{broken');
  assert.equal(invalidJson.status, 400);
  assert.deepEqual(await invalidJson.json(), {
    error: { code: 'invalid_json' },
  });

  const text = await fetch(`${gateway.url}/v1/jobs`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${TOKEN}`,
      'content-type': 'text/plain',
    },
    body: 'not json',
  });
  assert.equal(text.status, 415);

  const huge = await post(
    gateway,
    JSON.stringify({
      ...request(),
      payload: { text: 'x'.repeat(70000) },
    }),
  );
  assert.equal(huge.status, 413);
  assert.deepEqual(await huge.json(), {
    error: { code: 'request_too_large' },
  });

  const invalid = await post(gateway, { ...request(), extra: true });
  assert.equal(invalid.status, 400);
  const invalidBody = await invalid.text();
  assert.ok(!invalidBody.includes(TOKEN));
  assert.ok(!invalidBody.includes('Synthetic message'));
  assert.equal(internal.length, 0);
});
