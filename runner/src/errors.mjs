/**
 * A safe error that may be recorded as a terminal job reason. Only short
 * machine-readable codes are accepted so bodies, prompts and credentials
 * cannot accidentally end up in the journal or API response.
 */
export class WorkerBlockedError extends Error {
  constructor(reason = 'blocked_before_effect') {
    super(reason);
    this.name = 'WorkerBlockedError';
    this.reason = safeReason(reason, 'blocked_before_effect');
  }
}

export class WorkerUnknownError extends Error {
  constructor(reason = 'outcome_unknown') {
    super(reason);
    this.name = 'WorkerUnknownError';
    this.reason = safeReason(reason, 'outcome_unknown');
  }
}

export class JournalError extends Error {
  constructor(status, code) {
    super(code);
    this.name = 'JournalError';
    this.status = status;
    this.code = code;
  }
}

export class GatewayError extends Error {
  constructor(status, code) {
    super(code);
    this.name = 'GatewayError';
    this.status = status;
    this.code = code;
  }
}

const REASON_PATTERN = /^[a-z][a-z0-9_.-]{1,63}$/;

export function safeReason(value, fallback) {
  return typeof value === 'string' && REASON_PATTERN.test(value)
    ? value
    : fallback;
}
