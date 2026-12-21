import { useCallback, useEffect, useRef, useState } from 'react';
import { Link, useNavigate } from 'react-router-dom';
import type { Color } from 'shared';
import {
  createGame,
  getQuickGamePreset,
  listGames,
  searchUsernames,
  type GameListScope,
  type GameSummary,
  type QuickGamePreset,
  type TimeControlName,
  type UsernameSearchResult,
} from '../services/api';
import { useAuth } from '../hooks/useAuth';
import { useLiveSocket } from '../hooks/useLiveSocket';
import { katagoRankName, t } from '../i18n';

const BOARD_SIZES = [9, 13, 19];

const GAMES_PAGE_SIZE = 20;

// Matches the server's own floor for ?q= — below this the filter is
// ignored, so there's no point sending it.
const MIN_SEARCH_LENGTH = 3;

// Komi choices for an even (no handicap) game, supporting correct scoring
// under each classic ruleset.
const KOMI_OPTIONS_EVEN = [6.5, 5.5, 0.5, 0];

// A handicap game's stones are the real compensation, so komi there is
// only ever a tie-breaker: the standard 0.5, or 0 for no tie-breaker at all.
const KOMI_OPTIONS_HANDICAP = [0.5, 0];

// There is no game against the computer here: the browser has none to play
// against. KataGo runs in the iOS app, on the device, and a game played
// there appears in this list once it is published.
type Mode = 'local' | 'remote';

// Ascending "how much time you get", ending at unlimited — matches the
// board-size/handicap sliders' low-to-high feel.
const TIME_CONTROL_STEPS: { value: TimeControlName; label: () => string }[] = [
  { value: 'standard', label: () => t('10 minutes') },
  { value: 'correspondence', label: () => t('24h per move') },
  { value: 'unlimited', label: () => t('Unlimited') },
];

function getMaxHandicap(size: number): number {
  return size === 19 ? 9 : 5;
}

// Subtle step markers under a slider — a plain CSS overlay rather than
// <input list> datalist ticks, since Safari/iOS doesn't render those at all.
function SliderTicks({ count }: { count: number }) {
  return (
    <div className="modal-slider-ticks" aria-hidden="true">
      {Array.from({ length: count }, (_, i) => (
        <span key={i} />
      ))}
    </div>
  );
}

function Home() {
  const { user, isAdmin, logout } = useAuth();
  const navigate = useNavigate();
  const [games, setGames] = useState<GameSummary[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [size, setSize] = useState(19);
  const [handicap, setHandicap] = useState(0);
  const [komi, setKomi] = useState(KOMI_OPTIONS_EVEN[0]);
  const [title, setTitle] = useState('');
  const [mode, setMode] = useState<Mode>('remote');
  const [timeControl, setTimeControl] = useState<TimeControlName>('unlimited');
  const [opponentUsername, setOpponentUsername] = useState('');
  const [color, setColor] = useState<Color | 'random'>('black');
  const [usernameSuggestions, setUsernameSuggestions] = useState<UsernameSearchResult[]>([]);
  // The name last chosen from the suggestions, so filling it in is not mistaken
  // for typing it — see the search effect below.
  const pickedUsername = useRef<string | null>(null);
  // A create-game failure specific to the opponent field (not found, opted
  // out of invitations, self-invite) — shown under that input rather than
  // the form's generic error, and cleared as soon as the username changes
  // rather than lingering until the next submit attempt.
  const [opponentError, setOpponentError] = useState<string | null>(null);
  const [newGameOpen, setNewGameOpen] = useState(false);
  const [scope, setScope] = useState<GameListScope>('mine');
  const [search, setSearch] = useState('');
  // The debounced, long-enough-to-use version of `search` — what actually
  // gets sent. Kept separate so typing doesn't refetch on every keystroke
  // and so a 1-2 character query cleanly means "no filter" rather than a
  // request the server would ignore anyway.
  const [appliedSearch, setAppliedSearch] = useState('');
  const [hasMore, setHasMore] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const sentinelRef = useRef<HTMLLIElement | null>(null);

  // Resets back to page one — used for the initial load, a scope switch,
  // and every live-update/mutation refresh. Simpler than trying to merge
  // an in-place update into whatever pages are currently loaded, at the
  // cost of losing scroll-loaded pages on those refreshes.
  // Same 300ms debounce the opponent autocomplete above uses, for the same
  // reason: it drives visible feedback while typing.
  useEffect(() => {
    const query = search.trim();
    const timeoutId = setTimeout(() => {
      setAppliedSearch(query.length >= MIN_SEARCH_LENGTH ? query : '');
    }, 300);
    return () => clearTimeout(timeoutId);
  }, [search]);

  const refresh = useCallback(() => {
    listGames(scope, { limit: GAMES_PAGE_SIZE, offset: 0, q: appliedSearch })
      .then(({ games: page, hasMore: more }) => {
        setGames(page);
        setHasMore(more);
      })
      .catch((err: Error) => setError(err.message));
  }, [scope, appliedSearch]);

  useEffect(() => {
    refresh();
  }, [refresh]);

  const loadMore = useCallback(() => {
    if (!games || loadingMore || !hasMore) {
      return;
    }
    setLoadingMore(true);
    listGames(scope, { limit: GAMES_PAGE_SIZE, offset: games.length, q: appliedSearch })
      .then(({ games: page, hasMore: more }) => {
        setGames((prev) => (prev ? [...prev, ...page] : page));
        setHasMore(more);
      })
      .catch((err: Error) => setError(err.message))
      .finally(() => setLoadingMore(false));
  }, [games, scope, appliedSearch, hasMore, loadingMore]);

  // Fires loadMore once the sentinel row at the end of the list scrolls
  // into view — re-observing whenever loadMore itself changes (i.e. after
  // hasMore/loadingMore change) so a short page that doesn't fill the
  // viewport keeps pulling in more pages until it either fills up or runs
  // out, rather than waiting for a scroll event that may never come.
  useEffect(() => {
    const el = sentinelRef.current;
    if (!el) {
      return;
    }
    const observer = new IntersectionObserver((entries) => {
      if (entries[0]?.isIntersecting) {
        loadMore();
      }
    });
    observer.observe(el);
    return () => observer.disconnect();
  }, [loadMore]);

  // Live updates: a new invite, a finished game, or any other player's
  // move updates the list here without needing a manual reload.
  useLiveSocket('/ws/games', refresh);

  const maxHandicap = getMaxHandicap(size);
  const handicapOptions = [0, ...Array.from({ length: maxHandicap - 1 }, (_, i) => i + 2)];

  const handleSizeChange = (newSize: number) => {
    setSize(newSize);
    setHandicap((h) => Math.min(h, getMaxHandicap(newSize)));
  };

  const handleModeChange = (newMode: Mode) => {
    setMode(newMode);
    setOpponentError(null);
  };

  // The account's quick game: the one thing the person has said about what
  // game they like, and so the only place this form's settings come from.
  // Fetched once, and put into the form every time it opens — a form
  // reopened is a form back at the preset rather than one still holding
  // whatever was last typed into it.
  const preset = useRef<QuickGamePreset | null>(null);
  useEffect(() => {
    if (!user) {
      preset.current = null;
      return;
    }
    getQuickGamePreset()
      .then((saved) => {
        preset.current = saved;
      })
      // Nothing to open with is the form's old behaviour, not an error
      // worth showing over the game list.
      .catch(() => {});
  }, [user]);

  const openNewGame = () => {
    const saved = preset.current;
    if (saved) {
      // Straight in, without the handlers that keep the sliders in step:
      // a preset's own numbers already agree, since the server holds a
      // saved one to the same rules this form does.
      //
      // Its mode can be a game only the phone can play — against the
      // computer, or passed around one device — and there is no such game
      // in a browser, so a mode this client doesn't know is left alone.
      if (saved.mode === 'local' || saved.mode === 'remote') {
        setMode(saved.mode);
      }
      setSize(saved.size);
      setHandicap(saved.handicap);
      setKomi(saved.komi);
      setTimeControl(saved.timeControl ?? 'unlimited');
      setColor(saved.color);
      setOpponentUsername(saved.opponentUsername ?? '');
    }
    setNewGameOpen(true);
  };

  const handleHandicapChange = (newHandicap: number) => {
    setHandicap(newHandicap);
    // A handicap game only offers 0.5/0 — fall back to the default rather
    // than submit a now-invalid even-game value like 6.5.
    if (newHandicap > 0 && !(KOMI_OPTIONS_HANDICAP as number[]).includes(komi)) {
      setKomi(0.5);
    }
  };

  // Username autocomplete — debounced lightly, since it drives a list that
  // appears while typing. Any non-empty query is sent — the server
  // itself narrows a 1-2 character query to recent opponents rather than
  // the whole user base, only searching everyone once there's a 3rd
  // character. Doesn't clear usernameSuggestions when the query empties
  // out or mode changes — the render below already gates the dropdown on
  // the current length/mode, so stale results just stay harmlessly unused
  // in state until a new query replaces them.
  useEffect(() => {
    if (mode !== 'remote' || !opponentUsername.trim()) {
      return;
    }
    const query = opponentUsername.trim();
    // The field now holds a name that was just picked from the list: that
    // change is not a question, and searching for it would put the list back
    // under the field that has just been answered. Any edit afterwards is a
    // question again.
    if (pickedUsername.current !== null) {
      if (pickedUsername.current === query) {
        return;
      }
      pickedUsername.current = null;
    }
    const timeoutId = setTimeout(() => {
      searchUsernames(query)
        .then(setUsernameSuggestions)
        .catch(() => setUsernameSuggestions([]));
    }, 300);
    return () => clearTimeout(timeoutId);
  }, [mode, opponentUsername]);

  // Selecting the computer's or your own username doesn't fill in an
  // opponent — those aren't real remote opponents. Yours switches to a local
  // game; the computer's, which is not played in a browser, leaves the field
  // empty.
  const handleSuggestionSelect = (suggestion: UsernameSearchResult) => {
    setUsernameSuggestions([]);
    setOpponentError(null);
    pickedUsername.current = suggestion.username;
    if (suggestion.isAi) {
      setOpponentUsername('');
    } else if (user && suggestion.username === user.username) {
      setOpponentUsername('');
      handleModeChange('local');
    } else {
      setOpponentUsername(suggestion.username);
    }
  };

  const startNewGame = (e: React.FormEvent) => {
    e.preventDefault();
    setError(null);
    setOpponentError(null);
    createGame({
      size,
      handicap,
      komi,
      title: title.trim() || undefined,
      mode,
      timeControl,
      ...(mode === 'remote' ? { color, opponentUsername: opponentUsername.trim() } : {}),
    })
      .then((game) => navigate(`/games/${game.id}`))
      .catch((err: Error) => {
        if (mode === 'remote') {
          setOpponentError(err.message);
        } else {
          setError(err.message);
        }
      });
  };

  return (
    <div className="game-list-wrap">
      <div className="auth-status">
        {user ? (
          <>
            {/* The whole phrase is the link: splitting it around the
                username would fix the word order to English's, and
                Japanese puts the name first. */}
            <Link to={`/profile/${user.id}`}>
              <strong>{t('Logged in as %@', user.username)}</strong>
            </Link>
            <button type="button" onClick={() => logout().then(refresh)}>
              {t('Log out')}
            </button>
          </>
        ) : (
          <Link to="/login">{t('Log in / Register')}</Link>
        )}
      </div>
      {user ? (
        <>
          <div className="home-heading">
            <h1 className="page-title">{t('Your Games')}</h1>
            {/* Filled only while the filter is on: the star says what the
                list is showing, not what it could show. */}
            <button
              type="button"
              className={`star-button${scope === 'starred' ? ' star-button--active' : ''}`}
              aria-pressed={scope === 'starred'}
              aria-label={t('Show favourites only')}
              onClick={() => setScope((s) => (s === 'mine' ? 'starred' : 'mine'))}
            >
              <svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true">
                <path
                  fill={scope === 'starred' ? 'currentColor' : 'none'}
                  stroke="currentColor"
                  strokeWidth="1.5"
                  d="M12 17.27L18.18 21l-1.64-7.03L22 9.24l-7.19-.61L12 2 9.19 8.63 2 9.24l5.46 4.73L5.82 21z"
                />
              </svg>
            </button>
          </div>
          <div className="home-toolbar">
            <button type="button" className="new-game-trigger" onClick={openNewGame}>
              {t('New game')}
            </button>
          </div>
          <input
            type="search"
            className="game-search"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder={t('Search titles, players, tags')}
            aria-label={t('Search games')}
            maxLength={100}
          />
        </>
      ) : (
        <p>
          <Link to="/login">{t('Log in')}</Link> {t('Log in to start a new game.')}
        </p>
      )}
      {error && <p className="error">{error}</p>}
      {newGameOpen && (
        <div className="modal-overlay" onClick={() => setNewGameOpen(false)}>
          <form className="modal new-game-modal" onClick={(e) => e.stopPropagation()} onSubmit={startNewGame}>
            <h3>{t('New game')}</h3>
            <label className="modal-form-row">
              <span className="modal-form-label">{t('Title')}</span>
              <input
                type="text"
                value={title}
                onChange={(e) => setTitle(e.target.value)}
                placeholder={t('Optional')}
                maxLength={100}
              />
            </label>
            <label className="modal-form-row">
              <span className="modal-form-label">{t('Mode')}</span>
              <select value={mode} onChange={(e) => handleModeChange(e.target.value as Mode)}>
                <option value="local">{t('Local')}</option>
                <option value="remote">{t('Remote')}</option>
              </select>
            </label>
            {mode === 'remote' && (
              <label className="modal-form-row">
                <span className="modal-form-label">{t('Opponent')}</span>
                <div className="opponent-field">
                  <input
                    type="text"
                    value={opponentUsername}
                    onChange={(e) => {
                      setOpponentUsername(e.target.value);
                      setOpponentError(null);
                    }}
                    onBlur={() => setTimeout(() => setUsernameSuggestions([]), 150)}
                    placeholder={t('Username')}
                    required
                  />
                  {opponentUsername.trim().length >= 1 && usernameSuggestions.length > 0 && (
                    <ul className="opponent-suggestions">
                      {usernameSuggestions.map((suggestion) => (
                        <li key={suggestion.username}>
                          <button type="button" onMouseDown={() => handleSuggestionSelect(suggestion)}>
                            {suggestion.username}
                            {suggestion.isAi && ' (computer)'}
                            {user && suggestion.username === user.username && ' (you)'}
                          </button>
                        </li>
                      ))}
                    </ul>
                  )}
                  {opponentError && <p className="error">{opponentError}</p>}
                </div>
              </label>
            )}
            <label className="modal-form-row">
              <span className="modal-form-label">{t('Komi')}</span>
              <select value={komi} onChange={(e) => setKomi(Number(e.target.value))}>
                {(handicap > 0 ? KOMI_OPTIONS_HANDICAP : KOMI_OPTIONS_EVEN).map((option) => (
                  <option key={option} value={option}>
                    {option}
                  </option>
                ))}
              </select>
            </label>
            {mode === 'remote' && (
              <div className="modal-wide-row">
                <div className="modal-wide-row-label">
                  <span className="modal-form-label">{t('Your color')}</span>
                  <span>{color === 'black' ? 'Black' : color === 'white' ? 'White' : 'Random'}</span>
                </div>
                <div className="color-radio-group" role="radiogroup" aria-label={t('Your color')}>
                  {(['black', 'white', 'random'] as const).map((option) => (
                    <label
                      key={option}
                      className={`color-stone color-stone--${option}${
                        color === option ? ' color-stone--selected' : ''
                      }`}
                    >
                      <input
                        type="radio"
                        name="color"
                        value={option}
                        checked={color === option}
                        onChange={() => setColor(option)}
                        aria-label={option === 'black' ? t('Black') : option === 'white' ? t('White') : t('Random')}
                      />
                    </label>
                  ))}
                </div>
              </div>
            )}
            <div className="modal-wide-row">
              <div className="modal-wide-row-label">
                <span className="modal-form-label">{t('Board size')}</span>
                <span>
                  {size}x{size}
                </span>
              </div>
              <div className="modal-slider-wrap">
                <input
                  type="range"
                  className="modal-slider"
                  min={0}
                  max={BOARD_SIZES.length - 1}
                  step={1}
                  value={BOARD_SIZES.indexOf(size)}
                  onChange={(e) => handleSizeChange(BOARD_SIZES[Number(e.target.value)])}
                />
                <SliderTicks count={BOARD_SIZES.length} />
              </div>
            </div>
            <div className="modal-wide-row">
              <div className="modal-wide-row-label">
                <span className="modal-form-label">{t('Handicap')}</span>
                <span>{handicap === 0 ? 'None' : handicap}</span>
              </div>
              <div className="modal-slider-wrap">
                <input
                  type="range"
                  className="modal-slider"
                  min={0}
                  max={handicapOptions.length - 1}
                  step={1}
                  value={handicapOptions.indexOf(handicap)}
                  onChange={(e) => handleHandicapChange(handicapOptions[Number(e.target.value)])}
                />
                <SliderTicks count={handicapOptions.length} />
              </div>
            </div>
            <div className="modal-wide-row">
              <div className="modal-wide-row-label">
                <span className="modal-form-label">{t('Time control')}</span>
                <span>{TIME_CONTROL_STEPS[TIME_CONTROL_STEPS.findIndex((s) => s.value === timeControl)].label()}</span>
              </div>
              <div className="modal-slider-wrap">
                <input
                  type="range"
                  className="modal-slider"
                  min={0}
                  max={TIME_CONTROL_STEPS.length - 1}
                  step={1}
                  value={TIME_CONTROL_STEPS.findIndex((s) => s.value === timeControl)}
                  onChange={(e) => setTimeControl(TIME_CONTROL_STEPS[Number(e.target.value)].value)}
                />
                <SliderTicks count={TIME_CONTROL_STEPS.length} />
              </div>
            </div>
            {error && <p className="error">{error}</p>}
            <div className="modal-actions">
              <button type="button" className="modal-action" onClick={() => setNewGameOpen(false)}>
                Cancel
              </button>
              <button type="submit" className="modal-action">
                Start
              </button>
            </div>
          </form>
        </div>
      )}
      {!games ? (
        <p>{t('Loading games...')}</p>
      ) : games.length === 0 ? (
        <p>{appliedSearch ? t('No games match "%@".', appliedSearch) : t('No games yet')}</p>
      ) : (
        <ul className="game-list">
          {games.map((game) => (
            <GameListItem key={game.id} game={game} />
          ))}
          {hasMore && <li ref={sentinelRef} aria-hidden="true" />}
        </ul>
      )}
      {/* The one place the site says whose it is. On Home because that is
          what igo5.online opens to, signed in or not — the profile page
          would be tidier but half the visitors never see it. */}
      <footer className="site-footer">
        <a href="https://github.com/maciejken/go-game-monorepo" target="_blank" rel="noreferrer noopener">
          {t('Source on GitHub')}
        </a>
        {' · '}
        <a href="/privacy">{t('Privacy')}</a>
        {' · '}
        <a href="/support">{t('Support')}</a>
        {isAdmin && (
          <>
            {' · '}
            <Link to="/reports">Reports</Link>
            {' · '}
            <Link to="/users">Users</Link>
          </>
        )}
      </footer>
    </div>
  );
}

interface GameListItemProps {
  game: GameSummary;
}

// One card, one action. The whole card is a link into the game, and nothing
// inside it is separately clickable: the title, tags, favourite and delete
// all live in the game view now, so a card no longer carries edit/delete/
// star buttons or a link per player name competing with its own tap target.
function GameListItem({ game }: GameListItemProps) {
  const metaParts = [`${game.size}x${game.size}`];
  // KataGo is named with its rank, "KataGo 19k", the way the app names it;
  // its account is plain "katago".
  const playerName = (username: string | null) =>
    username === 'katago' && game.katagoRank ? `KataGo ${katagoRankName(game.katagoRank)}` : (username ?? '—');
  if (game.myColor !== 'both') {
    metaParts.push(t('%@ vs %@', playerName(game.blackUsername), playerName(game.whiteUsername)));
  }
  if (game.handicap > 0) {
    metaParts.push(t('handicap %lld', game.handicap));
  }
  metaParts.push(game.komi === 0 ? t('no komi') : t('komi %@', game.komi));
  // "time 10m", "time 24h/move", "time ∞" — the label says what the figure
  // is, which a bare "10m" in this line does not.
  const time =
    game.timeControl === null ? t('∞') : game.timeControl === 'standard' ? t('10m') : t('24h/move');
  metaParts.push(t('time %@', time));
  if (game.status === 'finished') {
    metaParts.push(game.shortResult ?? t('no result'));
  }

  return (
    <li>
      <Link to={`/games/${game.id}`} className="game-card">
        {game.title && <div className="game-card-title">{game.title}</div>}
        <div className="game-card-row">{metaParts.join(' · ')}</div>
        {game.tags.length > 0 && (
          <ul className="tag-chips tag-chips--readonly">
            {/* The arena leads: a card is scanned rather than read, and the
                tag that says which family of games this is should be the
                one the eye reaches first. */}
            {[...game.tags]
              .sort((a, b) =>
                Number(game.arena?.toLowerCase() === b.toLowerCase())
                - Number(game.arena?.toLowerCase() === a.toLowerCase()),
              )
              .map((tag) => (
              <li
                key={tag}
                className={`tag-chip${game.arena?.toLowerCase() === tag.toLowerCase() ? ' tag-chip--arena' : ''}`}
              >
                {tag}
              </li>
            ))}
          </ul>
        )}
      </Link>
    </li>
  );
}

export default Home;
