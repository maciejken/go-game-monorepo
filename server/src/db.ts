import Database from 'better-sqlite3';
import fs from 'fs';
import path from 'path';
import { hashBoard, type Board } from 'shared';

import { dbPath } from './config.js';

// Ensure directory exists
const dbDir = path.dirname(dbPath);
if (!fs.existsSync(dbDir)) {
  fs.mkdirSync(dbDir, { recursive: true });
}

// Open database
const db = new Database(dbPath);

// Enable WAL mode (best for Raspberry Pi)
db.pragma('journal_mode = WAL');

// Recommended for Pi: good balance of safety + speed
db.pragma('synchronous = NORMAL');

// Optional: reduce fragmentation
db.pragma('auto_vacuum = FULL');

// Create tables
db.exec(`
  CREATE TABLE IF NOT EXISTS events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    game_id TEXT NOT NULL,
    move_number INTEGER NOT NULL,
    event_type TEXT NOT NULL,
    payload TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  -- The log is the source of truth: a board is replayed from it rather than
  -- read from a stored position, so every game opened and every move played
  -- asks this table for one game's rows. The primary key above is the rowid
  -- and indexes nothing else, so each of those asks was a scan of every
  -- event of every game, plus a temporary sort for the ORDER BY. With the
  -- index they are a seek: SCAN becomes SEARCH, the sort goes (the index is
  -- already in move order), and MAX(move_number) — asked on every move, to
  -- number the next one — is answered from the index without reading the
  -- table at all.
  --
  -- The cost is one more B-tree insert per event written, against a read on
  -- every board, and the first start after this ships builds it over the
  -- events already there. Nothing depends on it being present: it changes
  -- how the same rows are found, and DROP INDEX puts things back.
  CREATE INDEX IF NOT EXISTS events_game_move ON events(game_id, move_number);

  CREATE TABLE IF NOT EXISTS snapshots (
    game_id TEXT NOT NULL,
    move_number INTEGER NOT NULL,
    state TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (game_id, move_number)
  );

  CREATE TABLE IF NOT EXISTS games (
    id TEXT PRIMARY KEY,
    created_at INTEGER NOT NULL,
    updated_at INTEGER NOT NULL,
    status TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS users (
    id TEXT PRIMARY KEY,
    username TEXT NOT NULL UNIQUE,
    password_hash TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  CREATE TABLE IF NOT EXISTS sessions (
    token TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  -- A user expressing interest in a game they're not playing in, so it
  -- still shows up in their filtered ("my games") home list.
  CREATE TABLE IF NOT EXISTS stars (
    user_id TEXT NOT NULL,
    game_id TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, game_id)
  );

  -- Free-text labels a player attaches to their own game ("teaching",
  -- "tournament"), searchable alongside the title and player names. Shared
  -- by both players rather than private per-user, matching the title they
  -- already share. tag_key is the lowercased tag, which is what the primary
  -- key dedupes on so "Teaching" and "teaching" can't both be added; tag
  -- keeps the casing it was entered with, for display.
  CREATE TABLE IF NOT EXISTS game_tags (
    game_id TEXT NOT NULL,
    tag_key TEXT NOT NULL,
    tag TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (game_id, tag_key)
  );

  -- What each player calls a game. One row per (game, viewer), exactly as
  -- game_tags is keyed, because a title is the same sort of thing as a tag:
  -- something a person wrote for themselves. It used to be one title on the
  -- games row, shared by both players and readable by anyone who could load
  -- the game — which made it content one person wrote and another was shown.
  -- Nobody sees anybody else's any more.
  CREATE TABLE IF NOT EXISTS game_titles (
    game_id TEXT NOT NULL,
    user_id TEXT NOT NULL,
    title TEXT NOT NULL,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (game_id, user_id)
  );

  -- One saved new-game configuration per user, for the iOS app's shake-to-
  -- play gesture: shaking creates a game from this rather than walking
  -- through the new-game form. Server-side rather than device-local so it
  -- follows the account, and one row per user because there is exactly one
  -- quick game — a list of presets would be a different feature.
  CREATE TABLE IF NOT EXISTS quick_game_presets (
    user_id TEXT PRIMARY KEY,
    mode TEXT NOT NULL,
    size INTEGER NOT NULL,
    handicap INTEGER NOT NULL,
    komi REAL NOT NULL,
    time_control TEXT,
    gnugo_level INTEGER,
    color TEXT NOT NULL,
    opponent_username TEXT,
    -- JSON array rather than rows in game_tags: these aren't attached to a
    -- game yet, they're the labels every quick game gets stamped with, and
    -- one row per preset keeps it a single read.
    tags TEXT NOT NULL DEFAULT '[]',
    shake_to_play INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL
  );

  -- Scoped credential for an external board-vision service: lets it submit
  -- moves for one specific game without a full player login. Valid for
  -- either color, since the camera identifies a move by stone color, not by
  -- which player placed it.
  CREATE TABLE IF NOT EXISTS vision_tokens (
    token TEXT PRIMARY KEY,
    game_id TEXT NOT NULL,
    created_by TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  -- Every tag a user has ever added, with how often they've used it, so
  -- the clients can offer them back sorted by popularity. Separate from
  -- game_tags because it outlives the games themselves: deleting the one
  -- game a tag was used on shouldn't erase the tag from the user's own
  -- vocabulary. Taking one's own tag off the last game that has it does.
  --
  -- kind is what sort of tag the word is, and this row is the only place
  -- it is recorded: 'arena' for the family a game belongs to (one to a
  -- game, and what a progress chart is drawn of), 'other' for anything
  -- else. It lives here rather than on each game_tags row because a word
  -- is one sort of tag everywhere or nowhere — moving it between the two
  -- is one update here, not one per game — and because a copy per game is
  -- a copy that can drift.
  CREATE TABLE IF NOT EXISTS user_tags (
    user_id TEXT NOT NULL,
    tag_key TEXT NOT NULL,
    tag TEXT NOT NULL,
    kind TEXT NOT NULL DEFAULT 'other',
    use_count INTEGER NOT NULL DEFAULT 0,
    updated_at INTEGER NOT NULL,
    PRIMARY KEY (user_id, tag_key)
  );

  -- An iOS device's APNs token, so the server knows where to push "it's
  -- your turn" notifications. One user can have several rows (multiple
  -- devices); a token moves to a new owner if it's re-registered under a
  -- different logged-in user (e.g. a shared device, or a reinstall).
  -- What one player has reported about another: an offensive username, a
  -- game title or tag, or how somebody behaved. Kept rather than only
  -- forwarded, so there is a record of what was reported and whether it
  -- was dealt with — handled_at is set once it has been.
  --
  -- What was reported is copied here when the report is made: the
  -- target's username, and the game's title and tags as the reporter saw
  -- them (target_username, game_title, game_tags). The game and the account
  -- can both be gone by the time anyone looks — rejecting the invitation
  -- deletes the game, blocking deletes it, deleting an account renames it —
  -- and a title that was changed or removed is exactly what a report
  -- usually causes. The live game is still reachable through game_id while
  -- it exists.
  CREATE TABLE IF NOT EXISTS reports (
    id TEXT PRIMARY KEY,
    reporter_user_id TEXT NOT NULL,
    target_user_id TEXT NOT NULL,
    game_id TEXT,
    reason TEXT NOT NULL,
    note TEXT,
    created_at INTEGER NOT NULL,
    handled_at INTEGER
  );

  CREATE TABLE IF NOT EXISTS device_tokens (
    token TEXT PRIMARY KEY,
    user_id TEXT NOT NULL,
    created_at INTEGER NOT NULL
  );

  -- Who refuses invitations from whom. One-directional: blocking somebody
  -- says nothing about what they may receive from you. It is the per-person
  -- version of users.accepts_invitations, and is enforced in the same two
  -- places — the username search and the invite guard — so that to the
  -- blocked person it is indistinguishable from someone who has turned
  -- invitations off for everyone.
  CREATE TABLE IF NOT EXISTS blocked_users (
    blocker_id TEXT NOT NULL,
    blocked_id TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (blocker_id, blocked_id)
  );
`);

// The preset table shipped before it carried tags.
const quickGamePresetColumns = new Set(
  (db.prepare('PRAGMA table_info(quick_game_presets)').all() as { name: string }[]).map((column) => column.name),
);
if (!quickGamePresetColumns.has('tags')) {
  db.exec("ALTER TABLE quick_game_presets ADD COLUMN tags TEXT NOT NULL DEFAULT '[]'");
}
if (!quickGamePresetColumns.has('katago_rank')) {
  db.exec('ALTER TABLE quick_game_presets ADD COLUMN katago_rank TEXT');
}

// Migrate older `games` tables that predate the `size`/`result` columns
const gamesColumns = new Set(
  (db.prepare('PRAGMA table_info(games)').all() as { name: string }[]).map((column) => column.name),
);
if (!gamesColumns.has('size')) {
  db.exec('ALTER TABLE games ADD COLUMN size INTEGER NOT NULL DEFAULT 19');
}
if (!gamesColumns.has('result')) {
  db.exec('ALTER TABLE games ADD COLUMN result TEXT');
}
if (!gamesColumns.has('handicap')) {
  db.exec('ALTER TABLE games ADD COLUMN handicap INTEGER NOT NULL DEFAULT 0');
}
if (!gamesColumns.has('title')) {
  db.exec('ALTER TABLE games ADD COLUMN title TEXT');
}
// Participant assignment: who may act as black and who as white.
if (!gamesColumns.has('black_user_id')) {
  db.exec('ALTER TABLE games ADD COLUMN black_user_id TEXT');
}
if (!gamesColumns.has('white_user_id')) {
  db.exec('ALTER TABLE games ADD COLUMN white_user_id TEXT');
}
// Time control: NULL main_time_seconds means unlimited (no clock at all).
// Byoyomi covers all timed presets uniformly — "correspondence" is just
// byoyomi with 0 main time and a single very long period, so no separate
// mechanism is needed for it.
if (!gamesColumns.has('time_control')) {
  db.exec('ALTER TABLE games ADD COLUMN time_control TEXT');
}
if (!gamesColumns.has('main_time_seconds')) {
  db.exec('ALTER TABLE games ADD COLUMN main_time_seconds INTEGER');
}
if (!gamesColumns.has('byoyomi_seconds')) {
  db.exec('ALTER TABLE games ADD COLUMN byoyomi_seconds INTEGER');
}
if (!gamesColumns.has('byoyomi_periods')) {
  db.exec('ALTER TABLE games ADD COLUMN byoyomi_periods INTEGER');
}
if (!gamesColumns.has('black_time_remaining_ms')) {
  db.exec('ALTER TABLE games ADD COLUMN black_time_remaining_ms INTEGER');
}
if (!gamesColumns.has('white_time_remaining_ms')) {
  db.exec('ALTER TABLE games ADD COLUMN white_time_remaining_ms INTEGER');
}
if (!gamesColumns.has('black_periods_left')) {
  db.exec('ALTER TABLE games ADD COLUMN black_periods_left INTEGER');
}
if (!gamesColumns.has('white_periods_left')) {
  db.exec('ALTER TABLE games ADD COLUMN white_periods_left INTEGER');
}
if (!gamesColumns.has('turn_started_at')) {
  db.exec('ALTER TABLE games ADD COLUMN turn_started_at INTEGER');
}
// How a finished game ended ('scoring' | 'resign' | 'timeout') — lets the
// "reopen scoring" feature offer itself only for games that actually went
// through the scoring phase, not ones that ended by resignation or timeout.
if (!gamesColumns.has('end_reason')) {
  db.exec('ALTER TABLE games ADD COLUMN end_reason TEXT');
}
// One player asks to reopen a finished game back into the scoring phase and
// the other confirms; this holds who asked.
if (!gamesColumns.has('pending_reopen_by')) {
  db.exec('ALTER TABLE games ADD COLUMN pending_reopen_by TEXT');
}
// The dead and seki marks of a game being scored between two players, kept
// here so both of them see and change the same ones, and which of them have
// said the score is right. Both are JSON text: {"dead":[{x,y}],"seki":[{x,y}]}
// and ["black","white"]. NULL means none — and for a game against the
// computer or on one device, where one player's say is enough, they are
// simply never used (see isSharedScoring in server.ts).
if (!gamesColumns.has('scoring_marks')) {
  db.exec('ALTER TABLE games ADD COLUMN scoring_marks TEXT');
}
if (!gamesColumns.has('scoring_confirmed_by')) {
  db.exec('ALTER TABLE games ADD COLUMN scoring_confirmed_by TEXT');
}

// game_tags shipped shared between both players, one row per (game, tag).
// Tags are now per-user and either public (everyone who can see the game
// sees the tag) or personal (only the owner does), which needs both a new
// owner column and a wider primary key — SQLite can't add either in place,
// so the table is rebuilt.
//
// Every existing tag becomes personal to each human player of its game, so
// nobody loses sight of a tag they can see today. GNU Go is skipped: the
// computer has no use for a vocabulary of its own. A tag on a game with no
// human owner at all (from before accounts existed) becomes public, which
// keeps it visible rather than orphaning it.
const gameTagColumns = new Set(
  (db.prepare('PRAGMA table_info(game_tags)').all() as { name: string }[]).map((column) => column.name),
);
if (!gameTagColumns.has('user_id')) {
  const aiUserId = (
    db.prepare('SELECT id FROM users WHERE username = ?').get('gnugo') as { id: string } | undefined
  )?.id;
  db.exec(`
    CREATE TABLE game_tags_new (
      game_id TEXT NOT NULL,
      tag_key TEXT NOT NULL,
      tag TEXT NOT NULL,
      -- '' for a public tag: one row everyone sees, owned by nobody.
      user_id TEXT NOT NULL DEFAULT '',
      is_public INTEGER NOT NULL DEFAULT 0,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (game_id, tag_key, user_id)
    );
  `);
  const legacy = db.prepare('SELECT game_id, tag_key, tag, created_at FROM game_tags').all() as {
    game_id: string;
    tag_key: string;
    tag: string;
    created_at: number;
  }[];
  const gameOwners = db.prepare('SELECT black_user_id, white_user_id FROM games WHERE id = ?');
  const insert = db.prepare(
    'INSERT OR IGNORE INTO game_tags_new (game_id, tag_key, tag, user_id, is_public, created_at) VALUES (?, ?, ?, ?, ?, ?)',
  );
  const migrate = db.transaction(() => {
    for (const row of legacy) {
      const owners = gameOwners.get(row.game_id) as
        | { black_user_id: string | null; white_user_id: string | null }
        | undefined;
      const humans = [owners?.black_user_id, owners?.white_user_id].filter(
        (id): id is string => id != null && id !== aiUserId,
      );
      if (humans.length === 0) {
        insert.run(row.game_id, row.tag_key, row.tag, '', 1, row.created_at);
        continue;
      }
      for (const userId of new Set(humans)) {
        insert.run(row.game_id, row.tag_key, row.tag, userId, 0, row.created_at);
      }
    }
  });
  migrate();
  db.exec('DROP TABLE game_tags; ALTER TABLE game_tags_new RENAME TO game_tags;');

  // Seed each user's vocabulary from the tags they just inherited, so the
  // suggestion list isn't empty on the first run after this migration.
  //
  // Writes `kind`, which came later than this block: on a database old
  // enough to reach here, user_tags is already the current shape, because
  // CREATE TABLE above made it. (It spelled is_public when this was
  // written; the column was dropped with public tags.)
  db.exec(`
    INSERT OR IGNORE INTO user_tags (user_id, tag_key, tag, kind, use_count, updated_at)
    SELECT user_id, tag_key, MIN(tag), 'other', COUNT(*), MAX(created_at)
    FROM game_tags
    WHERE user_id != ''
    GROUP BY user_id, tag_key;
  `);
}

// Tags were briefly public (one row everyone who could see the game saw) or
// personal. Public tags are gone: every tag is its owner's own, which is
// what the progress charts always treated them as, and what a tag on a game
// kept on the phone has always been. In their place a tag has a kind, held
// once in the owner's vocabulary (see user_tags above).
//
// Each public tag becomes personal to every human player of its game, so
// nobody loses sight of a tag they can see today — the same fan-out the
// migration above did, for the same reason. A public tag on a game with no
// human player at all has nobody to belong to any more and is dropped;
// those games predate accounts, and the tag was only ever visible because
// it was public.
//
// Both tables are rebuilt rather than altered: is_public is being removed,
// and the kind replacing it is not a rename of it — every existing tag
// becomes 'other', since which of them is meant to be an arena is a
// judgement only the player can make.
const gameTagKindColumns = new Set(
  (db.prepare('PRAGMA table_info(game_tags)').all() as { name: string }[]).map((column) => column.name),
);
if (gameTagKindColumns.has('is_public')) {
  const aiUserIds = new Set(
    (
      db
        .prepare("SELECT id FROM users WHERE username IN ('gnugo', 'katago')")
        .all() as { id: string }[]
    ).map((row) => row.id),
  );
  db.exec(`
    CREATE TABLE game_tags_new (
      game_id TEXT NOT NULL,
      tag_key TEXT NOT NULL,
      tag TEXT NOT NULL,
      user_id TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (game_id, tag_key, user_id)
    );
  `);
  const legacy = db.prepare('SELECT game_id, tag_key, tag, user_id, is_public, created_at FROM game_tags').all() as {
    game_id: string;
    tag_key: string;
    tag: string;
    user_id: string;
    is_public: number;
    created_at: number;
  }[];
  const gameOwners = db.prepare('SELECT black_user_id, white_user_id FROM games WHERE id = ?');
  const insert = db.prepare(
    'INSERT OR IGNORE INTO game_tags_new (game_id, tag_key, tag, user_id, created_at) VALUES (?, ?, ?, ?, ?)',
  );
  const migrate = db.transaction(() => {
    for (const row of legacy) {
      if (row.user_id !== '') {
        insert.run(row.game_id, row.tag_key, row.tag, row.user_id, row.created_at);
        continue;
      }
      const owners = gameOwners.get(row.game_id) as
        | { black_user_id: string | null; white_user_id: string | null }
        | undefined;
      const humans = [owners?.black_user_id, owners?.white_user_id].filter(
        (id): id is string => id != null && !aiUserIds.has(id),
      );
      for (const userId of new Set(humans)) {
        insert.run(row.game_id, row.tag_key, row.tag, userId, row.created_at);
      }
    }
  });
  migrate();
  db.exec('DROP TABLE game_tags; ALTER TABLE game_tags_new RENAME TO game_tags;');
}

// The vocabulary's half of the same change. use_count and the casing are
// carried over untouched; only how the tag was last shared is dropped, and
// every tag starts out an ordinary one.
const userTagColumns = new Set(
  (db.prepare('PRAGMA table_info(user_tags)').all() as { name: string }[]).map((column) => column.name),
);
if (userTagColumns.has('is_public')) {
  db.exec(`
    CREATE TABLE user_tags_new (
      user_id TEXT NOT NULL,
      tag_key TEXT NOT NULL,
      tag TEXT NOT NULL,
      kind TEXT NOT NULL DEFAULT 'other',
      use_count INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (user_id, tag_key)
    );
    INSERT INTO user_tags_new (user_id, tag_key, tag, kind, use_count, updated_at)
      SELECT user_id, tag_key, tag, 'other', use_count, updated_at FROM user_tags;
    DROP TABLE user_tags;
    ALTER TABLE user_tags_new RENAME TO user_tags;
  `);

  // A public tag the fan-out above handed to a player may be one their
  // vocabulary never held: it was the other player who wrote it. Seeding
  // again picks those up, so every tag a player can now see is a tag they
  // can offer back.
  db.exec(`
    INSERT OR IGNORE INTO user_tags (user_id, tag_key, tag, kind, use_count, updated_at)
    SELECT user_id, tag_key, MIN(tag), 'other', COUNT(*), MAX(created_at)
    FROM game_tags
    GROUP BY user_id, tag_key;
  `);
}

// A game's title was one row on `games`, written by either player and
// served to anyone who could load the game. Titles are now each player's
// own, held in game_titles above.
//
// Every existing title becomes the title of each human player of its game,
// so nobody loses sight of a name they can read today — the same fan-out
// public tags got, for the same reason. A title on a game with no human
// player at all has nobody to belong to and is left behind; those games
// predate accounts.
//
// Each title is cleared from `games` as it is handed over, and that is what
// says the migration has run — the same trick the favourite_tag migration
// below uses, and for the same reason. Keying on "game_titles is empty"
// instead would resurrect every title the moment somebody deleted all of
// theirs, which is the one thing a migration must never do.
const splitTitles = db
  .prepare("SELECT COUNT(*) AS count FROM games WHERE title IS NOT NULL AND title != ''")
  .get() as { count: number };
if (splitTitles.count > 0) {
  const aiTitleUserIds = new Set(
    (
      db
        .prepare("SELECT id FROM users WHERE username IN ('gnugo', 'katago')")
        .all() as { id: string }[]
    ).map((row) => row.id),
  );
  const titled = db
    .prepare("SELECT id, title, black_user_id, white_user_id, updated_at FROM games WHERE title IS NOT NULL AND title != ''")
    .all() as {
    id: string;
    title: string;
    black_user_id: string | null;
    white_user_id: string | null;
    updated_at: number;
  }[];
  const insertTitle = db.prepare(
    'INSERT OR IGNORE INTO game_titles (game_id, user_id, title, updated_at) VALUES (?, ?, ?, ?)',
  );
  db.transaction(() => {
    for (const row of titled) {
      const humans = [row.black_user_id, row.white_user_id].filter(
        (id): id is string => id != null && !aiTitleUserIds.has(id),
      );
      for (const userId of new Set(humans)) {
        insertTitle.run(row.id, userId, row.title, row.updated_at);
      }
    }
    db.prepare("UPDATE games SET title = NULL WHERE title IS NOT NULL").run();
  })();
}

// Per-game GNU Go difficulty (1-10, GTP --level) — NULL means "use the
// server's GNUGO_LEVEL default" (irrelevant for non-gnugo games).
if (!gamesColumns.has('gnugo_level')) {
  db.exec('ALTER TABLE games ADD COLUMN gnugo_level INTEGER');
}
// The player a game against KataGo imitates ('5k', '1d'...). Its being set is
// what makes the computer's moves come from KataGo rather than GNU Go: the
// opponent is the same account either way, so the game has to say which.
if (!gamesColumns.has('katago_rank')) {
  db.exec('ALTER TABLE games ADD COLUMN katago_rank TEXT');
}
// Explicit per-game komi, chosen at creation time (6.5/5.5/0 for an even
// game, 0.5 for a handicap game) — NULL means "predates this setting",
// falling back to the handicap-derived default (see getKomi).
if (!gamesColumns.has('komi')) {
  db.exec('ALTER TABLE games ADD COLUMN komi REAL');
}
// The level GNU Go is currently attempting (or last attempted) for the
// in-progress AI move — distinct from gnugo_level, the game's configured
// difficulty. Normally equal to it; only differs while a slow position has
// forced a step down in search of a response that returns in time (see
// maybeTriggerAiMove) — surfaced to the client so a human watching the
// board can see exactly when and how far that backoff happened.
if (!gamesColumns.has('ai_current_level')) {
  db.exec('ALTER TABLE games ADD COLUMN ai_current_level INTEGER');
}
// A remote-mode invite starts with invite_status 'pending' and
// invited_user_id set to the invited (not inviting) player's id, so that
// player can be shown a confirm/reject prompt before playing and the
// inviter — whichever of black_user_id/white_user_id isn't this one — can
// be told if it's declined. Both are cleared back to NULL on acceptance —
// there's nothing left to act on afterward, and NULL uniformly means "not
// an open invitation" for local/gnugo games and any game predating this
// feature.
if (!gamesColumns.has('invited_user_id')) {
  db.exec('ALTER TABLE games ADD COLUMN invited_user_id TEXT');
}
if (!gamesColumns.has('invite_status')) {
  db.exec('ALTER TABLE games ADD COLUMN invite_status TEXT');
}

// The game this one was continued from (Continue playing, and the branch a
// review hint starts): NULL for a game begun from an empty board. A game
// with a parent is a variation of it — somewhere to try a different move —
// so it is not counted as a result in the progress series, and it is what
// links a game to the one it came out of.
if (!gamesColumns.has('continued_from')) {
  db.exec('ALTER TABLE games ADD COLUMN continued_from TEXT');
}

// Which move of that game it was continued from, counting the way the
// review does. NULL for a game with no parent, and also for every variation
// made before this column existed — the branch point was not written down
// then and cannot be worked out afterwards once the new game has moves of
// its own, so those keep saying only that they came from somewhere.
if (!gamesColumns.has('continued_from_move')) {
  db.exec('ALTER TABLE games ADD COLUMN continued_from_move INTEGER');
}

// Taking back a move, keeping games on a device as they go and the record of
// what that deleted are all gone, so what they left behind goes with them.
// Dropped rather than left in place: a column nobody reads is a question
// every reader of this file has to answer again.
for (const column of ['pending_undo_by', 'origin', 'device_updated_at']) {
  if (gamesColumns.has(column)) {
    db.exec(`ALTER TABLE games DROP COLUMN ${column}`);
  }
}
db.exec('DROP TABLE IF EXISTS deleted_games');

// What a report is about, copied at the time (see the reports table above).
// NULL for reports made before they were kept, which fall back to the live
// username and have no title.
const reportsColumns = new Set(
  (db.prepare('PRAGMA table_info(reports)').all() as { name: string }[]).map((column) => column.name),
);
for (const column of ['target_username', 'game_title', 'game_tags']) {
  if (!reportsColumns.has(column)) {
    db.exec(`ALTER TABLE reports ADD COLUMN ${column} TEXT`);
  }
}

// Whether other users can find and invite this one to a remote game —
// defaults to on (1) so existing accounts keep today's behavior.
const usersColumns = new Set(
  (db.prepare('PRAGMA table_info(users)').all() as { name: string }[]).map((column) => column.name),
);
if (!usersColumns.has('accepts_invitations')) {
  db.exec('ALTER TABLE users ADD COLUMN accepts_invitations INTEGER NOT NULL DEFAULT 1');
}

// Favourites were briefly "whichever tag you nominate", and this column
// held that tag's key. Nothing reads or writes it any more — the stars
// table is the answer again — but it is still created, and still cleared
// by the migration at the end of this file, which is what stops that
// conversion running twice on a database that predates the change.
if (!usersColumns.has('favourite_tag')) {
  db.exec('ALTER TABLE users ADD COLUMN favourite_tag TEXT');
}

// When an account was deleted. The row survives its account because games
// point at it: a game played against somebody who later left is still the
// other player's game, and it would lose its opponent entirely. Everything
// that made the row theirs — name, password, settings — is scrubbed at
// that moment (see DELETE /api/auth/me), so what is left is a marker, not
// an account.
if (!usersColumns.has('deleted_at')) {
  db.exec('ALTER TABLE users ADD COLUMN deleted_at INTEGER');
}

// When an admin suspended the account, after a report. Unlike a deletion
// the account is kept as it was — name, password, games — so a suspension
// can be lifted; while it lasts, the account cannot sign in, has no live
// session, and drops out of search and invitations (see suspendUser in
// server.ts).
if (!usersColumns.has('suspended_at')) {
  db.exec('ALTER TABLE users ADD COLUMN suspended_at INTEGER');
}

// A one-time code that can set a new password without one, for an app with
// no email to send a link to. Stored the way a password is — only its hash
// — so the server can check a code without being able to show it again.
// NULL for accounts that predate it, until they ask for one.
if (!usersColumns.has('recovery_hash')) {
  db.exec('ALTER TABLE users ADD COLUMN recovery_hash TEXT');
}
if (!usersColumns.has('recovery_set_at')) {
  db.exec('ALTER TABLE users ADD COLUMN recovery_set_at INTEGER');
}

// Migrate older `snapshots` tables that predate the `hash` column (used for
// situational superko checks), backfilling it for any existing rows.
const snapshotsColumns = new Set(
  (db.prepare('PRAGMA table_info(snapshots)').all() as { name: string }[]).map((column) => column.name),
);
if (!snapshotsColumns.has('hash')) {
  db.exec("ALTER TABLE snapshots ADD COLUMN hash TEXT NOT NULL DEFAULT ''");

  const existingSnapshots = db.prepare('SELECT rowid, state FROM snapshots').all() as {
    rowid: number;
    state: string;
  }[];
  const updateHash = db.prepare('UPDATE snapshots SET hash = ? WHERE rowid = ?');
  for (const snapshot of existingSnapshots) {
    const board = JSON.parse(snapshot.state) as Board;
    updateHash.run(hashBoard(board).toString(), snapshot.rowid);
  }
}

export default db;

// The other direction of a migration that was reverted: favourites went
// from a table to "whichever tag you nominate", and are a table again,
// because nominating one turned out to be a step nobody wanted to take
// before they could star anything.
//
// Runs once per user, and clearing their favourite_tag is what says so —
// without that, a game un-starred later would come back as a star on the
// next restart, since the tag that created it is still on the game. The
// tags themselves are left alone: they are ordinary tags now, and someone
// may well want to keep them.
const taggedFavourites = db
  .prepare('SELECT id, favourite_tag FROM users WHERE favourite_tag IS NOT NULL')
  .all() as { id: string; favourite_tag: string }[];
if (taggedFavourites.length > 0) {
  const taggedGames = db.prepare('SELECT game_id, created_at FROM game_tags WHERE user_id = ? AND tag_key = ?');
  const star = db.prepare('INSERT OR IGNORE INTO stars (user_id, game_id, created_at) VALUES (?, ?, ?)');
  const forget = db.prepare('UPDATE users SET favourite_tag = NULL WHERE id = ?');
  const convert = db.transaction(() => {
    for (const owner of taggedFavourites) {
      const games = taggedGames.all(owner.id, owner.favourite_tag) as { game_id: string; created_at: number }[];
      for (const game of games) {
        star.run(owner.id, game.game_id, game.created_at);
      }
      forget.run(owner.id);
    }
  });
  convert();
}

// Indexes on the games table, last: every column below was added by one of
// the ALTER TABLE migrations above, so an index named here cannot be part
// of the CREATE TABLE block — on a fresh database those columns do not
// exist yet when that block runs.
//
// The list of games is read far more than anything else on this server, and
// it is read by who is in the game and shown newest first. Without these,
// both of those were a scan of every game.
//
//   black_user_id, white_user_id — separately, not as a pair: the filter is
//     "black is me OR white is me", and an OR across two columns cannot use
//     one index on both. Two single-column indexes let SQLite take each
//     side and union them (its MULTI-INDEX OR), which is what the query
//     plan shows it doing.
//   created_at — the order the list is in. For the unfiltered list this
//     turns the whole thing into an index scan that stops at the page's
//     last row instead of sorting every game. (With the OR above a sort
//     remains, since the rows arrive from two index searches — but it is a
//     sort of one person's games rather than a scan of everyone's.)
//
// updated_at deliberately has none: nothing orders games by it. The list is
// ordered by created_at on purpose, so that a correspondence game answered
// after a week does not jump to the top and turn the order into a record of
// activity rather than of games.
db.exec(`
  CREATE INDEX IF NOT EXISTS games_black_user ON games(black_user_id);
  CREATE INDEX IF NOT EXISTS games_white_user ON games(white_user_id);
  CREATE INDEX IF NOT EXISTS games_created_at ON games(created_at);
`);
