#!/usr/bin/env node
// What a tag may be, end to end against a running server: how long, how many
// on a game, and when a removed one is forgotten. The length is repeated in the web client's input and the iOS
// app's field, which stop the typing; this is the one that actually refuses.
//
//   node scripts/check-server-tags.mjs [baseUrl]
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

const MAX_LENGTH = 16;
const suffix = Date.now().toString(36).slice(-5);
const player = session();
await player('POST', '/api/auth/register', { username: `tg${suffix}`, password: 'password123' });
const game = await player('POST', '/api/games', { size: 9, mode: 'local', color: 'black', timeControl: 'unlimited' });
const gameId = game.body?.id;
expect(typeof gameId === 'string', `couldn't create a game (${JSON.stringify(game.body)})`);

const atLimit = 'a'.repeat(MAX_LENGTH);
const overLimit = 'a'.repeat(MAX_LENGTH + 1);

const accepted = await player('POST', `/api/games/${gameId}/tags`, { tag: atLimit, kind: 'other' });
expect(accepted.status < 300, `a ${MAX_LENGTH}-character tag: got ${accepted.status} (${accepted.body?.error})`);

const refused = await player('POST', `/api/games/${gameId}/tags`, { tag: overLimit, kind: 'other' });
expect(refused.status === 400, `a ${MAX_LENGTH + 1}-character tag: got ${refused.status}`);
expect(
  refused.body?.errorParams?.[0] === String(MAX_LENGTH),
  `the refusal should name the limit ${MAX_LENGTH}: ${JSON.stringify(refused.body)}`,
);

// Tags that ride along on a new game are cleaned by the same rule, and a bad
// one is dropped rather than failing the game.
const withTags = await player('POST', '/api/games', {
  size: 9, mode: 'local', color: 'black', timeControl: 'unlimited', tags: [atLimit.replace(/a/, 'b'), overLimit],
});
expect(withTags.status === 201, `a game created with a too-long tag among its tags: got ${withTags.status}`);
const kept = (await player('GET', `/api/games/${withTags.body?.id}`)).body?.tags ?? [];
expect(kept.length === 1 && kept[0].length === MAX_LENGTH, `only the tag within the limit survives: ${JSON.stringify(kept)}`);

// --- Taking a personal tag off the last game that has it ----------------
// drops it from the owner's own list, which is what the suggestions come from.

const newGame = async (who, body) =>
  (await who('POST', '/api/games', { size: 9, mode: 'local', color: 'black', timeControl: 'unlimited', ...body })).body?.id;
const tagIt = (who, id, tag, kind = 'other') => who('POST', `/api/games/${id}/tags`, { tag, kind });
const retype = (who, tag, kind) => who('PATCH', `/api/tags/${encodeURIComponent(tag)}`, { kind });
const kindOf = async (who, tag) =>
  ((await who('GET', '/api/tags')).body?.tags ?? []).find((t) => t.tag.toLowerCase() === tag.toLowerCase())?.kind;
const untag = (who, id, tag) => who('DELETE', `/api/games/${id}/tags/${encodeURIComponent(tag)}`);
const remembers = async (who, tag) =>
  ((await who('GET', '/api/tags')).body?.tags ?? []).some((t) => t.tag.toLowerCase() === tag.toLowerCase());

const one = await newGame(player);
const two = await newGame(player);

await tagIt(player, one, 'solo');
await untag(player, one, 'SOLO');
expect(!(await remembers(player, 'solo')), 'a personal tag taken off its only game is still remembered');

await tagIt(player, one, 'twice');
await tagIt(player, two, 'Twice');
await untag(player, one, 'twice');
expect(await remembers(player, 'twice'), 'a tag still on another game was forgotten');
await untag(player, two, 'twice');
expect(!(await remembers(player, 'twice')), 'a tag taken off its last game is still remembered');

// Removing a tag that isn't on the game says nothing about the others.
await tagIt(player, one, 'kept');
await untag(player, two, 'kept');
expect(await remembers(player, 'kept'), 'removing a tag the game never had forgot it');

// --- One arena to a game ------------------------------------------------

const arenaGame = await newGame(player);
const firstArena = await tagIt(player, arenaGame, 'KataGo 18k', 'arena');
expect(firstArena.body?.arena === 'KataGo 18k', `the arena reads ${JSON.stringify(firstArena.body?.arena)}`);
expect(await kindOf(player, 'KataGo 18k') === 'arena', 'the vocabulary does not call it an arena');

const second = await tagIt(player, arenaGame, 'KataGo 9k', 'arena');
expect(second.status === 400, `a second arena on one game: got ${second.status}`);
expect(
  second.body?.errorParams?.[0] === 'KataGo 18k',
  `the refusal should name the arena in the way: ${JSON.stringify(second.body)}`,
);

// An ordinary tag is not refused by a game that already has an arena, and
// it does not become one.
const alongside = await tagIt(player, arenaGame, 'evening');
expect(alongside.body?.arena === 'KataGo 18k', 'an ordinary tag displaced the arena');

// Taking the arena off is what makes room for another.
await untag(player, arenaGame, 'katago 18k');
const replaced = await tagIt(player, arenaGame, 'KataGo 9k', 'arena');
expect(replaced.body?.arena === 'KataGo 9k', `after making room the arena reads ${JSON.stringify(replaced.body?.arena)}`);

// A word already in the vocabulary keeps the kind it has there, whatever
// the request asks for: adding a tag never quietly retypes it.
const asArena = await tagIt(player, one, 'evening', 'arena');
expect(asArena.body?.arena == null, 'an ordinary word was made an arena by asking');
expect(await kindOf(player, 'evening') === 'other', 'the vocabulary was retyped by an add');

// --- Moving a word between the two rows ---------------------------------
// Done once, for every game that carries it.

// A word on games that have no arena of their own promotes cleanly, and it
// lands on every one of them.
const lateOne = await newGame(player);
const lateTwo = await newGame(player);
await tagIt(player, lateOne, 'late');
await tagIt(player, lateTwo, 'late');
const promoted = await retype(player, 'LATE', 'arena');
expect(promoted.status === 200, `promoting a tag: got ${promoted.status} (${promoted.body?.error})`);
expect(await kindOf(player, 'late') === 'arena', 'the promotion did not reach the vocabulary');
expect(
  (await player('GET', `/api/games/${lateOne}`)).body?.arena === 'late'
    && (await player('GET', `/api/games/${lateTwo}`)).body?.arena === 'late',
  'the promotion did not reach every game carrying the word',
);

// And it is refused where some game would then be in two arenas, naming
// the one in the way so it can be moved down first. 'evening' sits on the
// game whose arena is already 'KataGo 9k'.
const clash = await retype(player, 'evening', 'arena');
expect(clash.status === 409, `promoting into a clash: got ${clash.status}`);
expect(
  clash.body?.errorParams?.[1] === 'KataGo 9k',
  `the refusal should name the arena in the way: ${JSON.stringify(clash.body)}`,
);
expect(await kindOf(player, 'evening') === 'other', 'a refused promotion changed the vocabulary anyway');

// Demoting never clashes, and it takes the word off every game's arena.
expect((await retype(player, 'late', 'other')).status === 200, 'demoting a tag was refused');
expect(
  (await player('GET', `/api/games/${lateOne}`)).body?.arena === null,
  'demoting left the word as a game\'s arena',
);
expect((await retype(player, 'never used', 'arena')).status === 404, 'a word not in the vocabulary was moved');

// Deleting a game is not taking its tags off: those stay offered.
const doomed = await newGame(player);
await tagIt(player, doomed, 'survivor');
await player('DELETE', `/api/games/${doomed}`);
expect(await remembers(player, 'survivor'), 'deleting a game forgot its tag');

// Each player's list is their own.
const rival = session();
await rival('POST', '/api/auth/register', { username: `tr${suffix}`, password: 'password123' });
const against = await newGame(player, { mode: 'remote', opponentUsername: `tr${suffix}` });
await rival('POST', `/api/games/${against}/respond-invite`, { accept: true });
await tagIt(player, against, 'ours');
await tagIt(rival, against, 'ours');
await untag(player, against, 'ours');
expect(!(await remembers(player, 'ours')), 'the remover still remembers it');
expect(await remembers(rival, 'ours'), "removing one player's tag forgot the other's");
const theirs = (await rival('GET', `/api/games/${against}`)).body?.tags ?? [];
expect(theirs.includes('ours'), `the other player's tag left the game: ${JSON.stringify(theirs)}`);

// And neither sees the other's: every tag is its owner's own, so the same
// word on the same game is two tags, each visible to one person.
await tagIt(player, against, 'mine only');
const asRival = (await rival('GET', `/api/games/${against}`)).body?.tags ?? [];
expect(!asRival.includes('mine only'), `the other player's tag is visible: ${JSON.stringify(asRival)}`);

// An arena is each player's own too: the same game can be in one arena for
// one of them and another for the other.
await tagIt(player, against, 'my arena', 'arena');
await tagIt(rival, against, 'their arena', 'arena');
expect((await player('GET', `/api/games/${against}`)).body?.arena === 'my arena', 'the arena is not the viewer\'s own');
expect((await rival('GET', `/api/games/${against}`)).body?.arena === 'their arena', 'the other arena was overwritten');

if (failures.length === 0) {
  console.log(`Tags: ${MAX_LENGTH} characters, one arena to a game, forgotten with their last game (${checked} assertions).`);
  process.exit(0);
}
console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
