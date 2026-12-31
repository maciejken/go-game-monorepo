import type { Color, Point } from 'shared';

// The language the computer opponent is asked in: GTP, with its skip-"I"
// columns and row 1 at the bottom. (GNU Go, which this was written for, is
// retired; KataGo's service in katago.ts speaks it.)

// Same skip-"I" column convention already used by the client and by GTP
// itself, with row 1 at the bottom — so this is a direct port of the
// coordinate math already in Game.tsx's describeEntry.
const COLUMN_LABELS = 'ABCDEFGHJKLMNOPQRST';

export function pointToVertex(point: Point, size: number): string {
  return `${COLUMN_LABELS[point.x]}${size - point.y}`;
}

export function vertexToPoint(vertex: string, size: number): Point | null {
  const upper = vertex.toUpperCase();
  if (upper === 'PASS' || upper === 'RESIGN') {
    return null;
  }
  const x = COLUMN_LABELS.indexOf(upper[0]);
  const y = size - Number(upper.slice(1));
  return { x, y };
}

export interface ReplayMove {
  color: Color;
  point: Point | null; // null = pass
}

export type AiMoveResult = { type: 'move'; point: Point } | { type: 'pass' } | { type: 'resign' };
