import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, rm } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

import { Journal } from '../src/journal.mjs';
import { RunnerService } from '../src/service.mjs';
import {
  WorkerBlockedError,
  WorkerUnknownError,
} from '../src/errors.mjs';
import { startGateway } from '../src/gateway.mjs';

const TOKEN = 'runner-test-token-0123456789';

function request(id, text) {
  return {
    requestId: id,
    executionRoute: 'cloud',
    action: 'send',
    target: { avatar: 'stgo_fixture.png', chat: 'Synthetic chat' },
    payload: { text },
  };
}

const ids = [
  '1'.repeat(32),
  '2'.repeat(32),
  '3'.repeat(32),
  '4'.repeat(32),
];

async function temporaryJournal(t) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'stgo-runner-service-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  return new Journal({ directory }).init();
}

async function waitFor(check, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (check()) return;
    await new Promise((resolve) => setTimeout(resolve, 10));
  }
  assert.fail('condition not reached before deadline');
}

test('service executes claimed jobs serially and preserves order', async (t) => {
  const journal = await temporaryJournal(t);
  await journal.createOrGet(request(ids[0], 'first'));
  await journal.createOrGet(request(ids[1], 'second'));
  let active = 0;
  let maximum = 0;
  const calls = [];
  const worker = {
    async execute(job) {
      active += 1;
      maximum = Math.max(maximum, active);
      calls.push(job.id);
      await new Promise((resolve) => setTimeout(resolve, 20));
      active -= 1;
      return { chatCount: 3, assistantIndex: 2 };
    },
  };
  const logs = [];
  const service = new RunnerService({
    journal,
    worker,
    onLog: (entry) => logs.push(entry),
  });
  t.after(() => service.stop());
  service.start();
  service.notifyJobQueued();
  await waitFor(
    () =>
      journal.get(ids[0]).state === 'done' &&
      journal.get(ids[1]).state === 'done',
  );
  await service.drain();
  assert.deepEqual(calls, [ids[0], ids[1]]);
  assert.equal(maximum, 1);
  assert.deepEqual(
    logs.filter((entry) => entry.event === 'job_state').map((entry) => entry.state),
    ['done', 'done'],
  );
  assert.equal(JSON.stringify(logs).includes('first'), false);
});

test('blocked, unknown and internal failures are terminal with safe reasons', async (t) => {
  const journal = await temporaryJournal(t);
  const cases = [
    ['blocked', request(ids[0], 'blocked')],
    ['unknown', request(ids[1], 'unknown')],
    ['internal', request(ids[2], 'internal')],
  ];
  for (const [, body] of cases) await journal.createOrGet(body);
  const calls = [];
  const worker = {
    async execute(job) {
      calls.push(job.id);
      if (job.payload.text === 'blocked') {
        throw new WorkerBlockedError('st_target_not_found');
      }
      if (job.payload.text === 'unknown') {
        throw new WorkerUnknownError('st_generation_timeout');
      }
      throw new Error('sensitive internal details');
    },
  };
  const logs = [];
  const service = new RunnerService({ journal, worker, onLog: (entry) => logs.push(entry) });
  t.after(() => service.stop());
  service.start();
  service.notifyJobQueued();
  await waitFor(() => calls.length === 3);
  await service.drain();
  assert.equal(journal.get(ids[0]).state, 'blocked');
  assert.equal(journal.get(ids[0]).reason, 'st_target_not_found');
  assert.equal(journal.get(ids[1]).state, 'unknown');
  assert.equal(journal.get(ids[1]).reason, 'st_generation_timeout');
  assert.equal(journal.get(ids[2]).state, 'unknown');
  assert.equal(journal.get(ids[2]).reason, 'worker_internal_error');
  assert.equal(JSON.stringify(journal.list()).includes('sensitive'), false);
  assert.equal(JSON.stringify(logs).includes('sensitive'), false);
  service.notifyJobQueued();
  await service.drain();
  await new Promise((resolve) => setTimeout(resolve, 30));
  assert.equal(calls.length, 3);
  assert.equal(journal.get(ids[1]).steps.length, 3);
});

test('gateway wakeup runs a queued job and polling exposes its terminal result', async (t) => {
  const journal = await temporaryJournal(t);
  const worker = {
    async execute() {
      return { chatCount: 3, assistantIndex: 2 };
    },
  };
  const service = new RunnerService({ journal, worker });
  const gateway = await startGateway({
    port: 0,
    token: TOKEN,
    journal,
    onJobQueued: () => service.notifyJobQueued(),
  });
  t.after(async () => {
    await gateway.close();
    await service.stop();
  });
  service.start();
  const response = await fetch(`${gateway.url}/v1/jobs`, {
    method: 'POST',
    headers: {
      authorization: `Bearer ${TOKEN}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify(request(ids[0], 'via gateway')),
  });
  assert.equal(response.status, 202);
  await waitFor(() => journal.get(ids[0]).state === 'done');
  const poll = await fetch(`${gateway.url}/v1/jobs/${ids[0]}`, {
    headers: { authorization: `Bearer ${TOKEN}` },
  });
  const body = await poll.json();
  assert.equal(body.job.state, 'done');
  assert.deepEqual(body.job.result, { chatCount: 3, assistantIndex: 2 });
});
