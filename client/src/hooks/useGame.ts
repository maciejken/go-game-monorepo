import { useCallback, useEffect, useState } from 'react';
import type { Board, Color, Point } from 'shared';
import {
  ApiError,
  confirmScoring as confirmScoringRequest,
  endGame as endGameRequest,
  finalizeScoring as finalizeScoringRequest,
  getGame,
  makeMove,
  passTurn,
  reopenScoring as reopenScoringRequest,
  resignGame,
  setScoringMarks as setScoringMarksRequest,
  undoMove,
  type Captures,
  type EndReason,
  type LastEvent,
  type MyColor,
  type StoredTimeControl,
} from '../services/api';
import { useLiveSocket } from './useLiveSocket';

export function useGame(gameId: string) {
  const [board, setBoard] = useState<Board | null>(null);
  const [currentColor, setCurrentColor] = useState<Color>('black');
  const [status, setStatus] = useState<string>('in_progress');
  const [result, setResult] = useState<string | null>(null);
  const [handicap, setHandicap] = useState(0);
  const [komi, setKomi] = useState(6.5);
  const [title, setTitle] = useState<string | null>(null);
  const [tags, setTags] = useState<string[]>([]);
  // The subset shown as shared; the rest are the viewer's own.
  const [publicTags, setPublicTags] = useState<string[]>([]);
  const [starred, setStarred] = useState(false);
  const [createdAt, setCreatedAt] = useState<number | null>(null);
  const [captures, setCaptures] = useState<Captures>({ black: 0, white: 0 });
  const [blackUsername, setBlackUsername] = useState<string | null>(null);
  const [whiteUsername, setWhiteUsername] = useState<string | null>(null);
  const [blackUserId, setBlackUserId] = useState<string | null>(null);
  const [whiteUserId, setWhiteUserId] = useState<string | null>(null);
  const [myColor, setMyColor] = useState<MyColor>(null);
  const [pendingUndoBy, setPendingUndoBy] = useState<Color | null>(null);
  const [endReason, setEndReason] = useState<EndReason>(null);
  const [pendingReopenBy, setPendingReopenBy] = useState<Color | null>(null);
  const [scoringMarks, setScoringMarks] = useState<{ dead: Point[]; seki: Point[] } | null>(null);
  const [scoringConfirmedBy, setScoringConfirmedBy] = useState<Color[] | null>(null);
  const [isAiOpponent, setIsAiOpponent] = useState(false);
  const [gnugoLevel, setGnugoLevel] = useState<number | null>(null);
  const [katagoRank, setKatagoRank] = useState<string | null>(null);
  const [aiCurrentLevel, setAiCurrentLevel] = useState<number | null>(null);
  const [aiStalled, setAiStalled] = useState(false);
  const [timeControl, setTimeControl] = useState<StoredTimeControl>(null);
  const [mainTimeSeconds, setMainTimeSeconds] = useState<number | null>(null);
  const [byoyomiSeconds, setByoyomiSeconds] = useState<number | null>(null);
  const [byoyomiPeriods, setByoyomiPeriods] = useState<number | null>(null);
  const [blackTimeRemainingMs, setBlackTimeRemainingMs] = useState<number | null>(null);
  const [whiteTimeRemainingMs, setWhiteTimeRemainingMs] = useState<number | null>(null);
  const [blackPeriodsLeft, setBlackPeriodsLeft] = useState<number | null>(null);
  const [whitePeriodsLeft, setWhitePeriodsLeft] = useState<number | null>(null);
  const [turnStartedAt, setTurnStartedAt] = useState<number | null>(null);
  const [lastMove, setLastMove] = useState<Point | null>(null);
  const [lastEvent, setLastEvent] = useState<LastEvent | null>(null);
  const [canUndo, setCanUndo] = useState(false);
  const [shortResult, setShortResult] = useState<string | null>(null);
  const [resultBreakdown, setResultBreakdown] = useState<{ black: number; white: number } | null>(null);
  const [notFound, setNotFound] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(() => {
    return getGame(gameId)
      .then((game) => {
        setBoard(game.board);
        setCurrentColor(game.currentColor);
        setStatus(game.status);
        setResult(game.result);
        setHandicap(game.handicap);
        setKomi(game.komi);
        setTitle(game.title);
        setTags(game.tags);
        setPublicTags(game.publicTags ?? []);
        setStarred(game.starred);
        setCreatedAt(game.createdAt);
        setCaptures(game.captures);
        setBlackUsername(game.blackUsername);
        setWhiteUsername(game.whiteUsername);
        setBlackUserId(game.blackUserId);
        setWhiteUserId(game.whiteUserId);
        setMyColor(game.myColor);
        setPendingUndoBy(game.pendingUndoBy);
        setEndReason(game.endReason);
        setPendingReopenBy(game.pendingReopenBy);
        setScoringMarks(game.scoringMarks ?? null);
        setScoringConfirmedBy(game.scoringConfirmedBy ?? null);
        setIsAiOpponent(game.isAiOpponent);
        setGnugoLevel(game.gnugoLevel);
        setKatagoRank(game.katagoRank ?? null);
        setAiCurrentLevel(game.aiCurrentLevel);
        setAiStalled(game.aiStalled === true);
        setTimeControl(game.timeControl);
        setMainTimeSeconds(game.mainTimeSeconds);
        setByoyomiSeconds(game.byoyomiSeconds);
        setByoyomiPeriods(game.byoyomiPeriods);
        setBlackTimeRemainingMs(game.blackTimeRemainingMs);
        setWhiteTimeRemainingMs(game.whiteTimeRemainingMs);
        setBlackPeriodsLeft(game.blackPeriodsLeft);
        setWhitePeriodsLeft(game.whitePeriodsLeft);
        setTurnStartedAt(game.turnStartedAt);
        setLastMove(game.lastMove);
        setLastEvent(game.lastEvent);
        setCanUndo(game.canUndo);
        setShortResult(game.shortResult);
        setResultBreakdown(game.resultBreakdown);
      })
      .catch((err: Error) => {
        if (err instanceof ApiError && err.status === 404) {
          setNotFound(true);
        } else {
          setError(err.message);
        }
      });
  }, [gameId]);

  useEffect(() => {
    refresh();
  }, [refresh]);

  // Live updates: the opponent's move/pass/undo request lands here without
  // needing a manual reload.
  useLiveSocket(`/ws/games/${gameId}`, refresh);

  const play = useCallback(
    (x: number, y: number) => {
      setError(null);
      makeMove(gameId, x, y, currentColor)
        .then((res) => {
          setBoard(res.board);
          setCurrentColor(res.nextColor);
          setCaptures(res.captures);
          // The move response doesn't carry clock fields (they'd just
          // duplicate GameStateResponse) — refresh to pick up the newly
          // reset turnStartedAt and deducted remaining time.
          return refresh();
        })
        .catch((err: Error) => setError(err.message));
    },
    [gameId, currentColor, refresh],
  );

  const pass = useCallback(() => {
    setError(null);
    passTurn(gameId, currentColor)
      .then((res) => {
        setCurrentColor(res.nextColor);
        setStatus(res.status);
        setResult(res.result);
        return refresh();
      })
      .catch((err: Error) => setError(err.message));
  }, [gameId, currentColor, refresh]);

  const resign = useCallback(() => {
    setError(null);
    // Resigning isn't turn-gated, so it goes out as the caller's own
    // assigned color rather than whoever's turn it happens to be — for a
    // local game (myColor 'both') that distinction doesn't matter.
    const resignColor = myColor === 'black' || myColor === 'white' ? myColor : currentColor;
    resignGame(gameId, resignColor)
      .then((res) => {
        setStatus(res.status);
        setResult(res.result);
        setEndReason('resign');
        // The response doesn't carry shortResult — refresh to pick it up.
        return refresh();
      })
      .catch((err: Error) => setError(err.message));
  }, [gameId, currentColor, myColor, refresh]);

  const endGame = useCallback(() => {
    setError(null);
    endGameRequest(gameId)
      .then((res) => {
        setStatus(res.status);
        setResult(res.result);
        setEndReason('ended');
        return refresh();
      })
      .catch((err: Error) => setError(err.message));
  }, [gameId, refresh]);

  const undo = useCallback(() => {
    setError(null);
    undoMove(gameId)
      .then((res) => {
        setPendingUndoBy(res.pendingUndoBy);
        if (res.action === 'confirmed') {
          setBoard(res.board);
          setCurrentColor(res.currentColor);
          setStatus(res.status);
          setResult(res.result);
          setCaptures(res.captures);
          // Undo resets turnStartedAt server-side — pick that up.
          return refresh();
        }
      })
      .catch((err: Error) => setError(err.message));
  }, [gameId, refresh]);

  const reopenScoring = useCallback(() => {
    setError(null);
    reopenScoringRequest(gameId)
      .then((res) => {
        setPendingReopenBy(res.pendingReopenBy);
        if (res.action === 'confirmed') {
          setStatus(res.status);
          setResult(res.result);
          setEndReason(null);
        }
      })
      .catch((err: Error) => setError(err.message));
  }, [gameId]);

  const finalizeScoring = useCallback(
    (deadPoints: Point[], sekiPoints: Point[] = []) => {
      setError(null);
      return finalizeScoringRequest(gameId, deadPoints, sekiPoints)
        .then((res) => {
          setStatus(res.status);
          setResult(res.result);
          setCaptures(res.captures);
          setEndReason('scoring');
          // The response doesn't carry shortResult — refresh to pick it up.
          return refresh();
        })
        .catch((err: Error) => {
          setError(err.message);
          throw err;
        });
    },
    [gameId, refresh],
  );

  // Between two players the marks live on the server, so marking is a request
  // and the board follows the refreshed state — the same one the other player
  // is sent by the live socket.
  const markScoring = useCallback(
    (mode: 'dead' | 'seki', points: Point[], marked: boolean) => {
      setError(null);
      return setScoringMarksRequest(gameId, mode, points, marked)
        .then(() => refresh())
        .catch((err: Error) => {
          setError(err.message);
          throw err;
        });
    },
    [gameId, refresh],
  );

  const confirmScoring = useCallback(
    (confirmed: boolean) => {
      setError(null);
      return confirmScoringRequest(gameId, confirmed)
        .then(() => refresh())
        .catch((err: Error) => {
          setError(err.message);
          throw err;
        });
    },
    [gameId, refresh],
  );

  const clearError = useCallback(() => setError(null), []);

  return {
    board,
    currentColor,
    status,
    result,
    handicap,
    komi,
    title,
    // The Title & tags modal writes all three of these back directly
    // rather than refetching the whole game for one field; both tag
    // endpoints already answer with the full list.
    setTitle,
    tags,
    setTags,
    publicTags,
    setPublicTags,
    starred,
    setStarred,
    createdAt,
    captures,
    blackUsername,
    whiteUsername,
    blackUserId,
    whiteUserId,
    myColor,
    pendingUndoBy,
    endReason,
    pendingReopenBy,
    scoringMarks,
    scoringConfirmedBy,
    markScoring,
    confirmScoring,
    isAiOpponent,
    gnugoLevel,
    katagoRank,
    aiCurrentLevel,
    aiStalled,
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
    canUndo,
    shortResult,
    resultBreakdown,
    notFound,
    error,
    play,
    pass,
    resign,
    endGame,
    undo,
    finalizeScoring,
    reopenScoring,
    clearError,
  };
}
