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
so only the host that serves Gitea may write it. `restore`, `verify` and the others do not check.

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

Three package cleanup rules, turned on 2026-11-04 with the operator's approval, one per organisation:

| Rule | Owner | Enabled | Type | Keep the most recent | Keep versions matching | Remove versions older than | Remove versions matching | Match full name |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | theOrg | yes | container | 0 | the keep pattern below | 7 days | empty | off |
| 2 | asyla | yes | container | 0 | empty | 7 days | empty | off |
| 3 | personal | yes | container | 0 | empty | 7 days | empty | off |

theOrg's keep pattern, the whole field:

```text
(aa1af97aba037256eb10b0de16bd5b91bcab870e|beff7c55c9880facd23a1c289f667de5c1692795-20261126|d706369c435a092948f4e86fad36f1a8a74cac51|10b25f3905dd3240cf9651773a17b8d41eb29adb|19012224e30a1cfa1b53fc42c1d21d95f23e07cf|40afd21b0975e66b9ed69ca3b35c682a77c776db|696e15527e0dedc6d58f405b920f9382d351e170|3572ad8b14ca020ecf8eace649e9b1b4027a7585|6ff1842a27931ec34c30abda10803643d984a18c|2c9beed9b87b48d5fd24df784bcac3c18b112afa|e2f1711931876a0d6c9176319a07adfbdfa4ddfc|4e83164e8d6a8b875cf524c13c90078ccb5bdbd2|14476a2cb0edd22a1dc553fabf4f49d466589b41|044cc56dd2d39e20f81c085549ca0303ac7998b9|97cc077e4243effa4ea2dfa12d04e8ca86fba31e|cb177851f7f7fab9957650f732655fa883970b40|393fefc065fbe69f12eadc5a4654ce082b99caa5|5e3aaea6e456c839a7750bc406398cb27b654591|ac1e4afbfdea17b8065314755011a0c8dc3387b7|f4a365403e4aea0b8563d9097af9d191b795bde8|bb6554cd1d3b9c87300410dc776be7554983a12b|da1d0ca01dd8751f996cdaac9b76de941215da21|hostid-[0-9]{8}(\.[0-9]+)?)
```

- **Keep pattern:** `aa1af97a` and `beff7c55...-20261126` (d06) and `d706369c` (d05) are the tags
  pinned on 2026-11-26, when the operator set them (asyla #1508). `10b25f39` is d05's pin since
  2026-12-01, in place of `d706369c`. `hostid-[0-9]{8}(\.[0-9]+)?` is every release of theOrg's
  `workload-identity-hostid` image, which hosts pin by digest and which has no `latest` (asyla
  #1745; theOrg workload-identity `DEPLOY.md`, "Images"). `19012224` is the theOrg observability
  commit of the emporia-collector image that d06 pins by digest (asyla #1811), in the rule since
  2026-12-04. `40afd21` is the one of the scrape-proxy image and of the loki-gateway image that d06 pins by
  digest (asyla #1835; all three gateways run that image since asyla #1848); one entry covers both, in the rule since 2026-12-05. `696e155` is theOrg
  communications' commit of the vector image that d06 pinned by tag until theOrg #1892 (asyla
  #1844), kept for the back-out (communications `README.md`, Vector by SPIFFE identity).
  `3572ad8` is the one of the alert-relay image that d06 will pin by digest, theOrg observability
  PR 403's merge (asyla #1849). `6ff1842a` is theOrg communications' commit of the mail-relay image
  that d06 pins by digest, PR 57's merge (asyla #1861); `aa1af97a`, the relay's tag before it, stays
  for the back-out (communications `README.md`, Mail relay). `2c9beed9` is d05's pin since
  asyla-hosts' MR for theOrg #1716 (Keycloak through SecretSpec): theOrg identity-platform's
  merged main, the tag of the keycloak-spiffe image d05 pins by digest, of the cutover bundle's
  and, until #116 below, of the other identity-platform images d05 pins by `IDENTITY_PLATFORM_TAG`;
  `10b25f39`, d05's pin before it, stays for the back-out (identity-platform `README.md`, Keycloak
  through SecretSpec). `e2f17119` is d05's `IDENTITY_PLATFORM_TAG` since theOrg identity-platform
  #116 (theOrg #1891); `2c9beed9` stays, as keycloak-spiffe's and the cutover bundle's pin and the
  other images' back-out. `4e83164e` is theOrg communications' commit of the
  communications-vector-spiffe image that d06 pins by digest, PR 61's merge (theOrg #1892);
  `696e155` stays for the back-out. `14476a2c` is theOrg observability's commit of the
  observability-vector-spiffe image that d06 pins by digest for `vector-1`, PR 407's merge (asyla
  #1935); its back-out is `observability-vector` at `OBSERVABILITY_TAG`, as before. `044cc56d` is
  theOrg living-ops' commit of the living-ops-collector and living-ops-nginx-tls images that d06
  pins by digest, living-ops main at its hand-off (theOrg #1947, asyla #1948); the first pin there,
  so no back-out image. `97cc077e` is theOrg living-ops' commit of the living-ops-collector,
  living-ops-oauth2-proxy and living-ops-nginx-tls images that d06 pins by digest, living-ops main
  with sign-in through oauth2-proxy (theOrg #1635, asyla #1948); `044cc56d` stays for the
  collector's and the web's back-out (oauth2-proxy's first pin has none). `cb177851` is d05's
  `IDENTITY_PLATFORM_TAG` since theOrg identity-platform #119 (Keycloak client `living-ops`; theOrg
  #1634, asyla #1948); `e2f17119` stays for the back-out. `393fefc0` is theOrg living-ops' commit
  of the living-ops-collector, living-ops-oauth2-proxy and living-ops-nginx-tls images that d06
  pins by digest, living-ops PR #15's merge, the blank-panels fix (asyla #1948); `97cc077e` stays
  for the back-out. `5e3aaea6` is theOrg communications' commit of the communications-nats,
  -chat-api, -webhook-to-mq and -backup images that d06 pins by tag, PR 63's merge (theOrg #1031);
  `beff7c55...-20261126`, their tag before it, stays for the back-out. `ac1e4afb` is theOrg
  living-ops' commit of the three living-ops images that d06 pins by digest, living-ops PR #17's merge,
  the open tickets (theOrg #1638, asyla #2192); `393fefc0` stays for the back-out.
  `f4a36540` is living-ops' commit of the same three images, PR #18's merge, the Staff harness
  debugger (asyla #2209); `ac1e4afb` stays for the back-out. `bb6554cd` is
  theOrg communications' commit of the same four images as `5e3aaea6`, PR 64's merge (theOrg #1031);
  `5e3aaea6` stays for the back-out. `da1d0ca0` is theOrg identity-platform's commit of the
  keycloak-configure image that d05 pins by digest, PR 120's merge, the sign-in length (theOrg
  #1031); `cb177851` stays, for openldap and the two backup images and for the back-out.
  The pattern sees the tag only, so it keeps those commits' other images too. Until the operator
  sets the whole field above, `gitea.sh verify` warns for theOrg and still passes.
  - Gitea matches it, ignoring case, against the whole version (tag) and not the image's name,
    because "Match full name" is off: turn that on and it matches nothing
    ([cleanup.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/services/packages/cleanup/cleanup.go#L61-L68)).
    It compiles `\A<pattern>\z`, so the outer parentheses must stay: without them the anchors bind
    only to the first and last alternative
    ([package_cleanup_rule.go](https://github.com/go-gitea/gitea/blob/146cc3eec57174711eac0e0a0c7b38670c6e3922/models/packages/package_cleanup_rule.go#L46-L52)).
  - A tag that a host pins and that is neither here nor `latest` is deleted once it is 7 days old.
    A pin by digest needs its tag here as well: once no tag has that digest, it goes too (inference
    from "Always kept" below, not tried). On a re-pin, add the new tag to the rule, here, in `gitea.sh`
    (`GITEA_THEORG_KEEP_PATTERN`) and in `scripts/tests/test_gitea_verify.sh` (`PINS`), before the
    old one goes.
  - In the web page, replace the whole field with the block above: `verify` compares the text, so
    the same alternatives in another order warn too. First look that the field has no alternative
    that the block lacks.
- **Set in the web UI only:** Gitea 1.27.3 has no REST API for cleanup rules (org Settings →
  Packages → Cleanup rules, `/org/<owner>/settings/packages/rules`). Don't open theOrg's Preview
  page: on 2026-11-04 it held the database for 207 s and Gitea's health check failed meanwhile.
- **Always kept:** each package's `latest`, a version the keep pattern matches, and a `sha256:`
  digest version while a version still references it. Everything else older than 7 days is deleted with its files
  ([cleanup.go](https://github.com/go-gitea/gitea/blob/v1.27.3/services/packages/cleanup/cleanup.go),
  [container/cleanup.go](https://github.com/go-gitea/gitea/blob/v1.27.3/services/packages/container/cleanup.go)).
- **When:** Gitea's `cleanup_packages` job, once a night at 03:10 America/Chicago, and never at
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
  The same job frees blobs nothing references.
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
  Hosts follow `latest` and are redeployed weekly, or pin a tag that the keep pattern must name.
- `gitea.sh verify` prints the rules (read-only) and warns when one is missing or differs from the
  table and the keep pattern above (it does not read "Match full name").

History and the decision: asyla hub backlog `2026-11-03-hosts-gitea-registry-retention-for-theorg-images`.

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
