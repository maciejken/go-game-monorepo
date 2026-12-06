import { katagoEnabled, katagoToken, katagoUrl } from './config.js';
import { pointToVertex, vertexToPoint, type AiMoveResult, type ReplayMove } from './gtp.js';
import type { Color } from 'shared';

// What a player is asked to choose between: the ranks the Human-SL model
// was trained on, weakest first.
export const KATAGO_RANKS = [
  ...Array.from({ length: 20 }, (_, i) => `${20 - i}k`),
  ...Array.from({ length: 9 }, (_, i) => `${i + 1}d`),
];

// Below 20k, for the computer played on the device (the app's KataLevel):
// weakest first. The service here is never asked for one, so a game the
// server plays against KataGo keeps to KATAGO_RANKS; these are only what a
// game played on a device may name.
export const BEGINNER_RANKS = Array.from({ length: 6 }, (_, i) => `b${i + 1}`);
export const DEVICE_KATAGO_RANKS = [...BEGINNER_RANKS, ...KATAGO_RANKS];

export interface KatagoMoveRequest {
  size: number;
  komi: number;
  moves: ReplayMove[];
  colorToMove: Color;
  // One of KATAGO_RANKS: the player the opponent plays like.
  rank: string;
}

// The service runs on a machine that can be switched off, so a request that
// gets no answer is given up on rather than awaited: a move takes well under
// a second there, and a minute is a machine that is gone.
const MOVE_TIMEOUT_MS = 60000;

// Asks katago-service for one move. Stateless: the whole game goes with
// every request, so nothing on the other end has to agree with this server
// about the board. Serialising the requests is the
// service's job, since it is the one holding the engine.
export async function generateKatagoMove(request: KatagoMoveRequest): Promise<AiMoveResult> {
  if (!katagoEnabled || !katagoUrl || !katagoToken) {
    throw new Error('KataGo is not set up on this server');
  }
  const res = await fetch(`${katagoUrl}/move`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${katagoToken}` },
    body: JSON.stringify({
      size: request.size,
      komi: request.komi,
      moves: request.moves.map((move) => ({
        color: move.color,
        vertex: move.point ? pointToVertex(move.point, request.size) : 'pass',
      })),
      colorToMove: request.colorToMove,
      profile: `rank_${request.rank}`,
    }),
    signal: AbortSignal.timeout(MOVE_TIMEOUT_MS),
  });
  if (!res.ok) {
    throw new Error(`katago-service answered ${res.status}`);
  }
  const { vertex } = (await res.json()) as { vertex: string };
  const point = vertexToPoint(vertex, request.size);
  return point ? { type: 'move', point } : { type: 'pass' };
}

// Whether this server offers games against KataGo right now. That depends on
// another machine being up, so it is asked again as time passes — but never
// waited for more than once: /api/auth/me asks on
// every launch, and a machine that is off would otherwise make each of those
// wait out the timeout. The last answer is given at once, and a stale one
// sets off a fresh check for the next caller.
const REFRESH_AFTER_MS = 30000;
const PROBE_TIMEOUT_MS = 2000;

let lastProbe: { at: number; available: boolean } | null = null;
let probing: Promise<boolean> | null = null;

function probe(): Promise<boolean> {
  probing ??= (async () => {
    let available: boolean;
    try {
      const res = await fetch(`${katagoUrl}/health`, {
        headers: { Authorization: `Bearer ${katagoToken}` },
        signal: AbortSignal.timeout(PROBE_TIMEOUT_MS),
      });
      available = res.ok;
    } catch {
      available = false;
    }
    lastProbe = { at: Date.now(), available };
    probing = null;
    return available;
  })();
  return probing;
}

export async function isKatagoAvailable(): Promise<boolean> {
  if (!katagoEnabled || !katagoUrl || !katagoToken) {
    return false;
  }
  if (!lastProbe) {
    return probe();
  }
  if (Date.now() - lastProbe.at > REFRESH_AFTER_MS) {
    void probe();
  }
  return lastProbe.available;
}
