// Answers "what would a player of rank R play here?" for the game server,
// from a KataGo that stays loaded between requests. It lives on its own
// because the machines that host the game server are too small to hold
// KataGo's networks: this runs on a bigger one, and the game server asks.
//
// It knows nothing about Go rules or about games. A request carries the
// whole position as GTP moves, replayed from the game's own event log, so
// there is nothing here to get out of step with the server's idea of the
// board — and nothing to lose if this restarts.
//
//   POST /move   {size, komi, moves: [{color, vertex}], colorToMove, profile}
//                -> {vertex}   ("D4", "pass")
//   GET  /health -> {ok: true} once the engine is up and warm
//
// Every request needs `Authorization: Bearer $KATAGO_TOKEN`: this listens on
// the local network, and what it does costs a CPU's worth of effort.
import { spawn } from 'node:child_process';
import { timingSafeEqual } from 'node:crypto';
import { createServer } from 'node:http';

const port = Number(process.env.PORT) || 3030;
const token = process.env.KATAGO_TOKEN;
const bin = process.env.KATAGO_BIN || 'katago';
const model = process.env.KATAGO_MODEL;
const humanModel = process.env.KATAGO_HUMAN_MODEL;
const config = process.env.KATAGO_CONFIG || new URL('./gtp.cfg', import.meta.url).pathname;
// A long think is not expected here (a handful of visits), so a minute is a
// hung engine rather than a hard position.
const moveTimeoutMs = Number(process.env.KATAGO_MOVE_TIMEOUT_MS) || 60000;

if (!token || !model || !humanModel) {
  console.error('KATAGO_TOKEN, KATAGO_MODEL and KATAGO_HUMAN_MODEL must be set.');
  process.exit(1);
}

// --- The engine: one process, one GTP conversation at a time -----------

// Resolves with the text after "=", rejects on "?" or if the process goes
// away first (killing a stuck engine is how a timeout ends).
function send(child, command) {
  return new Promise((resolve, reject) => {
    let buffer = '';
    const finish = (settle, value) => {
      child.stdout.off('data', onData);
      child.off('exit', onExit);
      child.off('error', onExit);
      settle(value);
    };
    const onData = (chunk) => {
      buffer += chunk;
      if (!buffer.includes('\n\n')) {
        return;
      }
      const response = buffer.trim();
      if (response.startsWith('=')) {
        finish(resolve, response.slice(1).trim());
      } else {
        finish(reject, new Error(response.slice(1).trim() || `GTP command failed: ${command}`));
      }
    };
    const onExit = () => finish(reject, new Error(`katago exited before answering: ${command}`));
    child.stdout.on('data', onData);
    child.once('exit', onExit);
    child.once('error', onExit);
    child.stdin.write(`${command}\n`);
  });
}

// Started on demand and again after any exit, so a crashed or killed engine
// costs the next request a restart rather than the service its life. The
// first move after loading is slow (the backend compiles its kernels), so
// one is made before anyone is waiting for it.
let engine = null;

function startEngine() {
  const child = spawn(bin, ['gtp', '-model', model, '-human-model', humanModel, '-config', config]);
  child.stdout.setEncoding('utf8');
  // Must be drained or the process blocks on a full pipe; the config
  // already keeps it quiet.
  child.stderr.resume();
  // Writing to a process that has gone is reported on the pipe, and an
  // unhandled error there would take this service down with it.
  child.stdin.on('error', () => {});
  const ready = (async () => {
    await send(child, 'boardsize 19');
    await send(child, 'genmove black');
    return child;
  })();
  const entry = { ready };
  const forget = () => {
    if (engine === entry) {
      engine = null;
    }
  };
  child.on('exit', forget);
  ready.catch(() => {
    forget();
    child.kill();
  });
  return entry;
}

function getEngine() {
  engine ??= startEngine();
  return engine.ready;
}

// One position at a time: two searches at once would only fight over the
// same cores.
let queue = Promise.resolve();

function computeMove(request) {
  const run = queue.then(async () => {
    const child = await getEngine();
    const timeout = setTimeout(() => child.kill(), moveTimeoutMs);
    try {
      await send(child, `boardsize ${request.size}`);
      await send(child, 'clear_board');
      await send(child, `komi ${request.komi}`);
      await send(child, `kata-set-param humanSLProfile ${request.profile}`);
      for (const move of request.moves) {
        await send(child, `play ${move.color} ${move.vertex}`);
      }
      return await send(child, `genmove ${request.colorToMove}`);
    } finally {
      clearTimeout(timeout);
    }
  });
  queue = run.catch(() => {});
  return run;
}

// --- Requests: nothing reaches the engine without being checked --------

// These strings become lines of a text protocol, so each is matched against
// exactly what it may be rather than escaped.
const COLORS = new Set(['black', 'white']);
const VERTEX = /^([A-HJ-T](?:[1-9]|1[0-9])|pass)$/i;
const PROFILE = /^(rank|preaz)_(?:\d{1,2}[kd])$/;

function parseMoveRequest(body) {
  const { size, komi, moves, colorToMove, profile } = body ?? {};
  if (!Number.isInteger(size) || size < 2 || size > 19) {
    return 'size must be an integer from 2 to 19';
  }
  if (typeof komi !== 'number' || !Number.isFinite(komi) || Math.abs(komi) > 150) {
    return 'komi must be a number';
  }
  if (!COLORS.has(colorToMove)) {
    return 'colorToMove must be black or white';
  }
  if (typeof profile !== 'string' || !PROFILE.test(profile)) {
    return 'profile must look like rank_5k';
  }
  if (!Array.isArray(moves) || moves.length > size * size * 4) {
    return 'moves must be a list';
  }
  for (const move of moves) {
    if (!COLORS.has(move?.color) || typeof move?.vertex !== 'string' || !VERTEX.test(move.vertex)) {
      return 'every move needs a color and a vertex';
    }
  }
  return null;
}

function authorized(req) {
  const given = Buffer.from(req.headers.authorization ?? '');
  const expected = Buffer.from(`Bearer ${token}`);
  return given.length === expected.length && timingSafeEqual(given, expected);
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    let raw = '';
    req.setEncoding('utf8');
    req.on('data', (chunk) => {
      raw += chunk;
      if (raw.length > 64 * 1024) {
        reject(new Error('too large'));
        req.destroy();
      }
    });
    req.on('end', () => {
      try {
        resolve(JSON.parse(raw));
      } catch {
        reject(new Error('not JSON'));
      }
    });
    req.on('error', reject);
  });
}

function reply(res, status, body) {
  res.writeHead(status, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify(body));
}

const server = createServer(async (req, res) => {
  if (!authorized(req)) {
    return reply(res, 401, { error: 'unauthorized' });
  }
  try {
    if (req.method === 'GET' && req.url === '/health') {
      await getEngine();
      return reply(res, 200, { ok: true });
    }
    if (req.method === 'POST' && req.url === '/move') {
      let body;
      try {
        body = await readJson(req);
      } catch (err) {
        return reply(res, 400, { error: err.message });
      }
      const problem = parseMoveRequest(body);
      if (problem) {
        return reply(res, 400, { error: problem });
      }
      return reply(res, 200, { vertex: await computeMove(body) });
    }
    return reply(res, 404, { error: 'not found' });
  } catch (err) {
    console.error(`request failed: ${err.message}`);
    return reply(res, 502, { error: 'engine failed' });
  }
});

server.listen(port, () => console.log(`katago-service listening on ${port}`));
