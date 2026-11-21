// Boots katago-service against real KataGo and the two networks, and checks
// what the game server will rely on. Not part of check-server-rules.sh: it
// needs a KataGo install and about 130 MB of networks, which no other
// checker does.
//
//   KATAGO_MODEL=... KATAGO_HUMAN_MODEL=... node scripts/check-katago-service.mjs
import { spawn } from 'node:child_process';
import assert from 'node:assert/strict';

const model = process.env.KATAGO_MODEL;
const humanModel = process.env.KATAGO_HUMAN_MODEL;
if (!model || !humanModel) {
  console.error('Set KATAGO_MODEL and KATAGO_HUMAN_MODEL.');
  process.exit(2);
}

const PORT = Number(process.env.KATAGO_CHECK_PORT) || 3031;
const TOKEN = 'check-token';
const base = `http://localhost:${PORT}`;
const service = spawn('node', ['katago-service/server.mjs'], {
  env: { ...process.env, PORT: String(PORT), KATAGO_TOKEN: TOKEN },
  stdio: ['ignore', 'inherit', 'inherit'],
});
const stop = () => service.kill();
process.on('exit', stop);

const auth = { Authorization: `Bearer ${TOKEN}` };
async function call(path, { method = 'GET', body, headers = auth } = {}) {
  const res = await fetch(base + path, {
    method,
    headers: { 'Content-Type': 'application/json', ...headers },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}
const move = (body) => call('/move', { method: 'POST', body });

const request = { size: 9, komi: 6.5, moves: [], colorToMove: 'black', profile: 'rank_5k' };

// Waiting for the engine to load and warm up is the slow part.
for (let i = 0; i < 120; i++) {
  try {
    const health = await call('/health');
    if (health.status === 200) break;
  } catch {}
  await new Promise((r) => setTimeout(r, 1000));
}
assert.equal((await call('/health')).body.ok, true, 'engine never came up');

console.log('refuses a request without the token');
assert.equal((await call('/health', { headers: {} })).status, 401);
assert.equal((await call('/health', { headers: { Authorization: 'Bearer nope' } })).status, 401);

console.log('refuses anything that is not a position, including text meant for the engine');
for (const bad of [
  { ...request, size: 25 },
  { ...request, size: 9.5 },
  { ...request, komi: 'six' },
  { ...request, colorToMove: 'red' },
  { ...request, profile: 'rank_5k\nquit' },
  { ...request, profile: 'rank_5k; quit' },
  { ...request, profile: 'rank_100k' },
  { ...request, moves: [{ color: 'black', vertex: 'D4\nquit' }] },
  { ...request, moves: [{ color: 'black', vertex: 'I4' }] },
  { ...request, moves: 'D4' },
]) {
  const res = await move(bad);
  assert.equal(res.status, 400, JSON.stringify(bad));
}
assert.equal((await call('/move', { method: 'POST', body: 'x'.repeat(100) })).status, 400);
assert.equal((await call('/nowhere')).status, 404);

console.log('answers an empty board with a move on the board');
const vertexRe = /^[A-HJ-T](?:[1-9])$/;
const first = await move(request);
assert.equal(first.status, 200);
assert.match(first.body.vertex, vertexRe);

console.log('never plays on a stone that is already there');
const occupied = [
  { color: 'black', vertex: 'E5' },
  { color: 'white', vertex: 'D5' },
  { color: 'black', vertex: 'D4' },
  { color: 'white', vertex: 'E4' },
];
for (const profile of ['rank_20k', 'rank_5k', 'rank_1d', 'rank_9d']) {
  const res = await move({ ...request, moves: occupied, colorToMove: 'black', profile });
  assert.equal(res.status, 200, profile);
  assert.ok(vertexRe.test(res.body.vertex) || res.body.vertex.toLowerCase() === 'pass', res.body.vertex);
  assert.ok(!occupied.some((m) => m.vertex === res.body.vertex), `${profile} played on ${res.body.vertex}`);
}

console.log('plays a handicap game: several black stones in a row, then white');
const handicap = [
  { color: 'black', vertex: 'C3' },
  { color: 'black', vertex: 'G7' },
];
const reply2 = await move({ ...request, komi: 0.5, moves: handicap, colorToMove: 'white' });
assert.equal(reply2.status, 200);
assert.ok(!handicap.some((m) => m.vertex === reply2.body.vertex));

console.log('answers two requests made at once, one after the other');
const [a, b] = await Promise.all([move(request), move({ ...request, profile: 'rank_1d' })]);
assert.equal(a.status, 200);
assert.equal(b.status, 200);

console.log('all katago-service checks passed');
stop();
