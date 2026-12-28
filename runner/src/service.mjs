import {
  JournalError,
  WorkerBlockedError,
  WorkerUnknownError,
  safeReason,
} from './errors.mjs';

/**
 * Serial task dispatcher. A job is claimed durably before the injected worker
 * sees it. Only worker-blocked failures (raised before any side effect) become
 * `blocked`; every unexpected or post-effect failure becomes `unknown`, which
 * is terminal and is never retried automatically.
 */
export class RunnerService {
  constructor({ journal, worker, onLog = () => undefined }) {
    if (!journal || !worker || typeof worker.execute !== 'function') {
      throw new TypeError('journal and worker.execute are required');
    }
    this.journal = journal;
    this.worker = worker;
    this.onLog = onLog;
    this._running = false;
    this._active = null;
    this._notify = false;
  }

  start() {
    if (this._running) return;
    this._running = true;
    this._kick();
  }

  notifyJobQueued() {
    this._notify = true;
    this._kick();
  }

  _kick() {
    if (!this._running || this._active) return;
    this._notify = false;
    this._active = this._pump().finally(() => {
      this._active = null;
      if (this._running && this._notify) this._kick();
    });
  }

  async _pump() {
    while (this._running) {
      let job;
      try {
        job = await this.journal.claimNext();
      } catch {
        this._log('queue_error', null, '', 'journal_claim_failed');
        return;
      }
      if (!job) return;
      await this._execute(job);
    }
  }

  async _execute(job) {
    try {
      const result = await this.worker.execute(job);
      await this.journal.complete(job.id, result);
      this._log('job_state', job.id, 'done', '');
    } catch (error) {
      if (error instanceof WorkerBlockedError) {
        const reason = safeReason(error.reason, 'blocked_before_effect');
        await this._recordFailure(job, (id) => this.journal.block(id, reason));
        this._log('job_state', job.id, 'blocked', reason);
        return;
      }
      const reason =
        error instanceof WorkerUnknownError
          ? safeReason(error.reason, 'outcome_unknown')
          : 'worker_internal_error';
      await this._recordFailure(job, (id) =>
        this.journal.markUnknown(id, reason),
      );
      this._log('job_state', job.id, 'unknown', reason);
    }
  }

  async _recordFailure(job, transition) {
    try {
      await transition(job.id);
    } catch (error) {
      // A journal write failure leaves the job `claimed` on disk. A later
      // restart turns that claim into `unknown` rather than re-executing it.
      this._log(
        'journal_error',
        job.id,
        '',
        error instanceof JournalError ? error.code : 'journal_write_failed',
      );
    }
  }

  _log(event, id, state, reason) {
    try {
      this.onLog({
        event,
        ...(id ? { id } : {}),
        ...(state ? { state } : {}),
        ...(reason ? { reason } : {}),
      });
    } catch {
      // Logging must never affect job correctness.
    }
  }

  async drain() {
    while (this._active) {
      await this._active;
    }
  }

  async stop() {
    this._running = false;
    await this.drain();
  }
}
