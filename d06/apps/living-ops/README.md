# living-ops (d06)

theOrg's Living Ops: a collector that reads Prometheus through Grafana, and theOrg's open tickets
from Vikunja, by its SPIFFE identity and writes `data.json` every 60 s, the one-shot `hub-data` copy
of the hub's files it reads its structure from, `oauth2-proxy`, which reads its two secrets from
OpenBao by its own SPIFFE identity and answers the edge's sign-in check, and a TLS edge (`web`, nginx) that serves the page and that
file to people signed in through Keycloak. asyla deploys it here from theOrg living-ops
`docker-compose.yml`, `DEPLOY.md`, `scripts/deploy.sh` and `scripts/smoke.sh` at `ce23f5ed`
(`ce23f5edf125dc85534030e5396cf846a7911f00`, living-ops PR #40's merge: the Load view),
for asyla #1948, #2192, #2209 and #2238 (theOrg's hand-offs, theOrg #1947, #1635, #1638 and #2171).
From `6aac4bce` (tag `20270101183736`), the pin before it, that commit changes the page and the collector
(below, The Load view). Those four files, nginx's config and
`oauth2-proxy/` are unchanged, so nothing but the pins moves here. theOrg's own `deploy.sh`
does not run here.

- `compose.yml`: theOrg's file with asyla's changes listed at its top: images only (no `build:`),
  the collector, oauth2-proxy and the web pinned by theOrg's date-time tag and registry digest, no
  variables, no `pull_policy: always` on hub-data (the start pulls instead), the web on
  `10.0.0.65:3042` only.
- `living-ops.sh`: `pull`, `images`, `up`, `down`, `verify`; switches combine (`pull up verify`),
  and every one is checked before any runs. `logs [SERVICE]` and `image-id SERVICE` (the local id
  of the image compose.yml names for it; d05 lists the collector's and oauth2-proxy's) stand alone,
  as do `hub-refresh` (below, Nightly hub-data refresh) and the TLS leaf's `leaf-issue`,
  `leaf-schedule-install` and `leaf-status` (below, TLS leaf). `pull`, `up`, `down`, `hub-refresh`
  and an `images` that has to pull take one lock, `/mnt/docker/LivingOps/living-ops.lock`, and hold
  it until they end, so a refresh and a deploy never overlap. A deploy waits 900 s for it at most,
  `hub-refresh` 120 s; then each refuses and changes nothing.
- `living-ops-leaf.sh`, `living-ops-leaf-renew.service`, `living-ops-leaf-renew.timer`: theOrg
  identity-platform `deploy/d06/` at `cb177851` (`cb177851f7f7fab9957650f732655fa883970b40`),
  unchanged; their sha256s are in `scripts/tests/fixtures/living-ops-upstream.sha256`, which
  `scripts/tests/test_living_ops_sh.sh` checks.
- `theorg-v2-root.crt`: step-ca's public root, byte-identical to communications' and d05
  identity-platform's (the tests check both and its fingerprint).
- `living_ops_holder.py`: runs on the workstation; puts the image ids of both holders, the collector
  and oauth2-proxy, on d05's lists for their SPIFFE identities (below, SPIFFE identities and image
  digests).
- `docker-credential-living-ops-env`: a read-only Docker credential helper (a copy of
  communications') for the pulls.

`d06/host.toml` `[[app]] living-ops`: start `pull up`, verify `verify`, no restore, the pull token
only (`pull_token_env`), and `verify`, `leaf-issue` (one value, below), `leaf-schedule-install`
and `leaf-status` in `switch_env` (`scripts/app_switch.sh`).

## Names, ports and images

- Compose project `living-ops`, theOrg's fixed container names `living-ops-collector-1`,
  `living-ops-oauth2-proxy-1` and `living-ops-nginx-1`, network `living-ops-net`. Volumes, by
  theOrg's fixed names: `living-ops-data` (data.json, harness.json, history.json and health.json), `living-ops-hub` (the hub's files),
  `living-ops-tls-certs` (the TLS leaf; external, never made here) and
  `workload-identity-agent-socket` (external: the workload-identity-agent app owns it). `up`
  refuses, touching nothing, without either external volume.
- The web publishes 443 on d06's LAN address, `10.0.0.65:3042`, and nothing else (DEPLOY.md's d06
  values, written out). Every path but `/oauth2/*` needs a Keycloak session: nginx asks oauth2-proxy
  (`auth_request`), which listens on `living-ops-net` only (4180, never published). `verify` fails on
  any other publication. oauth2-proxy's settings in compose.yml are addresses and names only
  (`https://vault.asyla.org`, issuer `https://id.asyla.org/realms/theorg`, redirect
  `https://living-ops.asyla.org/oauth2/callback`).
- `living-ops-collector`, `living-ops-oauth2-proxy` and `living-ops-nginx-tls`, each by the date-time
  tag of theOrg's build (its UTC time, `YYYYMMDDhhmmss`, one for all three) and the registry's digest
  for it (asyla #2466); `hub-docs-seed:latest` for
  hub-data, which `pull` takes anew on every deploy (DEPLOY.md's default) and `hub-refresh` between
  deploys. Pulls never log in and
  never write a credential: a throwaway `DOCKER_CONFIG` names only the helper, which hands Docker the
  `theorg-registry` token from the process environment (build_host.py `pull_token_env`
  `THEORG_REGISTRY_PULL_TOKEN`, here as `LIVING_OPS_REGISTRY_PULL_TOKEN`). `up` pulls only missing
  images.

No secret is on the host, in a container's environment, or in asyla's hands: the collector's
credentials are the JWT-SVIDs d06's SPIRE agent answers it at run time and, in its memory only, the
read-only Vikunja token it reads from OpenBao with one (below, Tickets). oauth2-proxy's launcher (its image's entrypoint) logs in to OpenBao with its own
JWT-SVID, reads the Keycloak client secret and the cookie secret, revokes its token and hands
oauth2-proxy its config on stdin; asyla handles neither secret.

## SPIFFE identities and image digests

Two holders, each tied to its image:

- The collector calls Grafana's datasource proxy (`https://grafana.asyla.org`, datasources
  `prom-reporting`, `prom-trends` and `loki-reporting`) with a JWT-SVID for `spiffe://theorg.asyla.org/d06/living-ops/collector`;
  Grafana maps that ID to Viewer (theOrg #1946). With another one, for the audience `openbao`, it
  logs in to OpenBao (role `spiffe-living-ops-collector`) for its Vikunja reader token.
- oauth2-proxy logs in to OpenBao with a JWT-SVID for
  `spiffe://theorg.asyla.org/d06/living-ops/oauth2-proxy` (role `spiffe-living-ops-oauth2-proxy`).

d05's SPIRE gives each ID only to the container of project `living-ops`, that service, on d06, while
it runs an image whose id d05's `hostid/image-digests.json` lists for it (both holders are in d05's
`hostid/spiffe-roles.json`). A holder's first listed image shuts out every other, so both ids go on
the lists before d06 starts the images: deploy with `living_ops_holder.py deploy` (its docstring has
the steps), never a plain `build_host.py` run, for the first move and for every new pin:

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \
    python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py deploy
```

It runs `living-ops.sh images` and `image-id SERVICE` for both holders on d06 (both ids are read
before d05 is contacted), `workload-identity.sh holder-image add` for each on d05, `build_host.py
d06 build --only apps --app living-ops --apply`, then `verify` on d06, and only once verify exited 0
and printed both holders' OK lines, `holder-image only` for each on d05. A failed step stops it with
one `[ERROR]` line; `--dry-run` prints the plan and contacts nothing. `add` and `only` run alone for
a step-by-step move.

Before the first move: d05's holder table with `d06/living-ops/collector` and
`d06/living-ops/oauth2-proxy` deployed (`build_host.py d05 build --only bootstrap --apply`, then
`--only apps --app workload-identity --apply`), and master's scripts on d06 (`build_host.py d06 build
--only bootstrap --apply`; the whole command is in A new theOrg build, step 3).

## TLS leaf (theOrg #1634)

The web needs the leaf for `living-ops.asyla.org` (`cert.pem` with its chain, `key.pem`,
`root_ca.crt`) in volume `living-ops-tls-certs` (external in compose.yml); its entrypoint exits
without it, and there is no self-signed fallback. `up` requires it and refuses, touching no
container, without it: it checks the volume before anything mounts it (compose or `docker run -v`
would make it, empty), then, after pulling what is missing, the two files with the web's own image
(`--pull never`, no network): exit 3 is "no leaf", any other exit a Docker fault; both refuse.

The leaf comes from step-ca's JWK provisioner `living-ops` (certificate-management; it signs that
one name), through theOrg's `living-ops-leaf.sh` (identity-platform DEPLOY.md, "Production on d06:
Living Ops' TLS leaf (#1634)"). It lives 24 hours and is renewed at half life. The three leaf
switches run on d06 only (refused elsewhere: never on a replica) and each stands alone.

- **The secret.** The provisioner's password is in OpenBao at
  `secret/v2/certificate-management/step-ca/provisioners/living-ops`, field `password`; the hub
  names it `LIVING_OPS_PROVISIONER_PASSWORD`. Only `leaf-issue` takes it. It travels from the
  workstation's credentials capability through `app_switch.sh` on ssh stdin, one line, and
  `living-ops.sh` writes it to `living-ops-leaf.sh issue`'s stdin with bash's builtin `printf`. It
  is never in an environment on d06, an argv, a file or any output: `living-ops.sh` unsets the name
  at its start (`living-ops-leaf.sh` refuses to run with it in its environment) and `leaf-issue`
  then refuses, exit 3, as it does on a terminal or an empty line.
- **Issue** (the first leaf, or one that is no longer valid; it creates the volume when absent and
  refuses, exit 3, over a leaf that still verifies). From `~/local/asyla`:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec LIVING_OPS_PROVISIONER_PASSWORD -- \
    projects/asyla-hosts/scripts/app_switch.sh d06 living-ops leaf-issue LIVING_OPS_PROVISIONER_PASSWORD
  ```

  It ends with `leaf-status`.
- **Renew.** `living-ops-leaf-renew.timer` runs `living-ops-leaf.sh renew` every 3 hours (at :47
  past every third hour, up to 5 minutes late; a run missed while d06 was down runs at boot). It
  needs no secret, since step-ca renews over mTLS with the current leaf, once half its life is gone, and
  only `cert.pem` changes. nginx reloads a changed leaf by itself within about 60 s. Once the
  operator has approved that schedule and the first leaf is issued:

  ```bash
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d06 living-ops leaf-schedule-install
  ```

  It fills the service template (`@USER@` this user, `@SCRIPT@` `living-ops-leaf.sh` here,
  `@CA_ROOT@` `theorg-v2-root.crt` here, `@STATE@` `/mnt/docker/LivingOps/leaf`, the renewer's lock
  directory), installs each unit only when it differs from the installed one, reloads systemd only
  then, and enables the timer. Run it again after an update that changes either unit. A renewal that
  fails leaves the old leaf, which is still valid for hours: retry; once it has expired, issue again.
- **Status** (read-only: it starts, installs, creates and pulls nothing, and never reads `key.pem`):

  ```bash
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d06 living-ops leaf-status
  ```

  It prints the leaf's subject, SAN and notAfter, read from `cert.pem` with `living-ops-leaf.sh`'s
  own step-cli image (read-only mount, no network, never pulled), whether it verifies now against
  the pinned root for `living-ops.asyla.org` (exit 0 when it does, 1 when not), and the timer:
  enabled, active, its next run, and the service's last result.

A new identity-platform commit: copy the three files from its `deploy/d06/`, run `shasum -a 256`
over them and replace `scripts/tests/fixtures/living-ops-upstream.sha256`, change `cb177851` here
and in `living-ops.sh`, then run `leaf-schedule-install` again if a unit changed.

## Start order

One `up -d --no-build --force-recreate`, in compose.yml's order: hub-data and oauth2-proxy at once;
the collector once hub-data exited 0; the web once the collector started and oauth2-proxy is healthy
(it listens only once its launcher read both secrets). A failed copy or an oauth2-proxy that never
turns healthy fails `up`; the web is then created, not started: fix the cause, then `up` again.

## Nightly hub-data refresh (asyla #2233)

On from the first night that host-maintenance's main has its job `hub-refresh` (asyla #2233 has the
date). Without it the hub's files are as old as the last deploy.

`living-ops.sh hub-refresh` pulls `hub-docs-seed:latest` alone and runs `hub-data` alone again
(`up --no-deps --force-recreate hub-data`). The collector, oauth2-proxy and the web are not recreated
or restarted; the collector reads the new files in its next 60 s cycle. A cycle that falls within the
copy (about a second, the volume is emptied first) can miss files; the next one has them.

- **What runs it.** The job `hub-refresh` of host-maintenance, in the nightly 02:30 `scripts` pipeline
  once `scripts` has finished, or by hand a web pipeline there with `TASK=hub-refresh`. It reads the
  registry pull token from OpenBao and sends it to d06 on ssh's stdin. Nothing is stored on d06.
- **Success** is exit 0 and the last line `[INFO] hub-refresh OK: /hub is at <commit>`. It is printed
  only when the pull succeeded, a new hub-data container on the pulled image exited 0, and the
  volume's `.revision` is that image's. `<commit>` is theOrg's hub commit (40 hex).
- **Failure** is exit 1, a failed CI job and a last line `[ERROR] hub-refresh: ...` that says what
  happened to `/hub`. With no token, no volume, no lock, a failed or late pull, or an image without a
  revision, `/hub` is as it was. After a failed copy it may be incomplete: `docker logs
  living-ops-hub-data-1` has the reason; run the job again, or deploy.
- **No ContainerDown for it.** hub-data carries the label `observability.throwaway`, which theOrg's
  container alerts skip: it exits when its copy is done (asyla #2473). A failed nightly copy is the
  failed CI job, which host-maintenance's monitor files as the ticket `gitlab:hub-refresh:scripts`; a
  failed copy at a deploy fails `up`.
- **Longest run.** 120 s for the lock, 240 s for the pull (10 s more to kill it) and 180 s for the
  copy: 550 s, plus a few short docker calls. The CI job gives the ssh command 600 s.
- **Turn it off** by removing the job's first rule (`schedule` and `scripts`) in host-maintenance's
  `.gitlab-ci.yml`. Never by making the `scripts` schedule inactive: that stops script updates on every
  host. Nothing on d06 changes, and deploys still take the hub's files anew.

## No backup

Nothing here is stateful (DEPLOY.md): `data.json` is rewritten every 60 s and `harness.json` every
15 s (after a start, from Loki's last 24 hours), `history.json` about every 5 minutes (after a start, read
whole again from Prometheus and Vikunja), `health.json` holds only the time of each source's last
good read, the hub's files are
copied anew at every `up` and `hub-refresh`, the leaf is the deployer's, and sessions live in people's cookies. There
is no `backup` or `restore` switch, so d06's nightly backup skips the app, and `restore = false`.

## Verify

Every check is fatal, and each waits up to `LIVING_OPS_WAIT_S` (180 s).

- The collector: running and healthy (theOrg's `collector/health.py`: `data.json` under 3 minutes old,
  and the last good read of Prometheus, tickets and the harness feed each under 10 minutes old, of recorded history under 20) on the image id compose.yml names; `data.json` written since
  this start, with `sources.prometheus` real and no `HTTP 401`, `HTTP 403` or `svid unavailable` in
  `live.errors`; and its log since this start not ending in a missed SVID. Then it prints
  `[INFO] collector reads Prometheus through Grafana by its SPIFFE identity ...`.
- oauth2-proxy: running and healthy on the image id compose.yml names, and its log since this start
  holds its launcher's fixed line `secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy`
  (counted, never printed). Then it prints `[INFO] oauth2-proxy read its secrets from OpenBao by its
  SPIFFE identity ...`.
- The web: present (absent is a failure), healthy, and publishing `443/tcp -> 10.0.0.65:3042` only.
  Then the sign-in gate, as theOrg's `scripts/smoke.sh` checks it: five anonymous requests with
  d06's own `curl` to `https://living-ops.asyla.org` through `--connect-to` to `10.0.0.65:3042` (no
  DNS, no d03 route), trusting only the leaf's `root_ca.crt` read from the web's mount: `/` answers
  302 to `/oauth2/start`, `/data.json`, `/harness.json` and `/history.json` 401, and `/oauth2/start` 302 to Keycloak's authorization
  endpoint (its Location, which carries state and a PKCE challenge, is compared, never printed).

`living_ops_holder.py only` waits for both OK lines and exit 0 before d05 drops older image ids.

Why the collector's checks, and where DEPLOY.md at 044cc56 was wrong (read from theOrg's
`collect.py` and `svid.py`; `svid.py` is unchanged at 97cc077, 393fefc, ac1e4af, f4a3654, c6e73e2, aaf40a5d, cae6625b, 7e73be5c, 353a7d73, 46eb03e0, cd294338, 8d803284, 4dabf598, 6aac4bce and ce23f5ed):

- `svid unavailable` and `HTTP <code>` are never in `docker logs`, as DEPLOY.md said; they are in
  `data.json` `live.errors` (e.g. `prometheus up: HTTP 403`). The log says `no JWT-SVID for
  Grafana: <reason>` once per reason and `JWT-SVID for Grafana fetched again` on recovery. A miss
  followed by a recovery only warns; a last SVID line that is a miss fails.
- `sources.prometheus` is `real` when any one query succeeded, so verify also fails on a 401 or 403
  among the errors.
- A `tickets: ...` line in `live.errors` is shown, not itself a failure: theOrg's ticket reader says
  `status 403`, never `HTTP 403`. So a pass does not prove tickets:
  read `sources.tickets` too (below, Tickets).
- The harness feed is not in `data.json`, so a pass does not prove that the collector may read Loki:
  run the check below (Live Staff harness).
- **A source that stays unreadable** (Prometheus, tickets or the harness, 10 minutes; either Prometheus for
  recorded history, 20) makes the collector
  unhealthy, whatever the reason. theOrg's alert `ContainerUnhealthy` then fires after 5 minutes, and `verify`, so
  a deploy, fails until the source is read again: the times in `/data/health.json` outlive a restart. The containers run
  and the page is served all the same. `docker inspect living-ops-collector-1` says which source and since
  when; `docker logs living-ops-collector-1` says why (DEPLOY.md, Health check).
- `living-ops-data` survives a recreate, so an old `data.json` proves nothing: its `generated_at`
  must be at or after the container's start (compared at whole seconds).

## Tickets (asyla #2192, theOrg #1638)

The collector reads the open tickets of Vikunja project 212 (`Hubs/theOrg`) every 120 s as
`svc-living-ops-reader`, with a read-only token that theOrg ticketing's configure writes to OpenBao
and the collector reads there itself. Its settings are the four in `compose.yml` (`VIKUNJA_URL`,
`VIKUNJA_PROJECT_ID`, `TICKETS_INTERVAL`, `OPENBAO_ADDR`). Only ids, status, topic label, first
assignee, priority and times leave the process, never a title. On since the deploy of 2026-12-13
04:41Z: `tickets` was `real`, with the same 289 ids as Vikunja's own list of open tickets. To see what
it read, on d06:

```bash
docker exec living-ops-collector-1 python3 -c 'import json; d=json.load(open("/data/data.json"))["live"]; print(d["generated_at"], d["sources"], d["errors"])'
```

`'tickets': 'real'` is the goal; otherwise the reason is in the errors (theOrg living-ops DEPLOY.md,
Reading the tickets, has the table). After a fix it may take 10 minutes to try again. **The way
off:** set `VIKUNJA_URL: ""` in `compose.yml` (and in the check of it in
`scripts/tests/test_living_ops_sh.sh`), merge, install master on d06 (`build_host.py d06 build --only
bootstrap --apply`), then `living_ops_holder.py deploy`. Without the install the deploy runs d06's old
file, passes, and leaves tickets on: it tells an old tree by the image pins only, which do not change
here. Afterwards tickets are unavailable and nothing else changes.

## Live Staff harness (asyla #2238, theOrg #2171)

The page's STAFF HARNESS view plays real Staff turns, marked LIVE. With no turn in the last 24 hours it
says so and plays nothing; its invented examples play only when someone chooses them there. Every 15 s the collector reads the
lines that start with `hx1 ` of the `staff-*` containers from Loki, through Grafana's datasource
`loki-reporting` with the JWT-SVID it already has, and writes the last turns (20 at most, under 24
hours old) to `harness.json`, which nginx serves behind the same session as `data.json`. Its settings
are `LIVING_OPS_HARNESS` and `GRAFANA_LOKI_UID` in `compose.yml`, and no credential is new.

- **What it shows** is what Staff writes: at theOrg staff's main on 2026-12-14 only the `qa` role
  records, in its mode `events` (steps, times and sizes; every text reads "not recorded"). That
  mode alone keeps the text out: the collector passes on whatever Staff records. If theOrg sets Staff to
  `full`, redacted prompts and replies show to everyone who can sign in here, with no change by asyla.
- **What the collector could read** is more: any Grafana Viewer may query a whole datasource, so this
  identity can read every log in d06's Loki. Only the query fixed in its code
  (`collector/harness_source.py`, `QUERY`) keeps it to Staff's harness lines. The image pinned here is
  what d05 gives the identity to, so a new query needs a new pin.
- **Check** after a deploy, on d06 (it prints no turn text):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; d=json.load(open("/data/harness.json")); print(d["read_at"], d["tried_at"], d["error"], d["left_out"], len((d["feed"] or {"turns": []})["turns"]), "turns")'
  ```

  `error` must be `None` and `read_at` seconds old. `status 403` means that Grafana refused the
  collector for the datasource. `docker logs living-ops-collector-1` has a `harness feed:` line for
  each change. A failed read never touches `data.json`; one that lasts 10 minutes makes the collector
  unhealthy (above, Verify). Then ask
  staff-qa-1 something: its turn shows within about a minute.
- **The way off:** set `LIVING_OPS_HARNESS: "off"` (quoted) in `compose.yml` (and in the check of it
  in `scripts/tests/test_living_ops_sh.sh`), merge, install master on d06 (`build_host.py d06 build
  --only bootstrap --apply`), then `living_ops_holder.py deploy`. As with tickets, the install must
  come first. The collector removes `harness.json`, and the page says that live turns are not switched on and plays nothing.

## Recorded history (theOrg #2521)

The page's past (the timeline, and the past of the Living org, the heartbeat radar, the fleet
spectrogram and the physical topology) comes from `history.json`, which nginx serves behind the same
session as `data.json`. The switch is `LIVING_OPS_HISTORY: live` in `compose.yml`; without it the page
says what is not recorded. The Staff harness does not use it.

- **What is read, and how often.** About every 5 minutes, in a thread of its own: container CPU and
  network, `up` and the memory stores' counts from the operations Prometheus (datasource
  `prom-reporting`), and CPU, memory, disk and network of d04, d05 and d06 from the trends Prometheus
  (datasource `prom-trends`, the collector's default, so `GRAFANA_TRENDS_UID` is not set), 24 hours in
  5-minute steps and 15 days in hours; and from Vikunja when each ticket of project 212, closed ones
  included, was opened and closed. Every ticket is read once after each start, then only what changed.
  No credential is new: the same JWT-SVID and the same reader token. Of a ticket only the two times are
  written. ws02 has no host exporter, so it is not among the hosts.
- **Check** a few minutes after a deploy, on d06 (it prints counts and error words, no data):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; d=json.load(open("/data/history.json")); print(d["generated_at"], d["errors"], {k: d[k] and len(d[k]) for k in ("containers","hosts","up","stores")}, "tickets", d["tickets"] and len(d["tickets"]["rows"]))'
  ```

  `generated_at` must be under 10 minutes old, the errors `[]`, `hosts` 3 and tickets a number. The first
  read of every ticket can take some rounds: `tickets: read not finished after N s` then goes away by itself.
  `verify` checks only that `/history.json` without a session is 401.
- **When a part cannot be read** it is `null`, the page shows that part of the past as not recorded, and
  the rest goes on. `hosts.*: status 403` means that Grafana refused the collector for `prom-trends`,
  `status 404` that no datasource has that uid; `tickets: vikunja: no closed tickets, and no proof that is
  true` that the reader is shown open tickets only. The error words are in theOrg living-ops
  `docs/history-feed.md`. **A Prometheus that stays unreadable for 20 minutes also makes the collector
  unhealthy** (above, Verify): `ContainerUnhealthy` fires and the next deploy's `verify` fails, although
  the page is served. Repair it or switch history off. Missing ticket times do not do that.
- **Memory.** `mem_limit` is 256m for this. After 24 hours, from any machine on the LAN, the peak in MiB:

  ```bash
  curl -sSG https://prometheus.asyla.org/api/v1/query --data-urlencode 'query=max by (host) (max_over_time(container_memory_working_set_bytes{name="living-ops-collector-1"}[1d])) / 2^20'
  ```

  And on d06, whether it was killed or restarted (`false 0` is good):

  ```bash
  docker inspect -f '{{.State.OOMKilled}} {{.RestartCount}}' living-ops-collector-1
  ```

  Over 200 MiB, or any kill: switch it off and keep the 256m.
- **The way off:** set `LIVING_OPS_HISTORY: "off"` (quoted) in `compose.yml` (and in the check of it in
  `scripts/tests/test_living_ops_sh.sh`), merge, install master on d06 (A new theOrg build, step 3), then
  `living_ops_holder.py deploy`. As with tickets, the install must come first. The collector removes
  `history.json`; `data.json` and `harness.json` go on.

## Calls between Staff, ticketing and memory (theOrg #2532, #2581)

New with `cae6625b`. The Living org draws calls from the Staff roles to ticketing, and calls to the
memory stores, as embers, and the playback bar visibly runs at NOW and can be paused there. The collector
(`collector/activity.py`) reads counters that those services keep: the last 2 minutes every 60 s into
`live.activity` of `data.json`, and, with recorded history on, 24 hours and 15 days into `activity` of
`history.json` (about 18 KB more). There is no switch and no new credential: the queries go to
`prom-reporting` through the same Grafana proxy with the same JWT-SVID. The contract is theOrg
living-ops `docs/activity-feed.md`.

- **When a counter cannot be read** the page says `could not be read` there, never 0, and the rest goes on.
  The reason is in `live.errors` as `prometheus activity.<target>: ...`, or in `errors` of `history.json`.
  It names only
  the kind of error (a refusal reads `SourceError`), and `verify` does not look at it: a refusal of every
  Prometheus query still fails `verify` through the others. So run the check below after a deploy. Nobody counts
  `ms-procedural`'s calls: it is always in `unread`.
- **Check** after a deploy, on d06 (it prints counts and error words):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; d=json.load(open("/data/data.json"))["live"]; a=d["activity"]; print(d["errors"], a and (a["read_at"], len(a["edges"]), "edges", a["unread"])); h=json.load(open("/data/history.json"))["activity"]; print(h and {k: v and len(v) for k, v in h.items()})'
  ```

## Routine checks (theOrg #2582)

New with `7e73be5c`. The collector also says which callers' ticket calls are only Staff's scheduler looking at the
tickets on a timer: `live.activity.workers` in `data.json`, by role, and `activity.routine` in `history.json`, with one
more range query for each of its two grids. The page draws those calls like all others and names them in words. It is
said only when every counter it rests on was read; otherwise the calls are plain calls with no reason given. There is no
switch and no new credential.

- **Check** a few minutes after a deploy, on d06 (it prints counts, role names and error words;
  `routine` is `None` until the first new `history.json`):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; d=json.load(open("/data/data.json"))["live"]; a=d["activity"]; print(d["errors"], a and a.get("workers")); h=json.load(open("/data/history.json")); r=(h["activity"] or {}).get("routine"); print(h.get("errors"), r and {k: v and len(v) for k, v in r.items()})'
  ```

## A stuck Staff (theOrg #2598)

New with `353a7d73`. `activity.workers` in `history.json` says of each Staff worker since when it makes only routine
checks, when it last claimed or finished a ticket, and when a ticket event last reached it, each with how much of that
time was not read. It comes from the query of `activity.routine`, extended; the live reading has one small query more
(`looked` and `no_pr` as 30 minute medians). At NOW the page marks a worker as stuck when it only checks and at least 24
hours were read without work; what was not read is said to be unknown. No switch and no new credential.

- **Check** a few minutes after a deploy, on d06 (it prints times, role names and error words; `None` until the first new
  `history.json`):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; h=json.load(open("/data/history.json")); w=(h["activity"] or {}).get("workers"); print(h.get("errors")); [print(k, v) for k, v in (w or {"workers": None}).items()]'
  ```

## Ticket embers in their status colour (theOrg #2631)

New with `46eb03e0`, in the page alone: the ember of a ticket opened or closed has its dot's status colour and a thin
ring, and its legend stands also when the calls could not be read. No feed, query, switch or credential changes.

- **Check** after a deploy: the page d06 serves draws the ring (prints `1`):

  ```bash
  docker exec living-ops-nginx-1 grep -c 'function emberRing' /usr/share/nginx/html/index.html
  ```

## Staff turns with and without their texts (theOrg #2653)

New with `cd294338`, in the page alone. Once theOrg/staff PR #130 is deployed, three Staff workers record the full, redacted
text of their turns (theOrg #2171, the operator's yes of 2026-12-29); this page shows it in the Staff harness view. A turn
recorded without texts says so once and lists each text by name and size; a token count is told when its call has ended.
No feed, query, switch or credential changes here. Longer turns need more collector memory: 137 MiB at most when measured in a
container of 256 MiB, with made-up sources.

- **Check** after a deploy: the page d06 serves has the sentence (prints `1`):

  ```bash
  docker exec living-ops-nginx-1 grep -c 'function hwKeptSay' /usr/share/nginx/html/index.html
  ```

## No empty box for an unlabelled host (theOrg #2757)

New with `8d803284`, in the page alone. Physical Topology draws the UNLABELLED HOST box only when something reports, or
is expected, without a host, or when a reading is missing, failed, old or played back; otherwise the four machines take its room. The commits
since `cd294338` also bring the agent command (`agents/`, theOrg #2729 and #2730), which runs from a checkout and is in none of
these images. No feed, query, switch or credential changes here.

- **Check** after a deploy: the page d06 serves has the rule (prints `1`):

  ```bash
  docker exec living-ops-nginx-1 grep -c 'function noUnlabelled' /usr/share/nginx/html/index.html
  ```

## The new org chart (theOrg #2770)

New with `4dabf598`, in the page and the collector. Living Org draws the roles of theOrg's new org chart, still a draft, and
tells which of them run, exist today but are off, or are only designed. The chart is `org-docs/role-charters/roles.toml` in the
`hub-data` copy (the hub's image has it since theOrg PR #60); without it the collector sends its built-in copy, `data.json`
says `snapshot` in `structure.chart`, and `structure.problems` says why. No query, switch, mount or credential changes here.

- **Check** after a deploy: the collector reads the chart from the hub (prints `hub`):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; print(json.load(open("/data/data.json"))["structure"]["chart"])'
  ```

## Which roles run (theOrg #2789)

New with `6aac4bce`, in the page and the collector. Living Org draws a role as running when Staff's metrics report it or its
Staff container runs, and as off only when both were read. In `data.json`, `structure.roles_all_read` says whether both were,
and `structure.roles_by_container` names the roles known only from their container. No query, switch, mount or credential
changes here.

- **Check** after a deploy (prints `True`, then the roles whose metrics are missing):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; s = json.load(open("/data/data.json"))["structure"]; print(s["roles_all_read"], s["roles_by_container"])'
  ```

## The Load view (theOrg #2748)

New with `ce23f5ed`, in the page and the collector. Living Org has a switch, Status (the default) and Load. Load says of each
system and Staff role whether work waits for it and whether that grows, or that this is not known. The collector
decides it and writes it as `live.load` in `data.json`; theOrg living-ops `docs/load-feed.md` has the rules.

- **What it reads**, all of it on here already: the queues, CPU, memory and calls of the systems from the operations
  Prometheus (`prom-reporting`, as the collector's own identity), 16 more range queries a minute in a thread of their own; the
  `role:` labels of the tickets that the collector reads from Vikunja anyway, with the opened and closed times of Recorded
  history; and the turns of Live Staff harness, for how busy a role is. With history off no role has a trend, with the
  harness feed off none has a busy time.
- **No new access:** no mount, network, setting, credential, grant or datasource changes here, and there is no switch for it.
- **When something cannot be read** the box is `unknown`, never zero, and `live.errors` has a line that starts with `load`.
  Most systems record no queue and are always `unknown`.
- **Check the page** after a deploy, on d06 (prints `1`; the build before it prints `0`):

  ```bash
  docker exec living-ops-nginx-1 grep -c 'function lvDraw' /usr/share/nginx/html/index.html
  ```

- **Check the data** a few minutes after a deploy, on d06 (it prints times, counts and error words, no ticket text):

  ```bash
  docker exec living-ops-collector-1 python3 -c 'import json; from collections import Counter; d = json.load(open("/data/data.json"))["live"]; l = d["load"]; n = lambda k: dict(Counter(v["state"] for v in l[k].values())); print(l and (l["at"], l["systems_at"], n("systems"), n("roles"), len(l["unplaced"]), l["no_role"]), [e for e in d["errors"] if e.startswith("load")])'
  ```

  In order: `at` and `systems_at`, equal and under 5 minutes old; the systems by state, 19 together, not all `unknown`; the
  roles by state, as many as the org chart has; the role labels without a box; the open tickets without a role label; and
  the errors, `[]`. `None` first means that nothing was read yet: run it again after two minutes. Roles with tickets are
  `unknown` until the collector has read every ticket's times (Recorded history), some minutes after each start.
- **Memory.** The limit stays 256m. What this view adds was not measured on d06. Read the peak and the kills with the two
  commands under Recorded history, Memory, after an hour and after 24 hours: the range `[1d]` there also covers the
  collector before the deploy, so use `[1h]` for the first. Over 200 MiB, or any kill: go back (below), as this has no switch.

- **The way back** is the three pins before it, all three together: revert this change's commit, merge, then
  steps 3 and 4 of A new theOrg build (below). Tag `20270101183736`, and in `compose.yml`'s order:

  ```text
  living-ops-collector     sha256:5162da65c5d8e95b4ffaa15f989079f2693a8b8de3b17c6e1fc2ef2e4eba2d28
  living-ops-oauth2-proxy  sha256:6ae7fbf0f9e92a2e23c57f140b56df238654a374ab0f5c099e95dc154ba911f0
  living-ops-nginx-tls     sha256:17f5efdaf8dcd2659cf038f23ad15c845f49ea23fa8c5c66f8d6c16f5f942b51
  ```

  Once master no longer pins them, the registry keeps them only until they are 7 days old (built
  2027-01-01 18:37Z).

## The route (asyla #1637)

People reach the page as `https://living-ops.asyla.org` through d03's Caddy: a route to
`https://10.0.0.65:3042` with `tls_server_name living-ops.asyla.org`, trusting theOrg's v2 root, and
the name's CNAME. That is asyla #1637, a separate change, made only once `verify` passes here (the
web serves behind sign-in). `verify` never uses it.

## A new theOrg build

theOrg's Renovate checks the registry every hour and opens one merge request here that moves the
three pins together (theOrg #2404). It never merges.

1. The tag is the build's UTC time, so what is new is theOrg living-ops' `main` between the two
   times. The weekly rebuild has no new commits, only newer base images. If its `docker-compose.yml`, `scripts/deploy.sh`, `scripts/smoke.sh` or DEPLOY.md changed,
   carry that into `compose.yml` and `living-ops.sh` in the same merge request.
2. By hand instead: pin all three by the new date-time tag and the digest the registry gives for it
   (a HEAD of the manifest with the pull token). The tests check the form. Nothing to do in Gitea:
   d04 keeps every build that master pins (`d04/apps/gitea/README.md`, How a pinned image is kept). A
   back-out image stays only while master pins it or it is under 7 days old.
3. Merge, then install master on d06. `build_host.py` needs all four credentials in its environment:

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec GITLAB_TOKEN GITEA_TOKEN ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- \
       python3 projects/asyla-hosts/scripts/build_host.py d06 build --only bootstrap --apply
   ```

4. `living_ops_holder.py deploy` (above): it adds both new image ids on d05 first, deploys, and once
   verify passed runs `only`, which takes the old ids off d05's lists. A failed deploy leaves both
   ids listed for each holder, so either image runs.

## Not yet true

- This file describes the images that `compose.yml` pins. d06 runs them only after the steps above; what it
  runs is in `docker inspect -f '{{.Config.Image}}' living-ops-collector-1` there.
- The harness feed came with `c6e73e2`, deployed on d06 on 2026-12-14 03:30Z (asyla #2238), and read two real `qa`
  turns from Loki. Both were recorded before the deploy: a new turn appearing while the page is open has
  not been watched.
- A non-member's 403 is not measured live: the operator has no Keycloak account outside
  `ops-viewer` (asyla #1948).
