# What runs on the host

Everything in this directory lives outside the application: on the machine
that serves it. The copies here are kept so that the arrangement is
readable, reviewable and recoverable from the repository.

**Nothing installs them.** A push deploys the server, not these. Each one
was put in place by hand and has to be put in place again by hand after a
change, which also means a copy here can drift from the one that is
running. Where that matters, the command that reads the live one is given
below — prefer it to trusting this directory.

| File | Where it belongs | Owner |
|---|---|---|
| `crontab` | the `pi` user's crontab | `pi` |
| `post-receive` | `/home/pi/projects/go-server.git/hooks/post-receive` | `pi`, mode 755 |
| `letsencrypt-deploy-hook` | `/etc/letsencrypt/renewal-hooks/deploy/renewed-lineage-copy-and-restart.sh` | `root`, mode 755 |
| `pm2.config.example.cjs` | the shape of `/home/pi/pm2.config.js`, which holds secrets and is not kept here | `pi` |

## Rebuilding from nothing

Everything that had to be true before a push could deploy anything. Each
step says how to check it, because a host that is wrong in most of these
ways still starts and still serves — it is simply missing something, and
says so to nobody.

The test server is a Raspberry Pi on Node 20.19.2 with pm2; production is a
Mikrus VPS of the same shape on Node 22.23.3. The paths below are the
Pi's. That the two run different majors is worth knowing rather than
relying on: better-sqlite3 is rebuilt per host by the npm install in the
deploy hook, but the machine the work is tested on is then not the runtime
it will meet, and 20.x has been out of maintenance since April 2026.

1. **Node and pm2.** Node 20 — `better-sqlite3` is a native module built
   against one Node ABI, so changing the major breaks both the server and
   the nightly backup until `npm install` runs again, and the backup breaks
   without saying so.
   *Check:* `node -v && pm2 -v`

2. **Where the database lives:** `/mnt/sqlite3/go-db`, owned by `pi`,
   holding the database and its nightly snapshots. `/mnt/sqlite3` is an
   ext4 partition on a USB disk, labelled `sqlite3` and mounted from
   `/etc/fstab`:

   ```
   LABEL=sqlite3  /mnt/sqlite3  ext4  defaults,nofail,noatime  0  2
   ```

   Ownership comes from the filesystem — `chown pi:pi` once, on the
   mounted disk — and not from `uid=`/`gid=` mount options. Those belong to
   the FAT family, where ownership has to be synthesised; ext4 stores its
   own and the kernel rejects them, so a line carrying them fails at every
   boot. This one did, for eight months.

   `nofail` stops a dead disk from holding up the boot of a headless
   machine, and is also how such a failure goes unremarked. Two things
   follow from that, and both have already happened here:

   - **Leave nothing in the mount point.** systemd mounts over a non-empty
     directory regardless, noting it only in the journal, and whatever was
     underneath becomes invisible to anything that opens it afterwards. A
     server already running keeps writing through the descriptor it holds,
     so neither end of the split complains.
   - **The server must not start without the disk.** A mount that failed
     otherwise leaves it writing a fresh database into the empty mount
     point and taking games into that, while the real one sits unmounted.
     A drop-in on the pm2 unit is what prevents it, and lets `nofail` stay:

     ```
     # /etc/systemd/system/pm2-pi.service.d/require-sqlite3-mount.conf
     [Unit]
     RequiresMountsFor=/mnt/sqlite3
     ```

     Written as that file and followed by `systemctl daemon-reload`;
     `systemctl edit pm2-pi.service` does the same thing interactively but
     calls it `override.conf`. Either way `systemctl cat pm2-pi.service`
     shows it appended to the unit, which is how to tell it took.

   *Check:* `findmnt /mnt/sqlite3` names `/dev/sda1` and `lsblk -f` shows
   the label; `journalctl -b | grep -i mnt-sqlite3` is where a mount that
   failed says so, and a reboot is the only real test of the line.

3. **The bare repository and its hook,** which is what a deploy pushes to:

   ```sh
   git init --bare /home/pi/projects/go-server.git
   install -m 755 post-receive /home/pi/projects/go-server.git/hooks/post-receive
   mkdir -p /home/pi/projects/go-server
   ```

   The branch it answers to is named at the top of the hook — `develop`
   here, `main` on production — and that is the only difference between the
   two copies of it.
   *Check:* push to it; the hook's output streams back and ends with
   `Deployed to /home/pi/projects/go-server`.

4. **The certificate.** Issued with certbot for the host's name, which
   needs port 80 reachable from outside for the challenge. How this one was
   issued is recorded in `/etc/letsencrypt/renewal/test.igo5.online.conf` —
   read that rather than reconstructing the command. Then the copy the
   server reads, because it runs as `pi` and cannot read
   `/etc/letsencrypt`:

   ```sh
   mkdir -p /etc/node-app-certs
   install -m 755 letsencrypt-deploy-hook \
     /etc/letsencrypt/renewal-hooks/deploy/renewed-lineage-copy-and-restart.sh
   ```

   Make the first copies by hand, with the permissions the hook will go on
   reproducing: readable by `pi` is the entire reason the copy exists.
   *Check:* `sudo -u pi head -1 /etc/node-app-certs/privkey.pem`

5. **The settings.** `pm2.config.example.cjs` → `/home/pi/pm2.config.js`,
   every `CHANGE` filled in, and the APNs `.p8` put where
   `APNS_KEY_PATH` points. None of that is in this repository, and none of
   it should be.
   *Check:* `grep -n CHANGE /home/pi/pm2.config.js` finds nothing.

6. **The database** — empty or restored, see below. An empty one needs
   nothing done to it: `db.ts` creates every table and index at first
   start.

7. **Start it, and make it survive a reboot.**

   ```sh
   pm2 startOrRestart /home/pi/pm2.config.js --update-env
   pm2 save
   pm2 startup        # prints a command to run as root; run it
   ```

   *Check:* `pm2 list` shows `go-server` online, and from another machine
   `curl -sI https://<host>/` answers 200.

8. **The nightly backup:** `crontab server/deploy/crontab`.
   *Check:* `crontab -l`, then run the command from that line once by hand
   and look for the snapshot it names.

9. **The things that are not on the machine,** and are therefore the easy
   ones to forget: a DNS A record for the hostname, and ports 80 and 443
   forwarded to it. Renewal needs 80 as much as the redirect does, so a
   host that serves perfectly on 443 can still fail to renew sixty days
   later, with nothing wrong in the meantime to notice.
   *Check:* from somewhere else, `curl -sI http://<host>/` and
   `openssl s_client -connect <host>:443 -servername <host> </dev/null`.

10. **A copy of the snapshots on another machine** — the pull described
    below. Until that is running, the backups and the database they protect
    are on one disk, which is not a backup.

## Restoring the database

A snapshot is a whole database rather than a diff or a dump: there is
nothing to replay, which is also why the two files beside the live database
have to go rather than be kept — they belong to the database that was there
before. Expect them to be there: the server does not close SQLite when it
is stopped, so the `-wal` and `-shm` outlive it, and leaving them next to a
restored file hands the new database the old one's journal. That step is
the load-bearing one here.

```sh
pm2 stop go-server
gunzip -c go-20261231T030002.db.gz > /mnt/sqlite3/go-db/go.db
rm -f /mnt/sqlite3/go-db/go.db-wal /mnt/sqlite3/go-db/go.db-shm
chown pi:pi /mnt/sqlite3/go-db/go.db
pm2 start go-server
```

Look at it before trusting it — the difference between a backup and a file
is that somebody checked:

```sh
sqlite3 /mnt/sqlite3/go-db/go.db 'PRAGMA integrity_check;'
DB_PATH=/mnt/sqlite3/go-db/go.db node scripts/db-stats.mjs   # no sqlite3 needed
```

Schema migrations run forward at startup, so a snapshot taken before a
column existed is restored and brought up to date by the server that opens
it. The reverse does not hold: restore onto the same version of the server
or a later one, never an older one.

Rehearse this on a machine nobody is playing on, before the day you have to
do it on one they are. Rehearsed on 31 Dec 2026 against both ends of the
archive: last night's snapshot and one from two months earlier, each
restored into a scratch directory and served by a server on a spare port
over plain HTTP. Both came up, served every game and replayed history; the
older one had the four indexes created for it on first open, as migrating
forward is meant to do, and verified `ok` afterwards. Registering,
logging in, starting a game and playing a move all worked against the
restored file, so the read and the write halves are both covered. The
whole thing takes about a minute.

## crontab

This is the only file here that is genuinely the source: installing it
replaces what is running, so it cannot drift.

```sh
crontab server/deploy/crontab     # install, from the checkout on the host
crontab -l                        # what is installed now
```

It does two things nightly: takes a snapshot with
`scripts/backup-db.mjs`, and copies `/home/pi/pm2.config.js` in beside the
snapshots, so that one directory holds everything a rebuild needs and a
single pull fetches all of it — a key restricted to that directory
included. Two settings are deliberate and
should be decided again per host rather than inherited:

- `KEEP` — how many snapshots stay on the server. 60 suits a machine whose
  snapshots are small and whose disk is not. On a VPS with a quota, set it
  low and let the long archive live wherever they are pulled to; the pull
  does not delete.
- `BACKUP_DIR` — the script would infer it from `DB_PATH`, which means
  moving the database moves the backups. Naming it keeps that from
  happening by accident.

The snapshots land on the same mount as the database they protect, so by
themselves they are a defence against a mistake, not against losing the
disk. **The copy somewhere else is the backup**, and that is a pull from
another machine, never a push from this one — a server that can write to
your computer is a server whose compromise reaches your computer:

```sh
rsync -a pi@<host>:/mnt/sqlite3/go-db/backups/ ~/igo5-backups/
```

Plain `-a`, deliberately, and no `--ignore-existing`: snapshots never
change, so they are skipped on size and mtime without being read again,
while `pm2.config.js` is rewritten nightly and has to be allowed to update
— told to ignore what it already has, the pull would keep the first copy
of it for ever. And no `--delete`, so what the server's own pruning drops
is still held at this end.

A backup that stops happening does so quietly: there is no MTA on the Pi,
so cron's mail goes nowhere, and the job's own output is redirected to
`/home/pi/backup.log`. Nothing on the server will say it has stopped.
What notices is the far end — alert if the newest pulled snapshot is more
than about 36 hours old. Freshness is the thing to watch, not success.

A snapshot holds `sessions.token` in plain text for everyone signed in, as
well as APNs device tokens. They are written `600` for that reason, and
`rsync -a` keeps the mode, so treat the pulled copies as credentials too:
somewhere outside any cloud-synced folder, mode 700. On a host that isn't
yours, consider having the script encrypt to a public key whose private
half never goes near the server, so it can write backups it cannot read.

## post-receive

A push to this repository's `develop` (or `main`, on production) checks
the work tree out, installs, builds and restarts under pm2. The branch it
answers to is set at the top of the file. It is **not** the only difference
between the test and production copies, which this document claimed until a
deploy proved otherwise: production also keeps its paths and its pm2 config
under `/home/igo5`, and installs with `npm ci` rather than `npm install`.

That last one is worth knowing before a release. `npm ci` refuses to run at
all when `package-lock.json` disagrees with any `package.json`, so a version
bump committed without regenerating the lockfile fails the production deploy
while passing on the test server.

Both copies are `#!/bin/sh`, so nothing in them may be a bash-ism — and the
failure that taught us this is the shape to watch for. The hook died on its
ninth line, the push reported `3a4b275..e41c613  main -> main` and read as a
success, and production went on serving the old code with its bare
repository already advanced. Re-pushing could not re-trigger anything,
because there was nothing left to push: a deploy has to be run by hand from
that point.

```sh
cat /home/pi/projects/go-server.git/hooks/post-receive    # the live one
```

## letsencrypt-deploy-hook

The server runs as `pi` and cannot read `/etc/letsencrypt`, so it reads a
copy in `/etc/node-app-certs`; renewal updates the original and this puts
the new one where the server looks, then restarts it, because the
certificate and key are read once at startup. Its own comments explain the
two choices in it that look arbitrary and are not.

```sh
sudo ls -l /etc/letsencrypt/renewal-hooks/deploy/          # what is installed
sudo certbot renew --dry-run --run-deploy-hooks            # exercise it
```

The dry run exercises the hook against the certificate that is already
live, which copies the same bytes back — harmless, but it does restart the
server.
