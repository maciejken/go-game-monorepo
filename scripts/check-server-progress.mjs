#!/usr/bin/env node
// The progress series, end to end against a running server. GET
// /api/progress answers one question — "how have the games I marked been
// going?" — and what makes the answer trustworthy is the person's own
// honesty, not a check on the settings: a game the phone plays itself is
// configured on the phone and arrives here already finished, so its tags
// are the only thing both sides agree on. What this checks, then, is that
// the tags decide the series and nothing else does, and that a margin is
// told from the side of whoever asked.
//
//   node scripts/check-server-progress.mjs [baseUrl]
//
// Starts nothing: point it at a server with a scratch database.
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

const suffix = Date.now().toString(36).slice(-5);
const password = 'password123';
const nameA = `pa${suffix}`;
const nameB = `pb${suffix}`;

const alice = session();
const bob = session();
await alice('POST', '/api/auth/register', { username: nameA, password });
await bob('POST', '/api/auth/register', { username: nameB, password });

// Unlimited throughout: a clock that runs out mid-check would end a game
// by timeout, which is one of the things being excluded here, and it
// would do it to whichever game happened to be slowest.
const remoteGame = async (patch = {}) => {
  const created = await alice('POST', '/api/games', {
    size: 9,
    komi: 6.5,
    mode: 'remote',
    color: 'black',
    timeControl: 'unlimited',
    opponentUsername: nameB,
    ...patch,
  });
  const id = created.body?.id;
  expect(typeof id === 'string', `couldn't create a game (${JSON.stringify(created.body)})`);
  await bob('POST', `/api/games/${id}/respond-invite`, { accept: true });
  return id;
};

// Two passes on a board nobody has played on: every point is neutral, so
// the whole result is the komi, and the margin is known without having to
// build territory.
const scoreOut = async (id) => {
  await alice('POST', `/api/games/${id}/pass`, { color: 'black' });
  await bob('POST', `/api/games/${id}/pass`, { color: 'white' });
  await alice('POST', `/api/games/${id}/scoring-confirm`, { confirmed: true });
  const finished = await bob('POST', `/api/games/${id}/scoring-confirm`, { confirmed: true });
  return finished.body?.result ?? '';
};

const tag = (as, id, name) => as('POST', `/api/games/${id}/tags`, { tag: name });

const progress = async (as, tags) =>
  (await as('GET', tags === undefined ? '/api/progress' : `/api/progress?tags=${encodeURIComponent(tags)}`)).body;

const ids = (series) => (series?.games ?? []).map((game) => game.gameId);

// A game that is played, scored and marked: the one the chart is for.
const marked = await remoteGame();
const result = await scoreOut(marked);
expect(result.startsWith('White wins by 6.5'), `an empty 9x9 with komi 6.5 scored as "${result}"`);
await tag(alice, marked, 'opening');

// --- Nothing asked for, nothing counted --------------------------------
// There is no unfiltered series any more. The chart is of the games the
// person marked, so with no tags there is nothing to draw and the client
// says so rather than showing everything.
const unasked = await progress(alice);
expect(unasked?.games?.length === 0, `no tags still answered with ${unasked?.games?.length} games`);
expect(Array.isArray(unasked?.tags) && unasked.tags.length === 0, 'the empty series does not echo an empty tag list');
expect((await progress(alice, ''))?.games?.length === 0, 'an empty tags parameter counted games');

// --- The series itself --------------------------------------------------

const forAlice = await progress(alice, 'opening');
expect(forAlice?.games?.length === 1, `Alice's series has ${forAlice?.games?.length} games, expected 1`);
expect(forAlice?.games?.[0]?.gameId === marked, 'the marked game is missing from the series');
// She had black, and white won by the komi: from her side that is a loss
// by 6.5, and the sign is the entire point of the chart.
expect(forAlice?.games?.[0]?.margin === -6.5, `Alice's margin is ${forAlice?.games?.[0]?.margin}, expected -6.5`);
expect(forAlice?.games?.[0]?.opponent === nameB, `the opponent reads as ${forAlice?.games?.[0]?.opponent}`);
expect(typeof forAlice?.games?.[0]?.finishedAt === 'number', 'the entry has no finishedAt');
expect(forAlice?.games?.[0]?.tags?.includes('opening'), 'the tag did not come back with the game');
// What it was played under, which the series no longer promises is the
// same from game to game — so each game has to say it.
expect(forAlice?.games?.[0]?.size === 9, `the entry's size reads as ${forAlice?.games?.[0]?.size}`);
expect(forAlice?.games?.[0]?.handicap === 0, `the entry's handicap reads as ${forAlice?.games?.[0]?.handicap}`);
expect(forAlice?.games?.[0]?.komi === 6.5, `the entry's komi reads as ${forAlice?.games?.[0]?.komi}`);

// The same spelling as the tag, whatever case it is asked in: a tag is
// matched by its lowercase key everywhere else, and this is no different.
expect(ids(await progress(alice, 'OPENING')).includes(marked), 'a tag asked for in capitals matched nothing');
expect((await progress(alice, 'OPENING'))?.tags?.[0] === 'opening', 'the echoed tag is not the key it matched on');

// A personal tag is no more visible here than anywhere else: Alice's own
// label must not pull the game into Bob's chart, though the game is his too.
const forBob = await progress(bob, 'opening');
expect(forBob?.games?.length === 0, "another player's personal tag reached the series");

// The same game from the other side, once Bob marks it himself.
await tag(bob, marked, 'opening');
const bobsOwn = await progress(bob, 'opening');
expect(bobsOwn?.games?.length === 1, `Bob's series has ${bobsOwn?.games?.length} games, expected 1`);
expect(bobsOwn?.games?.[0]?.margin === 6.5, `Bob's margin is ${bobsOwn?.games?.[0]?.margin}, expected +6.5`);
expect(bobsOwn?.games?.[0]?.opponent === nameA, `Bob's opponent reads as ${bobsOwn?.games?.[0]?.opponent}`);

// --- What the tags leave out --------------------------------------------

// Played and scored, but never marked.
const unmarked = await remoteGame();
await scoreOut(unmarked);
expect(!ids(await progress(alice, 'opening')).includes(unmarked), 'an untagged game reached a tagged series');

// Marked, but with something else.
const elsewhere = await remoteGame();
await scoreOut(elsewhere);
await tag(alice, elsewhere, 'endgame');
expect(!ids(await progress(alice, 'opening')).includes(elsewhere), 'another tag reached this series');
expect(ids(await progress(alice, 'endgame')).includes(elsewhere), 'a game is missing from its own tag');

// Every tag, not any of them: a second tag narrows the series.
const both = await remoteGame();
await scoreOut(both);
await tag(alice, both, 'opening');
await tag(alice, both, 'shape');
const narrowed = await progress(alice, 'opening,shape');
expect(ids(narrowed).includes(both), 'the game carrying both tags is missing');
expect(!ids(narrowed).includes(marked), 'a game carrying only one of the tags survived the narrowing');

// Three at a time, as the chart offers; a fourth is dropped rather than
// quietly turning the answer into something else.
const capped = await progress(alice, 'opening,shape,joseki,ladder');
expect(capped?.tags?.length === 3, `the server kept ${capped?.tags?.length} tags, expected 3`);

// --- What has no number to plot -----------------------------------------

const resigned = await remoteGame();
const resignation = await alice('POST', `/api/games/${resigned}/resign`, { color: 'black' });
expect(resignation.status === 200, `couldn't resign the game (${resignation.body?.error})`);
await tag(alice, resigned, 'opening');
expect(!ids(await progress(alice, 'opening')).includes(resigned), 'a resignation reached the series');

// A game still being played has no result at all.
const unfinished = await remoteGame();
await tag(alice, unfinished, 'opening');
expect(!ids(await progress(alice, 'opening')).includes(unfinished), 'an unfinished game reached the series');

// --- Settings no longer narrow anything ---------------------------------
// This is the change: a bigger board is in the series if it is marked.
// The margins are then not comparable, which the person is trusted to
// know — the client says what the games share, and says when they share
// nothing. The server rules nothing out.
const bigger = await remoteGame({ size: 13 });
expect((await scoreOut(bigger)).startsWith('White wins by 6.5'), 'the 13x13 game did not score as expected');
await tag(alice, bigger, 'opening');
const mixed = await progress(alice, 'opening');
expect(ids(mixed).includes(bigger), 'a game on another board size was kept out of its own tag');
expect(
  mixed?.games?.some((game) => game.size === 13) && mixed?.games?.some((game) => game.size === 9),
  'the series does not report the board size each game was played on',
);

// And the quick game preset has nothing to do with it any more. It was
// the preset that used to decide the series, which is exactly what a game
// played on the phone could never agree with.
const before = ids(await progress(alice, 'opening')).join();
await alice('PUT', '/api/quick-game-preset', {
  mode: 'local', size: 19, handicap: 0, komi: 0.5, timeControl: 'blitz', color: 'black',
});
expect(ids(await progress(alice, 'opening')).join() === before, 'changing the preset changed the series');

// --- A variation is not a result ----------------------------------------
// Continue playing branches a game so a different move can be tried. The
// branch is a game in its own right, but counting it would let somebody
// play the same position until it came out well and call that progress —
// and a branch inherits nothing, so it is only ever here if it was marked.
const branched = await alice('POST', `/api/games/${marked}/continue`, { moveNumber: 0 });
const branchId = branched.body?.id;
expect(typeof branchId === 'string', `couldn't continue a game (${JSON.stringify(branched.body)})`);
expect(
  (await alice('GET', `/api/games/${branchId}`)).body?.continuedFrom === marked,
  'the branch does not name the game it came from',
);
await alice('POST', `/api/games/${branchId}/pass`, { color: 'black' });
await alice('POST', `/api/games/${branchId}/pass`, { color: 'white' });
await alice('POST', `/api/games/${branchId}/finalize-scoring`, { deadPoints: [], sekiPoints: [] });
await tag(alice, branchId, 'opening');
expect(!ids(await progress(alice, 'opening')).includes(branchId), 'a variation was counted in the series');

// --- Logged out ---------------------------------------------------------

const anonymous = session();
const refused = await anonymous('GET', '/api/progress?tags=opening');
expect(refused.status === 401, `GET /api/progress while logged out: got ${refused.status}`);

if (failures.length === 0) {
  console.log(`The progress series counts what the person marked (${checked} assertions).`);
  process.exit(0);
}

console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
