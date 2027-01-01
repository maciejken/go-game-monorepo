import { createSign } from 'crypto';
import { readFileSync } from 'fs';
import http2 from 'http2';

import { apnsBundleId, apnsHost, apnsKeyId, apnsKeyPath, apnsTeamId } from './config.js';
import db from './db.js';

// What a tap on the notification should open. A game for the ones a
// player gets; a report for the one the admin gets, which has no screen in
// the app and opens on the website instead.
export interface PushData {
  gameId?: string;
  reportId?: string;
}

export function isApnsConfigured(): boolean {
  return Boolean(apnsHost && apnsKeyPath && apnsKeyId && apnsTeamId && apnsBundleId);
}

function base64url(input: Buffer | string): string {
  return Buffer.from(input).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

// Apple's own guidance: sign one provider token and reuse it for up to an
// hour rather than minting a fresh one per push — this caches it for 55
// minutes to stay safely inside that window.
let cachedToken: { jwt: string; issuedAt: number } | null = null;
const TOKEN_TTL_MS = 55 * 60 * 1000;

function getProviderToken(): string {
  if (cachedToken && Date.now() - cachedToken.issuedAt < TOKEN_TTL_MS) {
    return cachedToken.jwt;
  }

  const header = base64url(JSON.stringify({ alg: 'ES256', kid: apnsKeyId }));
  const claims = base64url(JSON.stringify({ iss: apnsTeamId, iat: Math.floor(Date.now() / 1000) }));
  const signingInput = `${header}.${claims}`;
  const privateKey = readFileSync(apnsKeyPath!, 'utf8');
  // APNs auth keys are ES256 (P-256 ECDSA) — dsaEncoding 'ieee-p1363' gives
  // the raw r||s signature format JWTs expect, instead of Node's DER default.
  const signature = createSign('sha256').update(signingInput).sign({ key: privateKey, dsaEncoding: 'ieee-p1363' });

  const jwt = `${signingInput}.${base64url(signature)}`;
  cachedToken = { jwt, issuedAt: Date.now() };
  return jwt;
}

// The reasons that mean this particular token is not worth keeping: the app
// was removed from the device (410 Unregistered), or the token does not
// belong to this app at all (400, either issued under a different bundle id
// or for the other APNs environment). Deleting it is Apple's own advice, and
// it is what stops a dead token being retried forever — the four orphaned
// when the test and production bundle ids split in September went on failing
// for three months and twenty-three thousand log lines.
//
// A wrong APNS_HOST or APNS_BUNDLE_ID makes *every* token fail this way, so a
// typo empties the table. That heals on its own: each device registers again
// on its next launch with a live session (see SessionStore's session check),
// at the cost of one missed push apiece.
const DEAD_TOKEN_REASONS = new Set(['Unregistered', 'BadDeviceToken', 'DeviceTokenNotForTopic']);

// Fire-and-forget: a push is a nice-to-have nudge, not something any caller
// is waiting on, so failures are logged and swallowed rather than thrown.
// No-ops entirely (also without logging) until isApnsConfigured() is true —
// see config.ts for what that requires.
export function sendPushNotification(deviceToken: string, alert: string, data?: PushData): void {
  if (!isApnsConfigured()) {
    return;
  }

  const client = http2.connect(apnsHost!);
  client.on('error', (err) => console.error('APNs connection error:', err.message));

  const req = client.request({
    ':method': 'POST',
    ':path': `/3/device/${deviceToken}`,
    authorization: `bearer ${getProviderToken()}`,
    'apns-topic': apnsBundleId,
    'apns-push-type': 'alert',
  });

  let status: number | undefined;
  req.on('response', (headers) => {
    status = Number(headers[':status']);
  });

  req.setEncoding('utf8');
  let body = '';
  req.on('data', (chunk) => {
    body += chunk;
  });
  req.on('end', () => {
    if (status !== 200) {
      // The token's first characters rather than the whole thing: enough to
      // tell which of a player's devices failed from the others, without
      // writing a push credential into the log.
      const head = `${deviceToken.slice(0, 10)}\u2026`;
      let reason: string | undefined;
      try {
        reason = JSON.parse(body)?.reason;
      } catch {
        // Not JSON — the body itself is logged below either way.
      }
      let removed = false;
      if (reason !== undefined && DEAD_TOKEN_REASONS.has(reason)) {
        removed = db.prepare('DELETE FROM device_tokens WHERE token = ?').run(deviceToken).changes > 0;
      }
      console.error(`APNs push failed (status ${status}) for ${head}: ${body}${removed ? ' \u2014 token removed' : ''}`);
    }
    client.close();
  });
  req.on('error', (err) => {
    console.error('APNs request error:', err.message);
    client.close();
  });

  // gameId sits alongside aps as a plain custom top-level key — the iOS
  // app reads it back from the delivered notification's userInfo to know
  // which game to open on a tap (see AppDelegate's didReceive response:).
  req.end(JSON.stringify({ aps: { alert, sound: 'default' }, ...data }));
}
