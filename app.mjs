import { createServer } from 'node:http';

const server = createServer((request, response) => {
  const healthy = request.method === 'GET' && request.url === '/healthz';
  const body = healthy ? { status: 'ok' } : { error: 'not found' };

  response.writeHead(healthy ? 200 : 404, {
    'content-type': 'application/json',
  });
  response.end(JSON.stringify(body));
});

server.listen(8080, '0.0.0.0');
process.on('SIGTERM', () => server.close());
