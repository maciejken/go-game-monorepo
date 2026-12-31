#!/usr/bin/env node
// Stored boards are a cache of what replaying the log produces, and a game
// that finishes keeps only its last — the server prunes the rest, and
// scripts/prune-snapshots.mjs catches up the games that finished before it
// did. This checks what has to be true for that to be safe: the boards it
// deletes were reproducible, review mode reads the same either way, and the
// superko rule still bites when there is nothing stored to compare
// against.
//
//   node scripts/check-server-replay.mjs <baseUrl> <dbPath>
//
// Needs the database file as well as the API, because pruning is the
// thing being tested.
import Database from 'better-sqlite3';

const base = process.argv[2] ?? 'http://localhost:3010';
const dbPath = process.argv[3];

const failures = [];
let checked = 0;

function expect(condition, describe) {
  checked += 1;
  if (!condition) {
    failures.push(describe);
  }
}

let cookie = '';

async function call(method, urlPath, body) {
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
}

// Deletes every stored board for a game but its last, which is what
// pruning does to a finished one.
function pruneStoredBoards(gameId) {
  const db = new Database(dbPath);
  const removed = db
    .prepare(
      `DELETE FROM snapshots
        WHERE game_id = ?
          AND move_number < (SELECT MAX(move_number) FROM snapshots WHERE game_id = ?)`,
    )
    .run(gameId, gameId).changes;
  db.close();
  return removed;
}

// And every last one of them, which is further than anything does in
// earnest: a game left with nothing but its log.
function clearStoredBoards(gameId) {
  const db = new Database(dbPath);
  db.prepare('DELETE FROM snapshots WHERE game_id = ?').run(gameId);
  db.close();
}

const username = `rp${Date.now().toString(36).slice(-6)}`;
await call('POST', '/api/auth/register', { username, password: 'password123' });

// --- A finished game reads the same with its boards gone ----------------

const played = (await call('POST', '/api/games', { size: 9, handicap: 2, mode: 'local', color: 'black' })).body;
// A handicap game, so the replay has to get the placement and the
// white-moves-first numbering right as well as the moves. Black's second
// move takes the corner stone: a replay that places stones without
// resolving captures diverges there and nowhere else.
const opening = [
  ['white', 0, 0],
  ['black', 1, 0],
  ['white', 8, 8],
  ['black', 0, 1],
  ['white', 4, 4],
  ['black', 5, 5],
];
// Then enough quiet moves to cross a couple of keyframes, since what is
// being checked is that the boards between them can be reconstructed.
// Only points whose coordinates sum to an even number, which are never
// adjacent to each other, so nothing is captured or surrounded by
// accident — minus the ones already taken and the corner, where a stone
// would now be suicide.
const taken = new Set(['0,0', '8,8', '4,4', '5,5', '2,6', '6,2']);
const quiet = [];
for (let y = 0; y < 9 && quiet.length < 24; y += 1) {
  for (let x = 0; x < 9 && quiet.length < 24; x += 1) {
    if ((x + y) % 2 === 0 && !taken.has(`${x},${y}`)) {
      quiet.push([quiet.length % 2 === 0 ? 'white' : 'black', x, y]);
    }
  }
}

for (const [color, x, y] of [...opening, ...quiet]) {
  const response = await call('POST', `/api/games/${played.id}/moves`, { x, y, color });
  expect(response.status < 400, `playing out the finished game: ${color} ${x},${y} (${response.body?.error})`);
}
// The point of the exercise: what the replay produces has to equal what
// was stored at the time, position for position. Comparing the history
// with itself before and after pruning would pass just as happily with a
// replay that is wrong in the same way twice.
//
// It happens here, while the game is still being played and still has
// every board it wrote, because finishing it is what deletes them.
const inPlay = (await call('GET', `/api/games/${played.id}/history`)).body;
expect(inPlay?.moves?.length > 0, 'the game has no history to compare');

let storedInPlay = 0;
let lastStoredMove = -1;
{
  const db = new Database(dbPath, { readonly: true });
  const snapshots = db
    .prepare('SELECT move_number, state FROM snapshots WHERE game_id = ? ORDER BY move_number')
    .all(played.id);
  db.close();
  expect(snapshots.length > 1, `the game stored ${snapshots.length} boards, too few to be pruned to one`);
  storedInPlay = snapshots.length;
  lastStoredMove = snapshots.at(-1)?.move_number ?? -1;
  for (const snapshot of snapshots) {
    const entry = inPlay.moves.find((move) => move.moveNumber === snapshot.move_number);
    expect(
      entry !== undefined && JSON.stringify(entry.board) === snapshot.state,
      `move ${snapshot.move_number}: the replayed board differs from the one that was stored`,
    );
  }
}

await call('POST', `/api/games/${played.id}/pass`, { color: 'white' });
await call('POST', `/api/games/${played.id}/pass`, { color: 'black' });
await call('POST', `/api/games/${played.id}/finalize-scoring`, { deadPoints: [], sekiPoints: [] });

// Finishing the game is what prunes it, and only because the server
// replayed the log first and found every board it deletes reproducible.
{
  const db = new Database(dbPath, { readonly: true });
  const left = db
    .prepare('SELECT move_number FROM snapshots WHERE game_id = ? ORDER BY move_number')
    .all(played.id);
  db.close();
  expect(left.length === 1, `finishing the game left ${left.length} of ${storedInPlay} stored boards, expected 1`);
  expect(left[0]?.move_number === lastStoredMove, 'the board kept is not the last one that was stored');
}

const historyBefore = (await call('GET', `/api/games/${played.id}/history`)).body;
const stateBefore = (await call('GET', `/api/games/${played.id}`)).body;
expect(historyBefore?.moves?.length > 0, 'the finished game has no history to compare');

// With the last board gone as well, the log is all there is.
clearStoredBoards(played.id);

const historyAfter = (await call('GET', `/api/games/${played.id}/history`)).body;
expect(
  JSON.stringify(historyBefore) === JSON.stringify(historyAfter),
  'review mode reads differently once the stored boards are gone',
);
const stateAfter = (await call('GET', `/api/games/${played.id}`)).body;
expect(
  JSON.stringify(stateBefore?.board) === JSON.stringify(stateAfter?.board),
  'the finished board changed once the stored boards were gone',
);

// --- Superko still bites with nothing stored ----------------------------

const ko = (await call('POST', '/api/games', { size: 9, mode: 'local', color: 'black' })).body;
// The ko shape from shared/fixtures/rules.json, up to Black's capture.
for (const [color, x, y] of [
  ['black', 3, 2],
  ['white', 4, 2],
  ['black', 2, 3],
  ['white', 5, 3],
  ['black', 3, 4],
  ['white', 4, 4],
  ['black', 8, 8],
  ['white', 3, 3],
  ['black', 4, 3],
]) {
  const response = await call('POST', `/api/games/${ko.id}/moves`, { x, y, color });
  expect(response.status < 400, `setting up the ko: ${color} ${x},${y} was refused (${response.body?.error})`);
}

const refusal = 'Move violates the superko rule (position already occurred)';
const withBoards = await call('POST', `/api/games/${ko.id}/moves`, { x: 3, y: 3, color: 'white' });
expect(withBoards.body?.error === refusal, `retaking the ko: "${withBoards.body?.error}", expected the superko refusal`);

pruneStoredBoards(ko.id);

const withoutBoards = await call('POST', `/api/games/${ko.id}/moves`, { x: 3, y: 3, color: 'white' });
expect(
  withoutBoards.body?.error === refusal,
  `retaking the ko with nothing stored: "${withoutBoards.body?.error}", expected the superko refusal`,
);

// And a legal move is still legal — the replay mustn't refuse everything.
const elsewhere = await call('POST', `/api/games/${ko.id}/moves`, { x: 0, y: 8, color: 'white' });
expect(elsewhere.status < 400, `playing elsewhere with nothing stored was refused (${elsewhere.body?.error})`);

if (failures.length === 0) {
  console.log(`Replaying the log stands in for the stored boards (${checked} assertions).`);
  process.exit(0);
}

console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
