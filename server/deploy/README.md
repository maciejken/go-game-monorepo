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

## crontab

This is the only file here that is genuinely the source: installing it
replaces what is running, so it cannot drift.

```sh
crontab server/deploy/crontab     # install, from the checkout on the host
crontab -l                        # what is installed now
```

It runs `scripts/backup-db.mjs` nightly. Two settings are deliberate and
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
rsync -a --ignore-existing pi@<host>:/mnt/sqlite3/go-db/backups/ ~/igo5-backups/
```

A backup that stops happening does so quietly: there is no MTA on the Pi,
so cron's mail goes nowhere, and the job's own output is redirected to
`/home/pi/backup.log`. Nothing on the server will say it has stopped.
What notices is the far end — alert if the newest pulled snapshot is more
than about 36 hours old. Freshness is the thing to watch, not success.

A snapshot holds `sessions.token` in plain text for everyone signed in, as
well as APNs device tokens, so treat the pulled copies as credentials:
somewhere outside any cloud-synced folder, mode 700. On a host that isn't
yours, consider having the script encrypt to a public key whose private
half never goes near the server, so it can write backups it cannot read.

## post-receive

A push to this repository's `develop` (or `main`, on production) checks
the work tree out, installs, builds and restarts under pm2. The branch it
answers to is set at the top of the file, and it is the one difference
between the test and production copies.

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
