---
name: commit
description: Commit but do not push. Use when the user asks to commit changes.
---

# Commit Changes

This skill is for committing changes to the local git repository without pushing them to the remote. Use this when you want to save your work but are not ready to deploy or share it yet. Never commit a change before being asked to do so. When committing, always use a short message describing what actually changed, prefixed by the appropriate conventional-commit type (`feat:` for a new feature, `fix:` for a bug fix, etc. — ask if it's ambiguous). End the message with:
```
Co-Authored-By: Claude {name of the model} <noreply@anthropic.com>
```

## Version

Bump the version in the `package.json` of every workspace whose code the
commit changes — `client`, `server`, `shared` — in that same commit. A commit
that only touches documentation, deploy files, scripts or tests needs no bump.
The iOS app versions itself separately, through `MARKETING_VERSION` and
`CURRENT_PROJECT_VERSION` in `GoGame.xcodeproj`.

Then resync the lockfile:

```sh
npm install --package-lock-only
```

`package-lock.json` records each workspace's version too, and production
installs with `npm ci`, which **refuses to run when the lockfile and any
package.json disagree**. A bump without the resync produces a push that looks
successful while nothing deploys. Stage the lockfile with the bump, and
confirm with `npm ci --dry-run`.

### Patch, minor or major

Default to **patch**, and say which you chose. The question that decides it is
always the same: *can a client already in someone's hands keep working against
this?* An iOS build can sit on a phone, or in the App Store, for weeks after
the server moves on.

- **patch** — behaviour is fixed or made clearer, and nothing a client sends or
  receives changes: a bug fix, a log or comment change, an index, a
  performance change, a corrected config example.
- **minor** — something is added that an older client can simply ignore: a new
  endpoint, a new optional request or response field, a new column with a
  default, a new setting, a new screen. Every existing build still works.
- **major** — something an existing client relies on changes or goes away: an
  endpoint or field removed, renamed, retyped or given a new meaning; a
  request field that becomes required; a status code or error shape the
  clients branch on; a change to the session cookie or the auth flow; a
  migration an older server could not read.

When a change looks like minor or major, say so before committing rather than
bumping quietly — it is a release decision, not a formatting one. A `feat:`
commit is usually minor and a `fix:` usually patch, but the conventional-commit
type follows what changed and the version follows who it breaks, so they do not
always agree.