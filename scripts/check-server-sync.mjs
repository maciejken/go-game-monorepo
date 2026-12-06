#!/usr/bin/env node
// Keeps games on the server the way a device does — PUT /api/games/:id/sync —
// and checks what the server does with them. The device referees these
// games, so what matters here is that the server replays every log before
// keeping it, that the newest copy wins, that it never plays the computer's
// turn in one, and that nothing but the device can change it.
//
//   node scripts/check-server-sync.mjs [baseUrl]
//
// Starts nothing: point it at a server with a scratch database.
import { randomUUID } from 'node:crypto';

const base = process.argv[2] ?? 'http://localhost:3010';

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
  return async (method, urlPath, body) => {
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

const move = (color, x, y) => ({ type: 'move', color, x, y });
const pass = (color) => ({ type: 'pass', color });
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const anonymous = session();
const owner = session();
const other = session();

const name = (prefix) => `${prefix}${Date.now().toString(36).slice(-6)}`;
const ownerName = name('syo');
const otherName = name('syx');
for (const [who, username] of [[owner, ownerName], [other, otherName]]) {
  await who('POST', '/api/auth/register', { username, password: 'password123' });
  await who('POST', '/api/auth/login', { username, password: 'password123' });
}

const T0 = Date.now() - 60 * 60 * 1000;
const push = (who, id, patch = {}) =>
  who('PUT', `/api/games/${id}/sync`, { size: 9, handicap: 0, komi: 6.5, events: [], updatedAt: T0, ...patch });
const state = async (who, id) => (await who('GET', `/api/games/${id}`)).body;

// --- Who may, and what a server says it can do ---------------------------

const features = (await owner('GET', '/api/auth/me')).body?.features;
expect(features?.sync === true, `features.sync is ${features?.sync}, expected true`);

const anonymousPush = await push(anonymous, randomUUID());
expect(anonymousPush.status === 401, `anonymous sync: got ${anonymousPush.status}, expected 401`);
const notAnId = await push(owner, 'not-an-id');
expect(notAnId.status === 404, `a game id that isn't one: got ${notAnId.status}`);

// --- A game in progress, kept as it goes ---------------------------------

const id = randomUUID();
const first = await push(owner, id, { events: [move('black', 2, 2), move('white', 6, 6), move('black', 4, 4)], updatedAt: T0 });
expect(first.status === 201, `first push: got ${first.status} ${JSON.stringify(first.body)}`);
expect(first.body?.status === 'in_progress', `first push status: ${first.body?.status}`);
let game = await state(owner, id);
expect(game?.status === 'in_progress' && game?.playedOnDevice === true, `kept as: ${game?.status}/${game?.playedOnDevice}`);
expect(game?.board?.[2]?.[2] === 'black' && game?.board?.[6]?.[6] === 'white', 'the stones are not where the log put them');
expect(game?.currentColor === 'white', `whose turn: ${game?.currentColor}`);
const listed = (await owner('GET', '/api/games?scope=mine')).body ?? [];
expect(listed.some((row) => row.id === id && row.playedOnDevice === true), 'the game is not in the list, marked as played on a device');

const second = await push(owner, id, {
  events: [move('black', 2, 2), move('white', 6, 6), move('black', 4, 4), move('white', 3, 3)],
  updatedAt: T0 + 1000,
});
expect(second.status === 200, `second push: got ${second.status}`);
game = await state(owner, id);
expect(game?.board?.[3]?.[3] === 'white', 'a newer push did not replace the game');

const again = await push(owner, id, {
  events: [move('black', 2, 2), move('white', 6, 6), move('black', 4, 4), move('white', 3, 3)],
  updatedAt: T0 + 1000,
});
expect(again.status === 200, `the same push twice: got ${again.status}`);

// The newest wins: an older copy is refused and shown the newer one.
const stale = await push(owner, id, { events: [move('black', 0, 0)], updatedAt: T0 - 5000 });
expect(stale.status === 409, `an older copy: got ${stale.status}, expected 409`);
expect(stale.body?.log?.events?.length === 4, `the newer copy sent back has ${stale.body?.log?.events?.length} events`);
expect(stale.body?.log?.updatedAt === T0 + 1000, `and says it is from ${stale.body?.log?.updatedAt}`);
game = await state(owner, id);
expect(game?.board?.[3]?.[3] === 'white' && game?.board?.[0]?.[0] === null, 'an older copy was written anyway');

// A log that does not replay is refused and the stored copy left alone.
const forged = await push(owner, id, { events: [move('black', 2, 2), move('white', 2, 2)], updatedAt: T0 + 2000 });
expect(forged.status === 400, `a move onto a stone: got ${forged.status}`);
const wrongTurn = await push(owner, id, { events: [pass('white')], updatedAt: T0 + 2000 });
expect(wrongTurn.status === 400, `a pass out of turn: got ${wrongTurn.status}`);
const unknownEvent = await push(owner, id, { events: [{ type: 'teleport', color: 'black' }], updatedAt: T0 + 2000 });
expect(unknownEvent.status === 400, `an event that is not one: got ${unknownEvent.status}`);
game = await state(owner, id);
expect(game?.board?.[3]?.[3] === 'white', 'a refused log changed the stored game');
const tooMany = await push(owner, id, { events: Array.from({ length: 1001 }, () => pass('black')), updatedAt: T0 + 2000 });
expect(tooMany.status === 400, `too many events: got ${tooMany.status}`);
const noTime = await push(owner, id, { events: [], updatedAt: undefined });
expect(noTime.status === 400, `no time: got ${noTime.status}`);

// A clock set far ahead cannot win everything after it.
const clamped = await push(owner, randomUUID(), { updatedAt: Date.now() + 365 * 24 * 60 * 60 * 1000 });
expect(clamped.status === 201 && clamped.body.updatedAt < Date.now() + 10 * 60 * 1000, `a far-future time was kept as ${clamped.body?.updatedAt}`);

// --- The server only stores it -------------------------------------------

for (const [what, call] of [
  ['a move', () => owner('POST', `/api/games/${id}/moves`, { x: 1, y: 1, color: 'black' })],
  ['a pass', () => owner('POST', `/api/games/${id}/pass`, { color: 'black' })],
  ['a resignation', () => owner('POST', `/api/games/${id}/resign`, { color: 'black' })],
  ['an undo', () => owner('POST', `/api/games/${id}/undo`)],
  ['a new title', () => owner('PATCH', `/api/games/${id}`, { title: 'Renamed' })],
  ['a tag', () => owner('POST', `/api/games/${id}/tags`, { tag: 'web' })],
  ['a continuation', () => owner('POST', `/api/games/${id}/continue`, { moveNumber: 1 })],
]) {
  const response = await call();
  expect(response.status === 400, `${what} on a synced game: got ${response.status}, expected a refusal`);
}

// Nor does it play the computer's turn: the device does.
const vsComputer = randomUUID();
const computer = await push(owner, vsComputer, { opponent: { engine: 'katago', rank: '5k', colour: 'black' } });
expect(computer.status === 201, `a computer game: got ${computer.status} ${JSON.stringify(computer.body)}`);
await sleep(1500);
game = await state(owner, vsComputer);
expect(game?.isAiOpponent === true && game?.katagoRank === '5k' && game?.blackUsername === 'katago', 'the computer is not the opponent');
expect(game?.board?.[4]?.[4] === null && game?.status === 'in_progress', 'the server played the computer\'s turn');
const beginnerGame = randomUUID();
const beginnerPush = await push(owner, beginnerGame, { opponent: { engine: 'katago', rank: 'b4', colour: 'white' } });
expect(beginnerPush.status === 201, `a game against a beginner level: got ${beginnerPush.status} ${JSON.stringify(beginnerPush.body)}`);
game = await state(owner, beginnerGame);
expect(game?.isAiOpponent === true && game?.katagoRank === 'b4', `a beginner level is kept: ${JSON.stringify(game?.katagoRank)}`);
const badOpponent = await push(owner, randomUUID(), { opponent: { engine: 'katago', rank: '30k', colour: 'black' } });
expect(badOpponent.status === 400, `an opponent that does not exist: got ${badOpponent.status}`);

// --- Scoring and the end of a game ---------------------------------------

const scoring = randomUUID();
const toScoring = await push(owner, scoring, { events: [pass('black'), pass('white')] });
expect(toScoring.body?.status === 'scoring', `two passes: ${toScoring.body?.status}`);
const scoreStarted = await push(owner, scoring, { events: [pass('black'), pass('white')], updatedAt: T0 + 10, scored: true, deadPoints: [], sekiPoints: [] });
expect(scoreStarted.body?.status === 'finished' && /wins by 6\.5/.test(scoreStarted.body?.result ?? ''), `scored: ${JSON.stringify(scoreStarted.body)}`);
const reopened = await push(owner, scoring, { events: [pass('black'), pass('white')], updatedAt: T0 + 20 });
expect(reopened.body?.status === 'scoring' && reopened.body?.result === null, `scoring reopened: ${JSON.stringify(reopened.body)}`);
const resigned = randomUUID();
const resignedPush = await push(owner, resigned, { events: [move('black', 4, 4), { type: 'resign', color: 'white' }] });
expect(resignedPush.body?.status === 'finished' && /resigned/.test(resignedPush.body?.result ?? ''), `resigned: ${JSON.stringify(resignedPush.body)}`);
const carriedOn = await push(owner, randomUUID(), { events: [{ type: 'resign', color: 'white' }, move('black', 1, 1)] });
expect(carriedOn.status === 400, `play after a resignation: got ${carriedOn.status}`);

// A handicap game gets its stones from the server, not the log.
const handicapId = randomUUID();
const handicapPush = await push(owner, handicapId, { handicap: 2, komi: 0.5, events: [move('white', 4, 4)] });
expect(handicapPush.status === 201, `a handicap game: got ${handicapPush.status} ${JSON.stringify(handicapPush.body)}`);
game = await state(owner, handicapId);
const blackStones = (game?.board ?? []).flat().filter((cell) => cell === 'black').length;
expect(blackStones === 2, `a handicap game has ${blackStones} black stones`);

// The same against the computer, on either side: it keeps its seat and its rank.
for (const colour of ['black', 'white']) {
  const vsHandicap = randomUUID();
  const log = colour === 'black' ? [move('white', 4, 4)] : [];
  const pushed = await push(owner, vsHandicap, { handicap: 3, komi: 0.5, events: log, opponent: { engine: 'katago', rank: '20k', colour } });
  expect(pushed.status === 201, `a handicap game against the computer as ${colour}: got ${pushed.status} ${JSON.stringify(pushed.body)}`);
  game = await state(owner, vsHandicap);
  const stones = (game?.board ?? []).flat().filter((cell) => cell === 'black').length;
  expect(stones === 3 && game?.isAiOpponent === true && game?.katagoRank === '20k', `a handicap game against the computer as ${colour}: ${stones} stones, ${JSON.stringify(game?.katagoRank)}`);
}

// --- Reading it back, and what it carries --------------------------------

const log = (await owner('GET', `/api/games/${id}/sync-log`)).body;
expect(log?.events?.length === 4 && log.events[3].type === 'move' && log.events[3].x === 3, `the log read back: ${JSON.stringify(log?.events)}`);
expect(log?.size === 9 && log?.komi === 6.5 && log?.opponent === null && log?.updatedAt === T0 + 1000, 'the log read back has other settings');

const tagged = await push(owner, id, { events: log.events, updatedAt: T0 + 3000, title: 'Sunday', tags: ['blitz', 'Club night'] });
expect(tagged.status === 200, `tagged push: got ${tagged.status}`);
let taggedLog = (await owner('GET', `/api/games/${id}/sync-log`)).body;
expect(taggedLog?.title === 'Sunday' && [...(taggedLog?.tags ?? [])].sort().join('|') === 'Club night|blitz', `title and tags: ${taggedLog?.title} ${taggedLog?.tags}`);
await push(owner, id, { events: log.events, updatedAt: T0 + 4000, tags: ['blitz'] });
taggedLog = (await owner('GET', `/api/games/${id}/sync-log`)).body;
expect((taggedLog?.tags ?? []).join('|') === 'blitz', `the tags it no longer has go: ${taggedLog?.tags}`);

// --- Someone else's -------------------------------------------------------

const theirs = await push(other, id, { events: [], updatedAt: T0 + 5000 });
expect(theirs.status === 409, `someone else's game id: got ${theirs.status}, expected a refusal`);
const theirLog = await other('GET', `/api/games/${id}/sync-log`);
expect(theirLog.status === 404, `someone else's log: got ${theirLog.status}, expected 404`);
const theirFeed = (await other('GET', '/api/sync?since=0')).body;
expect((theirFeed?.games ?? []).length === 0, `someone else's feed lists ${theirFeed?.games?.length} games`);

// --- What changed, and deleting -------------------------------------------

const feed = (await owner('GET', '/api/sync?since=0')).body;
expect(feed?.games?.some((entry) => entry.id === id && entry.updatedAt === T0 + 4000), `the feed: ${JSON.stringify(feed?.games?.slice(0, 2))}`);
expect(typeof feed?.now === 'number', 'the feed does not say what time it is');
const quiet = (await owner('GET', `/api/sync?since=${feed.now}`)).body;
expect((quiet?.games ?? []).length === 0 && (quiet?.deleted ?? []).length === 0, 'the feed has changes since it was last asked');

await sleep(5);
const removed = await owner('DELETE', `/api/games/${id}`);
expect(removed.status === 204, `delete: got ${removed.status}`);
const afterDelete = (await owner('GET', `/api/sync?since=${feed.now}`)).body;
expect((afterDelete?.deleted ?? []).includes(id), `the feed does not say it was deleted: ${JSON.stringify(afterDelete)}`);
const resurrected = await push(owner, id, { events: log.events, updatedAt: T0 + 6000 });
expect(resurrected.status === 410, `pushing a deleted game: got ${resurrected.status}, expected 410`);
expect((await owner('GET', `/api/games/${id}`)).status === 404, 'a deleted game is still there');

if (failures.length === 0) {
  console.log(`Sync keeps, refuses and forgets games as it should (${checked} assertions).`);
  process.exit(0);
}

console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
