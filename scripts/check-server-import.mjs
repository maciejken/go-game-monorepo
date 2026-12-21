#!/usr/bin/env node
// Publishes games to a running server the way a device does — POST
// /api/games/import — and checks what comes back out of the ordinary game
// endpoints afterwards. A published game is one the server never refereed,
// so what matters here is that it refuses the logs it should and that the
// ones it accepts read back as real games: right result, right board, right
// history.
//
//   node scripts/check-server-import.mjs [baseUrl]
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
  // A server that fell over answers with an HTML error page. That is a
  // result like any other here, and worth reporting as one rather than
  // crashing the checker on it.
  try {
    return { status: response.status, body: text ? JSON.parse(text) : null };
  } catch {
    return { status: response.status, body: { error: text.slice(0, 120) } };
  }
}

const move = (color, x, y) => ({ type: 'move', color, x, y });
const pass = (color) => ({ type: 'pass', color });

// Nobody is logged in yet: publishing is not something a passer-by may do.
const anonymous = await call('POST', '/api/games/import', {
  size: 9,
  events: [move('black', 0, 0), { type: 'resign', color: 'white' }],
});
expect(anonymous.status === 401, `anonymous publish: got ${anonymous.status}, expected 401`);

// Usernames here are capped at 12 characters.
const username = `imp${Date.now().toString(36).slice(-6)}`;
await call('POST', '/api/auth/register', { username, password: 'password123' });
await call('POST', '/api/auth/login', { username, password: 'password123' });

// A game that ended by resignation.
const resigned = await call('POST', '/api/games/import', {
  size: 9,
  handicap: 0,
  komi: 6.5,
  title: 'Published resignation',
  tags: ['offline'],
  events: [move('black', 2, 2), move('white', 6, 6), { type: 'resign', color: 'white' }],
});
expect(resigned.status === 201, `resignation: got ${resigned.status} (${resigned.body?.error})`);

if (resigned.body?.id) {
  const state = (await call('GET', `/api/games/${resigned.body.id}`)).body;
  expect(state.status === 'finished', `resignation: status ${state.status}, expected finished`);
  expect(state.shortResult === 'B+R', `resignation: shortResult ${state.shortResult}, expected B+R`);
  expect(state.board?.[2]?.[2] === 'black', 'resignation: black stone missing from the published board');
  expect(state.board?.[6]?.[6] === 'white', 'resignation: white stone missing from the published board');
  expect(state.title === 'Published resignation', `resignation: title ${state.title}`);
  expect(
    Array.isArray(state.tags) && state.tags.includes('offline'),
    `resignation: tags ${JSON.stringify(state.tags)}, expected to include offline`,
  );
  // A published game's tags are the publisher's own, and none of them was
  // named as an arena, so the game is in none.
  expect(
    state.arena === null,
    `resignation: arena ${JSON.stringify(state.arena)}, expected none`,
  );
  // The log is what everything else is derived from, so it has to be there
  // move for move — review mode steps through exactly these.
  const history = (await call('GET', `/api/games/${resigned.body.id}/history`)).body;
  const types = history.moves.map((entry) => entry.eventType);
  expect(
    JSON.stringify(types) === JSON.stringify(['START', 'MOVE', 'MOVE', 'RESIGN']),
    `resignation: history ${JSON.stringify(types)}`,
  );
  // And it belongs to the person who published it, in their list.
  const list = (await call('GET', '/api/games?scope=mine')).body;
  expect(
    list.some((game) => game.id === resigned.body.id),
    'resignation: the published game is missing from the publisher\'s list',
  );
}

// A game that was played out and counted. Black fills the left three
// columns of a 9x9 board, white the right three, and the middle column is
// left empty — a position with no dead stones to argue about.
const countedEvents = [];
for (let y = 0; y < 9; y += 1) {
  for (let x = 0; x < 3; x += 1) {
    countedEvents.push(move('black', x, y));
    countedEvents.push(move('white', 8 - x, y));
  }
}
countedEvents.push(pass('black'), pass('white'));

const counted = await call('POST', '/api/games/import', {
  size: 9,
  handicap: 0,
  komi: 6.5,
  events: countedEvents,
  deadPoints: [],
  sekiPoints: [],
});
expect(counted.status === 201, `counted: got ${counted.status} (${counted.body?.error})`);

if (counted.body?.id) {
  const state = (await call('GET', `/api/games/${counted.body.id}`)).body;
  expect(state.status === 'finished', `counted: status ${state.status}, expected finished`);
  // 27 stones plus 9 points of territory each, and komi decides it: white
  // by 6.5. The server counts this itself — the request said nothing about
  // a result.
  expect(state.shortResult === 'W+6.5', `counted: shortResult ${state.shortResult}, expected W+6.5`);
}

// A handicap game: the placement is the server's to make, so the stones are
// on the board even though the request never described them.
const handicapGame = await call('POST', '/api/games/import', {
  size: 9,
  handicap: 4,
  komi: 0.5,
  events: [move('white', 4, 4), { type: 'resign', color: 'white' }],
});
expect(handicapGame.status === 201, `handicap: got ${handicapGame.status} (${handicapGame.body?.error})`);
if (handicapGame.body?.id) {
  const state = (await call('GET', `/api/games/${handicapGame.body.id}`)).body;
  expect(state.board?.[2]?.[2] === 'black', 'handicap: the placement is missing from the published board');
  expect(state.shortResult === 'B+R', `handicap: shortResult ${state.shortResult}, expected B+R`);
}

// What must not get through. Every one of these is a log a device could
// send but no game could have produced.
const refusals = [
  {
    what: 'a game that never ended',
    body: { size: 9, events: [move('black', 2, 2), move('white', 6, 6)] },
  },
  {
    what: 'playing out of turn',
    body: { size: 9, events: [move('black', 2, 2), move('black', 3, 3), { type: 'resign', color: 'white' }] },
  },
  {
    what: 'two stones on one point',
    body: { size: 9, events: [move('black', 2, 2), move('white', 2, 2), { type: 'resign', color: 'white' }] },
  },
  {
    what: 'a stone off the board',
    body: { size: 9, events: [move('black', 20, 20), { type: 'resign', color: 'white' }] },
  },
  {
    // Black to play and a legal point: nothing but "the game is over"
    // stands in the way of this one.
    what: 'a move after the game ended',
    body: {
      size: 9,
      events: [move('black', 2, 2), { type: 'resign', color: 'white' }, move('black', 4, 4)],
    },
  },
  {
    what: 'suicide',
    body: {
      size: 9,
      events: [
        move('black', 1, 0),
        move('white', 8, 8),
        move('black', 0, 1),
        move('white', 0, 0),
        { type: 'resign', color: 'black' },
      ],
    },
  },
  {
    what: 'a board size nobody plays on',
    body: { size: 11, events: [{ type: 'resign', color: 'white' }] },
  },
  {
    what: 'a game with no moves at all',
    body: { size: 9, events: 'all of them' },
  },
];

for (const refusal of refusals) {
  const response = await call('POST', '/api/games/import', refusal.body);
  expect(
    response.status === 400,
    `${refusal.what}: got ${response.status} (${JSON.stringify(response.body)}), expected a refusal`,
  );
}

// Nothing that was refused left a game behind.
const finalList = (await call('GET', '/api/games?scope=mine')).body;
expect(
  finalList.length === 3,
  `after the refusals: ${finalList.length} games in the list, expected the 3 that were accepted`,
);

// A game against the computer on the device. Its seat goes to the engine's
// account and the game reads back as the computer game it was; the old
// kind of publish, without an opponent, is the cases above and unchanged.
const features = (await call('GET', '/api/auth/me')).body?.features;
expect(features?.importOpponent === true, `features: importOpponent is ${features?.importOpponent}, expected true`);
expect(features?.computerPreset === true, `features: computerPreset is ${features?.computerPreset}, expected true`);

const computerEvents = [move('black', 2, 2), move('white', 6, 6), pass('black'), pass('white')];
// The arena is named alongside the tags, so a game published from a phone
// keeps the family it belonged to there: without it the word would arrive
// as an ordinary tag and reach no chart.
const publishVsComputer = (opponent, tags = [], startedAt = undefined, arena = tags[0]) =>
  call('POST', '/api/games/import', {
    size: 9,
    handicap: 0,
    komi: 6.5,
    events: computerEvents,
    deadPoints: [],
    sekiPoints: [],
    tags,
    arena,
    opponent,
    startedAt,
  });

// Published into the arena the preset would have put it in: that arena is
// how it reaches the progress chart, below.
const asBlack = await publishVsComputer({ engine: 'katago', rank: '5k', colour: 'white' }, ['katago5k']);
expect(asBlack.status === 201, `vs computer, person black: got ${asBlack.status} (${asBlack.body?.error})`);
if (asBlack.body?.id) {
  const state = (await call('GET', `/api/games/${asBlack.body.id}`)).body;
  expect(state.isAiOpponent === true, 'vs computer, person black: not marked as a computer game');
  expect(state.katagoRank === '5k', `vs computer, person black: rank ${state.katagoRank}`);
  expect(state.whiteUsername === 'katago', `vs computer, person black: white is ${state.whiteUsername}`);
  expect(state.blackUsername === username, `vs computer, person black: black is ${state.blackUsername}`);
  expect(state.myColor === 'black', `vs computer, person black: myColor ${state.myColor}`);
  expect(state.status === 'finished' && state.shortResult === 'W+6.5', `vs computer, person black: ${state.status} ${state.shortResult}`);
}

const asWhite = await publishVsComputer({ engine: 'katago', rank: '1d', colour: 'black' }, ['katago1d']);
expect(asWhite.status === 201, `vs computer, person white: got ${asWhite.status} (${asWhite.body?.error})`);
if (asWhite.body?.id) {
  const state = (await call('GET', `/api/games/${asWhite.body.id}`)).body;
  expect(state.blackUsername === 'katago' && state.whiteUsername === username, `vs computer, person white: seats ${state.blackUsername}/${state.whiteUsername}`);
  expect(state.myColor === 'white' && state.katagoRank === '1d', `vs computer, person white: ${state.myColor}/${state.katagoRank}`);
}

const otherRank = await publishVsComputer({ engine: 'katago', rank: '12k', colour: 'white' });
expect(otherRank.status === 201, `vs computer, 12k: got ${otherRank.status}`);

// The progress chart counts a published game by the tag it was published
// with. Nothing about the settings is consulted: the preset that played it
// lives on the phone and this server never saw it, so the tag is the only
// thing the two agree on.
const progress = (await call('GET', '/api/progress?arena=katago5k')).body;
const counted5k = (progress?.games ?? []).map((entry) => entry.gameId);
expect(
  asBlack.body?.id && counted5k.includes(asBlack.body.id),
  'progress: the published game is not in the series for its own arena',
);
expect(
  !counted5k.includes(asWhite.body?.id) && !counted5k.includes(otherRank.body?.id),
  'progress: a game published under another arena is in this series',
);
const first = (progress?.games ?? []).find((entry) => entry.gameId === asBlack.body?.id);
expect(first?.margin === -6.5 && first?.opponent === 'katago', `progress: margin ${first?.margin}, opponent ${first?.opponent}`);
expect(first?.katagoRank === '5k', `progress: the opponent's rank is ${first?.katagoRank}`);
// A tag published with the game is the publisher's own, and it is the
// publisher's chart it has to reach.
// The arena is left out of the game's own tags — every game in the series
// carries it, so it divides nothing — and the series echoes it instead.
expect(!first?.tags?.includes('katago5k'), `progress: the arena is among the game's tags ${JSON.stringify(first?.tags)}`);
expect(progress?.arena === 'katago5k', `progress: the series echoes arena ${JSON.stringify(progress?.arena)}`);

// The app keeps a "computer" preset (KataGo played on the device): the server
// stores it as it is, even though nothing about the chart depends on it.
const computerSaved = await call('PUT', '/api/quick-game-preset', {
  mode: 'computer', size: 9, handicap: 0, komi: 6.5, timeControl: 'unlimited', color: 'black', katagoRank: '5k',
});
expect(computerSaved.status === 200 && computerSaved.body?.mode === 'computer', `computer preset: ${JSON.stringify(computerSaved.body)}`);
expect(computerSaved.body?.katagoRank === '5k', `computer preset rank: ${computerSaved.body?.katagoRank}`);

const opponentRefusals = [
  { what: 'an engine the server does not have', opponent: { engine: 'gnugo', rank: '5k', colour: 'white' } },
  { what: 'a rank that does not exist', opponent: { engine: 'katago', rank: '30k', colour: 'white' } },
  { what: 'a colour that is neither', opponent: { engine: 'katago', rank: '5k', colour: 'green' } },
  { what: 'an opponent with no colour', opponent: { engine: 'katago', rank: '5k' } },
  { what: 'an opponent that is not an object', opponent: 'katago' },
];
for (const refusal of opponentRefusals) {
  const response = await publishVsComputer(refusal.opponent);
  expect(response.status === 400, `${refusal.what}: got ${response.status}, expected a refusal`);
}
const afterRefusals = (await call('GET', '/api/games?scope=mine')).body;
expect(afterRefusals.length === 6, `after the opponent refusals: ${afterRefusals.length} games, expected the 6 accepted`);

// A game played on a device is dated when it was played, not when it
// reached here. The two can be days apart — a game played with no signal
// is published when there is one — and the progress screen now compares
// games by the hour of the day they were played at, which would otherwise
// be the hour they were synced at.
const playedAt = Date.now() - 3 * 24 * 60 * 60 * 1000;
const backdated = await publishVsComputer({ engine: 'katago', rank: '5k', colour: 'white' }, ['katago5k'], playedAt);
expect(backdated.status === 201, `backdated publish: got ${backdated.status} (${backdated.body?.error})`);
const dated = (await call('GET', '/api/progress?arena=katago5k')).body?.games ?? [];
const kept = dated.find((entry) => entry.gameId === backdated.body?.id);
expect(kept?.startedAt === playedAt, `backdated publish: startedAt ${kept?.startedAt}, expected ${playedAt}`);
expect(kept?.finishedAt > playedAt, `backdated publish: finishedAt ${kept?.finishedAt} should be when it arrived`);
// And the series is in the order the games were played, so a game
// published late sits where it belongs rather than at the end.
expect(dated[0]?.gameId === backdated.body?.id, 'backdated publish: the series is not in the order the games were played');

// A clock that is wrong the other way is not believed: a game cannot have
// been played after it was sent.
const ahead = await publishVsComputer({ engine: 'katago', rank: '5k', colour: 'white' }, ['katago5k'], Date.now() + 86_400_000);
expect(ahead.status === 201, `publish dated in the future: got ${ahead.status}`);
const futureEntry = ((await call('GET', '/api/progress?arena=katago5k')).body?.games ?? [])
  .find((entry) => entry.gameId === ahead.body?.id);
expect(
  futureEntry && futureEntry.startedAt <= Date.now(),
  `publish dated in the future: kept ${futureEntry?.startedAt}, expected it to fall back to arrival`,
);
// Nonsense in the field is nonsense, not a date.
const nonsense = await publishVsComputer({ engine: 'katago', rank: '5k', colour: 'white' }, ['katago5k'], 'yesterday');
expect(nonsense.status === 201, `publish dated with nonsense: got ${nonsense.status}, expected it to be accepted anyway`);
const nonsenseEntry = ((await call('GET', '/api/progress?arena=katago5k')).body?.games ?? [])
  .find((entry) => entry.gameId === nonsense.body?.id);
expect(
  nonsenseEntry && nonsenseEntry.startedAt > Date.now() - 60_000,
  `publish dated with nonsense: kept ${nonsenseEntry?.startedAt}, expected arrival`,
);

if (failures.length === 0) {
  console.log(`Server accepts and refuses published games as it should (${checked} assertions).`);
  process.exit(0);
}

console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
