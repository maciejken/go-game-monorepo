import { randomBytes, randomUUID } from 'crypto';
import db from './db.js';
import { hashPassword } from './auth.js';
import { defaultUsername, defaultPassword } from './config.js';

// Every game created before multi-user auth existed was really just one
// person playing both sides on the same device — that maps directly onto
// today's "local game" shape (black_user_id === white_user_id). Seeding a
// default account and backfilling old rows onto it keeps that history
// playable without inventing per-game ownership after the fact.
//
// The password is never hardcoded: it comes from defaultPassword if
// set, otherwise a random one is generated and printed once — the only
// place it's ever recoverable, since only its hash is stored.
export function seedDefaultUser(): void {
  if (!defaultUsername) {
    console.warn(
      'defaultUsername is not set — skipping default-user seeding. ' +
        'Any pre-auth games will stay unowned until this is set and the server is restarted.',
    );
    return;
  }

  let defaultUser = db.prepare('SELECT id FROM users WHERE username = ?').get(defaultUsername) as
    | { id: string }
    | undefined;

  if (!defaultUser) {
    const password = defaultPassword || randomBytes(9).toString('base64url');
    const id = randomUUID();
    db.prepare('INSERT INTO users (id, username, password_hash, created_at) VALUES (?, ?, ?, ?)').run(
      id,
      defaultUsername,
      hashPassword(password),
      Date.now(),
    );
    defaultUser = { id };

    if (!defaultPassword) {
      console.log('');
      console.log(`Created default user "${defaultUsername}" (owns all pre-auth games) with password: ${password}`);
      console.log('This is shown once — save it now. Set defaultPassword to control it instead.');
      console.log('');
    }
  }

  db.prepare('UPDATE games SET black_user_id = ?, white_user_id = ? WHERE black_user_id IS NULL')
    .run(defaultUser.id, defaultUser.id);
}

// One reserved account per computer opponent. Which engine plays a game is
// who is on the other side of it, so each engine has to be somebody. GNU Go
// no longer plays, but its account stays, because the games it played are
// still in the list with its name on them.
const AI_USERNAMES = { gnugo: 'gnugo', katago: 'katago' } as const;
export type AiEngine = keyof typeof AI_USERNAMES;
const aiUserIds = new Map<AiEngine, string>();

// Reserved accounts representing the computer engines as opponents — not
// real logins (each password is a random value nobody is ever told), just
// stable user ids so AI games can reuse the existing black_user_id/
// white_user_id participant model without a schema change. Both exist on
// every server, whether or not it can run the engine: a name that is taken
// cannot be registered by a person, which would otherwise be a way to pose
// as the computer.
export function seedAiUsers(): void {
  for (const engine of Object.keys(AI_USERNAMES) as AiEngine[]) {
    const username = AI_USERNAMES[engine];
    let aiUser = db.prepare('SELECT id FROM users WHERE username = ?').get(username) as { id: string } | undefined;

    if (!aiUser) {
      const id = randomUUID();
      db.prepare('INSERT INTO users (id, username, password_hash, created_at) VALUES (?, ?, ?, ?)').run(
        id,
        username,
        hashPassword(randomBytes(32).toString('hex')),
        Date.now(),
      );
      aiUser = { id };
    }
    aiUserIds.set(engine, aiUser.id);
  }
}

export function getAiUserId(engine: AiEngine): string {
  const id = aiUserIds.get(engine);
  if (!id) {
    throw new Error('seedAiUsers() must run before getAiUserId()');
  }
  return id;
}

export function getAiUserIds(): string[] {
  return [...aiUserIds.values()];
}

// Which engine an account is, or null for a person.
export function aiEngineOf(userId: string | null): AiEngine | null {
  for (const [engine, id] of aiUserIds) {
    if (id === userId) {
      return engine;
    }
  }
  return null;
}
