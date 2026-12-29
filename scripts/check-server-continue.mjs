#!/usr/bin/env node
// "Continue playing": a new game branched off a finished one at a chosen
// move, end to end against a running server — which moves it carries over,
// which settings it keeps, and who may ask for it.
//
//   node scripts/check-server-continue.mjs [baseUrl] [katagoUrl] [token]
//
// Starts nothing: point it at a server with a scratch database, started
// with KATAGO_URL and KATAGO_TOKEN naming scripts/fake-katago-service.mjs,
// which check-server-rules.sh does.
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

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
const suffix = Date.now().toString(36).slice(-5);
const register = async (name) => {
  const who = session();
  await who('POST', '/api/auth/register', { username: name, password: 'password123' });
  return who;
};
const player = await register(`co${suffix}`);
const friend = await register(`cf${suffix}`);
const stranger = await register(`cs${suffix}`);

const create = async (who, body) => {
  const created = await who('POST', '/api/games', { size: 9, mode: 'local', color: 'black', timeControl: 'unlimited', ...body });
  expect(created.status === 201, `creating ${JSON.stringify(body)}: ${created.status} ${created.body?.error}`);
  return created.body?.id;
};
const state = async (who, id) => (await who('GET', `/api/games/${id}`)).body;
const history = async (who, id) => (await who('GET', `/api/games/${id}/history`)).body?.moves ?? [];
const move = async (who, id, x, y, color) => {
  const played = await who('POST', `/api/games/${id}/moves`, { x, y, color });
  expect(played.status < 300, `${color} at ${x},${y}: ${played.status} ${played.body?.error}`);
  return played;
};
const carryOn = (who, id, moveNumber) => who('POST', `/api/games/${id}/continue`, { moveNumber });
// What a position is, for comparing one game with another.
const events = (moves) => moves.map((m) => [m.moveNumber, m.eventType, m.color, m.point]);

// --- A local game ended by a resignation -------------------------------

const resigned = await create(player, { komi: 5.5, title: 'Branch me' });
await move(player, resigned, 2, 2, 'black');
await move(player, resigned, 6, 6, 'white');
await move(player, resigned, 4, 4, 'black');

const early = await carryOn(player, resigned, 3);
expect(early.status === 400, `an unfinished game was continued: ${early.status}`);

await player('POST', `/api/games/${resigned}/resign`, { color: 'white' });
const original = await history(player, resigned);
expect(original.length === 5, `the original has ${original.length} history entries`);

// The resignation is the selected move when a finished game is opened, so
// this is the ordinary case: it is dropped, and play goes on before it.
const fromEnd = await carryOn(player, resigned, 4);
expect(fromEnd.status === 201, `continuing from the end: ${fromEnd.status} ${fromEnd.body?.error}`);
const resumed = await state(player, fromEnd.body?.id);
expect(fromEnd.body?.id !== resigned, 'no new game was made');
expect(resumed?.status === 'in_progress', `the new game is ${resumed?.status}`);
expect(same(resumed?.board, original[3].board), 'the new board is not the one before the resignation');
expect(resumed?.currentColor === 'white', `${resumed?.currentColor} to move after three moves`);
// The title comes over too, and it is the continuer's own copy of it:
// nobody else's name for the source could be read to copy.
expect(resumed?.komi === 5.5 && resumed?.size === 9 && resumed?.title === 'Branch me', `settings: ${JSON.stringify([resumed?.komi, resumed?.size, resumed?.title])}`);
expect(resumed?.myColor === 'both', `a local game came out as ${resumed?.myColor}`);
// Where it branched, not only that it did: with the move recorded the two
// games can say how they are related, and a link can name the move instead
// of repeating a title.
expect(resumed?.continuedFrom === resigned, `the new game says it came from ${resumed?.continuedFrom}`);
expect(resumed?.continuedFromMove === 4, `it says it branches at ${resumed?.continuedFromMove}`);
expect(same(events(await history(player, fromEnd.body?.id)), events(original.slice(0, 4))), 'the moves carried over differ');
await move(player, fromEnd.body?.id, 1, 1, 'white');

const untouched = await state(player, resigned);
expect(untouched?.status === 'finished' && same(events(await history(player, resigned)), events(original)), 'the original game changed');

// And the source lists the branch the same way round, so the link down to
// it can be named without opening it.
const branches = untouched?.continuations ?? [];
expect(
  branches.some((branch) => branch.id === fromEnd.body?.id && branch.continuedFromMove === 4),
  `the source lists its branches as ${JSON.stringify(branches)}`,
);

const middle = await carryOn(player, resigned, 1);
const midway = await state(player, middle.body?.id);
expect(same(midway?.board, original[1].board) && midway?.currentColor === 'white', 'continuing from move 1');

const blank = await carryOn(player, resigned, 0);
const empty = await state(player, blank.body?.id);
expect(empty?.board?.flat().every((point) => point === null) && empty?.currentColor === 'black', 'continuing from the start');
// Move 0 is a real branch point and not "no branch point": the one a
// falsy check would quietly turn into null on the way out.
expect(empty?.continuedFromMove === 0, `continuing from the start says ${empty?.continuedFromMove}`);

for (const bad of [-1, 5, 1.5, 'x', null, undefined]) {
  const refused = await carryOn(player, resigned, bad);
  expect(refused.status === 400, `move ${JSON.stringify(bad)}: got ${refused.status}`);
}
expect((await carryOn(stranger, resigned, 1)).status === 403, 'a stranger continued the game');
expect((await carryOn(session(), resigned, 1)).status === 401, 'continued without signing in');
expect((await carryOn(player, 'nothing', 1)).status === 404, 'continued a game that does not exist');

// --- Captures and ko come across ---------------------------------------

// A ko: black takes at 2,1, and white may not take straight back at 1,1.
const ko = await create(player, {});
for (const [x, y, color] of [
  [1, 0, 'black'], [2, 0, 'white'], [0, 1, 'black'], [3, 1, 'white'], [1, 2, 'black'], [2, 2, 'white'],
  [8, 8, 'black'], [1, 1, 'white'], [2, 1, 'black'],
]) {
  await move(player, ko, x, y, color);
}
await player('POST', `/api/games/${ko}/resign`, { color: 'white' });
const koNext = await carryOn(player, ko, 10);
const koState = await state(player, koNext.body?.id);
expect(koState?.captures?.black === 1, `captures carried over: ${JSON.stringify(koState?.captures)}`);
const retake = await player('POST', `/api/games/${koNext.body?.id}/moves`, { x: 1, y: 1, color: 'white' });
expect(retake.status === 400, `the ko was retaken in the new game: ${retake.status}`);

// --- A game that was counted: the passes that ended it are dropped ------

const counted = await create(player, { handicap: 2, komi: 0.5 });
await move(player, counted, 4, 4, 'white');
await player('POST', `/api/games/${counted}/pass`, { color: 'black' });
await player('POST', `/api/games/${counted}/pass`, { color: 'white' });
await player('POST', `/api/games/${counted}/finalize-scoring`, { deadPoints: [] });
const afterCount = await carryOn(player, counted, 3);
const replayable = await state(player, afterCount.body?.id);
expect(replayable?.status === 'in_progress', `after dropping the passes: ${replayable?.status}`);
expect(replayable?.currentColor === 'black' && replayable?.handicap === 2, `turn after the passes: ${replayable?.currentColor}`);
expect((await history(player, afterCount.body?.id)).length === 2, 'the passes were carried over');
// Stopping between the two passes keeps the first: it is the position asked for.
const onePass = await carryOn(player, counted, 2);
const passed = await state(player, onePass.body?.id);
expect(passed?.status === 'in_progress' && passed?.currentColor === 'white', `after one pass: ${passed?.currentColor}`);
const placed = await carryOn(player, counted, 0);
const stones = await state(player, placed.body?.id);
expect(stones?.board?.flat().filter((p) => p === 'black').length === 2 && stones?.currentColor === 'white', 'the handicap stones');

// --- A continuation has no clock, whatever it came from -----------------

const timed = await create(player, { timeControl: 'correspondence' });
await move(player, timed, 2, 2, 'black');
await player('POST', `/api/games/${timed}/resign`, { color: 'white' });
const timedNext = await carryOn(player, timed, 1);
const clock = await state(player, timedNext.body?.id);
expect(clock?.timeControl === null, `time control: ${clock?.timeControl}`);
expect(clock?.mainTimeSeconds === null && clock?.byoyomiSeconds === null && clock?.byoyomiPeriods === null, 'a clock was carried over');
expect(clock?.blackTimeRemainingMs === null && clock?.whiteTimeRemainingMs === null, 'the sides were given time');

// --- Between two players: it is an invitation again ---------------------

const remote = await create(player, { mode: 'remote', opponentUsername: `cf${suffix}`, color: 'white', timeControl: 'correspondence' });
await friend('POST', `/api/games/${remote}/respond-invite`, { accept: true });
await move(friend, remote, 2, 2, 'black');
await player('POST', `/api/games/${remote}/resign`, { color: 'white' });

// Whoever asks, the colours stay and the other one is the invited.
const asked = await carryOn(friend, remote, 2);
expect(asked.status === 201, `a remote game: ${asked.status} ${asked.body?.error}`);
const mine = await state(friend, asked.body?.id);
const theirs = await state(player, asked.body?.id);
expect(mine?.myColor === 'black' && theirs?.myColor === 'white', `colours: ${mine?.myColor}/${theirs?.myColor}`);
expect(theirs?.pendingInviteResponse === true && mine?.pendingInviteResponse === false, 'the opponent was not invited');
expect(theirs?.turnStartedAt === null, 'the clock runs before the invitation is accepted');
expect(theirs?.board?.[2]?.[2] === 'black', 'the invitation does not show the position');

// The rules for inviting somebody hold here as on any new game.
const refusing = await create(player, { mode: 'remote', opponentUsername: `cf${suffix}`, color: 'black' });
await friend('POST', `/api/games/${refusing}/respond-invite`, { accept: true });
await player('POST', `/api/games/${refusing}/resign`, { color: 'black' });
await player('PATCH', '/api/auth/me', { acceptsInvitations: false });
const unwanted = await carryOn(friend, refusing, 0);
expect(unwanted.status === 400, `invited somebody who takes no invitations: ${unwanted.status}`);
await player('PATCH', '/api/auth/me', { acceptsInvitations: true });

// --- Against the computer: the same one, as strong -----------------------

const steer = (body) =>
  fetch(`${katago}/control`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });
const until = async (read, test) => {
  let value = await read();
  for (let i = 0; i < 50 && !test(value); i++) {
    await new Promise((resolve) => setTimeout(resolve, 100));
    value = await read();
  }
  return value;
};

await steer({ reset: true, replies: ['E5'], fail: 0 });
const computer = await create(player, { mode: 'katago', color: 'white', rank: '3d' });
await until(() => state(player, computer), (g) => g?.currentColor === 'white');
await player('POST', `/api/games/${computer}/resign`, { color: 'white' });
// From the empty board it is the computer's turn, so it is asked at once.
await steer({ reset: true, replies: ['D4'], fail: 0 });
const again = await carryOn(player, computer, 0);
expect(again.status === 201, `a computer game: ${again.status} ${again.body?.error}`);
const opened = await until(() => state(player, again.body?.id), (g) => g?.board?.[5]?.[3] === 'black');
expect(opened?.board?.[5]?.[3] === 'black', 'the computer did not move in the new game');
expect(opened?.katagoRank === '3d' && opened?.myColor === 'white' && opened?.blackUsername === 'katago', `opponent: ${JSON.stringify([opened?.katagoRank, opened?.myColor, opened?.blackUsername])}`);

if (failures.length > 0) {
  console.error(`${failures.length} of ${checked} checks failed:`);
  for (const failure of failures) {
    console.error(`  - ${failure}`);
  }
  process.exit(1);
}
console.log(`continue: ${checked} checks passed`);
