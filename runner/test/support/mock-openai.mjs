import http from 'node:http';

function sendJson(response, status, body) {
  const bytes = Buffer.from(JSON.stringify(body));
  response.writeHead(status, {
    'content-type': 'application/json',
    'content-length': bytes.length,
  });
  response.end(bytes);
}

/**
 * Deterministic OpenAI-compatible endpoint used only by isolated fixtures.
 * It records synthetic request bodies in memory for assertions and never
 * persists prompts, credentials or response content.
 */
export async function startMockOpenAi({ replyParts, delayMs = 0 } = {}) {
  const parts = replyParts ?? ['<content>STGo fixture reply.</content>'];
  const requests = [];
  let replyCount = 0;

  const server = http.createServer(async (request, response) => {
    const chunks = [];
    for await (const chunk of request) chunks.push(chunk);
    const raw = Buffer.concat(chunks).toString('utf8');
    let body = null;
    if (raw) {
      try {
        body = JSON.parse(raw);
      } catch {
        sendJson(response, 400, { error: { message: 'invalid json' } });
        return;
      }
    }

    requests.push({
      method: request.method,
      url: request.url,
      body,
      authorization: typeof request.headers.authorization === 'string',
    });

    if (request.method === 'GET' && request.url?.startsWith('/v1/models')) {
      sendJson(response, 200, {
        object: 'list',
        data: [
          {
            id: 'stgo-fixture-model',
            object: 'model',
            created: 1790000000,
            owned_by: 'stgo-fixture',
          },
        ],
      });
      return;
    }

    if (request.method === 'POST' && request.url?.startsWith('/v1/chat/completions')) {
      const reply = parts[Math.min(replyCount, parts.length - 1)];
      replyCount += 1;
      const model = typeof body?.model === 'string' ? body.model : 'stgo-fixture-model';
      const created = 1790000000;
      if (body?.stream === true) {
        response.writeHead(200, {
          'content-type': 'text/event-stream',
          'cache-control': 'no-cache',
          connection: 'keep-alive',
        });
        const pieces = [reply.slice(0, Math.max(1, Math.floor(reply.length / 2))), reply.slice(Math.max(1, Math.floor(reply.length / 2)))];
        for (let index = 0; index < pieces.length; index += 1) {
          if (delayMs > 0) await new Promise((resolve) => setTimeout(resolve, delayMs));
          const chunk = {
            id: 'chatcmpl-stgo-fixture',
            object: 'chat.completion.chunk',
            created,
            model,
            choices: [
              {
                index: 0,
                delta: index === 0 ? { role: 'assistant', content: pieces[index] } : { content: pieces[index] },
                finish_reason: null,
              },
            ],
          };
          response.write(`data: ${JSON.stringify(chunk)}\n\n`);
        }
        const stop = {
          id: 'chatcmpl-stgo-fixture',
          object: 'chat.completion.chunk',
          created,
          model,
          choices: [{ index: 0, delta: {}, finish_reason: 'stop' }],
        };
        response.write(`data: ${JSON.stringify(stop)}\n\n`);
        response.write('data: [DONE]\n\n');
        response.end();
        return;
      }
      sendJson(response, 200, {
        id: 'chatcmpl-stgo-fixture',
        object: 'chat.completion',
        created,
        model,
        choices: [{ index: 0, message: { role: 'assistant', content: reply }, finish_reason: 'stop' }],
        usage: { prompt_tokens: 12, completion_tokens: 8, total_tokens: 20 },
      });
      return;
    }

    sendJson(response, 404, { error: { message: 'not found' } });
  });

  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const address = server.address();
  if (!address || typeof address === 'string') throw new Error('mock server failed to bind');

  return {
    port: address.port,
    baseUrl: `http://127.0.0.1:${address.port}/v1`,
    requests,
    close: () => new Promise((resolve) => server.close(resolve)),
  };
}
