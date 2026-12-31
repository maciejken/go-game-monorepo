#!/usr/bin/env node
// The one-shot that turns tagged favourites back into rows in `stars`,
// checked on a database built to look like one that predates the change.
// Worth its own script because a migration runs once against real data
// and cannot be tried again afterwards — and because the way this one
// goes wrong is not by failing but by running a second time, resurrecting
// a star somebody has since removed.
//
//   node scripts/check-db-migration.mjs
//
// Loads the real db.ts through tsx, twice, in fresh processes, because
// the migration runs as an import side effect. The source rather than
// server/dist, so that what is checked is what the rest of the suite
// runs — a build left stale would otherwise quietly check nothing.
import { execFileSync } from 'child_process';
import fs from 'fs';
import os from 'os';
import path from 'path';
import { fileURLToPath } from 'url';

import Database from 'better-sqlite3';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dbModule = path.join(root, 'server/src/db.ts');

const failures = [];
let checked = 0;

function expect(condition, describe) {
  checked += 1;
  if (!condition) {
    failures.push(describe);
  }
}

const work = fs.mkdtempSync(path.join(os.tmpdir(), 'igo5-migration-'));
const dbPath = path.join(work, 'migrate.db');

// Importing the module is what runs the schema and the migrations.
function openServerDatabase() {
  const loader = path.join(work, 'load.ts');
  fs.writeFileSync(loader, `import ${JSON.stringify(dbModule)};\n`);
  execFileSync('npx', ['tsx', loader], {
    cwd: root,
    env: { ...process.env, DB_PATH: dbPath },
    stdio: 'pipe',
  });
}

try {
  // A database as it was before: the tables exist, nothing to migrate yet.
  openServerDatabase();

  const db = new Database(dbPath);
  const now = Date.now();
  db.exec(`
    INSERT INTO users (id, username, password_hash, created_at, favourite_tag)
      VALUES ('u1', 'tagger', 'x', ${now}, 'favourite');
    INSERT INTO users (id, username, password_hash, created_at)
      VALUES ('u2', 'plain', 'x', ${now});
    INSERT INTO games (id, size, status, created_at, updated_at, title, black_user_id, white_user_id)
      VALUES ('g1', 9, 'active', ${now}, ${now}, 'Shared name', 'u1', 'u2');
    INSERT INTO games (id, size, status, created_at, updated_at, title)
      VALUES ('g2', 9, 'active', ${now}, ${now}, 'Nobody''s game');
    INSERT INTO game_tags (game_id, tag_key, tag, user_id, created_at)
      VALUES ('g1', 'favourite', 'Favourite', 'u1', ${now});
    INSERT INTO game_tags (game_id, tag_key, tag, user_id, created_at)
      VALUES ('g2', 'teaching', 'teaching', 'u1', ${now});
    INSERT INTO game_tags (game_id, tag_key, tag, user_id, created_at)
      VALUES ('g1', 'favourite', 'Favourite', 'u2', ${now});
  `);
  db.close();

  // ...and now the version that migrates it.
  openServerDatabase();

  const after = new Database(dbPath, { readonly: true });
  const starred = after.prepare('SELECT user_id, game_id FROM stars ORDER BY user_id, game_id').all();
  expect(
    starred.length === 1 && starred[0].user_id === 'u1' && starred[0].game_id === 'g1',
    `after migrating: stars holds ${JSON.stringify(starred)}, expected only u1/g1`,
  );
  // A tag that wasn't the favourite one is just a tag.
  expect(
    !starred.some((row) => row.game_id === 'g2'),
    'a tag that was never the favourite one became a star',
  );
  // Somebody else's identically-named tag is not this user's favourite —
  // u2 never nominated one.
  expect(!starred.some((row) => row.user_id === 'u2'), 'a user who nominated no tag got stars anyway');
  // The tags themselves survive: they are ordinary tags now.
  const tagsLeft = after.prepare('SELECT COUNT(*) AS count FROM game_tags').get().count;
  expect(tagsLeft === 3, `the migration changed the tags: ${tagsLeft} left of 3`);
  // And the marker that says it has run.
  const stillNominated = after.prepare('SELECT COUNT(*) AS count FROM users WHERE favourite_tag IS NOT NULL').get();
  expect(stillNominated.count === 0, `${stillNominated.count} user(s) still carry a favourite_tag`);
  after.close();

  // The part that matters most: a star removed afterwards must stay
  // removed. The tag that produced it is still on the game, so a
  // migration that ran twice would quietly bring it back.
  const between = new Database(dbPath);
  between.prepare("DELETE FROM stars WHERE user_id = 'u1' AND game_id = 'g1'").run();
  between.close();

  openServerDatabase();

  const final = new Database(dbPath, { readonly: true });
  const resurrected = final.prepare('SELECT COUNT(*) AS count FROM stars').get().count;
  expect(resurrected === 0, 'an un-starred game came back: the migration ran a second time');
  final.close();

  // --- One shared title becomes one title each --------------------------
  // The column it came from is cleared as it is handed over, and that is
  // what says the split has run: keying on "game_titles is empty" would
  // bring every title back the moment somebody deleted all of theirs.
  const split = new Database(dbPath, { readonly: true });
  const titled = split
    .prepare("SELECT user_id, title FROM game_titles WHERE game_id = 'g1' ORDER BY user_id")
    .all();
  expect(
    titled.length === 2 && titled.every((row) => row.title === 'Shared name'),
    `the shared title went to ${JSON.stringify(titled)}, expected both players`,
  );
  // A title on a game with no human player has nobody to belong to.
  const orphan = split.prepare("SELECT COUNT(*) AS count FROM game_titles WHERE game_id = 'g2'").get().count;
  expect(orphan === 0, `a title on a game with no players was handed to ${orphan} user(s)`);
  // And the old column is empty, which is the marker.
  const leftover = split
    .prepare("SELECT COUNT(*) AS count FROM games WHERE title IS NOT NULL AND title != ''")
    .get().count;
  expect(leftover === 0, `${leftover} game(s) still carry the shared title`);
  split.close();

  // Deleting one player's title must not bring it back on the next start.
  const dropped = new Database(dbPath);
  dropped.prepare("DELETE FROM game_titles WHERE game_id = 'g1' AND user_id = 'u1'").run();
  dropped.close();

  openServerDatabase();

  const afterDrop = new Database(dbPath, { readonly: true });
  const back = afterDrop.prepare("SELECT COUNT(*) AS count FROM game_titles WHERE game_id = 'g1'").get().count;
  expect(back === 1, 'a deleted title came back: the split ran a second time');
  afterDrop.close();

  // --- Public tags become each player's own -----------------------------
  // The tables are put back the way they were before arenas — is_public on
  // both, and one row owned by nobody — so the migration that removes it
  // has something to do. It cannot be reached any other way: once it has
  // run, the column it keys on is gone.
  const before = new Database(dbPath);
  before.exec(`
    DROP TABLE game_tags;
    DROP TABLE user_tags;
    CREATE TABLE game_tags (
      game_id TEXT NOT NULL,
      tag_key TEXT NOT NULL,
      tag TEXT NOT NULL,
      user_id TEXT NOT NULL DEFAULT '',
      is_public INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (game_id, tag_key, user_id)
    );
    CREATE TABLE user_tags (
      user_id TEXT NOT NULL,
      tag_key TEXT NOT NULL,
      tag TEXT NOT NULL,
      is_public INTEGER NOT NULL DEFAULT 0,
      use_count INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (user_id, tag_key)
    );
    INSERT INTO game_tags (game_id, tag_key, tag, user_id, is_public, created_at)
      VALUES ('g1', 'ours', 'Ours', '', 1, ${now});
    INSERT INTO game_tags (game_id, tag_key, tag, user_id, is_public, created_at)
      VALUES ('g1', 'mine', 'mine', 'u1', 0, ${now});
    INSERT INTO user_tags (user_id, tag_key, tag, is_public, use_count, updated_at)
      VALUES ('u1', 'mine', 'mine', 0, 4, ${now});
  `);
  before.close();

  openServerDatabase();

  const arenas = new Database(dbPath, { readonly: true });
  const columns = arenas.prepare('PRAGMA table_info(game_tags)').all().map((column) => column.name);
  expect(!columns.includes('is_public'), `game_tags still has is_public: ${JSON.stringify(columns)}`);
  // The shared tag went to both players of the game, so neither loses
  // sight of a word they could see before.
  const owners = arenas
    .prepare("SELECT user_id FROM game_tags WHERE tag_key = 'ours' ORDER BY user_id")
    .all()
    .map((row) => row.user_id);
  expect(JSON.stringify(owners) === JSON.stringify(['u1', 'u2']), `the shared tag went to ${JSON.stringify(owners)}`);
  // Nothing is owned by nobody any more.
  const ownerless = arenas.prepare("SELECT COUNT(*) AS count FROM game_tags WHERE user_id = ''").get().count;
  expect(ownerless === 0, `${ownerless} tag(s) still belong to nobody`);
  // Every word starts out an ordinary tag: which of them is meant to be an
  // arena is a judgement only the player can make.
  const kinds = arenas.prepare('SELECT DISTINCT kind FROM user_tags').all().map((row) => row.kind);
  expect(JSON.stringify(kinds) === JSON.stringify(['other']), `user_tags holds kinds ${JSON.stringify(kinds)}`);
  // A count already in the vocabulary is carried over, not reset.
  const counted = arenas.prepare("SELECT use_count FROM user_tags WHERE user_id = 'u1' AND tag_key = 'mine'").get();
  expect(counted?.use_count === 4, `the use count reads ${counted?.use_count}, expected 4`);
  // And the word that was only ever shared is in both their vocabularies
  // now, so each can offer it back.
  const remembered = arenas
    .prepare("SELECT user_id FROM user_tags WHERE tag_key = 'ours' ORDER BY user_id")
    .all()
    .map((row) => row.user_id);
  expect(
    JSON.stringify(remembered) === JSON.stringify(['u1', 'u2']),
    `the shared word is remembered by ${JSON.stringify(remembered)}`,
  );
  arenas.close();
} finally {
  fs.rmSync(work, { recursive: true, force: true });
}

if (failures.length === 0) {
  console.log(`Favourites become stars; shared tags and titles become each player's own (${checked} assertions).`);
  process.exit(0);
}

console.log(`${failures.length} of ${checked} assertions failed:`);
for (const failure of failures) {
  console.log(`  - ${failure}`);
}
process.exit(1);
