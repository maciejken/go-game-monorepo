#!/usr/bin/env node
// Stands in for katago-service in the checkers: the same two routes, but
// the moves are the ones a checker has queued instead of KataGo's, so the
// game server's side of the conversation can be tested without a KataGo
// install. Started by check-server-rules.sh before the server, which asks
// it whether it is up the moment it starts.
//
//   node scripts/fake-katago-service.mjs <port>      (token in KATAGO_TOKEN)
//
// Beyond what the real one answers, a checker steers it:
//   POST /control  {replies: ["E5", ...], fail: 1}   queue moves / fail the next n
//   GET  /requests                                   every /move body seen so far
import { createServer } from 'node:http';

const port = Number(process.argv[2]);
const token = process.env.KATAGO_TOKEN;
if (!port || !token) {
  console.error('usage: KATAGO_TOKEN=... fake-katago-service.mjs <port>');
  process.exit(2);
}

let replies = [];
let failures = 0;
let seen = [];

function readBody(req) {
  return new Promise((resolve) => {
    let raw = '';
    req.on('data', (chunk) => (raw += chunk));
    req.on('end', () => resolve(raw ? JSON.parse(raw) : null));
  });
}

createServer(async (req, res) => {
  const send = (status, body) => {
    res.writeHead(status, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(body));
  };
  if (req.headers.authorization !== `Bearer ${token}`) {
    return send(401, { error: 'unauthorized' });
  }
  if (req.method === 'GET' && req.url === '/health') {
    return send(200, { ok: true });
  }
  if (req.method === 'GET' && req.url === '/requests') {
    return send(200, seen);
  }
  if (req.method === 'POST' && req.url === '/control') {
    const body = await readBody(req);
    replies = body.replies ?? replies;
    failures = body.fail ?? failures;
    if (body.reset) {
      seen = [];
    }
    return send(200, { ok: true });
  }
  if (req.method === 'POST' && req.url === '/move') {
    seen.push(await readBody(req));
    if (failures > 0) {
      failures -= 1;
      return send(502, { error: 'engine failed' });
    }
    return send(200, { vertex: replies.shift() ?? 'pass' });
  }
  return send(404, { error: 'not found' });
}).listen(port);
