import fsp from 'node:fs/promises';
import path from 'node:path';

import { JournalError } from './errors.mjs';

export const JOB_STATES = Object.freeze({
  queued: 'queued',
  claimed: 'claimed',
  done: 'done',
  blocked: 'blocked',
  unknown: 'unknown',
});

const REQUEST_ID_PATTERN = /^[0-9a-f]{32}$/;
const AVATAR_PATTERN = /^[A-Za-z0-9][A-Za-z0-9 ._-]{0,198}\.png$/;
const MAX_TEXT_CHARACTERS = 32000;
const MAX_REASON_CHARACTERS = 64;
const REASON_PATTERN = /^[a-z][a-z0-9_.-]{1,63}$/;
let temporaryCounter = 0;

function clone(value) {
  return structuredClone(value);
}

function isPlainObject(value) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) {
    return false;
  }
  const prototype = Object.getPrototypeOf(value);
  return prototype === Object.prototype || prototype === null;
}

function requireExactKeys(value, expected, code) {
  if (!isPlainObject(value)) throw new JournalError(400, code);
  const keys = Object.keys(value).sort();
  if (
    keys.length !== expected.length ||
    keys.some((key, index) => key !== expected[index])
  ) {
    throw new JournalError(400, code);
  }
}

function validateChatName(value) {
  if (
    typeof value !== 'string' ||
    value.length === 0 ||
    value.length > 240 ||
    value.trim() !== value ||
    value === '.' ||
    value === '..' ||
    /[\/\\\u0000-\u001f\u007f]/u.test(value)
  ) {
    throw new JournalError(400, 'invalid_target');
  }
  return value;
}

function normalizeRequest(input) {
  requireExactKeys(
    input,
    ['action', 'executionRoute', 'payload', 'requestId', 'target'],
    'invalid_request',
  );
  if (
    typeof input.requestId !== 'string' ||
    !REQUEST_ID_PATTERN.test(input.requestId)
  ) {
    throw new JournalError(400, 'invalid_request_id');
  }
  if (input.executionRoute !== 'cloud' || input.action !== 'send') {
    throw new JournalError(400, 'unsupported_request');
  }
  requireExactKeys(input.target, ['avatar', 'chat'], 'invalid_target');
  if (
    typeof input.target.avatar !== 'string' ||
    !AVATAR_PATTERN.test(input.target.avatar) ||
    input.target.avatar.includes('..')
  ) {
    throw new JournalError(400, 'invalid_target');
  }
  validateChatName(input.target.chat);
  requireExactKeys(input.payload, ['text'], 'invalid_payload');
  if (typeof input.payload.text !== 'string') {
    throw new JournalError(400, 'invalid_payload');
  }
  if (
    input.payload.text.length === 0 ||
    input.payload.text.length > MAX_TEXT_CHARACTERS ||
    input.payload.text.trim().length === 0
  ) {
    throw new JournalError(400, 'invalid_payload');
  }
  return {
    requestId: input.requestId,
    executionRoute: input.executionRoute,
    action: input.action,
    target: { avatar: input.target.avatar, chat: input.target.chat },
    payload: { text: input.payload.text },
  };
}

function fingerprintOf(request) {
  return JSON.stringify({
    action: request.action,
    executionRoute: request.executionRoute,
    target: request.target,
    payload: request.payload,
  });
}

function validateStoredJob(job, expectedId) {
  if (
    !isPlainObject(job) ||
    job.protocolVersion !== 1 ||
    job.id !== expectedId ||
    !REQUEST_ID_PATTERN.test(job.id) ||
    !Object.values(JOB_STATES).includes(job.state) ||
    !Number.isSafeInteger(job.created) ||
    !Number.isSafeInteger(job.updated) ||
    !Array.isArray(job.steps) ||
    job.steps.length === 0 ||
    typeof job.fingerprint !== 'string'
  ) {
    throw new JournalError(500, 'journal_corrupt');
  }
  const request = {
    requestId: job.id,
    executionRoute: job.executionRoute,
    action: job.action,
    target: job.target,
    payload: job.payload,
  };
  normalizeRequest(request);
  if (fingerprintOf(request) !== job.fingerprint) {
    throw new JournalError(500, 'journal_corrupt');
  }
  for (const step of job.steps) {
    if (
      !isPlainObject(step) ||
      !Object.values(JOB_STATES).includes(step.state) ||
      !Number.isSafeInteger(step.time) ||
      typeof step.reason !== 'string' ||
      step.reason.length > MAX_REASON_CHARACTERS
    ) {
      throw new JournalError(500, 'journal_corrupt');
    }
  }
  return clone(job);
}

/**
 * Single-writer durable job store. Every mutation is serialized, written to a
 * private temporary file, fsynced and atomically renamed over the job file.
 * The journal stores the pending request because a crash must retain the
 * original requestId and parameters; it never copies chat history.
 */
export class Journal {
  constructor({ directory, now = () => Date.now() }) {
    if (typeof directory !== 'string' || directory.length === 0) {
      throw new TypeError('journal directory is required');
    }
    this.directory = path.resolve(directory, 'jobs');
    this.now = now;
    this._jobs = new Map();
    this._tail = Promise.resolve();
  }

  async init() {
    await fsp.mkdir(this.directory, { recursive: true, mode: 0o700 });
    const entries = await fsp.readdir(this.directory, { withFileTypes: true });
    for (const entry of entries) {
      if (!entry.isFile() || !entry.name.endsWith('.json')) continue;
      const id = entry.name.slice(0, -'.json'.length);
      if (!REQUEST_ID_PATTERN.test(id)) {
        throw new JournalError(500, 'journal_corrupt');
      }
      let parsed;
      try {
        parsed = JSON.parse(
          await fsp.readFile(path.join(this.directory, entry.name), 'utf8'),
        );
      } catch {
        throw new JournalError(500, 'journal_corrupt');
      }
      this._jobs.set(id, validateStoredJob(parsed, id));
    }
    await this._recoverInterrupted();
    return this;
  }

  _withLock(operation) {
    const result = this._tail.then(operation, operation);
    this._tail = result.then(
      () => undefined,
      () => undefined,
    );
    return result;
  }

  async _persist(job) {
    const finalPath = path.join(this.directory, `${job.id}.json`);
    temporaryCounter += 1;
    const tempPath = path.join(
      this.directory,
      `.${job.id}.${process.pid}.${temporaryCounter}.tmp`,
    );
    const data = `${JSON.stringify(job, null, 2)}\n`;
    let handle;
    try {
      handle = await fsp.open(tempPath, 'wx', 0o600);
      await handle.writeFile(data, 'utf8');
      await handle.sync();
      await handle.close();
      handle = undefined;
      await fsp.rename(tempPath, finalPath);
      if (process.platform !== 'win32') {
        let directoryHandle;
        try {
          directoryHandle = await fsp.open(this.directory, 'r');
          await directoryHandle.sync();
        } catch {
          // Some filesystems do not permit fsync on directories. The rename
          // is still atomic on the same filesystem.
        } finally {
          await directoryHandle?.close().catch(() => undefined);
        }
      }
    } catch {
      if (handle) await handle.close().catch(() => undefined);
      await fsp.rm(tempPath, { force: true }).catch(() => undefined);
      throw new JournalError(503, 'journal_write_failed');
    }
  }

  async _recoverInterrupted() {
    const ids = [...this._jobs.keys()];
    for (const id of ids) {
      const current = this._jobs.get(id);
      if (current.state !== JOB_STATES.claimed) continue;
      const time = this.now();
      const recovered = {
        ...clone(current),
        state: JOB_STATES.unknown,
        updated: time,
        reason: 'runner_restarted_during_execution',
        steps: [
          ...current.steps,
          {
            state: JOB_STATES.unknown,
            time,
            reason: 'runner_restarted_during_execution',
          },
        ],
      };
      await this._persist(recovered);
      this._jobs.set(id, recovered);
    }
  }

  async createOrGet(input) {
    const request = normalizeRequest(input);
    const fingerprint = fingerprintOf(request);
    return this._withLock(async () => {
      const existing = this._jobs.get(request.requestId);
      if (existing) {
        if (existing.fingerprint !== fingerprint) {
          throw new JournalError(409, 'request_conflict');
        }
        return { job: clone(existing), created: false };
      }
      const time = this.now();
      const job = {
        protocolVersion: 1,
        id: request.requestId,
        executionRoute: request.executionRoute,
        action: request.action,
        target: clone(request.target),
        payload: clone(request.payload),
        fingerprint,
        state: JOB_STATES.queued,
        created: time,
        updated: time,
        reason: '',
        steps: [{ state: JOB_STATES.queued, time, reason: '' }],
        result: null,
      };
      await this._persist(job);
      this._jobs.set(job.id, job);
      return { job: clone(job), created: true };
    });
  }

  get(id) {
    if (typeof id !== 'string' || !REQUEST_ID_PATTERN.test(id)) {
      throw new JournalError(400, 'invalid_request_id');
    }
    const job = this._jobs.get(id);
    return job ? clone(job) : null;
  }

  list({ limit = 50 } = {}) {
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > 200) {
      throw new JournalError(400, 'invalid_limit');
    }
    return [...this._jobs.values()]
      .sort(
        (left, right) =>
          right.created - left.created ||
          (left.id < right.id ? -1 : left.id > right.id ? 1 : 0),
      )
      .slice(0, limit)
      .map(clone);
  }

  async claimNext() {
    return this._withLock(async () => {
      const next = [...this._jobs.values()]
        .filter((job) => job.state === JOB_STATES.queued)
        .sort(
          (left, right) =>
            left.created - right.created ||
            (left.id < right.id ? -1 : left.id > right.id ? 1 : 0),
        )[0];
      if (!next) return null;
      const time = this.now();
      const claimed = {
        ...clone(next),
        state: JOB_STATES.claimed,
        updated: time,
        reason: '',
        steps: [
          ...next.steps,
          { state: JOB_STATES.claimed, time, reason: '' },
        ],
      };
      await this._persist(claimed);
      this._jobs.set(claimed.id, claimed);
      return clone(claimed);
    });
  }

  async complete(id, result) {
    if (
      !isPlainObject(result) ||
      !Number.isSafeInteger(result.chatCount) ||
      result.chatCount < 2 ||
      !Number.isSafeInteger(result.assistantIndex) ||
      result.assistantIndex < 1 ||
      result.assistantIndex >= result.chatCount
    ) {
      throw new JournalError(500, 'invalid_result');
    }
    return this._transition(
      id,
      JOB_STATES.claimed,
      JOB_STATES.done,
      '',
      {
        chatCount: result.chatCount,
        assistantIndex: result.assistantIndex,
      },
    );
  }

  async block(id, reason) {
    this._validateReason(reason);
    return this._transition(
      id,
      JOB_STATES.claimed,
      JOB_STATES.blocked,
      reason,
      null,
    );
  }

  async markUnknown(id, reason) {
    this._validateReason(reason);
    return this._transition(
      id,
      JOB_STATES.claimed,
      JOB_STATES.unknown,
      reason,
      null,
    );
  }

  _validateReason(reason) {
    if (
      typeof reason !== 'string' ||
      reason.length > MAX_REASON_CHARACTERS ||
      !REASON_PATTERN.test(reason)
    ) {
      throw new JournalError(500, 'invalid_reason');
    }
  }

  async _transition(id, expectedState, nextState, reason, result) {
    return this._withLock(async () => {
      const current = this._jobs.get(id);
      if (!current) throw new JournalError(404, 'job_not_found');
      if (current.state !== expectedState) {
        throw new JournalError(409, 'invalid_transition');
      }
      const time = this.now();
      const updated = {
        ...clone(current),
        state: nextState,
        updated: time,
        reason,
        steps: [...current.steps, { state: nextState, time, reason }],
        result: result === null ? null : clone(result),
      };
      await this._persist(updated);
      this._jobs.set(id, updated);
      return clone(updated);
    });
  }
}

export function requestFingerprintForTests(request) {
  return fingerprintOf(normalizeRequest(request));
}
