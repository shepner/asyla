# ticketing (d06)

theOrg's work board, Vikunja and vikunja-mcp, moved from the Mac Mini. asyla deploys it here from
theOrg ticketing `DEPLOY.md` (main `041215a`, the #19 merge; its tree equals #19's head `89d6369`);
theOrg's own `deploy.yml` does not target d06.

- `compose.yml`: what any host runs, a replica included; nothing in it reaches the vault. DEPLOY.md's
  example with the network named `ticketing_net` (internal-access `hosts/d06` joins it), vikunja
  published on `127.0.0.1:3456` only and vikunja-mcp not published.
- `compose.vault.yml`: added by `ticketing.sh` on d06 only: `vikunja-jwt`, `configure`, Vikunja's
  JWT file on an in-memory volume, the vault settings of vikunja-mcp, and Vikunja run by theOrg's
  `serve` for Keycloak sign-in (below). Never on a replica (its containers reach nothing off the
  host, and configure would overwrite production's token).
- No secret is in any file here, and none is written to d06 as a file (but see the exception
  below: Docker's container config holds the Dex values). On d06, `up`, `restart`
  and `configure` need the `svc-ticketing-deploy-a`, `svc-ticketing-mcp-a` and `svc-ticketing-sso-a`
  Dex client values in the process environment (`TICKETING_DEPLOY_DEX_CLIENT_SECRET`,
  `TICKETING_MCP_DEX_CLIENT_SECRET`, `TICKETING_SSO_DEX_CLIENT_SECRET`): the workstation resolves
  them from OpenBao at deploy (build_host.py `start_env`), and `ticketing.sh` refuses to start
  without all three. A replica runs vikunja alone, with no JWT setting and no Keycloak sign-in.
- **An exception, for the operator to accept, not compliance:** compose hands each Dex value to its
  container as an environment variable, so `docker inspect` shows it and Docker stores it in the
  container's config on d06's disk. theOrg's other choice, a file in a tmpfs (`TICKETING_RUN_DIR`),
  is a file at run time and is gone after a reboot, when the restart then fails on the missing bind
  source. Each Dex value's role is narrow; `svc-ticketing-sso-a`'s one grant is read on the
  Keycloak client secret Vikunja already holds.
- People's sign-in through Keycloak (asyla #1693; theOrg ticketing DEPLOY.md "People's sign-in
  (Keycloak)", main `e3a6cc3`): on d06 `vikunja` runs the `ticketing-configure` image with
  `serve` and `TICKETING_KEYCLOAK_SSO` on. `serve` signs in to OpenBao as `svc-ticketing-sso`, reads
  `keycloak-client-vikunja#client_secret` and starts `vikunja web` with the provider `keycloak`
  ("theOrg sign-in", `https://id.asyla.org/realms/theorg`, client `vikunja`). The Keycloak client
  secret reaches only Vikunja's process environment: not `docker inspect`, not a file, not argv.
  Local sign-in stays on. A failed vault read starts Vikunja local-only with one ERROR line in its
  log, and a failed Keycloak discovery at Vikunja's start drops the provider until vikunja
  restarts, so `verify` on d06 fails unless `/api/v1/info` lists the provider `keycloak`. On d06
  the Vikunja binary is `ticketing-configure:latest`'s (theOrg's `Dockerfile.configure` pin), not
  `compose.yml`'s `vikunja/vikunja` pin, which governs only a replica; `verify` warns when the two
  versions differ and `sso-plan` prints both. A missing
  `TICKETING_SSO_DEX_CLIENT_SECRET` would make `serve` exit 1 in a restart loop (an outage), which
  is why `up` refuses without it. `configure` gets the flag too: its alerts step shares Alerts and
  the board with the team `tickets-user (OIDC)` once the first SSO sign-in has made it (run
  `configure` again after that sign-in).
- **Account linking, in this order:** sign in locally as the existing account, then link "theOrg
  sign-in" from Settings > Linked accounts **before any SSO sign-in**. Vikunja 2.8.0 matches an SSO
  sign-in by issuer and subject, or a linked identity, and otherwise creates a new account
  (`getOrCreateUser`, `getLinkedUser` in
  [openid.go](https://github.com/go-vikunja/vikunja/blob/v2.8.0/pkg/modules/auth/openid/openid.go));
  once that account exists, linking the same Keycloak identity is refused (409: `identityToLink` in
  [identities.go](https://github.com/go-vikunja/vikunja/blob/v2.8.0/pkg/modules/auth/openid/identities.go)
  refuses when an OIDC user already exists). Linking reuses the login redirect URI
  ([redirectToProvider.ts](https://github.com/go-vikunja/vikunja/blob/v2.8.0/frontend/src/helpers/redirectToProvider.ts)).
- `configure-accounts`: theOrg's `configure accounts` alone (ticketing DEPLOY.md, Accounts), after
  identity-platform onboards a Staff instance. It starts and restarts no service. From the hub:
  `python3 core/tools/credentials.py exec TICKETING_DEPLOY_DEX_CLIENT_SECRET --
  projects/asyla-hosts/scripts/app_switch.sh d06 ticketing configure-accounts TICKETING_DEPLOY_DEX_CLIENT_SECRET`.
- `sso-plan` (read-only, no secret, starts and writes nothing): the running vikunja's image and
  command (`docker inspect` of those fields only), the target's from `docker compose config` (image,
  command, the Keycloak flag, and the environment's names, never values), whether the target image
  is here with its `org.opencontainers.image.revision`, the live `/api/v1/info` sign-in state, and
  one line saying what an up would change. From `~/local/asyla`:
  `projects/asyla-hosts/scripts/app_switch.sh d06 ticketing sso-plan` (`d06/host.toml` switch_env).
- The operator's local account `shepner` (user id 27, issuer `local`; the operator signs in through
  Keycloak as another user), retired by theOrg ticketing DEPLOY.md "Retiring the operator's local
  account" (main `90170c5`), step 2, each change with the operator's approval of that exact command.
  From `~/local/asyla`:
  - `projects/asyla-hosts/scripts/app_switch.sh d06 ticketing operator-status`: read-only, with
    python in the running `vikunja` container, by theOrg's `_read_db` rule: with no `-wal` file,
    Vikunja's SQLite database is opened `immutable=1` (no lock, no `-wal` or `-shm` made); with one
    (Vikunja running), the live database is never opened: it and its `-wal` are copied into a fresh
    private directory on the container's `/dev/shm` tmpfs (refused if that is not a tmpfs or lacks
    room for twice the copy plus 1 MiB), the copy is read, and the directory is removed even on an
    error. It reads the user id, username, issuer and status (never the subject, email
    or hash), and the counts of its owned projects, `users_projects` shares, `team_members` rows,
    owned bots and linked identities. Fails unless exactly one account is named `shepner` and it is
    local. Not Vikunja's `user list`, which DEPLOY.md says is not a pure read (it runs the start-up
    migrations) and which prints emails and subjects.
  - `... operator-disable`: refused on a replica and unless `vikunja.asyla.org` resolves to this host;
    reads the account first and refuses unless it is that one local user with id 27, owning no bot
    and with no linked identity: the two step-1 counts (owned bots, linked identities); the rest of
    DEPLOY.md step 1 is checked before approval, not by this switch. Already disabled: nothing to do. Then
    `docker compose exec -T -w /app/vikunja vikunja /app/vikunja/vikunja user change-status 27 --disable`
    (the binary of the `ticketing-configure` image d06's `vikunja` runs, with that container's
    database and environment) and the account read again: fails unless it is still user id 27, its
    status is 2 (disabled) and what it holds is unchanged. That its local sign-in is then refused is DEPLOY.md's other
    check after the step, done by hand.
  - `... operator-enable`: the reverse (`--enable`), on a disabled account only, with the same
    read-back (user id 27, status 0, holdings unchanged).
  - `... operator-delete` (DEPLOY.md step 3): deletes the account for good. **It cannot be undone**
    but by the restore below. It runs `vikunja user delete 27 --now --confirm`, by id only.
    `--confirm` skips Vikunja's typed question, as `app_switch.sh` has no terminal: the operator's
    approval of this exact command replaces the typed confirmation.
    - It removes (Vikunja v2.8.0 [`user_delete.go`](https://github.com/go-vikunja/vikunja/blob/v2.8.0/pkg/models/user_delete.go#L197-L240)):
      the user, the projects it owns with all in them, and its shares, assignments, subscriptions,
      reactions, favourites, saved filters, API tokens, webhooks and sessions. A user whose default
      project was one of those then has none. Tasks, comments and attachments it made in other
      people's projects stay, but then show no creator or author (inference from the source: the row
      they name is gone).
    - It is refused on a replica and unless `vikunja.asyla.org` resolves to this host; unless the
      account is the one local `shepner`, id 27, status 2 (disabled), with no owned bot, linked
      identity, team, webhook, API token or task assignment (the last three are printed as `also
      holds`); unless every project it owns has 0 tasks, 0 child projects, no parent and no
      user, team or link share (each one's id, title and task count is printed first); and unless
      there is a verified backup under 24 hours old. That is: `backup/STATUS` is `OK` with that time,
      the NAS mirror finished and holds the same copy, and theOrg's `verify` passes again now. Its
      path and time are printed. The account is read again just before the delete and must not have
      changed.
    - It then reads back, and fails unless id 27, the name and every project it owned are gone and
      every other user, project and task from before, and every other user's webhook, API token and
      task assignment, is still there. Already gone: it says so, exit 0.
    - Keep its output. The `[INFO] before:` lines are what the read back compares with: each count
      with the highest id it covers, and the ids of the owned projects. When the delete or the read
      back fails, a rerun proves only that the account is gone, not that nothing else was lost:
      compare with those lines.
    - Do not start it near the nightly backup (03:45 Chicago): no lock is taken against a backup.
    - Take a backup right before it, so that a restore loses little. From `~/local/asyla`:
      `python3 tools/host_maintenance_run.py --task backup --hosts d06 --apps ticketing` (`backup` is
      not in `switch_env`).
  - To undo operator-delete, restore the last backup in place. **This in-place use is untested**:
    `restore` was written for a rebuilt host, and it refuses a `db/` that is not empty, hence the
    first `mv`. `backup/files` has a root-only `.tmp` that rsync would probably fail on (inference
    from its modes), hence the second. **It loses every ticket, comment and other change made since
    that backup**, and Vikunja is down meanwhile, so first find out what went. Do it before the next
    nightly backup (03:45 Chicago), which replaces `backup/` and the mirror with the state after the
    delete; later, only a NAS snapshot has the account. Do not start it near 03:45 either: no lock is
    taken against a backup. On d06:

    ```sh
    ~/scripts/d06/apps/ticketing/ticketing.sh down
    mv /mnt/docker/Ticketing/db /mnt/docker/Ticketing/db.replaced
    mv /mnt/docker/Ticketing/backup /mnt/docker/Ticketing/backup.replaced
    ~/scripts/d06/apps/ticketing/ticketing.sh restore
    ```

    `restore` copies the mirror to `backup/` and verifies it first. If that verify fails, the
    fallback is `backup.replaced`, the copy operator-delete verified: move the failed `backup/` away,
    move `backup.replaced` back to `backup`, create an empty `backup/SEED` (then `restore` takes that
    copy as it stands and does not read the mirror) and run `restore` again. Also untested.

    Then start it from the workstation by the normal deploy, `scripts/build_host.py d06 build --only
    apps --app ticketing --apply`, under `credentials.py exec` with `THEORG_REGISTRY_PULL_TOKEN` and
    the three `TICKETING_*_DEX_CLIENT_SECRET` names. Keep the two `.replaced` folders until the
    result is checked.
- Images: pulled with the `theorg-registry` read:package token, which the workstation hands over
  at use (build_host.py `pull_token_env`, as `TICKETING_REGISTRY_PULL_TOKEN`); see `ticketing.sh`.
- Data: `/mnt/docker/Ticketing/{db,mcp-data,backup,vector}`. `db` is the system of record.
- Backup (nightly, only on the host `vikunja.asyla.org` resolves to): theOrg's backup image writes
  one checked copy to `backup/`, `verify` re-checks it, and it is mirrored to
  `/mnt/nas/data1/docker/Ticketing/mirror`; history is the NAS's snapshots. `restore` puts the
  mirror back into `backup/` and runs theOrg's restore into an empty `db/`. When `backup/SEED`
  exists (a copy seeded there by the asyla hub's `seed_ticketing.py`), `restore` takes `backup/`
  as it stands instead, only if its `STATUS` starts with `OK`, never reads the NAS mirror, and
  removes `SEED` after theOrg's restore passes; the next backup then writes the mirror.
- Names (internal-access `hosts/d06`, LAN only, over `ticketing_net`): `vikunja.asyla.org` and
  `vikunja-mcp.asyla.org` (bearer-guarded).
- Images follow `latest` (`TICKETING_TAG` in `ticketing.sh`), which theOrg ticketing publishes from
  `main` and rebuilds weekly. `up` pulls only missing images, so it never moves to a new image by
  itself; a deploy does (`d06/host.toml` start: `pull up`), and the workstation's weekly agent
  (asyla hub `tools/redeploy_apps.py`) runs that deploy. Pin by hand with
  `TICKETING_TAG_OVERRIDE=<a theOrg main sha whose images are published>` in the call's environment,
  then `ticketing.sh backup update up verify`.
