import { createServer } from 'node:http';
import { query } from './db.mjs';

const maxBodyBytes = 64 * 1024;
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;

function json(response, status, body) {
  response.writeHead(status, { 'Content-Type': 'application/json' });
  response.end(JSON.stringify(body));
}

async function createPaste(request, response) {
  const chunks = [];
  let length = 0;
  for await (const chunk of request.iterator({ destroyOnReturn: false })) {
    length += chunk.length;
    if (length > maxBodyBytes) {
      response.setHeader('Connection', 'close');
      return json(response, 413, { error: 'request body is too large' });
    }
    chunks.push(chunk);
  }

  let input;
  try {
    input = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    return json(response, 400, { error: 'invalid JSON' });
  }

  if (typeof input?.body !== 'string' || !input.body.trim() || input.body.includes('\0')) {
    return json(response, 400, { error: 'body must be non-empty text without NUL' });
  }

  const { rows } = await query(
    'INSERT INTO public.pastes (body) VALUES ($1) RETURNING id, body, created_at',
    [input.body],
  );
  response.setHeader('Location', `/pastes/${rows[0].id}`);
  return json(response, 201, rows[0]);
}

async function handle(request, response) {
  const path = request.url.split('?')[0];
  if (request.method === 'GET' && path === '/healthz') {
           response.setHeader('X-Rollback-Drill', 'v2');
    return json(response, 200, { status: 'ok' });
  }
  if (request.method === 'POST' && path === '/pastes') {
    return createPaste(request, response);
  }
  if (request.method === 'GET' && path.startsWith('/pastes/')) {
    const id = path.slice('/pastes/'.length);
    if (!uuid.test(id)) return json(response, 400, { error: 'invalid paste ID' });

    const { rows } = await query(
      'SELECT id, body, created_at FROM public.pastes WHERE id = $1',
      [id],
    );
    if (!rows[0]) return json(response, 404, { error: 'paste not found' });
    return json(response, 200, rows[0]);
  }
  return json(response, 404, { error: 'not found' });
}

const server = createServer({ requestTimeout: 15000 }, (request, response) => {
  handle(request, response).catch(error => {
    console.error('paste-api request failed:', error.code ?? error.name);
    json(response, 503, { error: 'service temporarily unavailable' });
  });
});

server.listen(8080, '0.0.0.0');
process.on('SIGTERM', () => server.close());
