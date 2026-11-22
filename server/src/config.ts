export const dbPath = process.env.DB_PATH || './data/go.db';
export const port = process.env.PORT || 3000;
export const defaultUsername = process.env.DEFAULT_USERNAME;
export const defaultPassword = process.env.DEFAULT_USER_PASSWORD;
// Who gets told when somebody files a report. Optional: unset, reports
// are still recorded, they just wait to be read rather than announcing
// themselves. A username rather than an id so it can be set by hand.
export const adminUsername = process.env.ADMIN_USERNAME;
// Where a suspended player is told to write, and where the support page
// already sends everyone (server/public/support.html).
export const supportEmail = process.env.SUPPORT_EMAIL || 'support@igo5.online';
export const httpsPort = process.env.HTTPS_PORT;
export const keyPath = process.env.KEY_PATH;
export const certPath = process.env.CERT_PATH;

// APNs push notifications ("it's your turn"): all four must be set for
// pushes to actually send (see apns.ts's isApnsConfigured) — until then,
// device tokens are still accepted and stored, sending just no-ops. The
// auth key (.p8) requires a paid Apple Developer Program membership to
// generate, so this is expected to stay unset until that's in place.
// Whether something else terminates TLS in front of this process — a
// proxy, a tunnel, a CDN. It changes two things that must change
// together: req.secure starts following X-Forwarded-Proto (so the
// redirect below stops bouncing a request the proxy already served over
// HTTPS), and req.ip starts naming the client rather than the proxy (so
// rate limits count per person instead of throttling everybody at once).
// Off where this process is the edge server, as it is on the Pi.
export const trustProxy = process.env.TRUST_PROXY === 'true' || process.env.TRUST_PROXY === '1';

// Games against GNU Go, on or off for this server. Off unless asked for:
// a host that has the binary and wants to spawn a process per move says
// GNUGO_ENABLED=true, and everywhere else — including a machine that
// happens to have gnugo installed for other reasons — the clients simply
// don't offer the mode.
export const gnugoEnabled = process.env.GNUGO_ENABLED === 'true';

// Taking a move back, on or off for this server. On unless asked otherwise —
// it has always been there — so the way to switch it off is UNDO_ENABLED=false.
// Off, the undo endpoint refuses, the web client stops offering the button
// (and Resume from scoring, which is the same endpoint), and any request
// that was waiting for an answer is dropped when the server starts, so a
// request left over from before cannot hold a game up. It is a switch for
// when undo needs to be out of the way — the iOS app has no way to answer a
// request, and while one is waiting nobody can move.
export const undoEnabled = process.env.UNDO_ENABLED !== 'false';

// Times every GNU Go move and keeps the numbers, for the per-game report.
// Off unless asked for: the measuring is free, but a row per AI move on a
// server nobody is watching is a table that only grows.
export const gnugoDebugPerformance = process.env.GNUGO_DEBUG_PERFORMANCE === 'true';

export const apnsKeyPath = process.env.APNS_KEY_PATH;
export const apnsKeyId = process.env.APNS_KEY_ID;
export const apnsTeamId = process.env.APNS_TEAM_ID;
export const apnsBundleId = process.env.APNS_BUNDLE_ID;
export const apnsHost = process.env.APNS_HOST;

// How many accounts one address may create per hour. The default is the
// number a household might plausibly need; it exists as a setting because
// the rule checkers register a dozen accounts per run and have to be
// runnable twice in an hour (scripts/check-server-rules.sh raises it).
export const registerLimit = Number(process.env.REGISTER_RATE_LIMIT) || 5;

// How many login attempts one address may make per 15 minutes. Five is the
// real limit; it is a setting for the same reason the one above is — the
// checkers between them log in more often than that from one address.
export const loginLimit = Number(process.env.LOGIN_RATE_LIMIT) || 5;

// Games against a Human-SL KataGo, played by katago-service on a machine
// big enough to hold its networks (this one is too small). Both must be set
// for the mode to be offered; unset, nothing asks for it and nothing tries
// to reach it. The token is what the service checks on every request.
// And like GNU Go it is off unless asked for: KATAGO_ENABLED=true. Off, the
// clients don't offer the mode, a game of it can't be started, the service
// is never probed, and a move a game of it is waiting for is not asked for
// (the game waits, as when the service does not answer).
export const katagoEnabled = process.env.KATAGO_ENABLED === 'true';
export const katagoUrl = process.env.KATAGO_URL;
export const katagoToken = process.env.KATAGO_TOKEN;

// Which of the two apple-app-site-association files this server publishes
// — 'test' names the test app, anything else names the production one.
// Unset, the choice falls to the Host header, which is right while one
// machine answers on both igo5.online and test.igo5.online. A server
// behind a proxy can't rely on that header surviving the hop, so it says
// outright which app it is associated with.
export const aasaApp = process.env.AASA_APP;
