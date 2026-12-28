import crypto from 'node:crypto';
import http from 'node:http';

import { GatewayError, JournalError } from './errors.mjs';

const MAX_BODY_BYTES = 64 * 1024;

function writeJson(response, status, body, extraHeaders = {}) {
  const bytes = Buffer.from(JSON.stringify(body));
  response.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': bytes.length,
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    ...extraHeaders,
  });
  response.end(bytes);
}

function sameToken(supplied, expectedDigest) {
  const suppliedDigest = crypto
    .createHash('sha256')
    .update(supplied)
    .digest();
  return crypto.timingSafeEqual(suppliedDigest, expectedDigest);
}

function authorized(request, expectedDigest) {
  const header = request.headers.authorization;
  if (typeof header !== 'string' || !header.startsWith('Bearer ')) {
    return false;
  }
  const supplied = header.slice('Bearer '.length);
  if (supplied.length === 0) return false;
  return sameToken(supplied, expectedDigest);
}

async function readJson(request) {
  const contentType = request.headers['content-type'] ?? '';
  if (
    typeof contentType !== 'string' ||
    !contentType.toLowerCase().startsWith('application/json')
  ) {
    throw new GatewayError(415, 'unsupported_media_type');
  }
  const chunks = [];
  let size = 0;
  let tooLarge = false;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) {
      tooLarge = true;
      continue;
    }
    chunks.push(chunk);
  }
  if (tooLarge) throw new GatewayError(413, 'request_too_large');
  const text = Buffer.concat(chunks).toString('utf8');
  if (text.length === 0) throw new GatewayError(400, 'invalid_json');
  try {
    return JSON.parse(text);
  } catch {
    throw new GatewayError(400, 'invalid_json');
  }
}

/**
 * Token-protected, loopback-first HTTP gateway. It exposes only job
 * submission and status; browser/session handling stays in the worker.
 */
export async function startGateway({
  host = '127.0.0.1',
  port = 18400,
  token,
  journal,
  onJobQueued = () => undefined,
  onInternalError = () => undefined,
}) {
  if (typeof token !== 'string' || token.length < 16) {
    throw new TypeError('gateway token must be at least 16 characters');
  }
  if (!journal) throw new TypeError('journal is required');
  const expectedDigest = crypto.createHash('sha256').update(token).digest();

  const server = http.createServer(async (request, response) => {
    try {
      const url = new URL(request.url ?? '/', 'http://runner.invalid');
      const pathname = url.pathname;
      if (request.method === 'GET' && pathname === '/healthz') {
        writeJson(response, 200, { ok: true });
        return;
      }
      if (!pathname.startsWith('/v1/')) {
        throw new GatewayError(404, 'not_found');
      }
      if (!authorized(request, expectedDigest)) {
        writeJson(
          response,
          401,
          { error: { code: 'unauthorized' } },
          { 'www-authenticate': 'Bearer' },
        );
        return;
      }
      if (pathname === '/v1/jobs') {
        if (request.method === 'POST') {
          const input = await readJson(request);
          const { job, created } = await journal.createOrGet(input);
          if (created) {
            try {
              onJobQueued(job.id);
            } catch {
              onInternalError();
            }
          }
          writeJson(response, created ? 202 : 200, { job });
          return;
        }
        if (request.method === 'GET') {
          const rawLimit = url.searchParams.get('limit');
          let limit = 50;
          if (rawLimit !== null) {
            if (!/^[0-9]{1,3}$/.test(rawLimit)) {
              throw new GatewayError(400, 'invalid_limit');
            }
            limit = Number(rawLimit);
          }
          try {
            writeJson(response, 200, { jobs: journal.list({ limit }) });
          } catch (error) {
            if (error instanceof JournalError) throw error;
            throw error;
          }
          return;
        }
        writeJson(
          response,
          405,
          { error: { code: 'method_not_allowed' } },
          { allow: 'GET, POST' },
        );
        return;
      }
      const match = /^\/v1\/jobs\/([^/]+)$/u.exec(pathname);
      if (match) {
        if (request.method !== 'GET') {
          writeJson(
            response,
            405,
            { error: { code: 'method_not_allowed' } },
            { allow: 'GET' },
          );
          return;
        }
        const job = journal.get(match[1]);
        if (!job) throw new GatewayError(404, 'job_not_found');
        writeJson(response, 200, { job });
        return;
      }
      throw new GatewayError(404, 'not_found');
    } catch (error) {
      if (error instanceof GatewayError || error instanceof JournalError) {
        writeJson(response, error.status, { error: { code: error.code } });
        return;
      }
      onInternalError();
      if (!response.headersSent) {
        writeJson(response, 500, { error: { code: 'internal_error' } });
      } else {
        response.destroy();
      }
    }
  });

  server.on('clientError', (_error, socket) => {
    if (socket.writable) {
      socket.end(
        'HTTP/1.1 400 Bad Request\r\nConnection: close\r\nContent-Length: 0\r\n\r\n',
      );
    } else {
      socket.destroy();
    }
  });

  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(port, host, () => {
      server.off('error', reject);
      resolve();
    });
  });
  const address = server.address();
  const actualPort =
    typeof address === 'object' && address !== null ? address.port : port;
  return {
    server,
    host,
    port: actualPort,
    url: `http://${host}:${actualPort}`,
    async close() {
      await new Promise((resolve) => {
        server.close(() => resolve());
        server.closeIdleConnections?.();
      });
    },
  };
}
