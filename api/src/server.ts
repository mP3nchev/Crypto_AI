// What both ports share: one line of log for each request, without body, query, cookie, token or address, and errors as {code, message}.
import type { Socket } from 'node:net';
import Fastify, { type ConnectionError, type FastifyError, type FastifyInstance } from 'fastify';
import { DbError } from './db.ts';

export const problem = (status: number, code: string, message = code) => Object.assign(Error(message), { statusCode: status, code, ours: true });

// What Node answers by itself, before there is a request: not HTTP, headers over 16 kB, or a request that did not arrive within 60 seconds.
function broken(e: ConnectionError, socket: Socket) {
  if (e.code !== 'ECONNRESET' && socket.writable) {
    const [status, code] = e.code === 'ERR_HTTP_REQUEST_TIMEOUT' ? ['408 Request Timeout', 'REQUEST_TIMEOUT'] : e.code === 'HPE_HEADER_OVERFLOW' ? ['431 Request Header Fields Too Large', 'HEADERS_TOO_LARGE'] : ['400 Bad Request', 'BAD_REQUEST'];
    const body = JSON.stringify({ code, message: code });
    socket.write(`HTTP/1.1 ${status}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ${body.length}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n${body}`);
  }
  socket.destroy(e);
}

export function server(port: string, options: { bodyLimit: number; trustedProxy?: string; sqlDetails: boolean; log: (line: object) => void }): FastifyInstance {
  const { trustedProxy } = options;
  const app = Fastify({
    logger: false, clientErrorHandler: broken, bodyLimit: options.bodyLimit, requestTimeout: 60_000, keepAliveTimeout: 70_000,
    // Only the last hop is believed, and only when it is the proxy: the rest of X-Forwarded-For is written by the client.
    trustProxy: trustedProxy ? (address: string, hop: number) => hop === 0 && address.replace('::ffff:', '') === trustedProxy : false,
  });
  app.addHook('onSend', async (_req, reply) => { reply.header('cache-control', 'no-store').header('x-content-type-options', 'nosniff'); });
  app.addHook('onResponse', async (req, reply) => {
    if (req.url === '/healthz' && reply.statusCode === 200) return;
    options.log({ t: new Date().toISOString(), port, method: req.method, route: req.routeOptions.url ?? 'unknown', status: reply.statusCode, ms: Math.round(reply.elapsedTime), code: reply.getHeader('x-error') });
  });
  app.setNotFoundHandler(async (_req, reply) => { reply.code(404).send({ code: 'NOT_FOUND', message: 'NOT_FOUND' }); });
  app.setErrorHandler(async (e: FastifyError & { ours?: boolean }, _req, reply) => {
    let status = e.statusCode ?? 500, code = 'INTERNAL', message = 'INTERNAL';
    if (e instanceof DbError) {
      ({ status, code, message } = e.reply);
      if (!options.sqlDetails) code = message = status === 400 ? 'BAD_REQUEST' : status === 503 ? 'UNAVAILABLE' : 'INTERNAL';
      if (!options.sqlDetails && status === 403) status = 500; // a wrong right in the database is not the fault of the visitor
    } else if (e.ours) ({ code, message } = e);
    else if (status === 413) code = message = 'BODY_TOO_LARGE';
    else if (status === 415) code = message = 'JSON_ONLY';
    else if (status < 500) { status = 400; code = message = 'BAD_REQUEST'; }
    reply.header('x-error', e instanceof DbError ? e.reply.code : code).code(status).send({ code, message });
  });
  return app;
}
