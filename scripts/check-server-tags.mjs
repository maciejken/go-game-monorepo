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

const accepted = await player('POST', `/api/games/${gameId}/tags`, { tag: atLimit, isPublic: false });
expect(accepted.status < 300, `a ${MAX_LENGTH}-character tag: got ${accepted.status} (${accepted.body?.error})`);

const refused = await player('POST', `/api/games/${gameId}/tags`, { tag: overLimit, isPublic: false });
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
const tagIt = (who, id, tag, isPublic = false) => who('POST', `/api/games/${id}/tags`, { tag, isPublic });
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

await tagIt(player, one, 'mixed', true);
await tagIt(player, two, 'mixed');
await untag(player, two, 'mixed');
expect(await remembers(player, 'mixed'), 'a tag still shared on another of their games was forgotten');

await tagIt(player, one, 'shared', true);
await untag(player, one, 'shared');
expect(await remembers(player, 'shared'), 'taking off a shared tag forgot it');

// Removing a tag that isn't on the game says nothing about the others.
await untag(player, two, 'shared');
expect(await remembers(player, 'shared'), 'removing a tag the game never had forgot it');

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

if (failures.length === 0) {
  console.log(`Tags are held to ${MAX_LENGTH} characters and forgotten with their last game (${checked} assertions).`);
  process.exit(0);
}
console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
