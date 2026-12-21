import { useCallback, useEffect, useRef, useState } from 'react';
import { Link, useLocation, useNavigate, useParams, useSearchParams } from 'react-router-dom';
import { applyDeadStones, findSekiPartnerStones, getGroup, scoreBoard, type Color, type Point } from 'shared';
import { useAuth } from '../hooks/useAuth';
import { useDialog } from '../hooks/useDialog';
import { useGame } from '../hooks/useGame';
import { useGameHistory } from '../hooks/useGameHistory';
import {
  addGameTag,
  continueGame,
  listTagSuggestions,
  setTagKind,
  deleteGame,
  recomputeAiMove,
  removeGameTag,
  sgfExportUrl,
  starGame,
  unstarGame,
  updateGameTitle,
  validateMoveRequest,
  type Captures,
  type HistoryEntry,
  type TagKind,
  type TagSuggestion,
  type MyColor,
} from '../services/api';
import { computeLiveClock, formatClock } from '../utils/clock';
import { katagoRankName, t } from '../i18n';

// Go board columns skip the letter "I" to avoid confusion with the numeral 1
const COLUMN_LABELS = 'ABCDEFGHJKLMNOPQRST';

// Standard hoshi (star point) markers, as 0-indexed [x, y] coordinates
const HOSHI_POINTS: Record<number, [number, number][]> = {
  9: [[2, 2], [2, 6], [6, 2], [6, 6], [4, 4]],
  13: [[3, 3], [3, 9], [9, 3], [9, 9], [6, 6]],
  19: [
    [3, 3], [3, 9], [3, 15],
    [9, 3], [9, 9], [9, 15],
    [15, 3], [15, 9], [15, 15],
  ],
};

function getHoshiPoints(size: number): [number, number][] {
  return HOSHI_POINTS[size] ?? [];
}

function colorLabel(color: string | null): string {
  return color === 'black' ? t('Black') : color === 'white' ? t('White') : '';
}

// The result sentence, built from the server's SGF-style shortResult
// ("W+6.5", "B+R", "W+T") — each color gets its own catalogue entry so
// translators write whole sentences instead of fitting a color into one.
function describeResult(shortResult: string | null): string {
  switch (shortResult) {
    case null:
      return t('Game over');
    case 'B+R':
      return t('B+R');
    case 'W+R':
      return t('W+R');
    case 'B+T':
      return t('B+T');
    case 'W+T':
      return t('W+T');
  }
  return shortResult.startsWith('B') ? t('B+%@', shortResult.slice(2)) : t('W+%@', shortResult.slice(2));
}

// What the result button shows. The margin on its own, in the size the
// iOS footer's discs wear it: "B+12.5" put the winner's name in front of
// the number, and the winner's name is the colour the button is already
// filled with. A game that never reached a score has no number to show, so
// it shows how it ended instead — an hourglass with its sand run through,
// matching iOS's hourglass.bottomhalf.filled, or a flag for a resignation.
// Drawn as outlines, since the fill behind them is black in one game and
// white in the next; the hourglass's sand is the one solid part, and it is
// what says the time is up rather than merely that there was a clock.
function ResultMark({ shortResult }: { shortResult: string }) {
  const how = shortResult.slice(2);
  if (how !== 'T' && how !== 'R') {
    return <>{how}</>;
  }
  return (
    <svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true" fill="none" stroke="currentColor" strokeWidth="2">
      {how === 'T' ? (
        <>
          <path d="M6 3h12v2l-6 7 6 7v2H6v-2l6-7-6-7V3z" strokeLinejoin="round" />
          {/* The lower chamber, drawn on the outline's own corners so the
              sand and the frame meet exactly rather than leaving a sliver
              of background between them. */}
          <path d="M12 12 18 19v2H6v-2z" fill="currentColor" strokeLinejoin="round" />
        </>
      ) : (
        <path d="M5 21V4m0 0 13 0-3 4.5 3 4.5H5" strokeLinejoin="round" strokeLinecap="round" />
      )}
    </svg>
  );
}

// Under the result button: who won, in as few words. The button says by
// how much and the sheet behind it says the rest, so this is only the name
// — yours is "You".
//
// A local game, one person playing both sides, has no name to say: "you"
// won it either way, and "Black won" names a colour the button is already
// filled with. So that game gets no line at all.
function describeWinner(
  shortResult: string | null,
  myColor: MyColor | null,
  blackUsername: string | null,
  whiteUsername: string | null,
  katagoRank: string | null,
): string | null {
  if (!shortResult || myColor === 'both') {
    return null;
  }
  const winner: Color = shortResult.startsWith('B') ? 'black' : 'white';
  if (myColor === winner) {
    return t('You won');
  }
  const username = winner === 'black' ? blackUsername : whiteUsername;
  const name =
    username === 'katago' && katagoRank ? `KataGo ${katagoRankName(katagoRank)}` : (username ?? colorLabel(winner));
  return t('%@ won', name);
}

function describeEntry(entry: Pick<HistoryEntry, 'eventType' | 'color' | 'point' | 'capturedPoints'>, size: number): string {
  switch (entry.eventType) {
    case 'START':
      return t('Start of game');
    case 'HANDICAP':
      return t('Handicap stones placed');
    case 'PASS':
      return t('%@ passed', colorLabel(entry.color));
    case 'RESIGN':
      return t('%@ resigned', colorLabel(entry.color));
    case 'MOVE': {
      if (!entry.point) {
        return t('%@ played %@', colorLabel(entry.color), '');
      }
      const label = `${COLUMN_LABELS[entry.point.x]}${size - entry.point.y}`;
      const captureNote =
        entry.capturedPoints.length > 0 ? t(' (captured %lld)', entry.capturedPoints.length) : '';
      return t('%@ played %@', colorLabel(entry.color), label) + captureNote;
    }
    default:
      return '';
  }
}

// Cumulative captures as of `upToMoveNumber`, derived from the history log
// (which is densely indexed by moveNumber) for use in review mode.
function sumCaptures(entries: HistoryEntry[], upToMoveNumber: number): Captures {
  const captures: Captures = { black: 0, white: 0 };
  for (const entry of entries) {
    if (entry.moveNumber > upToMoveNumber || entry.eventType !== 'MOVE' || entry.capturedPoints.length === 0) {
      continue;
    }
    if (entry.color === 'black') {
      captures.black += entry.capturedPoints.length;
    } else if (entry.color === 'white') {
      captures.white += entry.capturedPoints.length;
    }
  }
  return captures;
}

const SHOW_COORDS_KEY = 'go-show-coordinates';
const CONFIRM_MOVES_KEY = 'go-confirm-moves';
const CANCEL_ON_LEFT_KEY = 'go-cancel-button-left';

function pointKey(point: Point): string {
  return `${point.x},${point.y}`;
}

function parsePointKey(key: string): Point {
  const [x, y] = key.split(',').map(Number);
  return { x, y };
}

// A local game (one account on both sides) or one against the computer has
// nobody to ask, so reopening happens at once; between two people it is
// asked for and confirmed.
function describeReopenAction(myColor: MyColor, pendingReopenBy: Color | null, isAiOpponent: boolean): string {
  if (myColor === 'both' || isAiOpponent) {
    return t('Reopen Scoring');
  }
  if (pendingReopenBy === null) {
    return t('Request Reopen Scoring');
  }
  if (pendingReopenBy === myColor) {
    return t('Cancel Reopen Request');
  }
  return t('Confirm Reopen Scoring');
}

// A click steps one move; holding for 0.4s jumps to that end of the game
// instead — same as the iOS app's ReviewNavButton. A pointer hold rather
// than a double click, since a double tap on a phone competes with the
// browser's own double-tap zoom.
function ReviewNavButton({
  direction,
  label,
  disabled,
  step,
  jump,
}: {
  direction: 'back' | 'forward';
  label: string;
  disabled: boolean;
  step: () => void;
  jump: () => void;
}) {
  const holdTimer = useRef<number | null>(null);
  // The click that follows a hold's release must not also step one move
  // back off the end it just jumped to. Cleared as each press begins, so a
  // hold released off the button (no click) can't swallow the next one.
  const didJump = useRef(false);
  const cancelHold = () => {
    if (holdTimer.current !== null) {
      window.clearTimeout(holdTimer.current);
      holdTimer.current = null;
    }
  };
  return (
    <button
      type="button"
      className="review-nav-button"
      aria-label={label}
      title={label}
      disabled={disabled}
      onPointerDown={() => {
        didJump.current = false;
        cancelHold();
        holdTimer.current = window.setTimeout(() => {
          holdTimer.current = null;
          didJump.current = true;
          jump();
        }, 400);
      }}
      onPointerUp={cancelHold}
      onPointerLeave={cancelHold}
      onPointerCancel={cancelHold}
      onContextMenu={(e) => e.preventDefault()}
      onClick={() => {
        if (didJump.current) {
          didJump.current = false;
          return;
        }
        step();
      }}
    >
      <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">
        <polyline
          points={direction === 'back' ? '15,5 8,12 15,19' : '9,5 16,12 9,19'}
          fill="none"
          stroke="currentColor"
          strokeWidth="2.5"
          strokeLinecap="round"
          strokeLinejoin="round"
        />
      </svg>
    </button>
  );
}

// A score as the apps write it: whole, or to one decimal.
function formatScore(value: number): string {
  return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

// A player's name shown in the header/status text, linked to their profile.
function PlayerLink({ username, userId }: { username: string | null; userId: string | null }) {
  if (!username || !userId) {
    return <>{username ?? '—'}</>;
  }
  return <Link to={`/profile/${userId}`}>{username}</Link>;
}

function Game() {
  const { id: gameId } = useParams<{ id: string }>();

  if (!gameId) {
    return <p>{t('Game not found.')}</p>;
  }

  // Keyed by the game, so that going from one board straight to another
  // (Continue playing) starts afresh.
  return <GameView key={gameId} gameId={gameId} />;
}

interface GameViewProps {
  gameId: string;
}

function GameView({ gameId }: GameViewProps) {
  const {
    board: liveBoard,
    currentColor,
    status,
    handicap,
    komi,
    title,
    setTitle,
    tags,
    setTags,
    arena,
    setArena,
    starred,
    setStarred,
    createdAt,
    captures,
    blackUsername,
    whiteUsername,
    blackUserId,
    whiteUserId,
    myColor,
    endReason,
    pendingReopenBy,
    scoringMarks,
    scoringConfirmedBy,
    isAiOpponent,
    aiStalled,
    katagoRank,
    continuedFrom,
    continuations,
    timeControl,
    mainTimeSeconds,
    byoyomiSeconds,
    byoyomiPeriods,
    blackTimeRemainingMs,
    whiteTimeRemainingMs,
    blackPeriodsLeft,
    whitePeriodsLeft,
    turnStartedAt,
    lastMove,
    lastEvent,
    shortResult,
    resultBreakdown,
    notFound,
    error,
    play,
    pass,
    resign,
    endGame,
    finalizeScoring,
    markScoring,
    confirmScoring,
    reopenScoring,
    clearError,
  } = useGame(gameId);
  const { history, error: historyError, load: loadHistory, clearError: clearHistoryError } = useGameHistory(gameId);
  const { user } = useAuth();
  const { confirm: confirmDialog, alert: alertDialog } = useDialog();
  const [searchParams, setSearchParams] = useSearchParams();
  const navigate = useNavigate();
  const location = useLocation();
  const wasReviewing = useRef(false);
  const [showCoords, setShowCoords] = useState(() => localStorage.getItem(SHOW_COORDS_KEY) !== 'false');
  const [confirmMoves, setConfirmMoves] = useState(() => localStorage.getItem(CONFIRM_MOVES_KEY) === 'true');
  // Which side of the turn button the cancel button sits on while a move
  // awaits confirmation: where "previous" is in a finished game, rather than
  // where "next" is.
  const [cancelOnLeft, setCancelOnLeft] = useState(() => localStorage.getItem(CANCEL_ON_LEFT_KEY) === 'true');
  const [pendingMove, setPendingMove] = useState<Point | null>(null);
  const [invalidMoveError, setInvalidMoveError] = useState<string | null>(null);
  const [menuOpen, setMenuOpen] = useState(false);
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [tagsOpen, setTagsOpen] = useState(false);
  const [turnMenuOpen, setTurnMenuOpen] = useState(false);
  const [resultOpen, setResultOpen] = useState(false);
  const [pendingDead, setPendingDead] = useState<Set<string>>(new Set());
  // A group marked seki stays on the board (it's alive) but scores nothing
  // for either side — a separate declaration from marking it dead, since
  // that would otherwise remove it and credit prisoners, which is wrong
  // for a group that isn't actually captured. See scoreBoard's
  // declaredSekiPoints in shared.
  const [pendingSeki, setPendingSeki] = useState<Set<string>>(new Set());
  const [markMode, setMarkMode] = useState<'dead' | 'seki'>('dead');
  const [nowMs, setNowMs] = useState(() => Date.now());
  const menuRef = useRef<HTMLDivElement>(null);
  const turnMenuRef = useRef<HTMLDivElement>(null);
  const moveChainRef = useRef<HTMLOListElement>(null);
  // Click-and-drag horizontal scrolling for the review move chain (touch
  // already scrolls natively) — tracked via a ref rather than state so
  // dragging doesn't trigger a re-render on every pointer move.
  const chainDrag = useRef({ dragging: false, moved: false, startX: 0, startScrollLeft: 0 });

  // Declared up here (rather than alongside the board-interaction handlers
  // further down) so the "game not found" early return below can use them
  // too, for a working Settings modal even without a loaded game.
  const toggleCoords = () => {
    setShowCoords((prev) => {
      const next = !prev;
      localStorage.setItem(SHOW_COORDS_KEY, String(next));
      return next;
    });
  };

  const toggleConfirmMoves = () => {
    setConfirmMoves((prev) => {
      const next = !prev;
      localStorage.setItem(CONFIRM_MOVES_KEY, String(next));
      return next;
    });
    setPendingMove(null);
  };

  const toggleCancelOnLeft = () => {
    setCancelOnLeft((prev) => {
      const next = !prev;
      localStorage.setItem(CANCEL_ON_LEFT_KEY, String(next));
      return next;
    });
  };

  // React Router sets location.key to 'default' only on the page's very
  // first load in this tab — i.e. there's no in-app history to go back to
  // (a direct link, a fresh tab). Falls back to the games list instead of
  // navigate(-1), which would otherwise leave the app or do nothing.
  const goBack = () => {
    if (location.key === 'default') {
      navigate('/');
    } else {
      navigate(-1);
    }
  };

  // Everything below the divider: just Settings now. Profile and log
  // in/out live on the home screen, not on a game.
  const userMenuItems = (
    <button
      type="button"
      onClick={() => {
        setMenuOpen(false);
        setSettingsOpen(true);
      }}
    >
      {t('Settings')}
    </button>
  );

  const tagsModal = tagsOpen && (
    <div className="modal-overlay" onClick={() => setTagsOpen(false)}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <h3>{t('Title & tags')}</h3>
        <TitleTagsEditor
          gameId={gameId}
          title={title}
          tags={tags}
          starred={starred}
          canEdit={myColor !== null}
          onTitleChange={setTitle}
          arena={arena}
          onTagsChange={(updated, updatedArena) => {
            setTags(updated);
            setArena(updatedArena);
          }}
          onStarredChange={setStarred}
        />
        <button type="button" className="modal-action" onClick={() => setTagsOpen(false)}>
          {t('Close')}
        </button>
      </div>
    </div>
  );

  const settingsModal = settingsOpen && (
    <div className="modal-overlay" onClick={() => setSettingsOpen(false)}>
      <div className="modal" onClick={(e) => e.stopPropagation()}>
        <h3>{t('Settings')}</h3>
        <label className="modal-checkbox-row">
          <input type="checkbox" checked={showCoords} onChange={toggleCoords} />
          {t('Show coordinates')}
        </label>
        <label className="modal-checkbox-row">
          <input type="checkbox" checked={confirmMoves} onChange={toggleConfirmMoves} />
          {t('Confirm moves before playing them')}
        </label>
        {confirmMoves && (
          <label className="modal-checkbox-row">
            <input type="checkbox" checked={cancelOnLeft} onChange={toggleCancelOnLeft} />
            {t('Cancel button on the left')}
          </label>
        )}
        <button type="button" className="modal-action" onClick={() => setSettingsOpen(false)}>
          {t('Close')}
        </button>
      </div>
    </div>
  );

  // Always on for a finished game — no more manual Review/Live toggle. A
  // ?move= param still selects which position within that history is shown
  // (bookmarkable, same as before), it just no longer controls whether
  // review mode itself is active.
  const isReviewing = status === 'finished';
  const moveParam = searchParams.get('move');
  const isTimed = mainTimeSeconds !== null;

  // Ticks the displayed clocks once a second — a preview only, the server
  // remains authoritative and resolves an actual timeout lazily on its own.
  // (status !== 'in_progress' already rules out isReviewing being true.)
  useEffect(() => {
    if (!isTimed || status !== 'in_progress') {
      return;
    }
    const interval = setInterval(() => setNowMs(Date.now()), 1000);
    return () => clearInterval(interval);
  }, [isTimed, status]);

  // Close the header dropdown on any click outside it.
  useEffect(() => {
    if (!menuOpen) {
      return;
    }
    const handleClickOutside = (e: MouseEvent) => {
      if (menuRef.current && !menuRef.current.contains(e.target as Node)) {
        setMenuOpen(false);
      }
    };
    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [menuOpen]);

  // Close the turn-actions balloon on any click outside it.
  useEffect(() => {
    if (!turnMenuOpen) {
      return;
    }
    const handleClickOutside = (e: MouseEvent) => {
      if (turnMenuRef.current && !turnMenuRef.current.contains(e.target as Node)) {
        setTurnMenuOpen(false);
      }
    };
    document.addEventListener('mousedown', handleClickOutside);
    return () => document.removeEventListener('mousedown', handleClickOutside);
  }, [turnMenuOpen]);

  // Auto-dismiss the error toast after 5s — it can also be closed early.
  useEffect(() => {
    if (!error && !historyError && !invalidMoveError) {
      return;
    }
    const timeout = setTimeout(() => {
      clearError();
      clearHistoryError();
      setInvalidMoveError(null);
    }, 5000);
    return () => clearTimeout(timeout);
  }, [error, historyError, invalidMoveError, clearError, clearHistoryError]);

  // Close the settings modal on Escape.
  useEffect(() => {
    if (!settingsOpen) {
      return;
    }
    const handleEscape = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        setSettingsOpen(false);
      }
    };
    document.addEventListener('keydown', handleEscape);
    return () => document.removeEventListener('keydown', handleEscape);
  }, [settingsOpen]);

  // Fetch history fresh each time a game is found finished (including
  // landing directly on an already-finished game's URL), so it can't go
  // stale between visits.
  useEffect(() => {
    if (isReviewing && !wasReviewing.current) {
      loadHistory().catch(() => {});
    }
    wasReviewing.current = isReviewing;
  }, [isReviewing, loadHistory]);

  // Defaults to the last move once history loads, unless a ?move= is
  // already present (a bookmarked/shared link to a specific position) —
  // mirrors the old manual "Review" button's own jump-to-last behavior,
  // just triggered by the game being finished instead of a click.
  useEffect(() => {
    if (isReviewing && history && searchParams.get('move') === null) {
      setSearchParams({ move: String(history.length - 1) }, { replace: true });
    }
  }, [isReviewing, history, searchParams, setSearchParams]);

  // Keeps the currently-selected stone in view in the move chain — on
  // footer-button navigation, on clicking a stone directly, and on first
  // entering review (which jumps straight to the last move).
  useEffect(() => {
    if (!isReviewing) {
      return;
    }
    const current = moveChainRef.current?.querySelector<HTMLElement>('.go-move-chain-stone--current');
    current?.scrollIntoView({ inline: 'center', block: 'nearest' });
  }, [isReviewing, moveParam, history]);

  // A pending (unconfirmed) move marker only makes sense for the turn it
  // was placed on — clear it once that turn ends, one way or another (our
  // own confirmed move, the opponent's move arriving live, or entering
  // review), so it can't linger and mislead about whose turn it is.
  // Reset during render rather than in an effect, so the stale marker is
  // never painted for a frame first.
  const turnKey = `${currentColor}-${isReviewing}`;
  const [pendingTurnKey, setPendingTurnKey] = useState(turnKey);
  if (pendingTurnKey !== turnKey) {
    setPendingTurnKey(turnKey);
    setPendingMove(null);
  }

  if (notFound) {
    return (
      <>
        <header className="go-header">
          <button type="button" className="back-toggle" onClick={goBack}>
            {t('Back')}
          </button>
          <span />
          <div className="go-menu" ref={menuRef}>
            <button type="button" className="go-menu-toggle" onClick={() => setMenuOpen((open) => !open)}>
              {t('Menu')} ▾
            </button>
            {menuOpen && <div className="go-menu-dropdown">{userMenuItems}</div>}
          </div>
        </header>
        <div className="go-board-wrap">
          <div className="go-empty-state">{t('Game not found.')}</div>
        </div>
        {settingsModal}
        {tagsModal}
      </>
    );
  }

  if (!liveBoard) {
    return <p>{t('Loading game...')}</p>;
  }

  const size = liveBoard.length;
  // Narrates live play for screen readers — the visible board already shows
  // this via the last-move marker and clocks, so it's announced but not
  // displayed. Review mode (always on once finished) gets its own
  // move-by-move list instead, so there's nothing left to narrate once the
  // game is over — this only ever fires for in-progress/scoring events.
  const liveAnnouncement = !isReviewing && lastEvent ? describeEntry(lastEvent, size) : '';
  const scoring = status === 'scoring';
  const finished = status === 'finished';

  const latestMoveNumber = history ? history.length - 1 : null;
  const requestedMove = moveParam !== null ? Number(moveParam) : null;
  const reviewMoveNumber =
    requestedMove !== null && latestMoveNumber !== null
      ? Math.min(Math.max(requestedMove, 0), latestMoveNumber)
      : requestedMove;
  const reviewEntry = history && reviewMoveNumber !== null ? history[reviewMoveNumber] : null;

  const displayedBoard = isReviewing && reviewEntry ? reviewEntry.board : liveBoard;
  const highlightedPoint = isReviewing ? (reviewEntry?.point ?? null) : lastMove;
  const displayedCaptures =
    isReviewing && history && reviewMoveNumber !== null ? sumCaptures(history, reviewMoveNumber) : captures;
  // A game played on a device is only stored here: whoever played it can
  // look at it, delete it, and nothing else — moves, scoring and the rest
  // are the app's. So for everything but deleting, its player is treated as
  // one of the people looking on.
  const ownsGame = myColor !== null;
  const isParticipant = ownsGame;
  const isMyTurn = myColor === 'both' || myColor === currentColor;
  // status === 'in_progress' already rules out isReviewing being true.
  const canInteract = status === 'in_progress' && isMyTurn;
  // Only while actually waiting on the computer: an AI game in progress whose
  // turn it currently is. Mirrors GameBoardView.swift's isAiTurn.
  const isAiTurn =
    isAiOpponent && status === 'in_progress' && myColor !== null && myColor !== 'both' && currentColor !== myColor;
  // Gates marking groups at all, regardless of which mode (dead vs seki).
  // scoring (status === 'scoring') already rules out isReviewing being true.
  const canMarkGroups = scoring && isParticipant;
  // Between two players the marks are the server's, so both see and change the
  // same ones and the game ends when both have said the score is right. The
  // server sends them only then (null otherwise), and a game against the
  // computer or on one device keeps them in the browser, as it always did.
  const sharedMarks = scoring && scoringMarks != null;
  const sharedScoring = sharedMarks && isParticipant && myColor !== 'both';
  const deadKeys = sharedMarks ? new Set(scoringMarks.dead.map(pointKey)) : pendingDead;
  const sekiKeys = sharedMarks ? new Set(scoringMarks.seki.map(pointKey)) : pendingSeki;
  const iHaveConfirmed = sharedScoring && myColor != null && (scoringConfirmedBy ?? []).includes(myColor);
  const opponentHasConfirmed =
    sharedScoring && myColor != null && (scoringConfirmedBy ?? []).some((color) => color !== myColor);
  const navDisabled = latestMoveNumber === null || reviewMoveNumber === null;
  const plainResult = describeResult(shortResult);
  const winnerLine = describeWinner(shortResult, myColor, blackUsername, whiteUsername, katagoRank);
  // Per-player setup details, shown under that player's name: KataGo's rank
  // under whichever side it played (it plays through one shared account
  // named "katago"), the handicap stones under black, who receives them.
  const playerDetails = (color: Color): string[] => {
    const details: string[] = [];
    const username = color === 'black' ? blackUsername : whiteUsername;
    if (isAiOpponent && katagoRank && username === 'katago') {
      details.push(t('rank %@', katagoRankName(katagoRank)));
    }
    if (color === 'black' && handicap > 0) {
      details.push(t('handicap %lld', handicap));
    }
    return details;
  };
  const resultSetupLine = [
    komi === 0 ? t('no komi') : t('komi %@', komi),
    t('time %@', timeControl === null ? t('∞') : timeControl === 'standard' ? t('10m') : t('24h/move')),
  ].join(' · ');
  // One quiet line saying who is on the other side, as in the iOS app.
  const gameKind = isAiOpponent ? t('Game vs computer') : myColor === 'both' ? t('Local game') : t('Remote game');
  const startedLine =
    createdAt === null
      ? null
      : t(
          'Started on %@',
          new Date(createdAt).toLocaleString(undefined, {
            dateStyle: 'medium',
            timeStyle: 'short',
          }),
        );

  // The details are padded to the longer list with empty lines, so that
  // both players' points land on the same row.
  const resultDetailLines = Math.max(playerDetails('black').length, playerDetails('white').length);
  // The colour as a bullet, and beside it a column: the name, the setup
  // details, then the points, which a resignation or timeout doesn't have.
  const resultPlayer = (color: Color) => {
    const details = playerDetails(color);
    const points = resultBreakdown?.[color];
    return (
      <div className="result-player">
        <span className={`result-stone result-stone--${color}`} role="img" aria-label={colorLabel(color)} />
        <div className="result-column">
          <PlayerLink
            username={color === 'black' ? blackUsername : whiteUsername}
            userId={color === 'black' ? blackUserId : whiteUserId}
          />
          {Array.from({ length: resultDetailLines }, (_, i) => (
            <span key={i} className="result-detail">
              {details[i] ?? '\u00a0'}
            </span>
          ))}
          {points !== undefined && <span className="result-points">{formatScore(points)}</span>}
        </div>
      </div>
    );
  };

  // The move on the board, which is where Continue playing starts from.
  // Not for a game against KataGo: the browser has none to play, so that is
  // continued in the iOS app, where it runs.
  const continueFrom = finished && isParticipant && !katagoRank ? (reviewMoveNumber ?? latestMoveNumber) : null;
  const handleContinue = (moveNumber: number) => {
    setResultOpen(false);
    continueGame(gameId, moveNumber)
      .then((next) => navigate(`/games/${next.id}`))
      .catch((err: Error) => alertDialog(err.message));
  };

  // Mirrors the iOS app's result sheet: the kind of game, the result
  // sentence, the two players either side of "vs", the shared setup, when
  // the game started, and the reopen-scoring action — which lives here
  // rather than in the menu, since it only ever applies to the result this
  // modal is about.
  const resultModal = resultOpen && (
    <div className="modal-overlay" onClick={() => setResultOpen(false)}>
      <div className="modal result-modal" onClick={(e) => e.stopPropagation()}>
        <div className="result-heading">
          <p className="result-detail">{gameKind}</p>
          <h3>{plainResult}</h3>
        </div>
        <div className="result-players">
          {resultPlayer('black')}
          <span className="result-vs">{t('vs')}</span>
          {resultPlayer('white')}
        </div>
        <div className="result-setup">
          <p className="result-detail">{resultSetupLine}</p>
          {startedLine && <p className="result-detail">{startedLine}</p>}
        </div>
        {finished && endReason === 'scoring' && isParticipant && (
          <button
            type="button"
            className="btn btn-secondary"
            onClick={() => {
              setResultOpen(false);
              reopenScoring();
            }}
          >
            {describeReopenAction(myColor, pendingReopenBy, isAiOpponent)}
          </button>
        )}
        {finished && endReason === 'scoring' && isParticipant && pendingReopenBy && myColor !== 'both' && (
          <p className="result-detail result-pending">
            {pendingReopenBy === myColor
              ? t('Waiting for the other player to confirm.')
              : t('The other player requested to reopen scoring.')}
          </p>
        )}
        {continueFrom !== null && (
          <div className="result-continue">
            <button type="button" className="btn btn-primary" autoFocus onClick={() => handleContinue(continueFrom)}>
              {t('Continue playing')}
            </button>
            <p className="result-detail">
              {myColor !== 'both' && !isAiOpponent
                ? t(
                    'Invites your opponent to a new game from the selected move, with the same settings and no clock. This game stays as it is.',
                  )
                : t(
                    'Starts a new game from the selected move, with the same players and settings, and no clock. This game stays as it is.',
                  )}
            </p>
          </div>
        )}
        {/* The primary only where there is nothing to continue. */}
        <button
          type="button"
          className={`btn ${continueFrom === null ? 'btn-primary' : 'btn-ghost'}`}
          autoFocus={continueFrom === null}
          onClick={() => setResultOpen(false)}
        >
          {t('Close')}
        </button>
      </div>
    </div>
  );

  // shortResult's leading letter names the winner regardless of how the
  // game ended (scored, resigned, or timed out) — reused here so the star
  // doesn't need its own separate parsing of `result`.

  // Live preview of the final result as dead/seki groups are marked,
  // computed client-side with the same shared scoring logic the server
  // uses at finalize time — so what's previewed here is exactly what gets
  // confirmed.
  let provisionalResult: string | null = null;
  // Which empty points to mark with a black/white territory square — kept
  // as key sets for O(1) lookup per board point below.
  let blackTerritoryKeys = new Set<string>();
  let whiteTerritoryKeys = new Set<string>();
  if (scoring) {
    const deadPointsArray = Array.from(deadKeys, parsePointKey);
    const sekiPointsArray = Array.from(sekiKeys, parsePointKey);
    const { board: effectiveBoard, captures: adjustedCaptures } = applyDeadStones(liveBoard, captures, deadPointsArray);
    const score = scoreBoard(effectiveBoard, adjustedCaptures, komi, sekiPointsArray);
    const marginLabel = Number.isInteger(score.margin) ? String(score.margin) : score.margin.toFixed(1);
    provisionalResult = t('Estimated: %@ wins by %@', colorLabel(score.winner), marginLabel);
    blackTerritoryKeys = new Set(score.blackTerritoryPoints.map(pointKey));
    whiteTerritoryKeys = new Set(score.whiteTerritoryPoints.map(pointKey));
  }
  // While actively in Seki mode (not just whenever a seki mark exists), dim
  // the rest of the board instead of ringing the marked group itself —
  // switching to Dead mode hides this so the semi-transparent dead-stone
  // styling isn't competing with it for attention.
  const sekiActive = markMode === 'seki' && sekiKeys.size > 0;

  const blackClock = isTimed
    ? computeLiveClock(
        status === 'in_progress' && currentColor === 'black',
        blackTimeRemainingMs ?? 0,
        blackPeriodsLeft ?? 0,
        byoyomiSeconds ?? 0,
        turnStartedAt,
        nowMs,
      )
    : null;
  const whiteClock = isTimed
    ? computeLiveClock(
        status === 'in_progress' && currentColor === 'white',
        whiteTimeRemainingMs ?? 0,
        whitePeriodsLeft ?? 0,
        byoyomiSeconds ?? 0,
        turnStartedAt,
        nowMs,
      )
    : null;

  const clockLabel = (clock: NonNullable<typeof blackClock>) => {
    return clock.inByoyomi ? formatClock(clock.periodMs) : formatClock(clock.mainMs);
  };

  // Byoyomi periods left, as a bottom-anchored column of dots instead of
  // "(N left)" text — narrow footer space is at a premium, especially on
  // small screens. The column's height is fixed to the game's starting
  // period count (so it never grows past the turn-marker stone's
  // diameter), and dots disappear from the top as periods are used, so the
  // last remaining one always stays anchored at the bottom.
  const periodDots = (clock: NonNullable<typeof blackClock>) => {
    if (!clock.inByoyomi || byoyomiPeriods === null || byoyomiPeriods <= 1) {
      return null;
    }
    return (
      <span className="byoyomi-dots" style={{ '--byoyomi-total': byoyomiPeriods } as React.CSSProperties}>
        {Array.from({ length: clock.periodsLeft }, (_, i) => (
          <span key={i} className="byoyomi-dot" />
        ))}
      </span>
    );
  };

  const goToMove = (n: number) => {
    setSearchParams({ move: String(n) }, { replace: true });
  };

  const handleChainMouseDown = (e: React.MouseEvent<HTMLOListElement>) => {
    const el = e.currentTarget;
    chainDrag.current = { dragging: true, moved: false, startX: e.pageX, startScrollLeft: el.scrollLeft };
    el.style.cursor = 'grabbing';
  };

  const handleChainMouseMove = (e: React.MouseEvent<HTMLOListElement>) => {
    const drag = chainDrag.current;
    if (!drag.dragging) {
      return;
    }
    const delta = e.pageX - drag.startX;
    if (Math.abs(delta) > 3) {
      drag.moved = true;
    }
    e.currentTarget.scrollLeft = drag.startScrollLeft - delta;
  };

  const stopChainDrag = (e: React.MouseEvent<HTMLOListElement>) => {
    chainDrag.current.dragging = false;
    e.currentTarget.style.cursor = 'grab';
  };

  const handleStoneClick = (moveNumber: number) => {
    // A drag that ended on a stone shouldn't also count as clicking it.
    if (chainDrag.current.moved) {
      chainDrag.current.moved = false;
      return;
    }
    goToMove(moveNumber);
  };


  // Toggles every stone of a group in `set` together, since a group lives
  // or dies (or is in seki) as a unit — clicking a second stone in an
  // already-marked group un-marks the whole group rather than adding to
  // it. A group can't be marked both dead and seki at once (that's a
  // contradiction — dead means captured, seki means alive but neutral) —
  // marking it in one clears it from the other.
  const toggleGroupMembership = (
    keys: string[],
    set: Set<string>,
    setSet: (updater: (prev: Set<string>) => Set<string>) => void,
    otherSet: Set<string>,
    setOtherSet: (updater: (prev: Set<string>) => Set<string>) => void,
  ) => {
    const alreadyMarked = keys.some((key) => set.has(key));
    setSet((prev) => {
      const next = new Set(prev);
      for (const key of keys) {
        if (alreadyMarked) {
          next.delete(key);
        } else {
          next.add(key);
        }
      }
      return next;
    });
    if (!alreadyMarked && keys.some((key) => otherSet.has(key))) {
      setOtherSet((prev) => {
        const next = new Set(prev);
        for (const key of keys) {
          next.delete(key);
        }
        return next;
      });
    }
  };

  const toggleMarkedGroup = (x: number, y: number) => {
    const group = getGroup(liveBoard, { x, y });
    if (group.length === 0) {
      return;
    }
    if (markMode === 'dead') {
      const keys = group.map(pointKey);
      if (sharedScoring) {
        markShared('dead', keys, deadKeys);
        return;
      }
      toggleGroupMembership(keys, pendingDead, setPendingDead, pendingSeki, setPendingSeki);
      return;
    }
    // Marking one side of a seki also marks the opposite-color group it
    // shares its vital liberty with — a seki is never just one group, and
    // requiring a second click on the other side is a natural spot to forget.
    const partnerStones = findSekiPartnerStones(liveBoard, { x, y });
    const keys = [...new Set([...group, ...partnerStones].map(pointKey))];
    if (sharedScoring) {
      markShared('seki', keys, sekiKeys);
      return;
    }
    toggleGroupMembership(keys, pendingSeki, setPendingSeki, pendingDead, setPendingDead);
  };

  // The same rule as toggleGroupMembership — any member already marked means
  // the click unmarks the whole group — said to the server instead.
  const markShared = (mode: 'dead' | 'seki', keys: string[], marked: Set<string>) => {
    const unmark = keys.some((key) => marked.has(key));
    markScoring(mode, keys.map(parsePointKey), !unmark).catch(() => {});
  };

  const finalize = () => {
    if (sharedScoring) {
      // Agreeing, not ending: the game ends when the other player has too,
      // and pressing again takes it back.
      confirmScoring(!iHaveConfirmed).catch(() => {});
      return;
    }
    finalizeScoring(Array.from(pendingDead, parsePointKey), Array.from(pendingSeki, parsePointKey))
      .then(() => {
        setPendingDead(new Set());
        setPendingSeki(new Set());
      })
      .catch(() => {});
  };

  const handleEndGame = () => {
    confirmDialog(t('End this game now? It will finish with no result.'), t('End game')).then((confirmed) => {
      if (confirmed) {
        endGame();
      }
    });
  };

  // Mirrors the iOS app's menu item of the same name: the server re-asks
  // the computer for the move it owes, and the usual live refresh delivers it.
  const handleRecomputeAiMove = () => {
    recomputeAiMove(gameId).catch((err: Error) => alertDialog(err.message));
  };

  const handleDeleteGame = () => {
    confirmDialog(t('Delete this game and all its moves? This cannot be undone.'), t('Delete')).then((confirmed) => {
      if (!confirmed) {
        return;
      }
      deleteGame(gameId)
        .then(() => navigate('/'))
        .catch((err: Error) => alertDialog(err.message));
    });
  };

  // With "confirm moves" on: a first click on a valid point just marks it
  // (like marking a dead group during scoring); clicking that same marked
  // point again is what actually sends the move. Clicking a different
  // valid point just moves the mark there instead. An invalid point never
  // gets marked — it surfaces as an error instead. Validity is checked
  // against the server (rather than replicated client-side) so checks that
  // need the full position history — superko — are just as reliable as
  // occupied/turn/suicide, instead of only surfacing on the confirm step.
  // With a move awaiting confirmation the turn button is that confirmation:
  // a tick, as on Finalize scoring, with a small cancel button beside it.
  const confirming = confirmMoves && pendingMove !== null && canInteract;
  const confirmPendingMove = () => {
    if (!pendingMove) {
      return;
    }
    setPendingMove(null);
    play(pendingMove.x, pendingMove.y);
  };
  const cancelButton = (
    <button type="button" className="review-nav-button" aria-label={t('Cancel move')} onClick={() => setPendingMove(null)}>
      <svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true">
        <path d="M6 6l12 12M18 6L6 18" fill="none" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round" />
      </svg>
    </button>
  );
  // As wide as the cancel button, on the other side, so that the turn button
  // stays in the exact centre.
  const cancelSlot = <span className="cancel-slot" />;

  const handlePointClick = (x: number, y: number) => {
    if (canMarkGroups) {
      toggleMarkedGroup(x, y);
      return;
    }
    if (!confirmMoves) {
      play(x, y);
      return;
    }
    if (pendingMove && pendingMove.x === x && pendingMove.y === y) {
      setPendingMove(null);
      play(x, y);
      return;
    }
    validateMoveRequest(gameId, x, y, currentColor)
      .then((result) => {
        if (result.valid) {
          setPendingMove({ x, y });
        } else {
          setInvalidMoveError(result.error ?? t('Invalid move'));
        }
      })
      .catch((err: Error) => setInvalidMoveError(err.message));
  };

  return (
    <>
      <header className="go-header">
        <button type="button" className="back-toggle" onClick={goBack}>
          {t('Back')}
        </button>
        {myColor === 'both' ? (
          <h2 className="game-title">
            {title || (
              <>
                <PlayerLink username={blackUsername} userId={blackUserId} /> (local)
              </>
            )}
          </h2>
        ) : (
          <h2 className="game-title">
            <PlayerLink username={blackUsername} userId={blackUserId} /> vs{' '}
            <PlayerLink username={whiteUsername} userId={whiteUserId} />
          </h2>
        )}
        <div className="go-menu" ref={menuRef}>
          <button type="button" className="go-menu-toggle" onClick={() => setMenuOpen((open) => !open)}>
            {t('Menu')} ▾
          </button>
          {menuOpen && (
            <div className="go-menu-dropdown">
              {/* Only meaningful while actually waiting on the computer — the
                  escape hatch for a request that died mid-thought. */}
              {isAiTurn && (
                <button
                  type="button"
                  onClick={() => {
                    setMenuOpen(false);
                    handleRecomputeAiMove();
                  }}
                >
                  {t("Recompute KataGo's move")}
                </button>
              )}
              {/* Open to anyone logged in: a spectator can't edit the title
                  or tags (the modal shows them read-only, as does the
                  server) but can still favourite the game from here. */}
              {user && (
                <button
                  type="button"
                  onClick={() => {
                    setMenuOpen(false);
                    setTagsOpen(true);
                  }}
                >
                  {t('Title & tags')}
                </button>
              )}
              <button
                type="button"
                onClick={() => {
                  setMenuOpen(false);
                  window.location.href = sgfExportUrl(gameId);
                }}
              >
                {t('Export SGF')}
              </button>
              {myColor === 'both' && !finished && (
                <button
                  type="button"
                  onClick={() => {
                    setMenuOpen(false);
                    handleEndGame();
                  }}
                >
                  {t('End game')}
                </button>
              )}
              {ownsGame && (
                <button
                  type="button"
                  onClick={() => {
                    setMenuOpen(false);
                    handleDeleteGame();
                  }}
                >
                  {t('Delete game')}
                </button>
              )}
              <hr className="go-menu-divider" />
              {userMenuItems}
            </div>
          )}
        </div>
      </header>
      <div className="sr-only" aria-live="polite">
        {liveAnnouncement}
      </div>
      {/* Waiting and stalled look identical on a board — a turn that never
          comes — so the one case the player can do something about says
          so, with the nudge otherwise buried in the menu. Mirrors
          GameBoardView.swift's aiStalledNotice. */}
      {aiStalled && isAiTurn && (
        <div className="ai-stalled">
          <p>{t("KataGo didn't answer in time.")}</p>
          <button type="button" onClick={handleRecomputeAiMove}>
            {t('Try again')}
          </button>
        </div>
      )}
      <div className="go-board-wrap">
        <div
          className={`go-board-frame${showCoords ? '' : ' go-board-frame--no-coords'}`}
          style={{ '--size': size } as React.CSSProperties}
        >
          {showCoords && (
            <div className="go-coords go-coords--top">
              {Array.from({ length: size }, (_, x) => (
                <span key={x}>{COLUMN_LABELS[x]}</span>
              ))}
            </div>
          )}
          {showCoords && (
            <div className="go-coords go-coords--left">
              {Array.from({ length: size }, (_, y) => (
                <span key={y}>{size - y}</span>
              ))}
            </div>
          )}
          <div className={`go-board${sekiActive ? ' go-board--dimmed' : ''}`}>
            <div className="go-board-lines">
              {getHoshiPoints(size).map(([gx, gy]) => (
                <span
                  key={`${gx}-${gy}`}
                  className="go-hoshi"
                  style={{ left: `${(gx / (size - 1)) * 100}%`, top: `${(gy / (size - 1)) * 100}%` }}
                />
              ))}
            </div>
            {displayedBoard.map((row, y) => (
              <div className="go-row" key={y}>
                {row.map((stone, x) => (
                  <button
                    key={x}
                    type="button"
                    className="go-point"
                    onClick={() => handlePointClick(x, y)}
                    disabled={canMarkGroups ? stone === null : stone !== null || !canInteract}
                    aria-label={`Point ${COLUMN_LABELS[x]}${size - y}`}
                  >
                    {stone && (
                      <span
                        className={`go-stone go-stone--${stone}${
                          highlightedPoint?.x === x && highlightedPoint?.y === y ? ' go-stone--last' : ''
                        }${markMode === 'dead' && deadKeys.has(pointKey({ x, y })) ? ' go-stone--dead' : ''}`}
                      />
                    )}
                    {!stone && pendingMove?.x === x && pendingMove?.y === y && (
                      <span className={`go-stone go-stone--${currentColor} go-stone--pending`} />
                    )}
                    {(!stone || deadKeys.has(pointKey({ x, y }))) &&
                      scoring &&
                      (blackTerritoryKeys.has(pointKey({ x, y })) || whiteTerritoryKeys.has(pointKey({ x, y }))) && (
                        <span
                          className={`go-territory-marker go-territory-marker--${
                            blackTerritoryKeys.has(pointKey({ x, y })) ? 'black' : 'white'
                          }`}
                        />
                      )}
                  </button>
                ))}
              </div>
            ))}
          </div>
          {sekiActive && (
            // .go-board--dimmed's blur/contrast filter also blurs its
            // descendants with no way to opt a child out, so the marked-seki
            // stones are re-drawn crisp here, in an unblurred sibling layer
            // stacked on top at the same board coordinates.
            <div className="go-board-seki-highlight">
              {Array.from(sekiKeys, parsePointKey).map(({ x, y }) => (
                <span
                  key={`${x}-${y}`}
                  className={`go-stone go-stone--${displayedBoard[y][x]}`}
                  style={{ left: `calc(var(--pad) + var(--cell) / 2 + ${x} * var(--cell))`, top: `calc(var(--pad) + var(--cell) / 2 + ${y} * var(--cell))` }}
                />
              ))}
            </div>
          )}
        </div>
        {canMarkGroups && (
          <div className="go-mark-mode" role="group" aria-label={t('Marking mode')}>
            <span className={`go-mark-mode-thumb go-mark-mode-thumb--${markMode}`} aria-hidden="true" />
            <button
              type="button"
              className={markMode === 'dead' ? 'go-mark-mode-active' : ''}
              aria-pressed={markMode === 'dead'}
              onClick={() => setMarkMode('dead')}
            >
              {t('Dead')}
            </button>
            <button
              type="button"
              className={markMode === 'seki' ? 'go-mark-mode-active' : ''}
              aria-pressed={markMode === 'seki'}
              onClick={() => setMarkMode('seki')}
            >
              {t('Seki')}
            </button>
          </div>
        )}
        {status === 'in_progress' && lastEvent?.eventType === 'PASS' && (
          <p>{t('%@ passed.', colorLabel(lastEvent.color))}</p>
        )}
        {scoring && (
          <p>
            {markMode === 'dead'
              ? t('Marking dead stones — click a stone to toggle its group.')
              : t(
                  'Marking seki groups — click a stone to toggle its group. Stays on the board; scores nothing for either side.',
                )}
            {provisionalResult && <> {provisionalResult}</>}
          </p>
        )}
        {sharedScoring && (iHaveConfirmed || opponentHasConfirmed) && (
          <p>
            {iHaveConfirmed
              ? t('Waiting for the other player to confirm the score.')
              : t('The other player agrees with the score. Confirm it if you do too.')}
          </p>
        )}
        {!isReviewing && isParticipant && pendingReopenBy && myColor !== 'both' && (
          <p>
            {pendingReopenBy === myColor
              ? t('Waiting for the other player to confirm reopening scoring.')
              : t('%@ requested to reopen scoring.', colorLabel(pendingReopenBy))}
          </p>
        )}
        {status === 'in_progress' && isParticipant && !isMyTurn && (
          <p>
            {t(
              'Waiting for %@ to move.',
              (currentColor === 'black' ? blackUsername : whiteUsername) ?? colorLabel(currentColor),
            )}
          </p>
        )}
        {!isParticipant && status !== 'finished' && (
          <p>{t("You're viewing as a spectator — log in as a player in this game to make moves.")}</p>
        )}
        {(continuedFrom || (continuations ?? []).length > 0) && (
          <p className="go-game-links">
            {continuedFrom && <Link to={`/games/${continuedFrom}`}>{t('Continued from another game')}</Link>}
            {(continuations ?? []).map((game) => (
              <Link key={game.id} to={`/games/${game.id}`}>
                {game.title
                  ? t('Continued: %@', game.title)
                  : t('Continued on %@', new Date(game.createdAt).toLocaleDateString())}
              </Link>
            ))}
          </p>
        )}
        {isReviewing && (
          <p>
            {reviewEntry ? describeEntry(reviewEntry, size) : t('Loading history...')}
            {!navDisabled && <> — {t('move %lld of %lld', reviewMoveNumber ?? 0, latestMoveNumber ?? 0)}</>}
          </p>
        )}
        {isReviewing && history && (
          <ol
            ref={moveChainRef}
            className="go-move-chain"
            aria-label={t('Move history')}
            onMouseDown={handleChainMouseDown}
            onMouseMove={handleChainMouseMove}
            onMouseUp={stopChainDrag}
            onMouseLeave={stopChainDrag}
          >
            {history.map((entry) => (
              <li key={entry.moveNumber}>
                <button
                  type="button"
                  className={`go-move-chain-stone go-move-chain-stone--${entry.color ?? 'neutral'}${
                    entry.moveNumber === reviewMoveNumber ? ' go-move-chain-stone--current' : ''
                  }`}
                  aria-current={entry.moveNumber === reviewMoveNumber ? 'step' : undefined}
                  aria-label={`${entry.moveNumber}: ${describeEntry(entry, size)}`}
                  onClick={() => handleStoneClick(entry.moveNumber)}
                >
                  {entry.moveNumber}
                </button>
              </li>
            ))}
          </ol>
        )}
      </div>
      <footer className="go-footer">
        <div className="footer-row">
          {/* Each side's count in that side's own stone, matching the turn
              marker between them and the result panel's score stones — and
              the iOS footer. The stones in a player's lid are the other
              colour, but a white disc sitting on black's side of the footer
              reads as a mistake rather than as a lid. */}
          <span className="capture-label">
            <span className="capture-count capture-count--black" aria-label={`Black's prisoners: ${displayedCaptures.black}`}>
              {displayedCaptures.black}
            </span>
            {!isReviewing && blackClock && (
              <span className={`go-clock${currentColor === 'black' && status === 'in_progress' ? ' go-clock--active' : ''}`}>
                {clockLabel(blackClock)}
                {periodDots(blackClock)}
              </span>
            )}
          </span>
          <div className="footer-buttons">
            {confirming && (cancelOnLeft ? cancelButton : cancelSlot)}
            {status === 'in_progress' && (
              <div className="go-turn-menu" ref={turnMenuRef} style={{ '--cell': '48px' } as React.CSSProperties}>
                <button
                  type="button"
                  className="go-turn-toggle"
                  aria-label={confirming ? t('Confirm move') : t('Game actions')}
                  disabled={!isParticipant}
                  onClick={() => {
                    if (confirming) {
                      setTurnMenuOpen(false);
                      confirmPendingMove();
                    } else {
                      setTurnMenuOpen((open) => !open);
                    }
                  }}
                >
                  <span className={`go-stone go-stone--${currentColor}`}>
                    {confirming && (
                      <svg className="go-stone-confirm" viewBox="0 0 24 24" width="24" height="24" aria-hidden="true">
                        <path fill="currentColor" d="M9 16.17 4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z" />
                      </svg>
                    )}
                  </span>
                </button>
                {isParticipant && turnMenuOpen && !confirming && (
                  <div className="go-turn-balloon">
                    <button
                      type="button"
                      onClick={() => {
                        setTurnMenuOpen(false);
                        pass();
                      }}
                      disabled={!isMyTurn}
                    >
                      {t('Pass')}
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        setTurnMenuOpen(false);
                        resign();
                      }}
                    >
                      {t('Resign')}
                    </button>
                  </div>
                )}
              </div>
            )}
            {scoring && isParticipant && (
              <div className="go-actions">
                <button
                  type="button"
                  className="icon-action-button"
                  aria-label={
                    sharedScoring ? (iHaveConfirmed ? t('Take back confirmation') : t('Confirm score')) : t('Finalize scoring')
                  }
                  aria-pressed={sharedScoring ? iHaveConfirmed : undefined}
                  onClick={finalize}
                >
                  <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
                    <path fill="currentColor" d="M9 16.17 4.83 12l-1.42 1.41L9 19 21 7l-1.41-1.41z" />
                  </svg>
                </button>
              </div>
            )}
            {finished && (
              // Prev/Next chevrons flanking the result circle (or "No
              // result"), mirroring the iOS footer — a hold on either one
              // jumps to the first/last move instead of stepping.
              <div className="review-flanked">
                <ReviewNavButton
                  direction="back"
                  label={t('Previous move — hold for the first')}
                  disabled={navDisabled || reviewMoveNumber === 0}
                  step={() => goToMove((reviewMoveNumber ?? 0) - 1)}
                  jump={() => goToMove(0)}
                />
                {shortResult ? (
                  <button
                    type="button"
                    className={`footer-result footer-result--${shortResult.startsWith('B') ? 'black' : 'white'}${
                      shortResult.length > 6 ? ' footer-result--long' : ''
                    }`}
                    aria-label={plainResult}
                    onClick={() => setResultOpen(true)}
                  >
                    <ResultMark shortResult={shortResult} />
                  </button>
                ) : (
                  endReason === 'ended' && <span className="footer-result--static">{t('No result')}</span>
                )}
                <ReviewNavButton
                  direction="forward"
                  label={t('Next move — hold for the last')}
                  disabled={navDisabled || reviewMoveNumber === latestMoveNumber}
                  step={() => goToMove((reviewMoveNumber ?? 0) + 1)}
                  jump={() => goToMove(latestMoveNumber ?? 0)}
                />
              </div>
            )}
            {confirming && (cancelOnLeft ? cancelSlot : cancelButton)}
          </div>
          <span className="capture-label">
            {!isReviewing && whiteClock && (
              <span className={`go-clock${currentColor === 'white' && status === 'in_progress' ? ' go-clock--active' : ''}`}>
                {clockLabel(whiteClock)}
                {periodDots(whiteClock)}
              </span>
            )}
            <span className="capture-count capture-count--white" aria-label={`White's prisoners: ${displayedCaptures.white}`}>
              {displayedCaptures.white}
            </span>
          </span>
        </div>
        {/* Who won, under the button that says by how much. It stays up
            for the whole review — it is about the game, not about the move
            you have stepped to, and a line that came and went as you
            stepped would resize the board under your thumb. */}
        {winnerLine && <span className="footer-winner">{winnerLine}</span>}
      </footer>
      {(error || historyError || invalidMoveError) && (
        <div className="error-toast">
          <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
            <path
              fill="#d1242f"
              d="M12 2C6.48 2 2 6.48 2 12s4.48 10 10 10 10-4.48 10-10S17.52 2 12 2zm1 15h-2v-2h2v2zm0-4h-2V7h2v6z"
            />
          </svg>
          <span>{error || historyError || invalidMoveError}</span>
          <button
            type="button"
            aria-label={t('Dismiss')}
            onClick={() => {
              clearError();
              clearHistoryError();
              setInvalidMoveError(null);
            }}
          >
            ×
          </button>
        </div>
      )}
      {settingsModal}
      {tagsModal}
      {resultModal}
    </>
  );
}

// The Title & tags modal's contents: the game's title in an editable field,
// its tags as removable chips with one input for adding another, and a star
// toggling the game in and out of the viewer's favourites. The server
// validates the title and every tag and answers with the whole tag list, so
// this holds no rules of its own beyond a maxLength hint — anything it
// rejects comes back as a message shown under the fields.
//
// Only the two players can edit a title or tags; anyone else sees them
// read-only, since the star is open to everyone and is reached through this
// same modal.
interface TitleTagsEditorProps {
  gameId: string;
  title: string | null;
  tags: string[];
  // Which of them says what family of games this one belongs to, if any.
  arena: string | null;
  starred: boolean;
  canEdit: boolean;
  onTitleChange: (title: string | null) => void;
  onTagsChange: (tags: string[], arena: string | null) => void;
  onStarredChange: (starred: boolean) => void;
}

function TitleTagsEditor({
  gameId,
  title,
  tags,
  arena,
  starred,
  canEdit,
  onTitleChange,
  onTagsChange,
  onStarredChange,
}: TitleTagsEditorProps) {
  const [titleDraft, setTitleDraft] = useState(title ?? '');
  const [draft, setDraft] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  // The title reads as a heading until the pencil is pressed; only then
  // does it become something to type in.
  const [editingTitle, setEditingTitle] = useState(false);
  // This user's own tag vocabulary, most-used first, and the field for one
  // that isn't in it yet — hidden until asked for, like the iOS sheet's.
  const [suggestions, setSuggestions] = useState<TagSuggestion[]>([]);
  const [addingTag, setAddingTag] = useState(false);

  const loadSuggestions = useCallback(() => {
    if (!canEdit) {
      return;
    }
    // A vocabulary that fails to load is an editor without suggestions,
    // not an error worth showing under the field.
    listTagSuggestions()
      .then(({ tags: loaded }) => setSuggestions(loaded))
      .catch(() => {});
  }, [canEdit]);

  useEffect(loadSuggestions, [loadSuggestions]);

  const offered = suggestions.filter(
    (suggestion) => !tags.some((tag) => tag.toLowerCase() === suggestion.tag.toLowerCase()),
  );
  // One row each, arenas above. A game is in one arena at a time, so once
  // it has one there is nothing to offer on that row and no Arena button
  // on the field: the way to another arena is to take this one off.
  // The arena leads, then the rest in the order they were added — the same
  // order a game card uses, so the sheet and the card agree.
  const orderedTags =
    arena === null
      ? tags
      : [
          ...tags.filter((tag) => tag.toLowerCase() === arena.toLowerCase()),
          ...tags.filter((tag) => tag.toLowerCase() !== arena.toLowerCase()),
        ];
  const offeredArenas = arena === null ? offered.filter((one) => one.kind === 'arena') : [];
  const offeredOther = offered.filter((one) => one.kind === 'other');

  const saveTitle = (e: React.FormEvent) => {
    e.preventDefault();
    const next = titleDraft.trim();
    if (busy || next === (title ?? '')) {
      return;
    }
    setBusy(true);
    updateGameTitle(gameId, next)
      .then((saved) => {
        onTitleChange(saved.title);
        setError(null);
      })
      .catch((err: Error) => setError(err.message))
      .finally(() => setBusy(false));
  };

  const toggleStarred = () => {
    setBusy(true);
    (starred ? unstarGame(gameId) : starGame(gameId))
      .then(() => {
        onStarredChange(!starred);
        setError(null);
      })
      .catch((err: Error) => setError(err.message))
      .finally(() => setBusy(false));
  };

  const add = (tag: string, kind: TagKind) => {
    if (!tag || busy) {
      return;
    }
    setBusy(true);
    addGameTag(gameId, tag, kind)
      .then(({ tags: updated, arena: updatedArena }) => {
        onTagsChange(updated, updatedArena ?? null);
        setDraft('');
        setAddingTag(false);
        setError(null);
        loadSuggestions();
      })
      .catch((err: Error) => setError(err.message))
      .finally(() => setBusy(false));
  };

  const remove = (tag: string) => {
    setBusy(true);
    removeGameTag(gameId, tag)
      .then(({ tags: updated, arena: updatedArena }) => {
        onTagsChange(updated, updatedArena ?? null);
        setError(null);
        // The server may have forgotten the tag with its last game.
        loadSuggestions();
      })
      .catch((err: Error) => setError(err.message))
      .finally(() => setBusy(false));
  };

  // Makes one of this game's tags its arena, or leaves it in none. The one
  // in hand goes down before the new one comes up: a word cannot be
  // promoted while this very game still holds another arena, which is
  // exactly the clash the one-arena rule refuses. If the promotion is then
  // refused anyway — some other game carrying the word has an arena of its
  // own — the old one goes back up, so a refusal leaves the game as it was.
  const chooseArena = async (next: string | null) => {
    if (busy) {
      return;
    }
    setBusy(true);
    const previous = arena;
    try {
      if (previous && previous.toLowerCase() !== next?.toLowerCase()) {
        await setTagKind(previous, 'other');
      }
      if (next) {
        try {
          await setTagKind(next, 'arena');
        } catch (err) {
          if (previous) {
            await setTagKind(previous, 'arena').catch(() => {});
          }
          throw err;
        }
      }
      onTagsChange(tags, next);
      setError(null);
      loadSuggestions();
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setBusy(false);
    }
  };

  // One row of the vocabulary. These only ever add: which of a game's tags
  // is its arena is asked and answered by the Arena row above them.
  const suggestionRow = (shown: TagSuggestion[], kind: TagKind, rowLabel: string) =>
    shown.length === 0 ? null : (
      <ul className="tag-suggestions" aria-label={rowLabel}>
        {shown.map((suggestion) => (
          <li key={suggestion.tag}>
            <button
              type="button"
              className={`tag-chip tag-chip--suggestion${kind === 'arena' ? ' tag-chip--arena' : ''}`}
              disabled={busy}
              aria-label={t('Add tag %@', suggestion.tag)}
              onClick={() => add(suggestion.tag, kind)}
            >
              {suggestion.tag}
              <span aria-hidden="true">+</span>
            </button>
          </li>
        ))}
      </ul>
    );

  return (
    <>
      <button
        type="button"
        className={`star-button star-button--modal${starred ? ' star-button--active' : ''}`}
        aria-label={starred ? t('Remove from favourites') : t('Add to favourites')}
        aria-pressed={starred}
        disabled={busy}
        onClick={toggleStarred}
      >
        <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">
          <path
            fill="currentColor"
            d="M12 17.27L18.18 21l-1.64-7.03L22 9.24l-7.19-.61L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21z"
          />
        </svg>
      </button>
      {canEdit && editingTitle ? (
        <form className="tag-form" onSubmit={saveTitle}>
          <input
            type="text"
            value={titleDraft}
            onChange={(e) => setTitleDraft(e.target.value)}
            placeholder={t('Game title')}
            aria-label={t('Game title')}
            maxLength={100}
            autoFocus
          />
          <button type="submit" className="modal-action" disabled={busy}>
            {t('Save')}
          </button>
        </form>
      ) : (
        <p className="tag-title">
          <strong className={title ? '' : 'tag-empty'}>{title || t('Untitled game')}</strong>
          {canEdit && (
            <button
              type="button"
              className="tag-title-edit"
              aria-label={t('Edit title')}
              onClick={() => {
                setTitleDraft(title ?? '');
                setEditingTitle(true);
              }}
            >
              <svg viewBox="0 0 24 24" width="14" height="14" aria-hidden="true">
                <path
                  fill="currentColor"
                  d="M3 17.25V21h3.75L17.81 9.94l-3.75-3.75L3 17.25zM20.71 7.04a1 1 0 0 0 0-1.41l-2.34-2.34a1 1 0 0 0-1.41 0l-1.83 1.83 3.75 3.75 1.83-1.83z"
                />
              </svg>
            </button>
          )}
        </p>
      )}
      {tags.length > 0 ? (
        <ul className="tag-chips">
          {orderedTags.map((tag) => {
            const isArena = arena !== null && arena.toLowerCase() === tag.toLowerCase();
            return (
            <li
              key={tag}
              className={`tag-chip${isArena ? ' tag-chip--arena' : ''}`}
              aria-label={isArena ? t('Arena %@', tag) : t('Tag %@', tag)}
            >
              {tag}
              {canEdit && (
                <button
                  type="button"
                  className="tag-chip-arena"
                  aria-label={isArena ? t('No arena') : t('Make this the arena')}
                  title={isArena ? t('No arena') : t('Make this the arena')}
                  aria-pressed={isArena}
                  disabled={busy}
                  onClick={() => chooseArena(isArena ? null : tag)}
                >
                  {isArena ? '\u2605' : '\u2606'}
                </button>
              )}
              {canEdit && (
                <button type="button" aria-label={t('Remove tag %@', tag)} disabled={busy} onClick={() => remove(tag)}>
                  ×
                </button>
              )}
            </li>
            );
          })}
        </ul>
      ) : (
        <p className="tag-empty">{t('No tags yet.')}</p>
      )}
      {canEdit && (
        <>
          {suggestionRow(offeredArenas, 'arena', t('Arenas'))}
          {suggestionRow(offeredOther, 'other', t('Other tags'))}
          <ul className="tag-suggestions">
            <li>
              <button
                type="button"
                className="tag-chip tag-chip--new"
                disabled={busy}
                onClick={() => setAddingTag(true)}
              >
                + {t('New tag')}
              </button>
            </li>
          </ul>
        </>
      )}
      {canEdit && addingTag && (
        // Arena makes the word the family this game belongs to; Add makes it
        // an ordinary label. Two buttons rather than a switch, so which one
        // was pressed is the whole answer. Arena is absent once the game has
        // one, for the same reason its row above is.
        <form
          className="tag-form tag-form--new"
          onSubmit={(e) => {
            e.preventDefault();
            add(draft.trim(), 'other');
          }}
        >
          <input
            type="text"
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            placeholder={t('Add a tag')}
            aria-label={t('Add a tag')}
            maxLength={16}
            autoFocus
          />
          <div className="tag-form-actions">
            {arena === null && (
              <button
                type="button"
                className="modal-action"
                disabled={busy || !draft.trim()}
                onClick={() => add(draft.trim(), 'arena')}
              >
                {t('Arena')}
              </button>
            )}
            <button type="submit" className="modal-action" disabled={busy || !draft.trim()}>
              + {t('Add')}
            </button>
          </div>
        </form>
      )}
      {error && <p className="error">{error}</p>}
    </>
  );
}

export default Game;
