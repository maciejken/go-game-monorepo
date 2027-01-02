// What pm2 runs, and every setting this server has.
//
// The live copy is /home/pi/pm2.config.js on the test server, and its
// equivalent on production. It is not in this repository, because some of
// what it holds is secret. This is its shape, with every variable the code
// reads, so that a rebuilt host can be given the same ones rather than
// quietly falling back to the defaults — a server started without these
// comes up on ./data/go.db over plain HTTP with no admin and no pushes,
// which works and is wrong in ways that do not announce themselves.
//
//   pm2 startOrRestart /home/pi/pm2.config.js --update-env
//   pm2 save
//
// `pm2 restart` does not re-read this file: a changed variable needs
// --update-env, and `pm2 save` for it to survive a reboot. The deploy hook
// restarts with the config, so a deploy picks up an edited file.
//
// Values written as CHANGE are secret or particular to one host.
//
// The copy here is .cjs and the installed one is .js: server/package.json
// declares "type": "module", so a .js file inside this directory would be
// read as ESM, where module.exports means nothing. /home/pi/pm2.config.js
// sits outside any package.json, where .js is still CommonJS, which is
// what pm2 reads. Variables
// commented out are the ones this host leaves at their default; they are
// listed so that the next host does not have to go looking for them.
module.exports = {
  apps: [
    {
      name: 'go-server', // what the deploy hook and the renewal hook restart
      cwd: '/home/pi/projects/go-server',
      script: 'npm',
      args: 'start',
      env: {
        // Where the database is. The default is ./data/go.db beside the
        // checkout, which is not where it lives here: it is on its own
        // mount, and so are the nightly snapshots beside it.
        DB_PATH: '/mnt/sqlite3/go-db/go.db',

        PORT: '3000',

        // Set, and the server also listens on HTTPS, reading these two
        // files once at startup — which is why renewing the certificate
        // has to restart it. They are copies the pi user can read; see
        // letsencrypt-deploy-hook.
        HTTPS_PORT: '443',
        KEY_PATH: '/etc/node-app-certs/privkey.pem',
        CERT_PATH: '/etc/node-app-certs/fullchain.pem',

        // 'test' publishes the apple-app-site-association naming the test
        // app; anything else names the production one. Unset, the Host
        // header decides, which is right only while one machine answers on
        // both names.
        AASA_APP: 'test',

        // Who is told when somebody files a report. A username rather than
        // an id, so it can be set by hand. Unset, reports are still
        // recorded — they just wait to be read.
        ADMIN_USERNAME: 'CHANGE-admin-username',

        // Push notifications. All five must be set before anything sends;
        // until then device tokens are accepted and stored and sending
        // no-ops. The .p8 is a secret: it belongs on the host, never in here.
        //
        // The host and the bundle id have to agree with how the build that
        // registered the token was signed, because a device token is only
        // valid for one app in one APNs environment:
        //
        //   development-signed (Debug, or any build installed from Xcode or
        //   devicectl)  -> https://api.sandbox.push.apple.com
        //                  com.maciejkedra.igo5.test
        //   distribution-signed (TestFlight, App Store)
        //               -> https://api.push.apple.com
        //                  com.maciejkedra.igo5
        //
        // This is the test host, so it is the first pair. Getting it wrong
        // is silent: Apple answers DeviceTokenNotForTopic or BadDeviceToken
        // and nothing reaches the phone.
        APNS_HOST: 'https://api.sandbox.push.apple.com',
        APNS_KEY_PATH: '/home/pi/secrets/AuthKey_CHANGE.p8',
        APNS_KEY_ID: 'CHANGE',
        APNS_TEAM_ID: 'CHANGE',
        APNS_BUNDLE_ID: 'com.maciejkedra.igo5.test',

        // Only where something else terminates TLS in front of this
        // process. It changes two things together: req.secure starts
        // following X-Forwarded-Proto, and req.ip starts naming the client
        // rather than the proxy. Unset here — this process is the edge.
        // TRUST_PROXY: 'true',

        // Where a suspended player is told to write. Defaults to
        // support@igo5.online, which is also where the support page sends
        // everyone.
        // SUPPORT_EMAIL: 'support@igo5.online',

        // Accounts one address may create an hour, and login attempts one
        // address may make per fifteen minutes. Both default to 5; they
        // are settings because the rule checkers exceed them.
        // REGISTER_RATE_LIMIT: '5',
        // LOGIN_RATE_LIMIT: '5',

        // Seeds one account at first start. Unset here, and the password
        // would be a secret if it were not.
        // DEFAULT_USERNAME: 'CHANGE',
        // DEFAULT_USER_PASSWORD: 'CHANGE',

        // Games against a Human-SL KataGo, played by katago-service on a
        // machine big enough to hold its networks — not this one. All
        // three are needed: unset, the clients do not offer the mode, the
        // service is never probed, and nothing waits on it. The token is
        // what the service checks on every request, and is a secret.
        // KATAGO_ENABLED: 'true',
        // KATAGO_URL: 'http://CHANGE:CHANGE',
        // KATAGO_TOKEN: 'CHANGE',
      },
    },
  ],
};
