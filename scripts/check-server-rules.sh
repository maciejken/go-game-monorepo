#!/bin/bash
# Boots a server on a scratch database, drives the game-flow fixtures
# through its real API, and shuts it down again. Never touches a database
# you care about: the file lives in a temp directory and goes with it.
set -e
cd "$(dirname "$0")/.."

# What the Pi runs on a push, run here first so a push cannot be the thing
# that finds a type error. Worth its own step even though the checks below
# boot the real server: they run it from source through tsx, which compiles
# each file as it is loaded and never looks at the client at all.
#
# It has to be this command and not `tsc --noEmit`. The client's tsconfig is
# a solution file holding nothing but references, so `--noEmit` against it
# checks no sources whatever and passes on a client that cannot build; the
# build runs `tsc -b`, which follows the references and also refuses an
# unused local. A removed feature once left two of those behind and the
# deploy was what caught them.
echo "building every workspace, as a deploy does"
BUILD_LOG=$(mktemp)
if ! npm run build > "$BUILD_LOG" 2>&1; then
  grep -E 'error|Error' "$BUILD_LOG" | head -20
  echo "the build failed; the whole log is in $BUILD_LOG"
  exit 1
fi
rm -f "$BUILD_LOG"

WORK=$(mktemp -d)
PORT=${FLOW_PORT:-3010}
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null || true
  [ -n "$KATAGO_PID" ] && { kill "$KATAGO_PID" 2>/dev/null; wait "$KATAGO_PID" 2>/dev/null; } || true
  rm -rf "$WORK"
}
trap cleanup EXIT

DB_PATH="$WORK/flow.db"
export DB_PATH
# The checkers between them register a dozen accounts from one address,
# which is more than the real limit allows in an hour — and the suite has
# to survive being run twice in a row.
REGISTER_RATE_LIMIT=1000
export REGISTER_RATE_LIMIT
ADMIN_USERNAME=suiteadmin
export ADMIN_USERNAME
# The suspension checks log in as accounts that were just suspended, which
# is more attempts from one address than the real limit allows in 15 minutes.
LOGIN_RATE_LIMIT=1000
export LOGIN_RATE_LIMIT
# A stand-in for katago-service, up before the server because the server
# asks it whether it is there the moment anybody asks the server anything.
KATAGO_PORT=$((PORT + 3))
KATAGO_TOKEN=suitekatago
export KATAGO_TOKEN
KATAGO_ENABLED=true
export KATAGO_ENABLED
node scripts/fake-katago-service.mjs "$KATAGO_PORT" > "$WORK/katago.log" 2>&1 &
KATAGO_PID=$!
KATAGO_URL="http://localhost:$KATAGO_PORT"
export KATAGO_URL
PORT="$PORT" npx tsx server/src/server.ts > "$WORK/server.log" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 40); do
  if curl -s -o /dev/null "http://localhost:$PORT/api/auth/me"; then break; fi
  sleep 0.25
done

node scripts/check-db-migration.mjs
node scripts/check-server-flow.mjs "http://localhost:$PORT"
node scripts/check-server-import.mjs "http://localhost:$PORT"
node scripts/check-server-account.mjs "http://localhost:$PORT"
node scripts/check-server-blocks.mjs "http://localhost:$PORT"
node scripts/check-server-stars.mjs "http://localhost:$PORT"
node scripts/check-server-tags.mjs "http://localhost:$PORT"
node scripts/check-server-scoring.mjs "http://localhost:$PORT"
node scripts/check-server-progress.mjs "http://localhost:$PORT"
node scripts/check-server-reports.mjs "http://localhost:$PORT" "$ADMIN_USERNAME"
node scripts/check-server-katago.mjs "http://localhost:$PORT" "$KATAGO_URL" "$KATAGO_TOKEN"
node scripts/check-server-continue.mjs "http://localhost:$PORT" "$KATAGO_URL" "$KATAGO_TOKEN"
# Takes the database file too: pruning stored boards is what it checks.
node scripts/check-server-replay.mjs "http://localhost:$PORT" "$DB_PATH"
