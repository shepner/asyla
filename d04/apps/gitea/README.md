# Gitea on d04

Copied from `d03/apps/gitea/` for the move to d04, theOrg's forge host (asyla hub
decisions/host-layout.md). Differences from d03's copy: `verify` fails on a local `:3000`
`/api/healthz` failure (until the cutover the public URL reaches d03's Gitea), and the comments
name d04.

Git server, internal only. Served by the internal-proxy at **gitea** or **gitea.asyla.org** (DNS alias to d03 until the cutover, then to d04). No ports published; no internet access.

## Data

- **Data:** `/mnt/docker/Gitea/data` (repos, SQLite DB, config)
- **Backups:** `gitea.sh backup` → rsync mirror at `/mnt/nas/data1/docker/Gitea/mirror` (~33 GB, ~43k files); history is nas01's daily ZFS snapshots. See [../README.md](../README.md).

## Backup

Not in the nightly until the cutover (operator, 2026-10-15): host-maintenance is to list gitea on d04
as watch-only, and the cutover moves the nightly (03:00 CDT, `TASK=backup`) from d03 to d04 in one change. Gitea's
[backup docs](https://docs.gitea.com/administration/backup-and-restore) say to stop it for a
consistent copy, so `gitea.sh backup` makes two passes into the mirror:

1. rsync while Gitea runs (the slow part; only what changed since last night).
2. Wait until no Gitea Actions job is running (up to `BACKUP_QUIET_WAIT_MIN`, 60), stop Gitea, rsync
   again (seconds), start it. The script logs how long Gitea was down. A trap restarts Gitea if the
   script is interrupted; if Gitea still stays down, the host-maintenance monitor alerts after 30 min.
3. `PRAGMA integrity_check` on the backed-up `gitea.db`; the backup fails if it isn't `ok`.

If Actions jobs are still running after the wait, Gitea is left up: the DB comes from an online
`sqlite3 .backup` snapshot (still consistent), the repos were copied live, and the backup exits 3 so
the digest shows it.

03:00 is after theOrg's `deploy-all` (Gitea Actions, cron 06:00 UTC, runs until ~02:20 CDT) and after
the 02:30 `scripts` task, which rewrites this script in place and must not run while Gitea is stopped.

`gitea.sh backup` refuses (`[ERROR]`, exit 1) unless `gitea.asyla.org` resolves to one of this
host's addresses (`getent ahostsv4`, `hostname -I`): every host's copy backs up to the same mirror,
so only the host that serves Gitea may write it. `prune-images` refuses the same way (exit 3); `restore`,
`verify` and the others do not check.

Not backed up: `data/ssh/` (host keys for the built-in sshd, root-only; nothing can reach that sshd and
the container regenerates the keys) and `gitea.db-journal`.

## Restore

With the app down (`gitea.sh down`):

```bash
sudo rsync -aH --delete --exclude=/.backup-status --exclude=/data/ssh/ /mnt/nas/data1/docker/Gitea/mirror/ /mnt/docker/Gitea/
~/scripts/d04/apps/gitea/gitea.sh up
docker exec -u git gitea gitea admin regenerate hooks   # Gitea docs: needed or pushes can fail
```

Existing `data/ssh/` keys are kept; on a fresh disk the container creates new ones (only SSH clients would notice).
For an earlier day, copy from nas01's ZFS snapshot instead (see [../README.md](../README.md)).

## Registry retention

Only `prune_images.py` prunes the registry ([Image pruning](#image-pruning-asyla-2393)). Every night it
keeps `latest`, every pinned build and every build under 7 days old, for every owner. It deletes the rest.

- **No Gitea cleanup rules:** Gitea's three package cleanup rules (theOrg, asyla, personal) were deleted
  on 2026-12-20 (asyla #2395). Don't add one: a rule deletes old tags whether a host pins them or not.
- **Gitea's blob cleanup:** Gitea's own `cleanup_packages` job still runs. With no rules it deletes no
  tag. It frees the blobs that nothing references.
- **When:** the `cleanup_packages` job runs once a night at 03:10 America/Chicago, and never at
  start (operator, 2026-11-06; the time was 01:30 until 2026-11-20, see "Why 03:10" below).
  app.ini `[cron.cleanup_packages]` sets `RUN_AT_START = false` and
  `SCHEDULE = 10 3 * * *`. Gitea's defaults are `@midnight` and at every start
  ([tasks_basic.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/services/cron/tasks_basic.go#L145-L157);
  Gitea reads each job's keys from its `cron.<name>` section,
  [setting/cron.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/modules/setting/cron.go#L13-L14),
  and runs a job at start only when `RUN_AT_START` is on,
  [cron.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/services/cron/cron.go#L41-L45)).
  A schedule of fewer than 6 fields is a standard 5-field crontab, minute first
  ([tasks.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/services/cron/tasks.go#L227-L244)),
  in Gitea's local time
  ([cron.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/services/cron/cron.go#L24)):
  the container's `/etc/localtime` is d04's, America/Chicago. Links are to v1.27.3; the keys are
  also in the [config cheat sheet](https://gitea.com/gitea/docs/src/commit/0ddb9a20710a0e3f040f87f35054b76da897db1b/versioned_docs/version-1.27/administration/config-cheat-sheet.md#L1102-L1108).
- **Why that time:** at Gitea's defaults the job ran two to four times a night (midnight, and
  at each start after the 03:35 backup), and each run held the sqlite database for 6 to 15
  minutes. Meanwhile issue creation, runner job fetches and scheduled Actions failed with
  `database is locked`. Details: asyla hub backlog
  `2026-11-06-hosts-gitea-nightly-package-cleanup-locks-the-forge`.
- **Set by `gitea.sh cron-config`:** it sets the two keys and changes no other line of app.ini,
  after a backup `app.ini.bak-<UTC time>Z` beside it. It prints only those keys, never the rest of
  app.ini (Gitea's secrets), and does nothing when they are already set. Gitea reads app.ini at
  start, so the change applies at Gitea's next start, the nightly backup's stop and start. It needs
  no extra restart, and `cron-config` never restarts Gitea. `gitea.sh verify` prints the two keys,
  warns when they differ or `ENABLED` is off, and notes when app.ini changed after Gitea started.
- **Why 03:10 (asyla #651, chosen 2026-11-20):** theOrg's deploy-all runs at 06:00 UTC
  (`.gitea/workflows/deploy-all.yml`, `cron: '0 6 * * *'`): 00:00 CST but 01:00 CDT. Its 52
  scheduled runs from 2026-10-07 to 2026-11-20 (Gitea Actions API, read-only) took 1 to 114
  minutes, the longest ending 07:54 UTC: 01:54 CST, or 02:54 CDT. The cleanup run takes 6 to 15
  minutes, and the nightly backup stops Gitea at about 03:35. 03:10 starts after deploy-all's
  longest end in both seasons, ends (at 15 minutes) before the backup, and exists on every day:
  02:00-02:59 does not exist on 2027-03-14. The old 01:30 would overlap deploy-all from 2027-03-15.
- **Why:** the registry grew about 2 GB a day from per-commit images (theOrg pushes every image
  tagged with the commit on each push to main), filling d04's disk and slowing the nightly backup.
  Hosts follow `latest` and are redeployed weekly, or pin an image, which is then kept as below.
- `gitea.sh verify` prints the two cron keys (read-only). It no longer reads any cleanup rule.

History and the decision: asyla hub backlog `2026-11-03-hosts-gitea-registry-retention-for-theorg-images`,
then asyla #2393 and #2395.

### How a pinned image is kept

Pin the image in this repo and merge. The nightly pruner keeps every build that master pins, however old.

- **A pin must name a tag or a digest that exists in the registry**, for example
  `gitea.asyla.org/theorg/NAME:<sha>@sha256:<digest>` or `gitea.asyla.org/theorg/NAME:<sha>`, where `<sha>`
  is a tag that theOrg published. A pin that the registry no longer has keeps nothing; the pruner warns.
- **Merge within 7 days of the image's publish.** Until then only its age keeps it. A pin on a branch
  does not count, only one on master. Once a build is deleted, nothing brings it back.
- **The two pin lists keep it.** d04's `update_scripts.sh` writes both every night, then runs
  `gitea.sh prune-images` ([Image pruning](#image-pruning-asyla-2393)).
- **No more `deploy-` tags.** Nothing creates them any more. A pin that already names one still works:
  the tag exists, and the pin keeps it.
- **To roll back** a pin, revert its commit and deploy. The older build is still there only while it is
  pinned somewhere on master or under 7 days old.
- **If the pin list is incomplete**, the scripts run ends with exit 1 and "The pin list is incomplete". The
  scripts are installed and the list is installed, and prune-images still runs. But a line of the repo names
  a theOrg image that the list does not explain: it has a variable that nothing resolves, or the image stands
  in neither an `image:` line nor an assignment in an app script. Its old builds can be deleted. Fix it
  within a few days.
  - The run's log has an `[ERROR]` line with the file and line number. The same check is a repo test, and from a clone
    it is `python3 d04/apps/gitea/keep_pins.py list --repo .` (exit 2: incomplete; it reads the last commit).
  - To fix it, pin the image in one of those two places; or reword the line, when it only mentions an image; or,
    when the line uses an image that is pinned elsewhere, add it to `ALLOWED` in `keep_pins.py`: the file, a
    text that the line contains, and the reason.
  - Only a name with the registry counts: `gitea.asyla.org/theorg/NAME:` or `@sha256:`, also with the registry in a
    variable. `theorg/NAME` alone does not, nor does a comment.

### Image pruning (asyla #2393)

- **Policy (asyla #2395):** for every owner that has container images, keep `latest`, every pinned build
  and every build under 7 days old. A build is one manifest digest. Its time is its oldest tag's
  `created_unix`. Delete every other tag. Then delete the leftover pieces that no tag uses and that are
  over 1 day old. A run deletes for at most 40 s; the next night goes on. `prune_images.py` does it.
- **When:** the 02:30 `scripts` task runs d04's `update_scripts.sh`. Its "gitea prune-images" block writes
  the two pin lists, then runs `gitea.sh prune-images`. It runs every night on every host, but it prunes
  only on the host that serves `gitea.asyla.org`; elsewhere it exits 3 and the run only warns.
- **Pin sources:** two lists beside `gitea.sh`. `theorg-pins.txt` is theOrg's pins, with their variables
  resolved (`keep_pins.py list`). `repo-pins.txt` is every owner's literal pins in the whole repo. The
  nightly updater writes it with `prune_images.py scan`. A missing or damaged list prunes nothing.
- **Switch:** `GITEA_PRUNE_IMAGES` in `gitea.sh`. It is 1, live since 2026-12-20. Set to 0,
  `prune-images` deletes nothing.
- **See what it would delete:** `gitea.sh prune-images-plan`. It only reads.
- **Renovate:** it is expected to keep the pins current (theorg #2404, #2405). It runs every hour and
  proposes a new build at its next run: its 3-day wait does not apply to these images, because this
  registry gives it no build time.
- **No Gitea cleanup rules:** the three (theOrg, asyla, personal) were deleted on 2026-12-20 (asyla #2395).
  The old pin keeper, which made the `deploy-` tags, is gone too.
- **History:** on 2026-12-20 the first run, under the old "newest 3 builds" rule and before pins were
  kept, deleted 18 pinned images (asyla #2395).

## Break-glass admin access (no identity provider)

The way back in as a site admin when sign-in through the identity provider (or any password) does
not work. Everything here runs on d04 through `docker exec`, so it needs only `ssh d04` as
`docker`; it never touches an identity provider. Hub runbook: `runbooks/gitea-break-glass.md` in
the asyla hub.

**Tested:** every command below on a throwaway `docker.gitea.com/gitea:1.27.3` by theOrg,
2026-11-08T02:52Z (theOrg people's-access plan piece 11; ms-procedural situation `70nkolo1`).
Live on d04, read-only, 2026-11-20T14:47Z: `gitea admin user list --admin` listed one admin,
`shepner` (ID 1, active); the only `GITEA__service` setting was `DISABLE_REGISTRATION=true`; Gitea
1.27.3. Nothing was changed. The compose pins the floating tag `gitea:1`: after a minor upgrade,
re-check the flags with `--help` before relying on them.

Rules that apply to every command:

- Run the CLI as the git user: `docker exec -u git gitea gitea admin ...`. As root it exits 1
  ("not supposed to be run as root").
- Gitea 1.27.3 takes a password only in argv (no stdin option), so it lands in the shell history
  and process list. Use a temporary one with `--must-change-password`, or `--random-password`.
- While must-change-password is set on a user, every API call as that user returns 403, tokens
  included, until they sign in on the web and change it.

**1. Who are the admins** (read-only):

```bash
ssh d04 'docker exec -u git gitea gitea admin user list --admin'
```

**2. Token path, no password** (works whether or not the password form is on):

```bash
ssh d04 'docker exec -u git gitea gitea admin user generate-access-token -u shepner -t break-glass-$(date -u +%Y%m%d) --scopes all --raw'
```

It prints an admin token once (`GET /api/v1/admin/users` → 200 with it). Keep it out of files and
logs; use it for the repair, then revoke it with itself:
`curl -fsS -X DELETE -H "Authorization: token <token>" https://gitea.asyla.org/api/v1/token`
(204; the token then gets 401). Gitea 1.27.3's route is `DELETE /api/v1/token`: it deletes the token
that authenticates the call, with no name in the path (`routers/api/v1/api.go`, `token.DeleteCurrentToken`). The CLI has no revoke; the web UI (Settings → Applications) also works.

**3. Web sign-in, while the password form is on** (today's d04 config):

```bash
# reset an existing admin's password; they must change it at first sign-in
ssh d04 'docker exec -u git gitea gitea admin user change-password -u shepner -p <temporary> --must-change-password'
# or make a second admin; the password is printed once
ssh d04 'docker exec -u git gitea gitea admin user create --username <name> --email <email> --admin --random-password --random-password-length 24 --must-change-password'
```

**4. Web sign-in, once the password form is off.** When SSO lands, theOrg's plan sets
`GITEA__service__ENABLE_PASSWORD_SIGNIN_FORM=false`. From then on a CLI password reset no longer
restores web sign-in (the correct password gets 403). The CLI token (2) and machine accounts'
tokens keep working, so repairs through the API still do. The only way back to the web without the
identity provider:

1. In `compose.yml`, set `GITEA__service__ENABLE_PASSWORD_SIGNIN_FORM=true` (or remove the line),
   and recreate the container: `~/scripts/d04/apps/gitea/gitea.sh up`. This is a production change
   on the forge (operator's yes for the exact action).
2. Reset the password as in (3) and sign in.
3. Once the identity provider is back, set the line to `false` again and recreate the container.

Open sign-up stays off throughout: the compose sets `GITEA__service__DISABLE_REGISTRATION=true`
(the image default is open sign-up).

## Sign-in through Keycloak

A login source `keycloak` (OAuth2, OpenID Connect) against theOrg's Keycloak, beside the local
login, which stays (asyla #645; theOrg people's access piece 10). Gitea's sign-in page then offers
it. Values (`gitea.sh`, `OIDC_*`):

| Setting | Value |
| --- | --- |
| Issuer / discovery | `https://id.asyla.org/realms/theorg` / its `/.well-known/openid-configuration` |
| Client id | `gitea` (secret: hub credential `GITEA_OIDC_CLIENT_SECRET`, OpenBao `v2/identity-platform/keycloak-client-gitea#client_secret`) |
| Redirect URI (registered in Keycloak) | `https://gitea.asyla.org/user/oauth2/keycloak/callback` |
| Scopes | `openid profile email` |
| Group claim, admin group | `groups`, `forge-admin` |

**Set it** with the operator's yes for the exact plan output, from `~/local/asyla`:

```bash
python3 core/tools/credentials.py exec GITEA_OIDC_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d04 gitea oidc-plan GITEA_OIDC_CLIENT_SECRET
```

```bash
python3 core/tools/credentials.py exec GITEA_OIDC_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d04 gitea oidc-apply GITEA_OIDC_CLIENT_SECRET
```

`oidc-plan` changes nothing. `oidc-apply` adds or updates the source, re-reads it, and exits 1
unless every value and the stored secret are then as wanted; a second run reports "Nothing to
change". The CLI gets every value the review compares, empty ones included, so `update-oauth`
also clears one that drifted. Both refuse, changing nothing, unless `[service]
DISABLE_REGISTRATION` is a true literal (`1 t true y yes on`, any case),
`[oauth2_client] ENABLE_AUTO_REGISTRATION` is unset or a false literal (`0 f false n no off`),
`ACCOUNT_LINKING` is unset, `login` or `disabled`, and the gitea container reads the discovery
document with the right issuer. app.ini values are read as go-ini reads them (quotes, then an
inline ` ;` or ` #` comment, then whitespace stripped); anything else is refused.

**The secret is in the gitea CLI's argv while it runs: an accepted exception (asyla #645).** It is
on no ssh or docker command line, but the in-container `gitea admin auth` process runs on d04's
kernel, so its `--secret` is readable in d04's process list and `/proc` (no `hidepid`) for the
second or so that it runs. Gitea's CLI takes it only as `--secret`
(`cmd/admin_auth_oauth.go`, v1.27.3 and v28.4.0), and there is no API for login sources. So it goes
the way Gitea's Helm chart passes it: by environment-variable name.
`GITEA_OIDC_SECRET=... docker exec -u git -e GITEA_OIDC_SECRET gitea sh -c 'exec gitea admin auth add-oauth "$@" --secret="$GITEA_OIDC_SECRET"' sh <flags>`
puts the value only in the docker CLI's environment; `sh -c` expands it inside the container, into
the short-lived gitea CLI's argv there (accepted). It reaches d04 as one line on ssh stdin
(`app_switch.sh`). `add-oauth` sets the secret at creation. `update-oauth --id N` gets `--secret`
only when the stored secret differs from the given one, and only `--secret` when nothing else
differs. The stored secret is compared read-only (SQL on sqlite3's stdin), so a second run passes
nothing. Gitea issue #8764 asks for env input; asyla #1687 is the upgrade to v28.x.

**No restart.** The running Gitea loads a source it has not registered from the database at that
source's first sign-in (`routers/web/auth/oauth.go` `SignInOAuth`, "no provider for" →
`ResetOAuth2`). A change to a source it already registered applies at its next start (the nightly
backup stops and starts it).

**Linking `shepner`.** Auto-registration is off and account linking is `login` (Gitea's
defaults), so an SSO sign-in creates no account. The first one shows Gitea's link page, and
signing in there with the local password links the Keycloak identity to the existing account once.

**Admin follows the group claim.** With an admin group set, Gitea sets the admin flag on every SSO
sign-in from whether `groups` contains `forge-admin` (`getUserAdminAndRestrictedFromGroupClaims`).
A token without it demotes the account. The way back is break-glass, above.

**PKCE.** Gitea 1.27.3 sends no PKCE, so Keycloak's `gitea` client must not require it. On
2026-12-01 the client required S256: an authorization request without a challenge got
`invalid_request` "Missing parameter: code_challenge_method".

Offline test: `scripts/tests/test_gitea_oidc.sh`.

## Retire the local password

Once `shepner` signs in through Keycloak, its local password is only an attack surface. Gitea
1.27.3 cannot clear it through the admin API: `PATCH /api/v1/admin/users/{name}` ignores an empty
`password` and a `source_id` of 0 (`routers/api/v1/admin/user.go`, `optional.FromNonDefault`). So
`local-password-retire` sets it to an unrecoverable random value instead: 48 bytes from d04's
`/dev/urandom`, held in a shell variable, never stored or shown. It mints a short-lived
`write:admin` token for the site admin with the gitea CLI, sends the PATCH with
`must_change_password` false (an omitted field is left as it was; a must-change-password user gets
403 on every API call), re-reads the user, and deletes the token with itself
(`DELETE /api/v1/token`), on failure too. The token and the password are never in an argv: curl's
whole config, header and body, goes on its stdin (`curl -K -`) from bash's builtin `printf`. It
refuses, changing nothing, when the user has no link (`external_login_user`) to the active OAuth2
source `keycloak`. The Keycloak link, login source 0 and the admin flag stay as they were.

From `~/local/asyla`:

```bash
projects/asyla-hosts/scripts/app_switch.sh d04 gitea local-password-plan     # read-only report
projects/asyla-hosts/scripts/app_switch.sh d04 gitea local-password-retire   # the change
```

Undo, with a value the operator supplies (stdin's first line; never in an argv):

```bash
python3 core/tools/credentials.py exec GITEA_LOCAL_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d04 gitea local-password-set GITEA_LOCAL_PASSWORD
```

Afterwards, access tokens used as basic auth and SSH keys keep working; 2FA and WebAuthn stay.
Remember-me sessions end (Gitea deletes them on a password change).

Break-glass (above) still works. But its CLI reset, `change-password ... --must-change-password`,
makes every API call by that user, its tokens included, get 403 until the password is changed on the
web. So the undo uses `local-password-set`, which sends `must_change_password` false.

Offline test: `scripts/tests/test_gitea_local_pw.sh`.

## Usage

```bash
# First run (ensure proxy networks exist; start Gitea before internal-proxy if proxy not yet up)
~/scripts/d04/apps/gitea/gitea.sh up

# Later: pull new image and start
~/scripts/d04/apps/gitea/gitea.sh refresh

# Backup
~/scripts/d04/apps/gitea/gitea.sh backup
```

## First-time setup

1. Start Gitea, then internal-proxy (see [../README.md](../README.md)).
2. Open https://gitea.asyla.org/ (or https://gitea/ if your DNS uses that).
3. Complete the web installer (SQLite, default paths). ROOT_URL is already set to `https://gitea.asyla.org/`.

## Automation: adding remotes for local repos

To create Gitea repos and add remotes for many local projects (e.g. under `personal/projects`) without using the web UI:

1. Create an API token: https://gitea.asyla.org/user/settings/applications — create a token with repo scope.
2. Make the token available (one of): `export GITEA_TOKEN=your_token`, or put it in `~/.config/gitea/token` (chmod 600), or set `GITEA_TOKEN_FILE`.
3. Run the helper from a machine that can reach gitea.asyla.org (e.g. on same network or VPN):

   ```bash
   python3 .cursor/helpers/add_gitea_remotes.py /path/to/personal/projects
   ```

   The script finds all project dirs that have a git repo but no remote, creates the repo on Gitea (if it doesn't exist), adds `origin`, and pushes the default branch.

## Commands

Same pattern as the other apps: `up`, `down`, `logs`, `refresh`/`update`, `backup`.
