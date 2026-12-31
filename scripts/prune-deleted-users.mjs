#!/usr/bin/env node
// Removes the rows that deleting an account leaves behind, where there is
// nothing left for them to anchor.
//
//   DB_PATH=… node scripts/prune-deleted-users.mjs            # says what it would do
//   DB_PATH=… node scripts/prune-deleted-users.mjs --apply    # does it
//
// Deleting an account does not remove its row: the username is replaced
// with a marker and the password and recovery hashes are cleared, so that
// a game it played still names an opponent and a report still names who
// was reported. Where it does neither, the row says nothing about anybody
// and the only thing it does is make the account count untrue — a server
// the deletion checker has been run against reads as fifty-one users when
// six of them are accounts.
//
// Which of them are still holding something up is checked rather than
// assumed: a marker stays if any game names it as a player or an invitee,
// or any report names it as reporter or target. On the test database that
// kept two of forty-five, one for a game and one for a report.
//
// Nothing is vacuumed afterwards. These are a few hundred bytes a row,
// and a VACUUM rewrites the entire file.
import fs from 'fs';
import Database from 'better-sqlite3';

const dbPath = process.env.DB_PATH || './data/go.db';
const apply = process.argv.includes('--apply');

if (!fs.existsSync(dbPath)) {
  console.error(`No database at ${dbPath}.`);
  process.exit(1);
}

const db = new Database(dbPath);

const unreferenced = `
  SELECT u.id, u.username FROM users u
   WHERE u.deleted_at IS NOT NULL
     AND NOT EXISTS (
       SELECT 1 FROM games g
        WHERE g.black_user_id = u.id OR g.white_user_id = u.id OR g.invited_user_id = u.id)
     AND NOT EXISTS (
       SELECT 1 FROM reports r
        WHERE r.reporter_user_id = u.id OR r.target_user_id = u.id)
   ORDER BY u.deleted_at`;

const markers = db.prepare('SELECT COUNT(*) AS count FROM users WHERE deleted_at IS NOT NULL').get().count;
const accounts = db.prepare('SELECT COUNT(*) AS count FROM users WHERE deleted_at IS NULL').get().count;
const doomed = db.prepare(unreferenced).all();

console.log(`${dbPath}: ${accounts} accounts, ${markers} markers left by deleted ones`);
console.log(`${doomed.length} of the markers are named by no game and no report`);

if (doomed.length === 0) {
  db.close();
  process.exit(0);
}

if (!apply) {
  console.log('\nNothing was changed. Pass --apply to remove them.');
  db.close();
  process.exit(0);
}

const removed = db
  .prepare(`DELETE FROM users WHERE id IN (SELECT id FROM (${unreferenced}))`)
  .run().changes;

console.log(`removed ${removed}; ${markers - removed} markers remain, each named by a game or a report`);
db.close();
