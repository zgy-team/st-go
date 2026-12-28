import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import { after, before, describe, test } from 'node:test';

import { Journal } from '../src/journal.mjs';
import { startGateway } from '../src/gateway.mjs';
import { RunnerService } from '../src/service.mjs';
import { SillyTavernWorker } from '../src/st-worker.mjs';
import { startIsolatedSt } from './support/st-fixture.mjs';

const sleep = (milliseconds) =>
  new Promise((resolve) => setTimeout(resolve, milliseconds));

const enabled = process.env.STGO_RUN_REAL_ST === '1';
const suite = enabled ? describe : describe.skip;

const isGenerationRequest = (request) =>
  request.method === 'POST' &&
  typeof request.url === 'string' &&
  request.url.startsWith('/v1/chat/completions');

suite(
  'S1 Cloud Runner against an isolated real SillyTavern 1.19.0',
  { concurrency: false },
  () => {
    const token = 'stgo-real-st-integration-token-0123456789';
    let fixture;
    let journalDir;
    let journal;
    let worker;
    let service;
    let gateway;

    before(async () => {
      journalDir = await fsp.mkdtemp(
        path.join(os.tmpdir(), 'stgo-runner-real-journal-'),
      );
      fixture = await startIsolatedSt({
        replyParts: [
          '<content>STGo runner reply 1.</content>',
          '<content>STGo runner reply 2.</content>',
          '<content>STGo runner reply 3.</content>',
        ],
      });
      journal = new Journal({ directory: journalDir });
      await journal.init();
      worker = new SillyTavernWorker({
        baseUrl: fixture.baseUrl,
        channel: process.env.STGO_BROWSER_CHANNEL || 'chrome',
        headless: true,
        connectTimeoutMs: 60000,
        generationTimeoutMs: 120000,
        persistTimeoutMs: 20000,
      });
      await worker.start();
      service = new RunnerService({ journal, worker });
      gateway = await startGateway({
        host: '127.0.0.1',
        port: 0,
        token,
        journal,
        onJobQueued: () => service.notifyJobQueued(),
      });
      service.start();
    });

    after(async () => {
      await gateway?.close().catch(() => undefined);
      await service?.stop().catch(() => undefined);
      await worker?.stop().catch(() => undefined);
      await fixture?.stop().catch(() => undefined);
      if (journalDir) {
        await fsp
          .rm(journalDir, {
            recursive: true,
            force: true,
            maxRetries: 6,
            retryDelay: 200,
          })
          .catch(() => undefined);
      }
    });

    async function submitJob(job) {
      const response = await fetch(`${gateway.url}/v1/jobs`, {
        method: 'POST',
        headers: {
          authorization: `Bearer ${token}`,
          'content-type': 'application/json',
        },
        body: JSON.stringify(job),
      });
      let body = null;
      try {
        body = await response.json();
      } catch {
        body = null;
      }
      return { status: response.status, body };
    }

    async function waitTerminal(requestId, timeoutMs = 120000) {
      const deadline = Date.now() + timeoutMs;
      while (Date.now() < deadline) {
        const response = await fetch(
          `${gateway.url}/v1/jobs/${requestId}`,
          { headers: { authorization: `Bearer ${token}` } },
        );
        assert.equal(response.status, 200);
        const { job } = await response.json();
        if (['done', 'blocked', 'unknown'].includes(job.state)) return job;
        await sleep(150);
      }
      throw new Error('job did not reach a terminal state before deadline');
    }

    function makeJob(requestId, text, chat = fixture.chat) {
      return {
        requestId,
        executionRoute: 'cloud',
        action: 'send',
        target: { avatar: fixture.avatar, chat },
        payload: { text },
      };
    }

    test(
      'three native sends persist in order with replay and conflict protection',
      { timeout: 240000 },
      async () => {
        assert.equal(fixture.baselineCount, 1);
        for (let round = 1; round <= 3; round += 1) {
          const requestId = crypto.randomBytes(16).toString('hex');
          const text = `STGO_S1_E2E_${round}`;
          const job = makeJob(requestId, text);

          const first = await submitJob(job);
          assert.equal(first.status, 202);
          assert.equal(first.body.job.id, requestId);
          assert.equal(first.body.job.state, 'queued');

          const replay = await submitJob(job);
          assert.equal(replay.status, 200);
          assert.equal(replay.body.job.id, requestId);
          assert.ok(
            ['queued', 'claimed', 'done'].includes(replay.body.job.state),
          );

          const conflict = await submitJob({
            ...job,
            payload: { text: `${text}_different` },
          });
          assert.equal(conflict.status, 409);
          assert.equal(conflict.body.error.code, 'request_conflict');

          const terminal = await waitTerminal(requestId);
          assert.equal(
            terminal.state,
            'done',
            `${terminal.state}:${terminal.reason}`,
          );
          const expectedCount = fixture.baselineCount + round * 2;
          assert.deepEqual(terminal.result, {
            chatCount: expectedCount,
            assistantIndex: expectedCount - 1,
          });
          assert.equal(
            fixture.mock.requests.filter(isGenerationRequest).length,
            round,
          );
          const promptBodies = fixture.mock.requests
            .filter(isGenerationRequest)
            .map((request) => JSON.stringify(request.body));
          assert.ok(promptBodies[round - 1].includes(text));

          const messages = await fixture.readMessages();
          assert.equal(messages.length, expectedCount);
          assert.equal(messages[expectedCount - 2].is_user, true);
          assert.equal(messages[expectedCount - 2].mes, text);
          assert.equal(messages[expectedCount - 1].is_user, false);
          assert.ok(
            messages[expectedCount - 1].mes.includes(
              `STGo runner reply ${round}`,
            ),
          );

          await sleep(300);
          const repeatedAfter = await submitJob(job);
          assert.equal(repeatedAfter.status, 200);
          assert.equal(repeatedAfter.body.job.state, 'done');
          assert.equal(repeatedAfter.body.job.result.chatCount, expectedCount);
          assert.equal(
            fixture.mock.requests.filter(isGenerationRequest).length,
            round,
          );
          assert.equal((await fixture.readMessages()).length, expectedCount);
          const stored = JSON.parse(
            await fsp.readFile(
              path.join(journalDir, 'jobs', `${requestId}.json`),
              'utf8',
            ),
          );
          assert.equal(stored.state, 'done');
          assert.deepEqual(stored.result, {
            chatCount: expectedCount,
            assistantIndex: expectedCount - 1,
          });
        }
      },
    );

    test(
      'a missing target becomes a persisted blocked result without sending',
      { timeout: 90000 },
      async () => {
        const requestId = crypto.randomBytes(16).toString('hex');
        const job = makeJob(
          requestId,
          'STGO_S1_E2E_BLOCKED',
          `${fixture.chat} - missing`,
        );
        const first = await submitJob(job);
        assert.equal(first.status, 202);
        const terminal = await waitTerminal(requestId);
        assert.equal(terminal.state, 'blocked');
        assert.equal(terminal.reason, 'st_target_not_found');
        assert.equal(terminal.result, null);
        const stored = JSON.parse(
          await fsp.readFile(
            path.join(journalDir, 'jobs', `${requestId}.json`),
            'utf8',
          ),
        );
        assert.equal(stored.state, 'blocked');
        assert.equal(stored.reason, 'st_target_not_found');
        const replay = await submitJob(job);
        assert.equal(replay.status, 200);
        assert.equal(replay.body.job.state, 'blocked');
        assert.equal(
          fixture.mock.requests.filter(isGenerationRequest).length,
          3,
        );
        assert.equal(
          (await fixture.readMessages()).length,
          fixture.baselineCount + 6,
        );
      },
    );
  },
);
