#!/usr/bin/env node
// Games against KataGo, as far as the game server is concerned: what it
// asks katago-service for, what it does with the answer, and what it
// remembers about the player's choice. The service itself is not under
// test here — a stand-in answers with moves this checker queues
// (scripts/fake-katago-service.mjs), so no KataGo is needed.
//
//   node scripts/check-server-katago.mjs [baseUrl] [katagoUrl] [token]
//
// Starts nothing: the server must have been started with KATAGO_URL and
// KATAGO_TOKEN naming the stand-in, which check-server-rules.sh does.
const base = process.argv[2] ?? 'http://localhost:3010';
const katago = process.argv[3] ?? 'http://localhost:3013';
const token = process.argv[4] ?? process.env.KATAGO_TOKEN ?? 'suitekatago';

const failures = [];
let checked = 0;

function expect(condition, describe) {
  checked += 1;
  if (!condition) {
    failures.push(describe);
  }
}

function session() {
  let cookie = '';
  return async function call(method, urlPath, body) {
    const response = await fetch(`${base}${urlPath}`, {
      method,
      headers: { 'Content-Type': 'application/json', ...(cookie ? { Cookie: cookie } : {}) },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const setCookie = response.headers.get('set-cookie');
    if (setCookie) {
      cookie = setCookie.split(';')[0];
    }
    const text = await response.text();
    try {
      return { status: response.status, body: text ? JSON.parse(text) : null };
    } catch {
      return { status: response.status, body: { error: text.slice(0, 120) } };
    }
  };
}

async function steer(body) {
  await fetch(`${katago}/control`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
}

async function requestsSeen() {
  const res = await fetch(`${katago}/requests`, { headers: { Authorization: `Bearer ${token}` } });
  return res.json();
}

// The computer's move is asked for after the request that caused it has
// been answered, so it is waited for rather than expected.
async function until(describe, read, test) {
  for (let i = 0; i < 50; i++) {
    const value = await read();
    if (test(value)) {
      return value;
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  expect(false, `never happened: ${describe}`);
  return read();
}

const suffix = Date.now().toString(36).slice(-5);
const player = session();
await player('POST', '/api/auth/register', { username: `kg${suffix}`, password: 'password123' });

// --- Offered, because the service answers -------------------------------

const me = await player('GET', '/api/auth/me');
expect(me.body?.features?.katago === true, `the mode was not offered: ${JSON.stringify(me.body?.features)}`);

// --- A game: what is asked, and what is done with the answer ------------

await steer({ reset: true, replies: ['E5'], fail: 0 });
const created = await player('POST', '/api/games', {
  mode: 'katago', size: 9, handicap: 0, komi: 6.5, color: 'white', rank: '1d',
});
expect(created.status === 201, `creating: ${created.status} ${created.body?.error}`);
const id = created.body?.id;

// The player is white, so KataGo (black) opens: E5 on a 9x9 board is the middle.
const opened = await until('the opening move', () => player('GET', `/api/games/${id}`), (g) => g.body?.board?.[4]?.[4] === 'black');
expect(opened.body?.katagoRank === '1d', `rank was ${opened.body?.katagoRank}`);
expect(opened.body?.isAiOpponent === true, 'the opponent is not the computer account');
// The computer plays as its own account, not as GNU Go.
expect(opened.body?.blackUsername === 'katago', `KataGo played as ${opened.body?.blackUsername}`);

const [first] = await requestsSeen();
expect(first?.size === 9 && first?.komi === 6.5, `size/komi sent: ${JSON.stringify(first)}`);
expect(first?.colorToMove === 'black' && first?.moves?.length === 0, `position sent: ${JSON.stringify(first)}`);
expect(first?.profile === 'rank_1d', `profile sent: ${first?.profile}`);

// The player answers at C7 (x=2, y=2); KataGo passes. A pass is a move like
// any other: the turn comes back, and one pass does not end the game.
await steer({ replies: ['pass'] });
const answered = await player('POST', `/api/games/${id}/moves`, { x: 2, y: 2, color: 'white' });
expect(answered.status === 200 || answered.status === 201, `the player's move: ${answered.status} ${answered.body?.error}`);
const seen = await until('the second request', requestsSeen, (all) => all.length >= 2);
const second = seen[1];
expect(
  JSON.stringify(second?.moves) === JSON.stringify([{ color: 'black', vertex: 'E5' }, { color: 'white', vertex: 'C7' }]),
  `history sent: ${JSON.stringify(second?.moves)}`,
);
const afterPass = await until('the pass', () => player('GET', `/api/games/${id}`), (g) => g.body?.currentColor === 'white');
expect(afterPass.body?.status === 'in_progress', `one pass ended the game: ${afterPass.body?.status}`);

// --- The account is KataGo's alone -------------------------------------

const taken = await session()('POST', '/api/auth/register', { username: 'katago', password: 'password123' });
expect(taken.status >= 400, `somebody registered as katago: ${taken.status}`);
const found = await player('GET', '/api/users/search?q=kata');
expect(
  found.body?.some((r) => r.username === 'katago' && r.isAi === true && r.engine === 'katago'),
  `search for kata: ${JSON.stringify(found.body)}`,
);

// --- A rank that is not one of the ranks is the default, not an error ---

await steer({ replies: [], fail: 0 });
const odd = await player('POST', '/api/games', { mode: 'katago', size: 9, handicap: 0, komi: 6.5, color: 'black', rank: '99z' });
expect(odd.status === 201, `an odd rank was refused: ${odd.status}`);
const oddGame = await player('GET', `/api/games/${odd.body?.id}`);
expect(oddGame.body?.katagoRank === '5k', `an odd rank became ${oddGame.body?.katagoRank}`);

// A beginner level is the device's: the service is never asked to play one.
const beginner = await player('POST', '/api/games', { mode: 'katago', size: 9, handicap: 0, komi: 6.5, color: 'black', rank: 'b3' });
const beginnerGame = await player('GET', `/api/games/${beginner.body?.id}`);
expect(beginnerGame.body?.katagoRank === '5k', `a beginner level in a game the server plays became ${beginnerGame.body?.katagoRank}`);

// --- An engine that does not answer leaves the game waiting -------------

await steer({ reset: true, replies: [], fail: 1 });
const stalled = await player('POST', '/api/games', {
  mode: 'katago', size: 9, handicap: 0, komi: 6.5, color: 'white', rank: '5k',
});
const stalledId = stalled.body?.id;
const waiting = await until('the stalled mark', () => player('GET', `/api/games/${stalledId}`), (g) => g.body?.aiStalled === true);
expect(waiting.body?.board?.flat().every((point) => point === null), 'a move was made although the engine failed');

// Asking again — the player's nudge — goes to the same engine and clears it.
await steer({ replies: ['D4'], fail: 0 });
const nudge = await player('POST', `/api/games/${stalledId}/recompute-ai-move`);
expect(nudge.status === 202, `the nudge: ${nudge.status} ${nudge.body?.error}`);
const recovered = await until('the retried move', () => player('GET', `/api/games/${stalledId}`), (g) => g.body?.board?.[5]?.[3] === 'black');
expect(recovered.body?.aiStalled === false, 'the game still says it is stalled after a move');

// --- What the next new game starts from ---------------------------------

const recent = await player('GET', '/api/games/recent-vs?ai=katago');
expect(recent.body?.katagoRank === '5k', `the remembered rank: ${JSON.stringify(recent.body)}`);

// GNU Go is retired, so asking about it (as an older client does, with
// ai=1) is a question without an opponent in it.
const gnugoHistory = await player('GET', '/api/games/recent-vs?ai=1');
expect(gnugoHistory.status === 400, `asking for GNU Go's history: got ${gnugoHistory.status}, expected a refusal`);

const saved = await player('PUT', '/api/quick-game-preset', {
  mode: 'katago', size: 9, handicap: 0, komi: 6.5, timeControl: 'standard', color: 'black', katagoRank: '3d',
});
expect(saved.body?.mode === 'katago' && saved.body?.katagoRank === '3d', `the preset: ${JSON.stringify(saved.body)}`);
const reread = await player('GET', '/api/quick-game-preset');
expect(reread.body?.mode === 'katago' && reread.body?.katagoRank === '3d', `the preset read back: ${JSON.stringify(reread.body)}`);

// The preset for the computer on the device may name a beginner level; the one
// the server plays may not.
const deviceBeginner = await player('PUT', '/api/quick-game-preset', {
  mode: 'computer', size: 9, handicap: 2, komi: 0.5, timeControl: null, color: 'black', katagoRank: 'b2',
});
expect(deviceBeginner.body?.mode === 'computer' && deviceBeginner.body?.katagoRank === 'b2' && deviceBeginner.body?.handicap === 2,
  `the computer preset at a beginner level: ${JSON.stringify(deviceBeginner.body)}`);
const serverBeginner = await player('PUT', '/api/quick-game-preset', {
  mode: 'katago', size: 9, handicap: 0, komi: 6.5, timeControl: 'standard', color: 'black', katagoRank: 'b2',
});
expect(serverBeginner.body?.mode === 'katago' && serverBeginner.body?.katagoRank === '5k', `the server's KataGo preset at a beginner level: ${JSON.stringify(serverBeginner.body)}`);

if (failures.length > 0) {
  console.error(`${failures.length} of ${checked} checks failed:`);
  for (const failure of failures) {
    console.error(`  - ${failure}`);
  }
  process.exit(1);
}
console.log(`katago: ${checked} checks passed`);
