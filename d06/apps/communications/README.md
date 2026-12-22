# communications (d06)

theOrg's web chat stack, moving from the Mac Mini: NATS (JetStream, WebSocket) with its Prometheus
exporter, chat-api with its PostgreSQL message store, the Vikunja webhook bridge (webhook-to-mq)
and the stack's vector. asyla deploys it here from theOrg communications `docker-compose.yml` and
`DEPLOY.md` at `beff7c55` (`beff7c55c9880facd23a1c289f667de5c1692795`, the #40 merge, 2026-11-09),
the commit the asyla hub backlog item "d06: deploy theOrg communications at beff7c55" names. The
images are pinned to a later build (below, Images and the tag pin).
theOrg's own deploy does not target d06.

- `compose.yml`: theOrg's file with asyla's changes listed at its top: images only (no `build:`),
  no cloudflared, `container_name` dropped except vector's (theOrg's `vector-http.toml` excludes
  `communications-vector-1` by name), the network named `communications_net` (internal-access
  `hosts/d06` joins it), data in bind mounts instead of named volumes, and only `127.0.0.1` ports
  but the mail relay's SMTP port, which is on d06's LAN address (below, Mail relay). With theOrg's
  `compose.docker-ro-proxy.yml` at 696e155 folded in: vector mounts no Docker socket and reads the
  Docker API through observability's `docker-ro-proxy-1` (below, Docker API through the read-only proxy).
- `communications.sh`: `up`, `down`, `restart`, `backup`, `restore`, `verify`, `update`, `pull`,
  `images`, `logs`, `relay-status`; switches combine (`backup update up verify`). `up` starts in
  DEPLOY.md's order: nats, nats-exporter, comms-postgres, chat-api, webhook-to-mq-vikunja, vector,
  then the mail relay last, waited for like the rest (asyla #1861). vector starts only
  when observability's networks `observability_observability-net` and `docker-ro` both exist;
  otherwise `up` warns (for `docker-ro`: deploy observability first) and the stack's logs and
  chronicle episodes are lost until it is started again. `import PATH`
  stands alone (C4: another host's backup into the mirror; below, Import), as does
  `image-id SERVICE` (the local id of the image compose.yml names for it; d05 lists the relay's and
  vector's).
  `relay-status` and `relay-arm` (the heal's wrapping token on stdin) are kept for the back-out
  only (below, Mail relay).
- `relay_holder.py`: runs on the workstation; puts the image id of the mail relay, or with
  `--service vector` of vector, on d05's list for its SPIFFE identity (below, Mail relay, and Vector
  by SPIFFE identity).
- `intake_mail_watch.py`, `intake-mail-watch.service` (a template), `intake-mail-watch.timer`: asyla's
  watch on the relay's rate limits for the dog-info page's code emails (below, Intake mail watch).
- `theorg-v2-root.crt`: step-ca's public root, which `up` places for the mail relay.
- `compose.no-ticketing.yml`: added by `up` only when ticketing's network is missing (below).
- `import_from_host.sh`: runs on the workstation; the Mini's final backup into d06's mirror (Import).
- `docker-credential-communications-env`: a read-only Docker credential helper (a copy of
  ticketing's) for the pulls.
- `theorg/`: theOrg's anonymous-refusal check, vendored unchanged (below).

## Names and ports

- Compose project `communications`, so containers are `communications-<service>-1`. Network
  `communications_net`; vector is also on `observability_observability-net` (where it pushed to
  `loki:3100`, plain HTTP, before theOrg #1892; it now pushes to `https://loki.asyla.org`, below,
  Vector by SPIFFE identity), and on `docker-ro` (internal, made by observability), where it reaches
  the Docker API at `tcp://docker-ro-proxy-1:2375` (`DOCKER_HOST`). It mounts no Docker socket.
  Chronicle episodes go to `10.0.0.150:6000` (memory-system, off the host).
- webhook-to-mq-vikunja alone also joins ticketing's network (`ticketing_net`, external: ticketing's
  compose owns it, nothing here creates it; `COMMS_TICKETING_NET` names another for a lab), with the
  alias `webhook-to-mq-vikunja`, so Vikunja posts to `http://webhook-to-mq-vikunja:9092/webhook/vikunja`.
  nats, chat-api and the store stay off it. When `ticketing_net` does not exist, `up` warns and
  starts webhook-to-mq on `communications_net` only (`compose.no-ticketing.yml`, compose's
  `!override`); start ticketing, then run `up` again to put it on both.
- Published on `127.0.0.1` only: chat-api `9098`, nats monitoring `8222` (no auth: `verify` and the
  exporter), the exporter `7777`. Not published: nats `4222`, NATS over WebSocket `8080`,
  webhook-to-mq `9092`. The mail relay: `10.0.0.65:2587` and `127.0.0.1:9116` (below). d06 already used 3456, 9090, 9091, 9093, 9099, 9107, 9111, 9598, 80 and
  443 (`ss`, 2026-11-10); none of these collide.
- Names (internal-access `hosts/d06`, later, each with the operator's approval):
  `theorg.asyla.org` -> `chat-api:9098`; `nats.asyla.org` -> `nats:8080` only after `verify`'s
  anonymous check passes on d06.

## Images and the tag pin

`gitea.asyla.org/theorg/communications-{nats,chat-api,webhook-to-mq,backup}`, all at one tag
(vector has its own, below):
`COMMS_TAG` in `communications.sh`, the UTC time of theOrg communications' build, `YYYYMMDDhhmmss`
(asyla #2466). theOrg's Renovate opens the merge request that moves it, together with the pins of
vector and the mail relay (below, Mail relay, A new pin). Merge it within 7 days of the build, and
d04's nightly pruner keeps the build while master pins it
([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept));
the build before it stays only while it is pinned somewhere on master or under 7 days old. Deploy it
the same day: once d06 has the new
script, `backup` needs the new backup image, and the nightly run has no pull token to get it.
Unlike ticketing this does not follow `latest`. Pin another by hand with
`COMMS_TAG_OVERRIDE=<a published theOrg tag>` in the call's environment, then `communications.sh backup update up verify`. Third-party images are pinned:
`natsio/prometheus-nats-exporter:0.20.2` by version, and `postgres:16-bookworm` by the digest of
its multi-arch index (16.15, read with `docker buildx imagetools inspect` on 2026-11-10; to move
it, read the index digest the same way and change `compose.yml`).

vector is pinned by digest in `compose.yml`, as the mail relay is, not by a tag in
`communications.sh` (theOrg #1892; below, Vector by SPIFFE identity):
`communications-vector-spiffe`, by its date-time tag and digest, whose vector reads the Docker API through the read-only proxy (asyla #1844) and gets its
Loki password by its SPIFFE identity. Since `4e83164e` its entrypoint requires `LOKI_ADDRESS` and
refuses a password with `"`, `\` or a control character; asyla sets the first, and its passwords are
URL-safe. Never one before 696e155 behind the proxy: Vector 0.40 never reopened its events stream
after the proxy restarted. `COMMS_VECTOR_TAG` and its override are gone. d04 keeps the pin by digest
by itself ([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept)).

Pulls never log in and never write a credential: they run under a throwaway `DOCKER_CONFIG` whose
`config.json` names only the helper beside the script, which hands Docker the `theorg-registry`
read:package token from the process environment. The workstation sends it at use (build_host.py
`pull_token_env` `THEORG_REGISTRY_PULL_TOKEN`, here as `COMMUNICATIONS_REGISTRY_PULL_TOKEN`). `up`
pulls only missing images, so it never moves to a new image by itself; a deploy (`d06/host.toml`
start: `pull up`) or `update` does.

## Secrets

No secret is in any file asyla writes, here or on the host (asyla SEC-5, SEC-7; d06 keeps no
secret on disk, the operator's rule of 2026-10-18). The workstation resolves six values from
OpenBao at deploy and sends them over SSH stdin into the process environment only (build_host.py
`start_env`); `up` and `restart` refuse before anything is stopped unless each is present, and
never print one.

The caveat: the values reach the containers as environment, and dockerd keeps each container's
environment at rest in `/var/lib/docker/containers/<id>/config.v2.json` (root, 0600), as it does
for ticketing's Dex values. That file is Docker's, not one asyla writes.

| Environment name | OpenBao record (KV v2) |
| --- | --- |
| `COMMS_POSTGRES_PASSWORD` | `v2/communications/postgres` `password` |
| `COMMS_NATS_WEBHOOK_MQ_USERNAME` | `v2/communications/nats-webhook-mq` `username` |
| `COMMS_NATS_WEBHOOK_MQ_PASSWORD` | `v2/communications/nats-webhook-mq` `password` |
| `COMMS_CHAT_API_TOKEN` | `v2/communications/chat-api-token` `value` |
| `COMMS_VIKUNJA_WEBHOOK_SECRET` | `v2/communications/vikunja-webhook-secret` `value` |
| `COMMS_CHAT_OIDC_CLIENT_SECRET` | `v2/identity-platform/keycloak-client-theorg-chat` `client_secret` |

The last is Keycloak client `theorg-chat`'s secret (identity-platform `scripts/keycloak_realm.py`
TOOLS writes it), for chat-api's sign-in through Keycloak (`CHAT_OIDC_*` in `compose.yml`; theOrg
communications DEPLOY.md "Chat sign-in through Keycloak and the Home page"). Browsers without a
session are sent to `/auth/login`, then `https://id.asyla.org/realms/theorg`; people outside the
group `front-door` are refused; the Home page is `/home`. The bearer token and the `/login` form
stay for scripts and Staff. `verify` fails unless `/health` reports `"oidc": "on"` and, from
inside chat-api, `https://id.asyla.org/realms/theorg/.well-known/openid-configuration` answers
over verified TLS with that `issuer` exactly (`CHAT_OIDC_ISSUER_URL` in `communications.sh`, kept
equal to `compose.yml`'s `CHAT_OIDC_ISSUER`; the test checks they agree). To turn it off, remove
the `CHAT_OIDC_ISSUER` line and verify's two sign-in checks, then `up`.

The names go in the asyla hub's `data/components.toml` `[credentials.stored]` (the hub repo, not
this one). `backup` and `restore` need only `COMMS_POSTGRES_PASSWORD`, and take it from the
running comms-postgres container when the environment has none: build_host.py's restore phase and
host-maintenance's nightly `backup` send no start values. `docker inspect`'s template matches that
one key (`POSTGRES_PASSWORD`) and emits nothing else; the value stays in the script's process and
reaches theOrg's backup image by name only. The docker group can read it there already (the
caveat above), so nothing new is exposed. With no running comms-postgres they refuse.

## NATS users

theOrg's broker reads its users from `/etc/nats/runtime/users.conf`. On the Mini theOrg's
bootstrap writes the passwords into that file; here it would be a secret file on d06, which asyla
SEC-7 does not allow. So `communications.sh` writes `users.conf` (into
`/mnt/docker/Communications/nats-runtime`, atomically) with user names and references only:

```
{ user: "webhook-mq", password: $NATS_PW_0 }
```

one line per user (theOrg's `nats-entrypoint.sh` `has_users` needs `user` and `password` on the
same line, and replaces a file with no such line by its refuse-all placeholder), and a compose override, generated per run in a temp directory and removed at exit, that names
`NATS_PW_<i>` in nats's environment (names only). Each value is the password pre-quoted as a NATS
string: `"` + the value with `\` doubled and `"` escaped + `"` (theOrg's `_esc`). Unquoted, nats
parses an environment value as config, so a value such as `-abc` stops nats from starting. The
users are `webhook-mq` (chat-api's and webhook-to-mq's principal) first, then each
`COMMS_MQ_USER_<X>_USERNAME`/`_PASSWORD` pair in the environment, sorted; a half pair, an empty
value, a repeated name or a control character is refused, and so is a run with no user (nats would
run open after a reload). Also refused, before `up` or `restart` stops or recreates anything: a `#`
or `/` in a user name (theOrg's `nats-entrypoint.sh` cuts each line at `#` and `//` before it
looks for users), and a webhook-mq user name or password with a character outside `A-Z a-z 0-9 _ -`
(chat-api percent-encodes both into its NATS URL and nats-py does not decode them, theOrg
`1d961052`; the vault's value is `token_urlsafe`). When `users.conf` changes while nats runs, nats is recreated: a reload
re-reads the file but not the environment that holds the passwords.

The workers' pairs are optional at deploy (`start_env_optional`), so a pair left out would drop that
worker's login without a word. `up` and `restart` therefore refuse, before any switch of the call
runs (a `pull` before them too), when `users.conf` names a worker with no pair in the environment.
The message names the variables, made from the user name: `staff-qa-1` gives
`COMMS_MQ_USER_STAFF_QA_1_USERNAME` and `_PASSWORD`. To drop a worker on purpose, delete its line
from `/mnt/docker/Communications/nats-runtime/users.conf` first, then start. With only `webhook-mq`
in the file, or no file (a first start), nothing is refused.

The design was proven in a Docker lab before it was written (session notes, 2026-11-10): "20/20
PASS, nats 2.10.29, built from beff7c55 Dockerfile.nats ... entrypoint has_users accepts references
(no placeholder); anonymous refused on 4222 and ws 8080; right password accepted, wrong refused,
on both; edge values (leading digits, `10k`, quotes/backslash/#/ //, leading `-`) accepted; reload
advances config_load_time and keeps auth; env unset -> nats refuses to start (fail closed)."

## Data, backup and restore

- Data: `/mnt/docker/Communications/{nats-data,nats-runtime,pg-data,webhook-buffer,vector,backup}`.
  `pg-data` (the message store) is the system of record; NATS streams are transport.
- `backup` runs only on the host `theorg.asyla.org` resolves to (ticketing.sh's rule): before the
  cutover that name reaches the Mini, and a d06 copy would overwrite the live chat's mirror. It
  runs theOrg's backup image (`backup`, then `verify`, which includes a scratch restore) into
  `backup/`, then mirrors it to `/mnt/nas/data1/docker/Communications/mirror`; history is the NAS's
  snapshots. `.lock` and the `.work/` of a running backup are left out.
- Why there is a stage: the backup image runs as uid 999 and keeps `backup/` at `999:999` mode
  `0700` with `0600` files (DEPLOY.md), so d06's `docker` user cannot read it. `backup` copies it
  with `sudo -n rsync` to `/mnt/docker/Communications/mirror-stage`, chowns that copy to the
  calling user (modes kept, owner-only), checks its `STATUS` starts with `OK`, and mirrors the
  stage. `restore` inverts it: mirror -> stage -> `backup/` (chowned back to `999:999`, `0700`).
- `restore` refuses when `pg-data` holds data (build_host.py reads that refusal as "data
  present" on a re-run); a `pg-data` this user cannot list belongs to an initialised
  comms-postgres, so it counts as holding data. It starts comms-postgres (on a rebuilt host, on the
  empty `pg-data`), stops chat-api, runs theOrg's restore, which verifies the copy first, and
  starts chat-api again if it was running; then run `verify`.
- `RESTORE_FORCE=1 communications.sh restore` replaces the live database of a running stack (C4:
  the Mini's final copy, put into the mirror). theOrg's restore refuses while another session is
  connected and keeps the database it replaced in `backup/.pre-restore-<UTC time>/` (DEPLOY.md,
  Undo a restore). Those safety copies stay on d06: no copy here carries them to the mirror or
  deletes them, so prune each by hand once its restore is accepted
  (`sudo rm -rf /mnt/docker/Communications/backup/.pre-restore-<time>`).
- A `backup` killed between its `sudo -n rsync` and its `chown` leaves `mirror-stage` owned by
  999. The next `backup` takes it back itself, and `restore` takes it back before it copies the
  mirror in, so nothing needs doing by hand.
- `d06/host.toml` sets `restore = false` for now: there is no data on d06 before the cutover, and
  no nightly backup schedule yet.

### Import

`communications.sh import PATH` puts another host's backup (C4: the Mini's final one) into the
mirror, where `restore` reads it. `PATH`, on d06, is a tar of, or a directory holding, the four
files of theOrg's backup: `STATUS`, `comms.dump`, `tables.tsv`, `manifest.sha256`. It copies them
owner-only into a work directory under `/mnt/docker/Communications/import/` (removed at exit),
checks them as theOrg's restore will (`STATUS` starts `OK `; the manifest lists exactly `comms.dump`
and `tables.tsv`, each with a matching sha256; `tables.tsv` names `public.messages`, whose row count
it prints), and mirrors them with backup_lib's `do_rsync_mirror_backup`, so `.backup-status` reads
`IN PROGRESS` until the copy is whole. It refuses a mirror that already holds anything unless
`IMPORT_FORCE=1` (the NAS snapshots keep the one replaced). It needs no start value and no
container, and it never restores: that is `RESTORE_FORCE=1 ... restore`, its own approval.

`import_from_host.sh MINI_PATH` runs on the workstation: `ssh 10.0.0.150` (as this user) packs the
four files in `MINI_PATH` as a tar, piped through the workstation's memory into `ssh docker@d06`,
which writes `/mnt/docker/Communications/import/mini-<UTC time>.tar` under umask 077; then it runs
`import` on d06 and removes the tar (kept for a retry when import fails). `IMPORT_FORCE=1` is
passed on. `import_from_host.sh --volume NAME` reads the four files from the named Docker volume
`NAME` on the Mini instead (exactly one of the two modes): on Docker Desktop a volume has no host
path the Mac user can read, so the Mini runs `docker run --rm -v NAME:/b:ro IMAGE tar -C /b -cf -
...`, a throwaway read-only mount (`IMAGE` is `IMPORT_TAR_IMAGE`, default `alpine:3.20`). In
`MINI_PATH` mode no container runs, so the Mini's ssh user must be able to read the four files.
`MINI_SSH`, `D06_SSH`, `D06_IMPORT_DIR` and `D06_SCRIPT` name others for a lab.

C4 steps 3-4 (each its own approval; theOrg's final `backup.yml` on the Mini writes the volume
`communications-final-backup` in step 2):

```sh
cd ~/local/asyla/projects/asyla-hosts && d06/apps/communications/import_from_host.sh --volume communications-final-backup
cd ~/local/asyla && ssh docker@d06 'RESTORE_FORCE=1 ~/scripts/d06/apps/communications/communications.sh restore'
```

Step 3 checks: import prints the manifest OK and `public.messages` N rows, and the mirror's
`.backup-status` reads `OK`. Step 4 takes the password from the running comms-postgres (no start
values); then `verify`.

## Verify

DEPLOY.md, After a restore, checks 1-4, each fatal: chat-api `/health` 200 on `127.0.0.1:9098`
(waits up to `COMMS_WAIT_S`, 180 s); `python /app/chat_smoke.py` inside chat-api; nats `/healthz`
ok on `127.0.0.1:8222`; an anonymous client refused on 4222 and 8080; webhook-to-mq-vikunja
`/health` 200 from inside its container. `theorg.asyla.org` is not checked: until the cutover it
reaches the Mini.

The anonymous check is theOrg's `scripts/check_nats_refuses_anonymous.sh` and
`scripts/nats_auth_probe.py`, vendored byte-identical from `beff7c55` into `theorg/` (git blobs
`e3ac2097` and `0d783ae0`; compare with `git hash-object` against
`git rev-parse beff7c55:scripts/<file>` in theOrg communications). It runs with
`NATS_CONTAINER=communications-nats-1` and the chat-api image at `COMMS_TAG` as the probe image,
from inside `communications_net`. Update them only by copying a later theOrg commit's files whole.

vector's check comes before the relay's (theOrg #1892; below, Vector by SPIFFE identity). Absent
warns. Otherwise it waits up to `COMMS_VECTOR_WAIT_S` (90 s) for vector to be running and healthy
(its health check reads Vector's own metrics, which serve only once SecretSpec got the password and
started Vector), then checks that it runs compose.yml's image and that its log since this start
has no line of `spiffe-entrypoint.sh`'s die (`vector-spiffe: `) or of `vector-entrypoint.sh`'s
refusals (`vector-entrypoint: LOKI_TLS` or `vector-entrypoint: LOKI_PUSH_PASSWORD`). Each of these
is fatal. It reads the container's State and image reference only, never the rest of its Config
(which holds its environment).

The mail relay's check (below) is the last one (asyla #1861). Absent warns. `waiting` or `armed`,
the wrapped mode's states, are fatal: the relay runs an image or settings from before its SPIFFE
identity. Otherwise it waits for the relay to be healthy, then checks that it runs compose.yml's
image, that `mail_relay_openbao_login_current{mode="spiffe"}` is 1 on `127.0.0.1:9116/metrics`,
and that theOrg's `smoke.py probe` passes. Each of these is fatal.

## Mail relay (asyla #657, #1861)

theOrg's SMTP submission relay, `mail-relay.asyla.org:2587` (STARTTLS and AUTH required), for
d05's Keycloak and later callers. Written from theOrg communications DEPLOY.md "Mail relay on d06"
at `aa1af97a` (theOrg #1097, design v3). Since asyla #1861 it signs in to OpenBao by its SPIFFE
identity, from DEPLOY.md "Mail relay by SPIFFE identity" and `compose.mail-relay-spiffe.yml` at
`6ff1842a` (theOrg #1124), folded into `compose.yml`.

- **Image**: pinned by date-time tag and digest in `compose.yml`,
  `gitea.asyla.org/theorg/communications-mail-relay` (JWT-SVID logins, theOrg #2291, asyla #2353),
  separate from `COMMS_TAG`, the chat images' tag. Not a tag alone and no override:
  SPIRE gives the relay its identity only for the image ids d05 lists, so an image that moved by
  itself would lose it. The pull uses the same pull token.
- **Ports**: `10.0.0.65:2587` (d06's LAN address only) and `127.0.0.1:9116` (`/metrics`,
  `/healthz`). Its own bridge network `communications_mail_relay` (egress only: step-ca, OpenBao,
  Gmail), off nats and the message store. The container is `communications-mail-relay-1`; the
  scripts find it by its compose labels (project `communications`, service `mail-relay`).
- **Identity**: `OPENBAO_IDENTITY=spiffe` and `OPENBAO_SPIFFE_ROLE=spiffe-communications-mail-relay`
  (secrets-vault `policies/spiffe.toml`). Its policy `communications-d06-mail-relay` has the same
  three records as the token role `communications-d06`. The relay asks d06's SPIRE agent for a
  JWT-SVID over the socket in the volume `workload-identity-agent-socket`, mounted read-only at
  `/run/spire/agent/public`. The volume is external and belongs to the app
  `workload-identity-agent`; `up` makes it, empty, only when it is absent. There is no
  `OPENBAO_BROKER_PORT`, no `MAIL_RELAY_TOKEN_ROLE` and no wrapped token. The relay logs in by
  itself after a restart or a d06 reboot, renews its login, and logs in again before 24 h.
  `/healthz` turns 503 after 15 minutes without a current login, so the monitor's
  ContainerUnhealthy reports it.
- **No secret here**: no token in the environment or compose, no TLS or key mount. Its environment
  is DEPLOY.md's table (`MAIL_RELAY_TLS=stepca`, the identity settings above, the root pin, and
  theOrg's defaults spelled out). It makes its own 24 h leaf from step-ca with the key in memory,
  and reads its records with its own login.
- **Root pin**: `theorg-v2-root.crt` is internal-access `hosts/d03/upstream-ca/theorg-v2-root.pem`
  (1c4446c), byte-identical to d05's copy. `up` and `restart` check it against `CA_FINGERPRINT`
  before anything is started or stopped, place it at `/mnt/docker/Communications/mail-relay-ca/root_ca.crt`
  (0644, atomic) and check the placed copy; the relay mounts that one file read-only and checks it
  again against `MAIL_RELAY_STEPCA_ROOT_SHA256` (the same SHA-256 in lower-case hex) before it
  starts. A root rotation re-pins d05 and d06 together: the file, `CA_FINGERPRINT` and the
  compose pin in one commit (the test asserts they agree), then `up`, which recreates the relay.
- **d05's image list**: SPIRE gives the identity to the container of compose project
  `communications`, service `mail-relay`, only while it runs an image whose id d05's
  `hostid/image-digests.json` lists for it (d05 `workload-identity` README, Holders).
  `relay_holder.py` puts the id there.
- **The deploy is `relay_holder.py deploy`**, not a plain `build_host.py` run, whenever the relay's
  pin changes (and for the first move): a relay on an image d05 does not list gets no identity, and
  mail stops until `add`. When vector's pin moves too, it is step 2 of three (A new pin, below).
  `deploy` runs `add`, then `build_host.py d06 build --only apps --app
  communications --apply` with the same environment, then `only` (which first wants `verify` to
  print `mail-relay healthy, signed in by its SPIFFE identity`; its exit 0 alone is not enough).
  The names are host.toml's `pull_token_env` and `start_env`. Add a `start_env_optional` pair (a Staff
  worker's NATS user) only once its OpenBao record exists: `credentials.py exec` refuses a name whose
  record is missing, and none of the four existed on 2026-12-05 (asyla #1861). `--dry-run` prints the
  plan and contacts nothing:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN \
      COMMS_POSTGRES_PASSWORD COMMS_NATS_WEBHOOK_MQ_USERNAME COMMS_NATS_WEBHOOK_MQ_PASSWORD \
      COMMS_CHAT_API_TOKEN COMMS_VIKUNJA_WEBHOOK_SECRET COMMS_CHAT_OIDC_CLIENT_SECRET \
      -- \
      python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py deploy
  ```

  A failed `add` builds nothing. A failed build stops before `only`: d05 then accepts both images,
  the old one and the new one, so either runs. `add` and `only` stay for a step-by-step run
  (`relay_holder.py add`, the build, `relay_holder.py only`; the script's docstring has the
  commands).
- **First move, a restart check** (theOrg communications DEPLOY.md, "Mail relay by SPIFFE
  identity", step 4): after the deploy, `docker restart communications-mail-relay-1` once, then
  check again, with no heal run in between: the gauge
  `mail_relay_openbao_login_current{mode="spiffe"}` is 1 (`curl -s 127.0.0.1:9116/metrics`), the
  relay's log since the restart has `OpenBao login as role spiffe-communications-mail-relay`, and
  `communications.sh verify` passes its probe. This proves the relay signs in again by itself.
- **`up` waits for the relay**: `up` (and so a deploy or `restart`) exits 1 when the relay does not
  turn healthy in time (no SPIRE agent on d06, d05 or OpenBao down, its image not on d05's list),
  while the rest of the stack runs; the relay keeps trying by itself.
- **A new pin**: theOrg's Renovate opens one merge request that moves `COMMS_TAG` and both pins in
  `compose.yml`, the mail relay's and vector's; a person or session merges it. The tag is the build's UTC time, so
  what is new is theOrg communications' `main` between the two times. The weekly rebuild has no new
  commits, only newer base images. d04 keeps the images in Gitea by
  itself ([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept)).
  Deploy the same day: from the 02:30 scripts update until the deploy, the 03:45 backup fails. Once
  d06 has the merged scripts (`build_host.py d06 build --only bootstrap --apply`):

  1. Put vector's new image on d05's list:

     ```bash
     cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \
         python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py --service vector add
     ```

  2. Run `relay_holder.py deploy`, the full command above: the relay's `add`, the whole app, `only`.
  3. Take vector's old image off the list:

     ```bash
     cd ~/local/asyla && python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py --service vector only
     ```

  Step 1 comes first because `deploy` recreates vector too: on an image d05 does not list, vector gets
  no identity.
- **The heal leaves it alone**: host-maintenance `runner/heal.py` arms the relay only when
  `relay-status` says `waiting`, and a relay on its SPIFFE identity never logs that wait. The heal's
  relay branch is kept for the back-out.
- **Deploy right after the merge**: communications is not updated by host-maintenance, but the
  02:30 scripts update moves `compose.yml`, and the nightly backup's `pull_missing` needs every
  image it names on d06. So deploy right after the merge, before 02:30, or that night's backup fails.
- **`relay-status`** and **`relay-arm`** are the wrapped mode's, kept for the back-out only.
  `relay-status` prints one word: `absent`, `waiting` (running, and its log since this start holds
  `wrapped token spent: waiting for the token broker` with no `listening on 2587` after it),
  `armed`, `running`, `stopped` or `restarting`. `relay-arm` hands the heal's single-use wrapping
  token, on ssh's stdin, to `/app/arm.py` in the relay as uid 10002.
- **Verify**: `docker exec communications-mail-relay-1 python3 /app/smoke.py probe --tls-name mail-relay.asyla.org`
  (what `verify` runs when it is healthy), and `curl -s 127.0.0.1:9116/metrics | grep mail_relay_`.
  The probe logs in only as a random wrong user, never as Keycloak, and no separate Keycloak mail
  probe exists. So for a repin, read Keycloak's side from the relay's metrics before and after the
  deploy (asyla #2353): the `clients/keycloak` series of `mail_relay_secret_present` stays 1, and
  `mail_relay_messages_total{caller="keycloak",result="auth_failed"}` does not rise (counters
  restart with the container). As a general check, `mail_relay_upstream_login_ok` stays 1; it has
  no labels and tracks the relay's own login to its upstream (Gmail), not Keycloak's.
  `mail_relay_jwt_bundle_fetches_total{result="ok"}` rising, with `result="failed"` at 0, shows the
  relay reads d05's JWT bundle through d06's agent. That concerns the callers that log in by
  SPIFFE (JWT-SVID), such as breeding-research-intake (theOrg #2291), not Keycloak, which logs in
  with a password. A Keycloak test mail sends real mail: only with the operator's yes.
- **Back out**: in one deploy, put back the old compose block (`COMMS_RELAY_TAG`
  `aa1af97aba037256eb10b0de16bd5b91bcab870e`, `OPENBAO_BROKER_PORT=9117`,
  `MAIL_RELAY_TOKEN_ROLE` set to the role `communications-d06`, no SPIFFE settings and no socket volume) and
  `communications.sh` as it was: a `git revert` of asyla #1861's change. The next hourly heal then
  arms the relay, so mail can be down for up to an hour. Never move only the image back: an older
  image does not know `OPENBAO_IDENTITY`.
- **The Mini**: theOrg's Mini relay keeps running until theOrg retires it, after d05's Keycloak
  sends through d06 (#1097 step 7). The `mail-relay.asyla.org` CNAME to d06 is set through the
  Pi-hole pipeline.

### Intake mail watch (asyla #2380)

The dog-info page (d03 breeding-research, caller `breeding-research-intake`) sends its sign-in codes
through this relay. When the relay refuses one for a rate limit, that person gets no code.
`intake_mail_watch.py` watches for that from the relay's own metrics and writes
`/mnt/docker/IntakeMailWatch/status.json`. host-maintenance's monitor reads that file (`[[status]]
intake-mail-watch` in its `config/maintenance.toml`, stale after 20 minutes) and makes a ticket of each
problem. Every problem is a `warn`, never mail: a refusal is a work item, not an action needed now. The
page's own refusals are d03's dsf-intake watch (d03 breeding-research README).

Each run GETs `http://127.0.0.1:9116/metrics` (loopback only, 5 s timeout). It keeps only this caller's
`mail_relay_messages_total` and `mail_relay_messages_created` series, per `result`, as a reading in
`/mnt/docker/IntakeMailWatch/state.json`. It keeps 60 minutes of readings, and writes both files
atomically. The counts in the status file are each result's growth over those readings.

- The relay's metrics are in its own registry (theOrg communications `mail-relay/relay.py`, `Metrics`),
  so there is no `process_start_time`. The `_created` series marks a restart.
- A counter reset is a value that went down, or a changed `_created`. It never counts as a negative
  increase. Every series starts again at 0, so the new value is what the relay counted since its
  restart. From then on, that reading is the baseline.
- The first reading, or the first after a gap longer than the window, is a baseline only.

| Problem | When | Why |
| --- | --- | --- |
| `rate-limited` | `result="rate_limited"` grew in the window | a code email was not sent. The relay counts both of its limits under this result: the caller's (20 an hour, 100 a day) and one recipient's (3 an hour, 5 a day), theOrg `mail-relay-clients.toml` |
| `metrics-unreadable` | the GET failed: refused, timed out, not 200, or over 4 MiB | nothing is counted for that run. The kept readings still count |
| `no-series` | the metrics were read, but this caller has no `_total` series | the relay creates every caller it knows at start, at 0, before any message (`Metrics.__init__`; theOrg's `tests/test_mail_relay.py` asserts it). So a missing series is never normal: the running relay does not know the caller, or the metric was renamed |

No address and no message content leave the script: the relay's metrics carry neither, and the script
keeps only this caller's counts per result. A result label is kept only when it is a plain lower-case word.

- `intake_mail_watch.py run` reads and writes the files. It is safe to run by hand at any time.
  `--window MIN`, `--status FILE`, `--state FILE` and `--url URL` change the defaults.
- `intake_mail_watch.py status` shows the timer and the last file. It changes nothing.
- `intake_mail_watch.py install` installs and starts `intake-mail-watch.timer` (every 5 minutes, and 2
  minutes after boot) and its service. The service is a template; install fills in the user and this
  script's path. Install writes a unit only when it differs, reloads systemd only then, and then runs
  `enable --now`. Run it as the user docker, from `~/scripts/d06/apps/communications/`, once the
  operator has approved the schedule for d06. It refuses to run as root, or on any host but d06. The
  02:30 scripts update copies the script and the unit templates; it installs nothing. A changed script
  takes effect at the next run; a changed unit needs `install` again.
- `intake_mail_watch.py remove` stops the timer and removes both units. It has the same refusals.

Offline test: `scripts/tests/test_intake_mail_watch.py`.

## Docker API through the read-only proxy (asyla #1844)

vector reads the Docker API through observability's `docker-ro-proxy-1` on `docker-ro`, not the
socket (theOrg #1824; theOrg communications `DEPLOY.md` at 696e155, "Volumes"). Its label
`socket-proxy.allow.get` lets it GET `/containers/json`, `/containers/<id>/json`,
`/containers/<id>/logs` and `/events`, and nothing else. It starts only once `GET /containers/json`
answers through the proxy, logging "waiting for the Docker API" until then. It is not scraped, so
that wait shows only in its log and as missing Loki lines (`forwarder="vector-communications"`).
What the proxy is, why, its limits, the checks (`docker_ro_check.sh`) and the rollout are in the
observability README:
[Docker socket behind a read-only proxy](../observability/README.md#docker-socket-behind-a-read-only-proxy-asyla-1844).

Deploy observability first: it makes `docker-ro` and starts the proxy. Without them, `up` starts
the rest and warns that vector did not start. The deploy command is in the observability README's
[Rollout](../observability/README.md#rollout).

Back out: [Back out (asyla #1844)](../observability/README.md#back-out-asyla-1844), communications
before observability. Its commits carry `asyla #1844, communications`; after the revert vector
mounts the socket again at `COMMS_TAG`. Back out theOrg #1892 (below) first.

## Vector by SPIFFE identity (theOrg #1892)

vector pushes the stack's logs to Loki through observability's authenticated gateway,
`https://loki.asyla.org` (d06's Caddy, Let's Encrypt, in front of `loki-gateway`), as the account
`vector-communications` (observability `loki-clients.toml`), instead of to `loki:3100` in plain HTTP
with no account. Its password is read at each start from OpenBao by its SPIFFE identity
`spiffe://theorg.asyla.org/d06/communications/vector` (role `spiffe-communications-vector`, d05's
`hostid/spiffe-roles.json`): theOrg communications' `communications-vector-spiffe` image runs
`spiffe-entrypoint.sh`, which fetches a JWT-SVID from d06's SPIRE agent over the socket in the
external volume `workload-identity-agent-socket` (read-only), and SecretSpec, which logs in, reads
profile `d06`'s record (`hubs/asyla/own/loki-clients/vector-communications`) and starts Vector with
the password in Vector's process environment only. No token or password is in `compose.yml`, the
deploy or `docker inspect`; `spiffe-entrypoint.sh` refuses to start when the container's
environment has `LOKI_PUSH_PASSWORD`. A failure exits and the restart policy tries again, so it
signs in by itself after any restart or reboot. `compose.yml` folds in theOrg's
`compose.vector-spiffe.yml` and `compose.vector-spiffe-docker-ro.yml` at `4e83164e` (environment:
`LOKI_ADDRESS=loki.asyla.org:443`, `LOKI_TLS=system`, `OPENBAO_ADDR=https://vault.asyla.org`,
`OPENBAO_SPIFFE_ROLE`, `VECTOR_SECRETSPEC_PROFILE=d06`; `init: true`; no `OPENBAO_CACERT`, as
`vault.asyla.org` is Let's Encrypt's).

SPIRE gives that identity only to the container of project `communications`, service `vector`, on
d06, while it runs an image whose id d05's `hostid/image-digests.json` lists for it. So the image is
pinned by digest, and a new pin is a change of `compose.yml` and of d05's list (d04 keeps the
image in Gitea by itself). Renovate moves this pin and the mail relay's together: deploy those with the
three steps under Mail relay, A new pin. When vector's pin moves alone, deploy with
`relay_holder.py --service vector deploy` (its docstring has the steps and the names), not a plain
`build_host.py` run:

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN \
    COMMS_POSTGRES_PASSWORD COMMS_NATS_WEBHOOK_MQ_USERNAME COMMS_NATS_WEBHOOK_MQ_PASSWORD \
    COMMS_CHAT_API_TOKEN COMMS_VIKUNJA_WEBHOOK_SECRET COMMS_CHAT_OIDC_CLIENT_SECRET \
    -- \
    python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py --service vector deploy
```

What must exist before the first move:

- the Loki account `vector-communications` on observability's gateway, with its record in OpenBao
  (asyla-hosts MR !25, deployed);
- d05's holder table with `d06/communications/vector` and its role, and SPIRE's entry for it read
  back (asyla-hosts MR !26, deployed);
- the pinned image kept in Gitea, with nothing to do: d04 keeps every build that master pins;
- master's scripts on d05 and d06;
- from d06, a container on `communications_net` that resolves `loki.asyla.org`, reaches d06's Caddy
  on 443 and reaches `vault.asyla.org`.

Then `relay_holder.py --service vector deploy` (above) puts the image id on d05's list, deploys, and
waits for `verify`'s vector check (above, Verify).

Back out: revert this change's merge request and redeploy: `build_host.py d06 build --only apps
--app communications --apply` under the same `credentials.py exec` names (the reverted
`relay_holder.py` has no `--service`). The image before it, `communications-vector` at 696e155 (`COMMS_VECTOR_TAG` again after the revert), is
pullable only while master pins it or it is under 7 days old; vector then pushes to `loki:3100` again. d05's list entry for
vector can stay: nothing else runs as that holder.

## Lab

`COMMS_REGISTRY_OVERRIDE` names locally built images under another prefix and
`COMMS_OBSERVABILITY_NET` another network; the deploy sets neither. There is no hostname bypass:
a lab maps `theorg.asyla.org` to its own address (`--add-host`).

The lab (`lab/communications_lab.sh`) is not updated for the read-only proxy. It still mounts the
Docker socket and makes no `docker-ro` and no proxy, so its vector does not start (`up` warns).

## Not yet true

- asyla cannot read the four `v2/communications/*` records: hub asyla's policy in theOrg
  secrets-vault (`policies/hub-asyla-d06.hcl`, at c214d21) grants none of them. theOrg's item
  `backlog/open/2026-11-09-secrets-vault-secrets-vault-hub-asyla-reads-communications-four-records-an.md`
  (theOrg `f263c2bf`) asks for it. Until it lands nothing here is deployed.
- The mail relay is written (above) but not yet deployed or armed on d06, the CNAME is not set,
  and d05's Keycloak does not send through it (asyla #657, a later d05 change).
- No mq-users: the Staff workers' NATS users (`COMMS_MQ_USER_<X>_USERNAME`/`_PASSWORD`, to be
  `start_env_optional`) wait for theOrg to name the principals (one exact vault path each).
- The C4 cutover: the names (`theorg.asyla.org` and `nats.asyla.org` CNAMEs, the off-LAN tunnel
  on d06), Vikunja's webhook target moved to d06's webhook-to-mq (reachable over `ticketing_net`
  once deployed; Vikunja's setting is theOrg's), Staff's `NATS_URL=wss://nats.asyla.org`, the Mini's
  final message-store copy put into the mirror (Import), `restore = true`, and a nightly backup schedule.
