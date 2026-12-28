import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtemp, readdir, rm, writeFile, mkdir } from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

import { Journal, JOB_STATES } from '../src/journal.mjs';
import { JournalError } from '../src/errors.mjs';

const ID_A = 'a'.repeat(32);
const ID_B = 'b'.repeat(32);

async function temporaryDirectory(t) {
  const directory = await mkdtemp(path.join(os.tmpdir(), 'stgo-runner-journal-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  return directory;
}

function request(id = ID_A, overrides = {}) {
  return {
    requestId: id,
    executionRoute: 'cloud',
    action: 'send',
    target: { avatar: 'stgo_fixture.png', chat: '合成聊天 1' },
    payload: { text: '合成测试消息' },
    ...overrides,
  };
}

async function rejectsCode(promise, status, code) {
  await assert.rejects(promise, (error) => {
    assert.ok(error instanceof JournalError);
    assert.equal(error.status, status);
    assert.equal(error.code, code);
    return true;
  });
}

test('enqueue is idempotent by requestId and rejects payload conflicts', async (t) => {
  const directory = await temporaryDirectory(t);
  let clock = 1000;
  const journal = await new Journal({ directory, now: () => clock }).init();

  const first = await journal.createOrGet(request());
  assert.equal(first.created, true);
  assert.equal(first.job.id, ID_A);
  assert.equal(first.job.protocolVersion, 1);
  assert.equal(first.job.executionRoute, 'cloud');
  assert.equal(first.job.state, JOB_STATES.queued);
  assert.equal(first.job.steps.length, 1);
  assert.deepEqual(first.job.target, {
    avatar: 'stgo_fixture.png',
    chat: '合成聊天 1',
  });

  clock = 2000;
  const duplicate = await journal.createOrGet(request());
  assert.equal(duplicate.created, false);
  assert.deepEqual(duplicate.job, first.job);
  assert.equal(duplicate.job.steps.length, 1);

  await rejectsCode(
    journal.createOrGet(
      request(ID_A, { payload: { text: '不同的合成消息' } }),
    ),
    409,
    'request_conflict',
  );
  await rejectsCode(
    journal.createOrGet(
      request(ID_A, { target: { avatar: 'stgo_fixture.png', chat: '其他' } }),
    ),
    409,
    'request_conflict',
  );
  assert.equal(journal.list().length, 1);
});

test('request validation rejects unsafe identifiers, targets and payloads', async (t) => {
  const journal = await new Journal({
    directory: await temporaryDirectory(t),
  }).init();
  await rejectsCode(journal.createOrGet(request('not-a-request-id')), 400, 'invalid_request_id');
  await rejectsCode(
    journal.createOrGet(request(ID_A.toUpperCase())),
    400,
    'invalid_request_id',
  );
  await rejectsCode(
    journal.createOrGet(request(ID_A, { executionRoute: 'pc' })),
    400,
    'unsupported_request',
  );
  await rejectsCode(
    journal.createOrGet(request(ID_A, { action: 'delete' })),
    400,
    'unsupported_request',
  );
  await rejectsCode(
    journal.createOrGet(
      request(ID_A, { target: { avatar: '../secret.png', chat: 'x' } }),
    ),
    400,
    'invalid_target',
  );
  await rejectsCode(
    journal.createOrGet(
      request(ID_A, { target: { avatar: 'ok.png', chat: '../secret' } }),
    ),
    400,
    'invalid_target',
  );
  await rejectsCode(
    journal.createOrGet(request(ID_A, { payload: { text: '   ' } })),
    400,
    'invalid_payload',
  );
  await rejectsCode(
    journal.createOrGet(request(ID_A, { payload: { text: 'x'.repeat(32001) } })),
    400,
    'invalid_payload',
  );
  await rejectsCode(
    journal.createOrGet(request(ID_A, { extra: 'not allowed' })),
    400,
    'invalid_request',
  );
});

test('claim, complete and reload are durable and ordered by creation time', async (t) => {
  const directory = await temporaryDirectory(t);
  let clock = 100;
  const journal = await new Journal({ directory, now: () => clock }).init();
  await journal.createOrGet(request(ID_B));
  clock = 200;
  await journal.createOrGet(request(ID_A));

  const claimed = await journal.claimNext();
  assert.equal(claimed.id, ID_B);
  assert.equal(claimed.state, 'claimed');
  assert.deepEqual(
    claimed.steps.map((step) => step.state),
    ['queued', 'claimed'],
  );
  clock = 300;
  const completed = await journal.complete(ID_B, {
    chatCount: 3,
    assistantIndex: 2,
  });
  assert.equal(completed.state, 'done');
  assert.equal(completed.updated, 300);
  assert.deepEqual(completed.result, { chatCount: 3, assistantIndex: 2 });
  assert.deepEqual(
    completed.steps.map((step) => step.state),
    ['queued', 'claimed', 'done'],
  );
  await rejectsCode(
    journal.complete(ID_B, { chatCount: 3, assistantIndex: 2 }),
    409,
    'invalid_transition',
  );

  const reopened = await new Journal({ directory }).init();
  assert.equal(reopened.get(ID_B).state, 'done');
  assert.deepEqual(reopened.get(ID_B).result, {
    chatCount: 3,
    assistantIndex: 2,
  });
  assert.equal(reopened.get(ID_A).state, 'queued');
  assert.equal((await reopened.claimNext()).id, ID_A);
  const names = await readdir(path.join(directory, 'jobs'));
  assert.deepEqual(names.sort(), [`${ID_A}.json`, `${ID_B}.json`]);
});

test('restart turns an interrupted claim into unknown and never retries it', async (t) => {
  const directory = await temporaryDirectory(t);
  let clock = 1000;
  const journal = await new Journal({ directory, now: () => clock }).init();
  await journal.createOrGet(request(ID_A));
  await journal.createOrGet(request(ID_B));
  assert.equal((await journal.claimNext()).id, ID_A);

  clock = 5000;
  const reopened = await new Journal({ directory, now: () => clock }).init();
  const interrupted = reopened.get(ID_A);
  assert.equal(interrupted.state, 'unknown');
  assert.equal(interrupted.reason, 'runner_restarted_during_execution');
  assert.equal(interrupted.steps.at(-1).reason, 'runner_restarted_during_execution');
  assert.equal(reopened.get(ID_B).state, 'queued');
  assert.equal((await reopened.claimNext()).id, ID_B);
  await rejectsCode(
    reopened.markUnknown(ID_A, 'again'),
    409,
    'invalid_transition',
  );
});

test('corrupt journal files fail startup instead of being silently reassigned', async (t) => {
  const directory = await temporaryDirectory(t);
  const journalDirectory = path.join(directory, 'jobs');
  await mkdir(journalDirectory, { recursive: true });
  await writeFile(path.join(journalDirectory, `${ID_A}.json`), '{broken');
  await rejectsCode(new Journal({ directory }).init(), 500, 'journal_corrupt');
});

test('blocked and unknown transitions are terminal and retain safe reasons', async (t) => {
  const directory = await temporaryDirectory(t);
  const journal = await new Journal({ directory }).init();
  await journal.createOrGet(request(ID_A));
  await journal.claimNext();
  const blocked = await journal.block(ID_A, 'st_target_not_found');
  assert.equal(blocked.state, 'blocked');
  assert.equal(blocked.reason, 'st_target_not_found');
  assert.equal(blocked.result, null);
  await rejectsCode(journal.markUnknown(ID_A, 'late'), 409, 'invalid_transition');
  await rejectsCode(journal.block(ID_A, 'Reason With Spaces'), 500, 'invalid_reason');
});
