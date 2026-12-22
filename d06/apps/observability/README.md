# observability (d06)

theOrg's observability stack: Loki, Prometheus, the trends and ingest Prometheus, Alertmanager,
alert-relay, emporia-collector, scrape-proxy, the pushgateway, Vector, docker-state-exporter,
blackbox-exporter, cAdvisor and three gateways from theOrg's loki-gateway image (theOrg's option B and route
modes, asyla #1268; On, off, below): loki-gateway, prometheus-write-gateway (in front of the ingest
Prometheus, which the operations Prometheus federates) and pushgateway-gateway. asyla deploys it here from
theOrg observability `DEPLOY.md`, last read at main `f7579118fdac5d90101a5ec6698200ae2c9d836f`
(#327; design 4 since #311). The images follow theOrg's `latest` (operator 2026-11-03: "keep
'latest' no matter what. Anything running older images will need to update"); the revision is read
from the images' provenance at deploy: `deploy_role.py` pulls every image on d06, reads the theOrg
commit each was built from out of the provenance attestation the registry holds for the digest d06
pulled, and stops, with nothing minted or started, when one is missing, names no theOrg commit, or
the images disagree. It prints that revision and passes it to `verify`. The images of the
[SPIFFE holders](#spiffe-holders) do not follow `latest`: they are pinned by digest in `compose.yml`
([A new version of a pinned image](#a-new-version-of-a-pinned-image)).

- `compose.yml`: theOrg's `docker-compose.yml` with `compose.docker-ro-proxy.yml` (at 08ae3c6, in
  place of `compose.docker-socket.yml`, asyla #1844), `compose.blackbox.yml` and
  `compose.cadvisor.yml` (at 7c200a7, asyla #1694) folded in (the read-only Docker proxy, blackbox
  and cAdvisor pieces are on; [Docker socket behind a read-only proxy](#docker-socket-behind-a-read-only-proxy-asyla-1844),
  [cAdvisor](#cadvisor-asyla-1694)). `MONITOR_THEORG`
  is on ("theOrg's rules" below), with `THEORG_SCRAPE=false`, so theOrg's `scrape-theorg/`
  jobs are not here (communications' `chat-api` is); credential-probe and the Ollama log are theOrg's, not here. Project,
  container, volume and network names are theOrg's. No build sections.
- `observability.sh`: `up`, `down`, `restart`, `verify`, `update`, `pull`, `images`, `logs`,
  `status`, `digests`, `image-id`, `alert-test`. It names the tag (`latest`), sets the settings, creates the
  data directories and keeps the start order. A replica (a host with `[replica] of = "d06"`) runs
  only the services with nothing to reach off the host (docker-ro-proxy and cadvisor among them): no alert-relay, emporia-collector,
  scrape-proxy, Vector or any of the three gateways.
- `docker_ro_check.sh`: the d06 checks of the read-only Docker proxy, `status`, `probe` and
  `restart` ([Docker socket behind a read-only proxy](#docker-socket-behind-a-read-only-proxy-asyla-1844)).
- `deploy_role.py`: the deploy (below): pulls, tells d05 the holders' images, mints alert-relay's
  wrapped token, starts the stack.
- `loki_accounts.py` and the three account registries, created once in OpenBao (Secrets, below):
  `loki-clients.toml`, asyla's own 16 Loki accounts for d06, which loki-gateway checks
  (alert-relay's query account, communications' Vector on d06 (theOrg #1892), this stack's own
  Vector vector-1 (asyla #1935), the Mini's senders and readers, theOrg's WS01 readers
  (`hub-theorg`), and the two check accounts),
  checked end to end; `prometheus-write-clients.toml` (1 account) for prometheus-write-gateway;
  `pushgateway-clients.toml` (6 accounts) for pushgateway-gateway.
- Tests, offline: `python3 scripts/tests/test_d06_deploy_role.py`,
  `python3 scripts/tests/test_d06_loki_accounts.py` and `python3 scripts/tests/test_build_host_args.py`.
- `prometheus/rules/`, `prometheus/scrape/`: asyla's own alert rules and scrape jobs, mounted
  read-only over the operations Prometheus's `/etc/prometheus/rules` and `/etc/prometheus/scrape`;
  `prometheus/tests/`: their promtool tests ([Hardware alerts](#hardware-alerts-asyla-610)).
- `docker-credential-observability-env`: the credential helper `observability.sh` points Docker at
  for the pulls (below).
- Data: `/mnt/docker/Observability/{alertmanager-data,loki-data,prometheus-data,prometheus-trends-data}`
  on d06's local data disk, bound into the named volumes; never NFS (theOrg decision
  asyla-network-monitoring section 8). Vector's disk buffer is a plain named volume.
- Caps: DEPLOY.md's defaults, none overridden here. Loki keeps 744h, ingests 0.05 MB/s with a
  burst of 16 MB; Prometheus keeps 15d or 8GB; the trends Prometheus keeps 24GB (size only, sized
  for the 64 GiB data disk). `compose.yml` takes `PROMETHEUS_RETENTION_TIME`,
  `PROMETHEUS_RETENTION_SIZE` and `TRENDS_RETENTION_SIZE` from the environment if one is ever set.
- Ports: none on every address; each published port is on `127.0.0.1` only: Prometheus `9090`,
  trends `9107` (container `9090`), Alertmanager `9093`, alert-relay `9111`, Vector `9598`,
  docker-state-exporter `9099`. Loki (`3100`, plain HTTP, reached as `loki:3100` only on
  `observability-loki`),
  the three gateways (each `3100`, plain HTTP, reached by Caddy by its edge alias on `loki-edge`),
  the pushgateway (`9091`, reached only on `push`), prometheus-ingest (`9090`, reached only on
  `ingest`), alert-relay's health port, emporia-collector (`9108`), scrape-proxy (`9119`) and
  blackbox-exporter and cadvisor (`8080`, reached only on `observability-net`) are not published. The pushgateway's old `127.0.0.1:9091` publish is dropped:
  a grep of asyla-hosts for `9091` found no d06 user of it (the other hits are d01's own apps and
  communications' list of ports d06 had in use). The operations Prometheus's own remote-write receiver stays off; remote writes go to
  prometheus-ingest (Gateways, below).
- Names (`caddy-internal-d06`, LAN only): `prometheus.asyla.org`, `alertmanager.asyla.org`,
  `prometheus-trends.asyla.org`, `loki.asyla.org`, `prometheus-write.asyla.org` and
  `pushgateway.asyla.org`. The first three are the external URLs Prometheus and Alertmanager put
  in links (`PROMETHEUS_EXTERNAL_URL`, `ALERTMANAGER_EXTERNAL_URL` in `observability.sh`). For
  the three gateway names, d06's Caddy ends TLS with a Let's Encrypt certificate, as it does for
  `nats.asyla.org`, and reaches the gateway in plain HTTP by its edge alias:
  `loki-gateway-edge:3100`, `prometheus-write-gateway-edge:3100` and
  `pushgateway-gateway-edge:3100`. That hop carries each caller's Basic-auth password in plain
  text, so it is not on `observability-net`, which the whole stack, `caddy-internal-d06` and
  communications' Vector share (a container there with `NET_RAW` could ARP-spoof it). It is on
  `loki-edge` (`observability-loki-edge`, `internal`, no egress), which only the three gateways
  and `caddy-internal-d06` join; the name is historical (it was loki-gateway's alone) and the
  network now carries all three gateways' hops. Each edge alias is on that network alone, so it
  resolves to its gateway's `loki-edge` address. `prometheus.asyla.org` refuses the write paths
  (`/api/v1/write`, `/api/v1/otlp`), so the operations Prometheus takes no write through Caddy.
  The proxy entries belong to the asyla `internal-access` repo (`hosts/d06/Caddyfile`).
- Networks: beside `observability-net`, five external networks, each `internal` (no egress):
  `observability-loki-edge` (`loki-edge`, above); `observability-ingest` (`ingest`), where
  prometheus-ingest's receiver takes writes, joined only by prometheus-write-gateway, the
  operations Prometheus and prometheus-ingest; `observability-push` (`push`), where anything on it
  can push to or wipe the pushgateway, joined only by pushgateway-gateway, the operations
  Prometheus (which scrapes the pushgateway there) and the pushgateway, which is no longer on
  `observability-net`; `observability-loki` (`loki-net`, asyla #1937), where anything on it can
  push to Loki with no account, joined only by Loki, which is no longer on `observability-net`,
  loki-gateway (its one way in for a push, with an account) and Loki's readers: the operations
  Prometheus (its scrape), alert-relay (logql queries) and Alertmanager (Loki's ruler posts
  there) ([Loki on its own network](#loki-on-its-own-network-asyla-1937));
  `docker-ro` (asyla #1844), where docker-ro-proxy serves the Docker API,
  joined only by the proxy, docker-state-exporter, Vector and communications' Vector, which shares
  it as it shares `observability-net`
  ([Docker socket behind a read-only proxy](#docker-socket-behind-a-read-only-proxy-asyla-1844)).
  Being external, compose never makes or removes them: `observability.sh`
  makes all five before every `up` (`ensure_networks`), with or without alert-relay's token and
  on a replica too (compose needs every external network a started service joins: the operations
  Prometheus joins `ingest`, `push` and `loki-net`, and Loki `loki-net`), and refuses one that
  exists and is not internal (compose
  would use it as it is). internal-access makes `observability-loki-edge` the same way from
  `hosts/d06/networks.txt` (`observability-loki-edge internal`). Either stack may start first, and
  `down` leaves the networks, so the proxy's `up` never fails with "declared as external, but
  could not be found".

## Secrets

No secret is in any file, volume or container environment, here or on the host (core
`secrets.md` SEC-5 and SEC-7; the operator, 2026-11-03: "secrets are to live in the vault").
Nothing in this directory writes a value anywhere. Values reach `observability.sh` only as named
environment variables that the workstation sends at use over SSH stdin (build_host.py):

- `OBSERVABILITY_REGISTRY_PULL_TOKEN` (`pull_token_env = "THEORG_REGISTRY_PULL_TOKEN"` in
  `d06/host.toml`): the `theorg-registry` read:package token for the image pulls. The credential
  helper answers Docker from it under a throwaway `DOCKER_CONFIG`; nothing is stored.
- No wrapped token: every component that reads OpenBao is a [SPIFFE holder](#spiffe-holders), the two
  metrics gateways since asyla #1848 and alert-relay, the last, since asyla #1849. `d06/host.toml` has no
  `start_env_optional` for observability, and `deploy_role.py`'s `IDENTITIES` is empty, so a deploy signs in
  to nothing and mints nothing. Its token mode stays: a component in `IDENTITIES` would get a
  response-wrapped, single-use token minted from the `observability-d06` token role (theOrg
  `scripts/vault_identity.py` at the images' revision), unwrapped once at start, so what Docker keeps in
  the container's config is a spent wrapping token. A wrapping token lapses 300 s after it is minted.

### SPIFFE holders

A holder is a service that signs in to OpenBao by its SPIFFE identity. It has no token from us. The holders are in `SPIFFE_HOLDERS`
(`observability.sh`) and `HOLDERS` (`deploy_role.py`): alert-relay, loki-gateway, prometheus-write-gateway,
pushgateway-gateway, emporia-collector, scrape-proxy and vector, in that order (asyla #1811, #1835, #1848, #1849, #1935).
alert-relay is first because it is how alerts leave the host; it moved last of the first six (asyla #1849,
[The move of alert-relay](#the-move-of-alert-relay-asyla-1849)). vector came after
([vector-1 by SPIFFE identity](#vector-1-by-spiffe-identity-asyla-1935)).

A holder gets its identity, `spiffe://theorg.asyla.org/d06/observability/<service>`, from SPIRE's agent on d06 (the app
`workload-identity-agent`), over the socket in the volume `workload-identity-agent-socket`. It signs in with it as the role
`spiffe-observability-<service>`. SPIRE gives the identity only to the image ids that d05 lists
([Holders](../../../d05/apps/workload-identity/README.md#holders)).

**A new holder goes to d05 first.** d05 reads its holder table from where its `workload-identity.sh up` placed it, not from the
scripts that `--only bootstrap` installs. So merge the new `hostid/spiffe-roles.json` and run that `up` on d05 before d06's
holder lists change on d06. Then deploy d06. A deploy before d05's `up` stops at step 4 ("not a holder"), with nothing minted.
But a heal after d06's scripts change and before d05's `up` recreates the new holder with no identity: it stays down, and the
heal only warns.

### What each component reads

Each component reads only the records its policy grants (secrets-vault `policies/hubs.toml`,
`[token_roles.observability-d06.components]`; a holder's role has the same policy), named in `compose.yml`, all
under `secret/hubs/asyla/` but alert-relay's Vikunja token:

- alert-relay (`ALERT_RELAY_<X>_KV`, `PATH#FIELD`): `smtp-relay-username#value`,
  `smtp-relay-password#value`, `observability-watchdog-ping-url#value`,
  `observability-delivery-ping-url#value`, and the Vikunja token of user `svc-alert-relay-d06`,
  `secret/v2/vikunja/alert-tokens/svc-alert-relay-d06#value`, outside `hubs/asyla/`
  (secrets-vault#46, 5a75b93, grants the role read on it; `deploy_role.py` names it by its full
  path), and its Loki query account `own/loki-clients/alert-relay#password` (`ALERT_RELAY_LOKI_KV`;
  created by `loki_accounts.py`, below; secrets-vault
  `policies/hubs/observability-d06-alert-relay.hcl` grants the role read on it). A record it
  cannot read switches that feature off, logged by category (never a value), and it tries again
  later (`alert-relay/relay.py`). Its role `spiffe-observability-alert-relay` has the policy
  `observability-d06-alert-relay`, which grants exactly these six (secrets-vault `main`, read by
  theOrg's session; the applied policy was not read). Since asyla #1849 nothing checks the six at
  deploy: there is no mint for the relay any more. A missing one shows in `verify`
  (`alert_relay_secret_present`, Upgrade, below). It does not read chat-api's token while
  `CHAT_API_URL` is empty, as it is on d06.
- emporia-collector (`EMPORIA_USERNAME_KV`, `EMPORIA_PASSWORD_KV`, plain paths, field `value`):
  `emporia-username`, `emporia-password`.
- scrape-proxy (`HOME_ASSISTANT_TOKEN_KV`, plain path, field `value`):
  `home-assistant-prometheus-token`.
- loki-gateway (`LOKI_CLIENTS_KV_PREFIX`, `LOKI_GATEWAY_ACCOUNTS`): every account of
  `loki-clients.toml`, `secret/hubs/asyla/own/loki-clients/<name>` (16 records). It reads each at
  its start, and only then, and checks each caller's Basic auth against it, push accounts
  for pushes only and query accounts for queries only (theOrg `loki-gateway/gateway.go`).
  `observability.sh` lists the accounts of `loki-clients.toml` in `LOKI_GATEWAY_ACCOUNTS` (a test
  checks the two agree).
- prometheus-write-gateway (the same two settings, `PROMETHEUS_WRITE_GATEWAY_ACCOUNTS` in
  `observability.sh`): every account of `prometheus-write-clients.toml`,
  `secret/hubs/asyla/own/prometheus-write-clients/<name>` (1 record: `host-agent-ws02`, the Mini's
  Prometheus agent, push). Push accounts only, on `POST /api/v1/write` (theOrg DEPLOY.md, "Route
  modes").
- pushgateway-gateway (the same two settings, `PUSHGATEWAY_GATEWAY_ACCOUNTS`): every account of
  `pushgateway-clients.toml`, `secret/hubs/asyla/own/pushgateway-clients/<name>` (6 records:
  `deploy-all`, `functionality-test`, `host-agent-ws02`, `identity-platform-dex-client-validity`,
  `memory-system-deploy-marker`, `staff-stack`, each push). Push accounts only, with `PUT`, `POST`
  and `DELETE` on `/metrics/job/<job>[/<label>/<value>...]`; a path holding `%2F` is 404, so a
  name with a slash goes in its `@base64` form.

Each gateway has its own prefix, policy and accounts, so no password is shared across gateways, and
for each the same tests check that `observability.sh`'s account list matches its registry. Each signs in
by its own SPIFFE role, `spiffe-observability-<service>`, with the policy `observability-d06-<service>`
(secrets-vault `policies/spiffe.toml`; the two metrics gateways' since secrets-vault `0442ccb`, asyla
#1848). The `observability-d06` token role still holds components `prometheus-write-gateway` and
`pushgateway-gateway` (since the second vault apply, 2026-11-23: secrets-vault `7327bcb9`, vault-auth run
26910), so that a back-out works, until theOrg trims them once the move has held ([Back out](#back-out)).

The gateways' account records are asyla's own: `loki_accounts.py` makes them, once, before the
first deploy that names them, from the workstation. The mint reads none of them, so nothing stops a deploy
for a missing one; the gateway waits at its start instead ("A new account of a gateway", below).

```sh
cd ~/local/asyla && python3 projects/asyla-hosts/d06/apps/observability/loki_accounts.py [--registry loki|prometheus-write|pushgateway|all]
```

It runs theOrg's `scripts/loki_clients.py provision` (with `openbao.py`, at `deploy_role.py`'s
`TOOL_REV`, from the local theOrg clone) on each registry with asyla's hub token and its own
`LOKI_CLIENTS_KV_PREFIX`: `loki` (`loki-clients.toml`, `secret/hubs/asyla/own/loki-clients`),
`prometheus-write` (`prometheus-write-clients.toml`, `secret/hubs/asyla/own/prometheus-write-clients`)
and `pushgateway` (`pushgateway-clients.toml`, `secret/hubs/asyla/own/pushgateway-clients`);
`all`, the default, runs the three in that order with one sign-in, and the first that fails stops
the rest. For an account with no record it writes `username` and a generated `password` with
`cas=0`, so it never overwrites; a second run changes nothing (`<name>: exists`). It prints no
value. `--dry-run` prints the plan and contacts nothing.

The same holds for each of the three gateways (asyla #1848). Each has its own registry, account list in `observability.sh`,
policy, `loki_accounts.py --registry` name, container and name on Caddy:

| Gateway | Registry | Account list | Policy | `--registry` | Container | Name |
| --- | --- | --- | --- | --- | --- | --- |
| loki-gateway | `loki-clients.toml` | `LOKI_GATEWAY_ACCOUNTS` | `observability-d06-loki-gateway` | `loki` | `loki-gateway-1` | `loki.asyla.org` |
| prometheus-write-gateway | `prometheus-write-clients.toml` | `PROMETHEUS_WRITE_GATEWAY_ACCOUNTS` | `observability-d06-prometheus-write-gateway` | `prometheus-write` | `prometheus-write-gateway-1` | `prometheus-write.asyla.org` |
| pushgateway-gateway | `pushgateway-clients.toml` | `PUSHGATEWAY_GATEWAY_ACCOUNTS` | `observability-d06-pushgateway-gateway` | `pushgateway` | `pushgateway-gateway-1` | `pushgateway.asyla.org` |

**A new account of a gateway**, in this order:

1. theOrg's secrets-vault lets the gateway's policy read the new record (`policies/hubs.toml`), and that is applied.
2. Put the account into the gateway's registry and its account list (`observability.sh`), on a branch. Do not merge it yet.
3. Run `loki_accounts.py --registry <name>` from the checkout of that branch, as it reads the registry beside itself. It makes the record.
4. Merge, install the scripts and deploy, in one sitting ([A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy)).

In another order the gateway starts with an account that it cannot read. Then it waits at its start and tries again every 2.5 to 5 minutes.
Until it can read every account, every request through its name fails, not only those of the new account.

**Removing an account of a gateway**, in this order:

1. Take it out of the registry and the account list. Merge, install the scripts on d06 and deploy. The scripts matter: the
   names come from d06's own `observability.sh`, and a deploy does not notice an old one.
2. On d06, this must print one line, and the account must not be in it (it prints names, no password). For loki-gateway:

   ```sh
   docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' loki-gateway-1 | grep '^LOKI_GATEWAY_ACCOUNTS='
   ```

   For the other two, their container in place of `loki-gateway-1`; the variable inside each container is `LOKI_GATEWAY_ACCOUNTS` too.
3. Only then theOrg takes the record out of the policy, and the record can be deleted. Done earlier, the running gateway shows nothing,
   but at its next start it waits for an account that it cannot read, and its name stops.

**After a change of a record or of that policy**, on d06: `docker restart` the gateway's container, then `observability.sh verify`. Until
the restart the gateway goes on with the accounts that it has read. So while it runs, it does not show that the policy is wrong.

`verify` is Loki's alone (its default registry): theOrg's `loki_clients.py verify` signs in on
Loki's routes only and has no check for the other two modes, so their anonymous refusals are
`observability.sh verify`'s (Upgrade, below).

Once loki-gateway is deployed and `loki.asyla.org` resolves, `loki_accounts.py verify` (same
command line, `verify` after the script) checks it end to end: it runs theOrg's
`scripts/loki_clients.py verify --url https://loki.asyla.org --ca-volume ''` with the same registry,
prefix, revision and hub token. It checks `/ready` with no account (200), a push and a query with
no account or a wrong password (401), the push account's push (204) and the query account's query
(200), each refused the other's scope (401), and that a line pushed with
`observability-check-push` reads back with `observability-check-query` (theOrg
`scripts/loki_clients.py` `verify` at `TOOL_REV`).
`--ca-volume ''` means no `--cacert`, so curl trusts its image's own store, which holds Let's
Encrypt's roots. It runs `docker run curlimages/curl` on the workstation and needs both check
accounts. `verify --dry-run` prints its plan and contacts nothing.

`loki_accounts.py verify --registry pushgateway` and `verify --registry prometheus-write` (asyla
#1268) check the two metrics gateways the same way, in the script itself: the account's password
(`deploy-all`, `host-agent-ws02`) is read with the hub token through the tool's `openbao.py`, and
each check is a `docker run curlimages/curl` with verified TLS and the account in curl's config on
stdin. pushgateway.asyla.org: `/ready` 200; `PUT /metrics/job/asyla_verify` with no account or a
wrong password 401, with `deploy-all` 200 or 202; its `DELETE` 202 (cleanup); `GET /metrics` 404
(not an admitted path; theOrg `loki-gateway/gateway.go` at `28b23389`). prometheus-write.asyla.org:
`POST /api/v1/write` with no account or a wrong password 401; with `host-agent-ws02` 204 for a
valid snappy-compressed empty WriteRequest and 204 for one hand-encoded sample,
`asyla_remote_write_verify{job="asyla-verify"} 1` at now (each body a valid remote write, so a
refusal is the account's, never the body's); and `/ready` 200 (prometheus-ingest's `/-/ready`).
The sample then stays in prometheus-ingest alone (its buffer keeps a day): `ingest-federate`
carries only theOrg's scrape-theorg jobs, and `asyla-verify` is not one of them, so it never
reaches the operations Prometheus.

## Deploy

From the workstation, on the LAN:

```sh
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/d06/apps/observability/deploy_role.py
```

It pulls first (`observability.sh images`: every theOrg image, so a newer `latest` replaces the one
d06 has; pushgateway and cadvisor, pinned by version, socket-proxy, pinned by digest, and the holders' pinned images only when missing), then reads the theOrg revision R the
images were built from (`observability.sh digests`, then the registry's provenance attestation of
each digest, every answer hash-checked against its digest; each digest must name exactly one commit,
the images must agree, every theOrg image and the provenance source must be on `REGISTRY`, and R must
be on the theOrg clone's `origin/main`; each pinned image must name exactly one commit too, which may be another than R, below),
then tells d05 the holders' images, then mints alert-relay's wrapped token with theOrg's tool at
`TOOL_REV` (`deploy_role.py`; the tool runs with asyla's hub token, so it stays at a commit asyla
reviewed while the images follow `latest`) and starts the stack (`build_host.py d06 build --only apps --app observability --apply`, which runs
`observability.sh up`), then runs `OBSERVABILITY_REVISION=R observability.sh verify` on d06
(`--only apps` skips build_host's verify phase) and exits 1 when it fails; last it takes the holders' old images off d05's list.
`deploy_role.py --dry-run` prints the plan and contacts
nothing (its header has the steps, 1 to 8). `deploy_role.py --revision-only` (same command line) pulls,
reads R and checks the minting tool, prints `R = <sha>` and stops: no hub token, nothing minted,
nothing started, d05 not contacted. When theOrg changed `scripts/vault_identity.py` or `scripts/openbao.py` between
`TOOL_REV` and R, the deploy stops before the mint: read the change, then bump `TOOL_REV` in a
commit here. On a failure it says which step failed: the mint (nothing
started) or the start (the stack may be partly recreated: run `observability.sh status` and
`verify` on d06). If d06's installed `observability.sh` lists images of another tag, or another pin, d06's
scripts tree is not master yet: after the merge, install it with `build_host.py d06 build --only
bootstrap --apply` (the error prints the whole command). `up` never pulls while a wrapped token is in its environment, since a pull
could outlast the token: a missing image there is an error (a holder's: a warning). `up` recreates each tokened container
with its new token and leaves the others as they are unless their configuration changed. alert-relay is a holder since asyla
#1849, so a deploy recreates `alert-relay-1` only when its pin or its settings change.

A tokened service (none since asyla #1849; the script keeps the mode) starts only when its token is set and not empty. Without it, `up` leaves that
service as it is, running or not, with a warning, and `verify` skips a tokened service that has
neither a container nor a token (a warning). So `observability.sh up` by hand, or a d06 build
without the tokens, starts the rest
and never fails on a component it cannot start. `restart` on d06 refuses unless every token
is set, because `down` removes the tokened containers. After `down`, they come back only with a
deploy. A holder has no token, so a restart of it needs no deploy. Every `up` on d06 starts each holder whose image is
there: after the rest, one by one, and without waiting for it to work (after 120 s Compose is stopped, with a warning). Without its
image `up` leaves a holder as it is, with a warning. `restart` refuses then, because `down` would remove it. A replica never starts one.

`up` starts the rest without the holders. So it does not apply a change of a network's own definition (its entry under the
top-level `networks:` in `compose.yml`, which Compose would have to recreate) while a holder is attached to it. Such a change
needs `restart`, which removes every container first. On d06 `restart` wants every token, so there it is
`observability.sh down` and then a deploy. Moving a service onto or off an existing external network is different: `up`
applies it, as it recreates the container ([Loki on its own network](#loki-on-its-own-network-asyla-1937)).

### A merge is the decision to deploy

Nobody has to start the rest. The nightly script update (02:30) puts master on d05 and d06, and the redeploy on
Thursday at 05:00 deploys it, with nobody watching. So do these in one sitting:

1. Merge to master.
2. Install the scripts, first with `HOST` = `d05`, then with `d06`:

   ```sh
   cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py HOST build --only bootstrap --apply
   ```

3. [Deploy](#deploy), without `--installed`.
4. When this deploy moved a service from its token to its SPIFFE identity, and host-maintenance lists its container in `TOKENED`
   (`runner/heal.py`): merge the change there that takes it out, right after the deploy has verified. Earlier, nothing would heal it if
   it restarted on its spent token. Later, a container that loops would start a heal each hour, which does not help it: no
   service has a token left for a heal to renew.

A heal between the merge of a new pin and its deploy brings the tokens back and goes on without the new pin, with a
WARNING. It pulls nothing and tells d05 nothing about that holder. The holder keeps its old image, and one that is down may stay down
until the deploy.
If d06's scripts are from before a service became a holder, they still count it as one with a token. After a restart it then loops on
its spent token, and the heal is reported as failed, though the other tokens are back. host-maintenance then holds its next scheduled heals for 6 hours.

### What d05 gets

d05 gets the image id of each [holder](#spiffe-holders) and no secret, with
[`holder-image`](../../../d05/apps/workload-identity/README.md#switches). alert-relay's is among them since asyla #1849: after the
first deploy of its move, d05's `hostid/image-digests.json` lists it under `spiffe://theorg.asyla.org/d06/observability/alert-relay`.
Both steps are part of a deploy
without `--installed`:

- **Step 4, before the mint: `add`.** d05 accepts the new image next to the old one. It waits until SPIRE has it. When it
  fails, the deploy stops with nothing minted and nothing started. The added id stays on the list, which does no harm.
- **Step 8, after a `verify` that passed: `only`.** d05 accepts that one image for the holder and no other. When it fails, the
  deploy exits 1, but the stack runs and verifies. Run the deploy again, or the command that it prints. Each holder has at
  most 90 s, and all holders together 180 s (`ONLY_BUDGET`), so more holders never make a deploy longer. A holder for which
  nothing is left is skipped with a WARNING, and the deploy goes on and exits 1 as for a failure: d05 keeps the old image
  id next to the new one until the next deploy.
- When the mint, the start or `verify` fails, step 8 does not run. d05 then accepts both images, so either can run.
- `verify` also fails when a holder still runs another image than `compose.yml` names, because `up` could not recreate it.
  So step 8 never takes the running image off the list.

Without `--installed`, d05 has to answer: no deploy while it is down.

With `--installed` (the hourly heal) the alerts come first. The heal starts each holder if it can. It never waits for one, and
never fails because one does not work. d05 comes last:

- Step 4 (`add`) runs after a `verify` that passed, not before the mint. Until then a holder whose image is not on d05's list
  has no login; it tries again by itself. All holders together have 120 s for this step. They go in the order of `HOLDERS`, so
  alert-relay has the first of it.
- Step 8 (`only`) never runs, because a heal has not shown that the holders work. d05 keeps every image id it has.

Each of these is only a WARNING:

- d05 does not answer, or the step there fails. If d05 lists images for the holder, it gets its identity only when its
  image is among them. If d05 lists none, any image with its compose labels gets the identity.
- Nothing is left of the 120 s. The holder is then skipped.
- d06 does not have the pinned image. Step 4 is then skipped for that holder.
- A holder runs another image than the pinned one.
- The registry cannot give the pinned image's provenance. d06 has the image already, by the digest in `compose.yml`.

One thing about a holder still stops a heal: the pinned image's provenance does not name exactly one theOrg commit, or
that commit is not on theOrg's `main`. Then the image is not one that theOrg published from `main`.

### A holder without a login

It tries again by itself, and is unhealthy after 15 minutes without a login to OpenBao (loki-gateway after a restart: sooner, below). Nothing else in the stack needs it to start:

- `up` does not fail for it. The other containers are started first.
- A deploy fails, at `verify`. The rest runs, and step 8 does not.
- A heal only warns, so host-maintenance does not hold the next one because of it.
- `ContainerUnhealthy` reports it once it is unhealthy. For alert-relay that alert goes through the relay itself (below).

What stops meanwhile:

- alert-relay: while it runs, nothing. It goes on filing and emailing alerts with the secrets that it has read, and it never exits
  for lack of a login. Its `/healthz` answers 503 after 15 minutes without a login, and then it turns unhealthy. After a restart it
  has read nothing: at its start it waits up to 60 s for a login, then serves without one. Until its first login it files nothing
  (theOrg `alert-relay/relay.py`, observability PR 403), and it holds no ping URL, so it pings nothing. The alert about it,
  `ContainerUnhealthy`, goes through the relay itself, so after a restart it has no way out. What reports that needs no OpenBao: asyla's d03 monitor of the status entry `host-certificate-d06` (d06's
  identity) and of the drill's `alert-path-drill-d06`, and the healthchecks.io Watchdog check, which goes down when the relay's pings
  stop ([Restart behaviour](#restart-behaviour)).
- emporia-collector: no new Emporia data until its login. It needs OpenBao only to sign in to Emporia, so one that has done that goes on.
- scrape-proxy: Home Assistant's metrics go on with the token that it has already read. After a restart it has read none. Then it
  answers 503 for them until its login, and the trends Prometheus gets no Home Assistant data. On d06 nothing else is lost: theOrg's
  job for OpenBao's own metrics, which also goes through the proxy, is not loaded here (`THEORG_SCRAPE=false`).
- loki-gateway: while it runs, nothing. It goes on with the accounts that it has read. Its `/healthz` answers 503 from 15 minutes after
  the lease of its last login ended, and then it turns unhealthy. After a restart it does not listen until it has its login and has read
  all its accounts. Until then every push and query through `loki.asyla.org` fails, and it is unhealthy after about 2 minutes.
  alert-relay is not affected, as it uses `loki:3100` directly. Both Vectors are: communications-vector-1 pushes through
  `loki.asyla.org` since theOrg #1892, and observability's own vector-1 since asyla #1935. A push the gateway does not
  accept is lost, not held (Vector 0.56 drops a batch answered 401; `check_vector_sink`).

**When the policy of scrape-proxy's role refuses the read**, its login still works. So it stays healthy, and no alert fires: the
trends Prometheus has no rules. While it holds Home Assistant's token, nothing is missing either, until it restarts or Home Assistant
refuses that token. So after every change of that policy, on d06: `docker restart scrape-proxy-1`, then `observability.sh verify`.

**A holder that loops** is another case: with wrong settings it exits at once, and Docker starts it again. No heal
looks for that, and new tokens would not help. Correct `compose.yml`, and deploy. Two things report it:

- `ContainerRestartLoop` (theOrg `alerts/containers.yml` at 1901222): 3 starts in 10 minutes, and running less than 90% of the time. It
  should fire here; that is read from the rule, not tried.
- host-maintenance's monitor, with "restarted Nx since last check".

**A rebuilt d06** has holders without a login. A person has to approve the host first
([A rebuilt host](../workload-identity-agent/README.md#a-rebuilt-host)). Until then no agent runs, and the agent's app may not have made its
volume. `observability.sh up` makes an empty one, as Docker would not start a holder without it. The holders
wait and turn unhealthy, and the deploy's `verify` fails. The rest runs, but alert-relay files no alert until its login, so
only d03's monitor and the Watchdog check report this. The
agent's app uses that volume later; its compose warns each time that it did not make it. The deploy puts the images' ids on
d05 before the start. Once the host is approved and its agent runs, the holders sign in by themselves. Then run the deploy
again, for `verify` and step 8.

### The move of alert-relay (asyla #1849)

alert-relay signs in by its SPIFFE identity, with no wrapped token, since the commits of asyla #1849 (asyla-hosts draft MR 13). Its
first pin was theOrg's 3572ad8, the merge of observability PR 403. Before it: the alert-path drill has passed
([d05's Holders](../../../d05/apps/workload-identity/README.md#holders)). There is nothing to do in Gitea
([A new version of a pinned image](#a-new-version-of-a-pinned-image), step 4). In one sitting:

1. Merge MR 13 to master.
2. Install the scripts on d04, d05 and d06, with the command in [A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy),
   step 2.
3. [Deploy](#deploy) with `deploy_role.py`, without `--installed`. Its `verify` has to pass.
4. Check, on d06 unless said otherwise:
   - No wrapped token. This prints names only, and `OPENBAO_WRAPPED_TOKEN` must not be among them:

     ```sh
     docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' alert-relay-1 | cut -d= -f1 | grep '^OPENBAO_'
     ```

   - A restart logs in again: `docker restart alert-relay-1`, then `observability.sh verify`. It reads
     `alert_relay_openbao_login_current{mode="spiffe"}` 1 (`check_relay_login`).
   - A login with the relay's identity as another holder's role is refused.
   - d05's `hostid/image-digests.json` has the relay's image id, as `docker image inspect -f '{{.Id}}'` prints it on d06 for the
     image in `compose.yml`.
5. Merge host-maintenance MR 5, which empties `TOKENED` (step 4 of [A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy)).

Open, not decided: the plan recommends the read-only Docker proxy first (asyla #1824). Nothing here changes for it.

### vector-1 by SPIFFE identity (asyla #1935)

Why: vector-1 pushed to `loki:3100` with no account. It now pushes through loki-gateway (`https://loki.asyla.org`) as the
Loki account `vector-observability`, whose password it reads from OpenBao after signing in as `spiffe-observability-vector`
(secrets-vault 9e401e41, #97). Its image is theOrg's `observability-vector-spiffe` (first published from observability
14476a2c, PR 407), pinned by digest in `compose.yml` like the other holders. Order, each step done before the next:

1. Asyla-hosts MR !28: record the account (`loki_accounts.py --registry loki`), merge, install the scripts on d06
   ([A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy), step 2) and run `deploy_role.py`.
2. MR !29 merged, then `build_host.py d05 build --apply --only apps --app workload-identity` (the role and holder on d05).
3. Nothing to do in Gitea: it keeps the pinned image ([A new version of a pinned image](#a-new-version-of-a-pinned-image), step 4).
4. Before merging this, never during a deploy, from a checkout of this change (d06 only; nothing of the stack started, nothing minted):
   `cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/d06/apps/observability/deploy_role.py --vector-precheck`.
   It must pass all three: (1) a throwaway container with vector's labels signs in as `spiffe-observability-vector` and reads
   its record, (2) loki-gateway answers 204 to one push as `vector-observability`, (3) master's `observability-vector` is on
   d06 and vector-1 runs it. Its line is labelled `forwarder="vector-observability-precheck"`: never counted as vector-1's.
5. Merge this; at once push a revert branch of the merge and open its MR, unmerged. Then install the scripts on d05 and
   d06, and [deploy](#deploy) with `deploy_role.py`; its `verify` has to pass.

`verify` checks, in order: `check_vector_signin` (vector-1 running and healthy within 90 s, one reading in a heal, so a
SecretSpec that failed to read the password fails here; then no `vector-spiffe: `, `vector-entrypoint: LOKI_TLS` or
`vector-entrypoint: LOKI_PUSH_PASSWORD` line
in vector-1's log since it started), then `check_vector_logs` (lines labelled `forwarder="vector-observability"` in Loki)
and `check_vector_sink` (the loki sink's answers on `:9598`: no 401, 403 or error, 204s present). `check_vector_sink` reads
Vector's counters since vector-1 started, so after one batch that was not retried (an error, a 401 or a 403) verify keeps
failing until the cause is fixed and `docker restart vector-1` clears the counters.

Risks: vector-1 starts Vector only after SPIRE and OpenBao answer; until then it ships nothing and verify's vector probes
(and the `vector-1` wgets in other checks) fail. A wrong or missing account loses lines: Vector 0.56's loki sink drops a
batch answered 401 and does not retry, so `check_vector_sink` is the signal, not a backlog.

Back-out: after the deploy, roll back if `check_vector_sink` shows no 204s or any 401, 403 or error, or `check_vector_logs`
finds no `forwarder="vector-observability"` line from vector-1 since its start within about 5 minutes. Rollback: merge the
revert MR of step 5, install the scripts on d06 and run `deploy_role.py`: vector-1 goes back to `observability-vector`
at `OBSERVABILITY_TAG`, pushing to `loki:3100` with no account.

### Loki on its own network (asyla #1937)

Why: Loki takes a push from anything that reaches it, with no account (`auth_enabled: false`, on HTTP `3100` and gRPC `9096`).
Asked "Once #1935 is done, should Loki refuse unauthenticated pushes?", the operator answered "Yes, after #1935" (2026-12-06).
Since #1935 every forwarder pushes through loki-gateway with its own account, so Loki left `observability-net` for
`observability-loki` (`loki-net`), an internal network made by `ensure_networks` like `observability-push` and
`observability-ingest`. Only loki-gateway (upstream), the operations Prometheus (scrape), alert-relay (reads, still
`http://loki:3100`) and Alertmanager (Loki's ruler posts to `alertmanager:9093`) join it. From `observability-net`
(both Vectors, Caddy, the exporters, emporia-collector, scrape-proxy and the rest) Docker's DNS no longer answers `loki`,
and neither `3100` nor `9096` can be reached. A bare `loki` may still resolve through `search asyla.org` (`ndots:0`)
to `loki.asyla.org`, d06's Caddy in front of the authenticated gateway, where both ports are closed. A push through
`https://loki.asyla.org` with no account gets 401 from the gateway. The verify probes that read Loki
(`observability.sh vector_lines`, `docker_ro_check.sh loki_lines`) ask from inside `loki-1` (`127.0.0.1:3100`, busybox
wget, no account), as `alert-test` already pushed its line.

Not `auth_enabled: true`: `X-Scope-OrgID` names a tenant, it is not a credential, so any caller could still push with
a made-up one; every reader and the ruler's tenant directory would change; and gRPC `9096` would stay open.

Accepted, as for `push` and `ingest`: the four other members of `observability-loki`, and anyone with `docker exec` on
d06, can still push with no account. Reads are unchanged: alert-relay and the scrape still need no account.

The deploy applies it with a plain `up`, nothing taken down first: `up` recreates Loki, the operations Prometheus and
Alertmanager on their new networks, then starts each holder by itself (`up --no-deps`), which recreates loki-gateway
and alert-relay on theirs (measured with Compose v5.8.1, d06's version, on a throwaway project, 2026-12-07). This is
not the network-definition case of [Deploy](#deploy): `observability-net`'s definition is unchanged, and
`observability-loki` is external and made beforehand (`ensure_networks`). Between Loki's recreation and loki-gateway's,
the gateway cannot reach Loki and answers 502; Vector retries a 5xx, unlike a 401 (Vector 0.56.0
`src/sinks/loki/service.rs`, `LokiRetryLogic`: every server error but 501, and 429). vector-1's settings do not change,
so it is not recreated.

In one sitting, after the MR is reviewed and the operator has said yes in the session that deploys:

1. Read the baseline: each forwarder's lines in 5 minutes and newest line (`vector-communications`, `vector-observability`),
   and each Vector's loki sink answers (`check_vector_sink`'s counters on `:9598`).
2. Merge; at once push a revert branch of the merge and open its MR, unmerged.
3. Install the scripts on d05 and d06 ([A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy), step 2), then
   [deploy](#deploy) with `deploy_role.py`; its `verify` has to pass.
4. Check on d06:
   - `docker network inspect observability-loki`: internal, its members exactly loki-1, loki-gateway-1, prometheus-1,
     alert-relay-1 and alertmanager-1; loki-1 on no other network.
   - From vector-1 and communications-vector-1, `wget http://loki:3100/ready` fails. Test the port, not the lookup: a
     bare `loki` may still resolve through `search asyla.org` to `loki.asyla.org` (d06's Caddy, in front of the
     authenticated gateway), where `3100` and `9096` are closed.
   - No address on `observability_observability-net` belongs to loki-1
     (`docker network inspect observability_observability-net`); its old address may have been given to another
     recreated container, so an answer there is checked against that list, not read as Loki.
   - With no account, a push to `https://loki.asyla.org/loki/api/v1/push` gets 401.
   - Both forwarders' loki sinks have new 204s and no 401, 403 or error, and their newest lines stay fresh at about the baseline rate.
   - alert-relay's logql queries succeed (`alert-test`), `up{job="loki"}` is 1, and the ruler reaches Alertmanager: one
     `{job="loki-ruler-selftest"}` line pushed inside loki-1, under a short Alertmanager silence of `LokiRulerSelfTest`,
     shows that alert in Alertmanager (silenced, so nothing is filed).

Back out: when a forwarder's sink shows a 401, 403 or error, or no new 204 for 5 minutes, or alert-relay, the scrape or
the ruler cannot reach Loki: merge the revert MR of step 2, install the scripts on d06 and run `deploy_role.py`. Its `up`
puts Loki back on `observability-net` and the four others off `observability-loki`, which stays, empty and internal
(`down` never removes a network). Pushes then work again as they did before; no data moves.

## Hardware alerts (asyla #610)

asyla's hardware checkers write `asyla_hw_problem{host,key,severity} 1` (one series per open
problem, severity `warning` or `urgent`) and `asyla_hw_check_last_run_timestamp_seconds{host,checker}`
into node_exporter textfiles. The job `asyla-hw` (`prometheus/scrape/asyla-hw.yml`) scrapes d01-d07
and vmh01-03 on `:9100` and keeps only `asyla_hw_*`; the rules (`prometheus/rules/asyla-hw.yml`)
alert through Alertmanager and alert-relay, which files a task in asyla/asyla-hosts (`alert_repo`),
named `HOST:hw:KEY`. Both directories are mounted by `compose.yml` on theOrg's deployer hooks
(DEPLOY.md at 04f3170). Each target carries its short name as `host` (`up{job="asyla-hw",host="d01"}`;
asyla #1686), with `honor_labels`, so a checker's own `host` wins (d03 serves `host="nas01"`).

The stack's own jobs get `host="d06"` from `STACK_HOST` (theOrg 18921fc, #1681): `observability.sh`
sets it to `hostname -s` and `compose.yml` passes it to the operations Prometheus. Only `prometheus`
(the self-scrape job) and `pushgateway` (its series are other hosts') stay without `host`.

| Checker | Host (served by) | Runs | Stale after |
| --- | --- | --- | --- |
| `nas-smart` | nas01 (d03's `smart.prom`) | hourly at :17, TrueNAS cron job 9 (hub `tools/export_nas_smart.py`) | 3h |
| `vmh-health` | vmh01-03 (`asyla-vmh-health.prom`) | hourly, host-maintenance's monitor (`vmh/health.sh`; its */15 schedule runs hourly on GitLab Free) | 3h |
| guests | d01-d07 (`~/maint/guest-health.prom`) | hourly, host-maintenance's monitor | 3h |

- `AsylaHwProblemUrgent`: fires at once; `AsylaHwProblemWarning`: after 10 minutes. Both keep firing
  15 minutes after the series goes, so a missed scrape does not close and reopen the task.
- `AsylaHwCheckerStale` (warning): a checker's last run is older than its limit above.
- `AsylaHwCheckerMissing` (warning, 30m): an `asyla-hw` exporter answers with no checker series, or
  there is no nas01 series at all. An exporter that does not answer is theOrg's `ScrapeTargetFailing`.

What to do: read the checker's own output for the key. nas01: `status.json` (host-maintenance's
`[[status]] nas01-smart`); a vmh: `vmh/apply.sh health NODE`; a guest: host-maintenance's
`maint_host.py check`. A stale or missing checker: is its schedule running, and is its textfile in
the node_exporter's textfile directory?

Check before a deploy (prom/prometheus:v2.55.1 is the base of theOrg's image at 04f3170):

```sh
docker run --rm -v "$PWD/d06/apps/observability/prometheus:/r:ro" -w /r/tests --entrypoint promtool prom/prometheus:v2.55.1 test rules asyla-hw_test.yml
```

theOrg's `scripts/check_deployer_rules.sh <image> d06/apps/observability/prometheus/rules
d06/apps/observability/prometheus/tests` also checks every rule has a `runbook_url`, with the image
d06 runs. A changed, added, renamed or removed rule or scrape file reaches Prometheus at the next
`up`, so a deploy loads it; no restart by hand. compose does not look inside a mounted directory, so
`observability.sh` puts a sha256 of both directories' files in a label on `prometheus`, and `up`
recreates that container, and no other, when it changes. The first `up` with the label recreates
`prometheus` once, whatever changed. Until an `up`, a file that only reached d06's scripts tree is
not loaded.

## Workload identity (asyla #1745)

`prometheus/scrape/workload-identity.yml` watches theOrg's workload-identity stack (SPIRE and the
host certificate issuer on d05, an agent on d05 and d06), from theOrg's
`examples/workload-identity/scrape/workload-identity.yml` at 5abcf143 with asyla's names. The rules
are theOrg's `alerts/theorg/workload-identity.yml`, in the prometheus image from 5abcf143 on
(`MONITOR_THEORG`), and depend on the job names, the `host` labels, `honor_labels` on the issuer's
job and the last job's four addresses and relabelling.

| Job | Target | verify |
| --- | --- | --- |
| `workload-identity-issuer` | `d05.asyla.org:9987` | `OTHER_STACK_JOBS`: there, health not judged |
| `workload-identity-server` | `d05.asyla.org:9988` | the same |
| `workload-identity-agent` | `d05.asyla.org:9989`, `d06.asyla.org:9989`, `d03.asyla.org:9989` | the same, all three and no other |
| `workload-identity-endpoints` | `blackbox-exporter`, for four addresses at `https://spiffe.asyla.org` | `STACK_JOBS`: up |

- The first three are another stack's, so they do not fail a deploy here, nor a replica's (the ports
  admit only d06). A new host's agent goes into the scrape file and `OTHER_STACK_JOBS` together.
- `workload-identity-endpoints` is this stack's own `blackbox-exporter`, which answers 200 also when
  the probe fails, so it reads up with d05 stopped, on a replica too. It reads down when
  `blackbox-exporter` lacks a module (`http_oidc_discovery`, `http_jwks`, `http_spiffe_bundle`,
  `http_pem_certificate`: images from 5abcf143 on).
- Deploy it only when the stack answers on both hosts: a target that does not answer is an alert.
  Then use a deploy that pulls (not `--installed`), so both images are at 5abcf143 or later. What
  `latest` was built from, read-only, from the workstation (the same for `observability-blackbox-exporter`,
  and for what d06 runs with `@sha256:...` from `observability.sh digests`):

  ```sh
  docker buildx imagetools inspect gitea.asyla.org/theorg/observability-prometheus:latest --format '{{json .Provenance}}' | grep -F vcs:revision
  ```

Check the scrape files before a deploy: `bash scripts/tests/test_d06_scrape_files.sh` (promtool, in
Docker); the two lists against them: `python3 scripts/tests/test_d06_deploy_role.py`.

### The alert path drill (asyla #1849)

Before alert-relay signs in by SPIFFE, an alert path that needs no OpenBao has to be shown to work with
d06's identity gone (theOrg's plan workload-identity-spiffe, "Rule for every task that moves a holder";
theOrg #1125). The operator chose a simulated drill (2026-12-05). The path is d03's host-maintenance
monitor: its `[[status]]` entry `alert-path-drill-d06` (`mail = true`) reads
`/mnt/docker/AlertPathDrill/status.json` and mails `[URGENT]` with its own SMTP login.

`theorg/alert_path_drill.sh` is theOrg observability's `scripts/alert_path_drill.sh`, vendored
byte-identical: `alert_path_drill.sh` is theOrg's blob `6b4d23f8fd2e59aee1c5502d5c7fe7dda5e33eaf`
(PR 403's merge commit 3572ad8, the same blob as its head addb8b9; compare `git hash-object` with `git rev-parse <commit>:scripts/alert_path_drill.sh`
in theOrg observability). Its header is the manual. Update it only by copying a later theOrg commit's
file whole, with the blob here; `bash scripts/tests/test_d06_alert_path_drill.sh` checks both.

It runs on d06 as `docker`, from the installed scripts tree, `~/scripts/d06/apps/observability/theorg/`:

- `init` writes a clean status file and nothing else (no docker call). Run it once after the install,
  and before the `[[status]]` entry reaches host-maintenance main, or the monitor mails "unreadable".
- `check` only reads: spire-agent, emporia-collector's login, alert-relay, the status file.
- `start` is the drill: it stops spire-agent for up to 30 minutes, restarts emporia-collector, and
  writes a DRILL "certificate has expired" problem that stays 75 minutes. Only with the operator's
  approval of the run. A background job undoes it; `stop` undoes it at once (`stop --force` starts
  spire-agent in any case). After a reboot of d06 during a drill, run `stop`.

The status entry stays after the drill: a clean file never goes stale (`max_age_minutes = 5256000`).

## cAdvisor (asyla #1694)

Per-container CPU, memory and network use for every container on d06 (theOrg #1669): theOrg's
cAdvisor piece, `compose.cadvisor.yml` at 7c200a7 (observability#395), folded into `compose.yml`
as service `cadvisor` (`ghcr.io/google/cadvisor:0.61.1`, upstream, pinned by version, pulled only
when missing) with `SCRAPE_CADVISOR=true` on the operations Prometheus, which scrapes it as job
`cadvisor` (`host="d06"` from `STACK_HOST`). Its series are `container_*` with `name`, `project`
and `service` (theOrg `prometheus/scrape-optional/cadvisor.yml`), about 49 per container.

It runs unprivileged (every capability dropped, read-only, `no-new-privileges`), capped at 0.25 CPU
and 256 MiB, and mounts the Docker socket and containerd's directory read-only, each full control
of the host. d06's storage driver is `overlayfs` (the containerd image store), so cAdvisor's docker
factory needs a containerd client: d06's daemon uses the system containerd
(`docker info --format '{{.Containerd.Address}}'` read `/run/containerd/containerd.sock`,
2026-12-01), so `CADVISOR_CONTAINERD_DIR` keeps its default, `/run/containerd`. Never point it at
a path d06 does not have: Docker would create an empty directory there, and a
`/run/containerd/containerd.sock` directory stops dockerd starting its own containerd (theOrg
`DEPLOY.md`, "Optional pieces"). Check after a deploy:
`count(container_memory_working_set_bytes{job="cadvisor",name!=""})` is about d06's container
count (`count(docker_container_running{host="d06"})`); near 0 means the docker factory did not
register (cAdvisor's log, `factory.go`). No alert covers that; `verify` checks only that `cadvisor-1` is
healthy and its target up.

## Restart behaviour

After a reboot of d06 or a Docker restart, no service loops on a spent token: none has one. Until then a tokened service
started again under `restart: unless-stopped` with a spent wrapping token, exited on it and looped until the next deploy:
the two metrics gateways until asyla #1848 (no metrics got in through them meanwhile), and alert-relay until asyla #1849
(no alert was filed or emailed, including the alerts about the loop).

A [holder](#spiffe-holders) has no token to spend, so it does not loop: it signs in again by its SPIFFE identity once
d06's agent runs. No heal is needed for it ([A holder without a login](#a-holder-without-a-login)). alert-relay files and emails
again from its first login. emporia-collector then
backfills what Emporia still holds. scrape-proxy does not: the Home Assistant trends have a gap from the restart to its login.
Each of the three gateways (holders since asyla #1835 and #1848) takes requests again once it has read its accounts; until
then no logs or metrics get in through it.

alert-relay's delivery counters (`check_delivery`, Upgrade, below) belong to its process, so a restart clears them
(`prometheus_client` counters, theOrg `alert-relay/relay.py:263-285` at 3572ad8). A deploy no longer does: it recreates
`alert-relay-1` only when its pin or settings change, as it passes no token. Once the cause of a counted failure is fixed, run
`docker restart alert-relay-1` on d06, then `observability.sh verify`.

A reboot comes without anyone deciding it: host-maintenance's `os` rota patches d06 on Fridays
(host-maintenance `setup/schedules.py:75-77` at f7b027c, `config/maintenance.toml:55`) and reboots
when the host says one is required (`remote/maint_host.py:301-306`). What notices a container that loops: host-maintenance's restart
count, a "container ... restarted Nx since last check" warning for each (`runner/maint.py:295-298`).

What notices a relay with no login, since it files nothing (above), needs no OpenBao:

- the watchdog ping (`ALERT_WATCHDOG_PING="on"`): the healthchecks.io dead-man check, since
  Alertmanager's Watchdog reaches it only through alert-relay: a relay that holds no ping URL
  sends no ping, and the check goes down;
- asyla's d03 monitor, of the status entries `host-certificate-d06` and `alert-path-drill-d06`.

The recovery was asyla's own heal, host-maintenance `runner/heal.py` (at 506c735): the `heal` job
(`.gitlab-ci.yml:124-141`) runs it hourly after the `monitor` schedule, or on a web run with
`TASK=heal`. alert-relay no longer loops, and host-maintenance draft MR 5 empties `TOKENED`. Once that is merged, no heal
redeploys for a spent token. How the heal worked until then: when alert-relay looped on a
spent token (its `TOKENED`), it ran `deploy_role.py --installed`, logging in as
`asyla-redeploy-apps` (`runner/redeploy.py` `login()`): a new token on the images d06 already has,
no pull. It is not an update, so it is not held by the 36 h backup gate that holds the weekly
redeploy; until asyla #1550 it pulled `latest` and was held, and a d06 backup that kept ending
`warn` (the ticketing mirror, 2026-11-24 on) left the stack looping from the 2026-11-27 reboot
until a deploy by hand. After a failed heal it waits 6 hours (`heal-state.json`); a run with `TASK=heal` by hand
does not wait. A holder that does not work never makes a heal fail. The job also
arms communications' mail relay (asyla #657: its relay branch, once merged, sends a wrapping token
over ssh's stdin to `d06/apps/communications/communications.sh relay-arm`; the communications
README, Mail relay). The deploy above (`deploy_role.py`, add `--installed` to start again on the
same images) remains the recovery by hand. theOrg's own heal (`scripts/heal_spent_tokens.py`,
f757911) is the Mini's and does not run here.

## On, off, and what turns each on

On: alert tasks (alert-relay files each alert as a task in Vikunja, on `https://vikunja.asyla.org`,
the relay's `VIKUNJA_URL` default, with its Vikunja token; `ALERT_PROJECTS="asyla=170 theOrg=169"`
in `observability.sh`: 170 is asyla's child of theOrg's `Alerts` project and the default, as the
first entry, and 169 is theOrg's child, for an alert whose `alert_repo` label's owner part names
theOrg, case-insensitive; any other alert files in 170, and one in a project Vikunja refuses falls
back to 170 with a Routing note; theOrg alert-relay, and theOrg `DEPLOY.md` at b5bd228,
"alert-relay on d06 (asyla)". User `svc-alert-relay-d06` gets write on 169 from theOrg ticketing
8c1cc236 (theorg #1277), live after d06's next ticketing redeploy; every rule in theOrg's
`alerts/theorg/` carries `alert_repo: theOrg` at 04f31709 (theorg #1278); `ALERT_TEST_PROJECT=theOrg alert-test`, below, proves it), critical
alerts by email (Alertmanager's email piece posts them to alert-relay, which sends them to
`ALERT_EMAIL_TO` through `smtp.gmail.com:587` with the SMTP login), the delivery ping (alert-relay
pings its healthchecks.io check with `observability-delivery-ping-url` after each delivery and
after its Vikunja self-test, at start and then daily: success, or the check's `/fail` when Vikunja
refused; theOrg `alert-relay/relay.py` `record_delivery`, `record_selftest`), the Watchdog ping
(Alertmanager's watchdog piece, `ALERT_WATCHDOG_PING="on"` in `observability.sh`: the always-firing
Watchdog goes to alert-relay's `/watchdog` every 5 to 6 minutes, and the relay pings the
healthchecks.io check with `observability-watchdog-ping-url`; `""` turns it off), the trends Home
Assistant job (through scrape-proxy), emporia-collector, and Vector's container-log pipeline
(`VECTOR_DOCKER_LOGS`, reading the Docker API through docker-ro-proxy as theOrg's
`compose.docker-ro-proxy.yml` does, in place of its `compose.docker-socket.yml`):
this stack's own container logs to Loki through loki-gateway (`https://loki.asyla.org`, account `vector-observability`,
since asyla #1935; before it over plain HTTP inside `observability-net`), and their
`CHRONICLE_EPISODE` lines to memory-system's Vector on the Mini. At 7572365 it was off, because its
Loki sink named `/etc/loki-ca/root_ca.crt`; at f757911 no Vector file names a CA or has a tls block.

alert-relay's log lines are on too: for an alert with a `logql` annotation the relay runs it
against `LOKI_QUERY_URL`, here Loki itself at `http://loki:3100` on `observability-loki`, from
`LOGQL_LOOKBACK_SECONDS` (900) before the alert's start to now, and puts the newest lines in the task it
opens (theOrg `alert-relay/relay.py` `log_section` at b5bd228). Loki has `auth_enabled: false`
(theOrg `loki-config-http.yaml` at b5bd228) and plain HTTP, as Prometheus reaches it (and `verify`'s queries, with loki-1's own wget to
`127.0.0.1:3100` since asyla #1937; vector-1 pushes through loki-gateway since asyla #1935).
The relay fetches only with its query password as well (`loki_password`, `ALERT_RELAY_LOKI_KV`),
which it sends as Basic auth `alert-relay:<password>`: Loki ignores it, and loki-gateway would
check it were the relay to query through the gateway. At b5bd228 the only theOrg rule with a `logql` annotation is
`loki-rules/selftest.yml` (`LokiRulerSelfTest`), so today lines appear for the self-tests
(`alert-test`, below) and any later rule with one.

`vector-1` and `docker-state-exporter-1` no longer mount the Docker socket: they read the Docker
API through `docker-ro-proxy-1`, which lets each make only the GET calls its label names (theOrg's
`compose.docker-ro-proxy.yml` at 08ae3c6; [Docker socket behind a read-only
proxy](#docker-socket-behind-a-read-only-proxy-asyla-1844)). The proxy mounts the socket, and
`cadvisor-1` still does, with containerd's socket directory and `/` at `/rootfs`, all read-only, as
theOrg's `compose.cadvisor.yml` binds them ([cAdvisor](#cadvisor-asyla-1694)). The bind's `:ro`
does not make the Docker API read-only: whatever can connect to the socket has the whole API.
Vector's only inputs are `internal_metrics` and `docker_logs` limited to compose project
`observability` (theOrg `vector.toml` and `vector-docker-logs.toml` at f757911).

The delivery ping and the Vikunja token go on together. Holding the ping URL without a token that
can read project 170, the relay's self-test fails at its first start and pings the check's
`/fail`, which takes the check down and pages (theOrg `alert-relay/relay.py` `delivery_selftest`,
`record_selftest`). So user `svc-alert-relay-d06`, its token record and the vault grant
(secrets-vault#46) come before the deploy that names them. To turn the ping off, drop
`ALERT_RELAY_DELIVERY_PING_KV` from `compose.yml`, and want `delivery_ping_url=0` in `check_tokened` and no
`check_delivery`. The relay has no `IDENTITIES` line since asyla #1849: its records are its role's policy's.

`ALERT_PROJECTS` goes to alert-relay only, as in theOrg's `docker-compose.yml` at b5bd228.
`GITEA_URL`, `GITEA_ALERT_REPO`, `ALERT_REPOS` and `ALERT_RELAY_FORGE_KV` are gone: the relay no
longer reads them and has no Gitea fallback (theOrg `DEPLOY.md` at b5bd228).

The Gitea alert side was retired on 2026-11-07, on the operator's go-ahead (asyla hub backlog
`2026-11-07-d06-retire-the-gitea-alert-side`). secrets-vault#48 dropped the vault read grants on
`secret/hubs/asyla/observability-alert-relay-gitea-token`. `asyla/alerts` is archived and kept
with its 5 closed issues, which other backlog items cite. The gitea user `asyla-alert-relay` and
its team `asyla/alert-filers` are deleted, and the user's token with them. The vault record is
left holding that dead token: only root can delete it.

The Loki gateway is on (theOrg's option B, asyla #1268), so callers off this host push logs to and
query Loki at `https://loki.asyla.org`, each with its own account. It is theOrg's `loki-gateway`
service (`compose.yml`) with d06's settings: `LOKI_GATEWAY_TLS` off, so it serves plain HTTP and
needs no step-ca, provisioner or `loki-ca` volume (theOrg `loki-gateway/main.go`, `loadConfig`
returns before them); no published port; the accounts of `loki-clients.toml`, read from
`secret/hubs/asyla/own/loki-clients/<name>` (Secrets, above). TLS ends
at d06's Caddy, which reaches the gateway on `loki-edge` only (Names, above). The gateway reaches Loki on
`observability-loki` ([Loki on its own network](#loki-on-its-own-network-asyla-1937)). alert-relay stays
on `loki:3100` inside the stack; Vector pushes through `loki.asyla.org` as `vector-observability` since asyla #1935
([vector-1 by SPIFFE identity](#vector-1-by-spiffe-identity-asyla-1935)). A replica runs no gateway: it would read production's OpenBao. The volumes `loki-tls` and
`loki-gateway-auth` on d06, from the first deploy, are unused; deleting them is the operator's
decision.

The two metrics gateways (theOrg's route modes, asyla #1268 items 3 and 4) run from the same image, at loki-gateway's pin,
with `LOKI_GATEWAY_MODE` set. Each signs in by its own SPIFFE identity, as loki-gateway does, with no token (asyla #1848),
and has its own accounts and prefix (Secrets, above). Each is on
`observability-net` (OpenBao), `loki-edge` (Caddy) and its own upstream's network:

- prometheus-write-gateway (`remote-write`), `https://prometheus-write.asyla.org`: admits only
  `POST /api/v1/write` with a push account and forwards it to prometheus-ingest on `ingest`;
  `/ready` is open and forwarded to the upstream's `/-/ready`; every other path is 404,
  Prometheus's query, admin and federate paths included. It starts once prometheus-ingest is
  healthy (`depends_on`), and its healthcheck is theOrg's `/loki-gateway healthcheck` (`GET
  /ready`, so prometheus-ingest's `/-/ready`, and `/healthz`).
- prometheus-ingest is the ingest Prometheus (theOrg DEPLOY.md, "Where the writes go";
  `compose.ingest.yml` at `04f31709`): the operations image with `PROMETHEUS_MODE=ingest`
  (`/etc/prometheus/ingest.yml`, globals only: no scrape job and no rule), its receiver on, its
  only network `ingest`, no port, 1 day or 2 GB kept, whichever first: a buffer, not history. Its
  data is under `OBSERVABILITY_ROOT` like the other Prometheus data. It reads nothing off the host,
  so it runs on a replica too (empty there: no gateway writes to it).
- the operations Prometheus federates it: `FEDERATE_INGEST=true` with
  `FEDERATE_INGEST_HOST=prometheus-ingest` and `FEDERATE_INGEST_PORT=9090` makes theOrg's
  entrypoint write the job `ingest-federate` (`/federate` with one `match[]` per job name in its
  `scrape-theorg/`, `honor_labels`), whatever `MONITOR_THEORG` says; its own receiver stays off.
  With `MONITOR_THEORG` on too the entrypoint refuses to start unless `THEORG_SCRAPE=false`, which
  d06 sets (theOrg's rules, below). So the remote-write path end to end:
  the Mini's agent writes to `https://prometheus-write.asyla.org` with its account, Caddy hands it
  to prometheus-write-gateway on `loki-edge`, the gateway checks the account (its record read from OpenBao at start) and
  forwards to `prometheus-ingest:9090` on `ingest`, and the operations Prometheus reads it from
  there by `ingest-federate`. `observability.sh verify` checks prometheus-ingest's `/-/healthy`
  from `prometheus-1` on `ingest`, the `ingest-federate` target up, and the gateway's `/ready` 200;
  `loki_accounts.py verify --registry prometheus-write` checks a write with the account (204,
  above).
- pushgateway-gateway (`pushgateway`), `https://pushgateway.asyla.org`: admits only `PUT`, `POST`
  and `DELETE` on `/metrics/job/...` with a push account and forwards it to `pushgateway:9091` on
  `push`. The pushgateway is on `push` alone (off `observability-net`, no published port), so
  this gateway is the one way in; the operations Prometheus scrapes it there by service name
  (theOrg's `prometheus/scrape-stack/pushgateway.yml`).
- theOrg's rules: `MONITOR_THEORG=true` (on since the Mini's agent, theorg #1269, pushes, 2026-11-23;
  asyla #1268) makes theOrg's entrypoint copy its `alerts-theorg/` into the rules the operations
  Prometheus reads, so they run on the federated series. Every one carries `alert_repo: theOrg`,
  so alert-relay files it in 169. `THEORG_SCRAPE=false` leaves out `scrape-theorg/` (those jobs
  scrape `host.docker.internal`, which here is d06, not the Mini). `MONITOR_THEORG` also copies one
  communications scrape set: `COMMUNICATIONS_REMOTE=true` (theOrg's communications-placement is
  d06) picks `remote/`, the one job `chat-api` at `theorg.asyla.org:443` over verified https, so
  `ChatApiUnavailable` watches d06's chat-api; `local/`'s four `host.docker.internal` jobs would
  read down here (chat-api and the NATS exporter are published on 127.0.0.1 only). From d06's
  `observability-net`, blackbox-exporter's `http_2xx` probe of `https://theorg.asyla.org/metrics`
  read success, 200, TLS (2026-11-23). verify wants a `chat-api` target at `theorg.asyla.org:443`
  (`OTHER_STACK_JOBS`; one at `local/`'s address fails it) but does not judge its health: that needs communications and internal-access, which d06's build
  starts after this stack, and a replica has neither; `ChatApiUnavailable` alerts on it. verify
  also wants theOrg's `chat-api` rule group loaded from `alerts-enabled/` (`check_theorg_rules`, as
  theOrg's `deploy.yml` does). The Mini's own operations Prometheus still loads the same rules
  (theOrg `deploy.yml` at 04f31709 names `compose.theorg.yml`), so until theOrg drops them there a
  theOrg alert can be raised on both hosts. Six of theOrg's rules use `absent()` on a
  series only the Mini's agent writes (theOrg `DEPLOY.md` at 04f31709, "theOrg's rules without its
  jobs"), so an outage of that agent fires them here. Before the switch each of the six read
  present in the operations Prometheus, and no federated `up{host="ws02"}` read 0 (2026-11-23).

Off here and nowhere else:

- chat-api delivery: `CHAT_API_URL` is empty (alert-relay posts no chat message); theOrg's, not
  asyla's. chat-api itself is scraped ("theOrg's rules", above).

## Upgrade

The stack follows theOrg's `latest`: a deploy (above) moves it to the newest images, and the
tokened services move only through a deploy. The deploy prints the revision R it read from the
images' provenance (`theOrg observability revision R`), and `verify` prints it again. A pin is a
commit here that sets `OBSERVABILITY_TAG`'s default in `observability.sh` to the full 40-hex theOrg
`main` sha whose images are published. Merge it within 7 days of the publish; d04's nightly pruner then
keeps it while master pins it
([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept)). Then
deploy; the deploy stops unless the images' provenance names that sha. A pin by hand on d06,
`OBSERVABILITY_TAG_OVERRIDE=<sha>`, takes the published sha itself, which d04 keeps for 7 days.
A pin does not move a holder, which has [its own pin](#a-new-version-of-a-pinned-image).
After a deploy to a new R, check `compose.yml` against theOrg's `docker-compose.yml` at R (nothing
checks that before the start; `verify` after it catches a job theOrg drops or renames, as "no
target", but not a service theOrg adds that `compose.yml` lacks), and what `check_tokened`,
`check_watchdog` and `check_delivery` read against theOrg at R: the relay's metric names
(`alert-relay/relay.py`) and the watchdog piece's receiver name and route
(`alertmanager-pieces/watchdog/`). `verify` checks the services
are healthy (`docker-ro-proxy-1` among them: it has a health check), Prometheus is healthy with one
Alertmanager, `docker_container_running` on `9099` (read through the proxy),
the trends retention is a size, the three blackbox self-probes, every target of the operations
Prometheus (below), and (not on a replica) that Vector's container logs reach Loki: lines labelled
`forwarder="vector-observability"` since `vector-1` started, 10 minutes at most (so a recreated Vector
must ship its own; the last 10 minutes when its start time cannot be read), read from inside Loki
(`loki-1`'s wget to `127.0.0.1:3100`, since asyla #1937), after its sign-in (`check_vector_signin`: no `vector-spiffe: `,
`vector-entrypoint: LOKI_TLS` or `vector-entrypoint: LOKI_PUSH_PASSWORD` line in its log since it started) and before its loki sink's answers (`check_vector_sink`:
no 401, 403 or error since Vector started, 204s present; none yet only warns). Each waits up to `VERIFY_WAIT_S`, the targets up to
`SCRAPE_GRACE_S` after the self-probes. For alert-relay and the gateways, each
when its container exists, it then checks that the service read its secrets. alert-relay has one more wait of
up to `VERIFY_WAIT_S`:

- alert-relay: its own metrics (`9111`) read `alert_relay_secret_present` 1 for
  `delivery_ping_url`, `loki_password` and `vikunja_token`, for `smtp_username` and
  `smtp_password` (with `ALERT_EMAIL_TO`) and for `watchdog_ping_url` (with `ALERT_WATCHDOG_PING`)
  (theOrg `alert-relay/relay.py`). That it holds them, not that Gmail takes the login; that the
  token can read project 170 is `check_delivery`'s; that a `logql` query returns lines is
  `alert-test`'s. Then, with the same wait, `check_relay_login`: the same metrics read
  `alert_relay_openbao_login_current{mode="spiffe"}` 1, a login by its SPIFFE identity whose lease has not ended. The relay
  keeps every secret that it has read, so the first check alone would pass with the login gone. A container from before
  asyla #1849 reads `mode="wrapped"`. In a heal (`OBSERVABILITY_HEAL=1`) both read once, and a failure is a warning, as for
  every holder; so are `check_watchdog` and `check_delivery` (below).
- the three gateways (`check_gateway`), each whose container exists, asked from inside the stack
  (`vector-1`'s wget to `<gateway>:3100`): `/ready` with no account, and an anonymous request on
  its one admitted route must be 401 (the account check comes before the upstream: theOrg
  `loki-gateway/gateway.go`), and `/healthz` 200. A gateway has `/healthz` only when it signs in by its SPIFFE identity, and it
  listens only once it has its login and its accounts. Each is a holder (asyla #1835, #1848), so in a heal its part is a warning.
  loki-gateway: `/ready` 200, `GET /loki/api/v1/labels` 401;
  prometheus-write-gateway: `/ready` 200 (prometheus-ingest's `/-/ready`),
  `POST /api/v1/write` 401; pushgateway-gateway: `/ready` 200,
  `PUT /metrics/job/verify` 401. vector-1's wget is GNU Wget (theOrg's `Dockerfile.vector` installs
  Debian's `wget` into `timberio/vector:0.56.0-debian`, which has no busybox; Wget 1.25.0 there
  lists `--method` and `--body-data`, checked 2026-11-22), so a POST or PUT is
  `--method=<M> --body-data=` (an empty body). That each account gets in with its own password is
  `loki_accounts.py verify`'s, with `--registry` for each gateway.

With `ALERT_WATCHDOG_PING` on and alert-relay running, verify then checks the Watchdog's ping
(`check_watchdog`): the running Alertmanager loaded the watchdog piece (its `/api/v2/status`
configuration has the receiver `watchdog` and a route to it; Alertmanager shows webhook URLs there
as `<secret>`), and the relay's `alert_relay_watchdog_pings_total{result="sent"}` is 1 or more, a
ping the check's endpoint answered 2xx. A healthchecks.io check that never got a ping stays "new"
and never alerts, so that first ping arms it. It waits until `WATCHDOG_WAIT_S` (450 s) after the
later `.State.StartedAt` of `alertmanager-1` and `alert-relay-1`: Alertmanager keeps its last send
in `alertmanager-data` across a restart and sends again only once `repeat_interval` (5m) has passed,
at a `group_interval` (1m) tick (theOrg `alertmanager-pieces/watchdog/route.yml`). A later verify
reads once, and so does a heal, for which no ping is only a warning. The relay's `error` count alone is a failure.

With alert-relay running, verify then checks its Vikunja self-test and the delivery ping
(`check_delivery`), from the relay's own metrics (`9111`; a series the relay has not counted yet
reads 0): `alert_relay_delivery_selftests_total{result="ok"}` 1 or more and `{result="failed"}` 0;
`alert_relay_delivery_pings_total{kind="success",result="sent"}` 1 or more, and
`{kind="fail",result="sent"}` and `{kind="fail",result="error"}` (a `/fail` ping the endpoint did
not take) 0; and `alert_relay_delivery_failures_total{sink="vikunja"}` (an alert the relay did not
get into Vikunja) 0. A Vikunja HTTP 500 that a retry cleared (the relay tries a delivery again, up to 4 tries in all, none begun later than 5 s after the first 500, since observability PR 419) is not a failure: it counts in `alert_relay_vikunja_retries_total` (theOrg `alert-relay/relay.py` `_deliver`), so a collision shows there and this check stays 0. Holding the ping URL, the relay runs the self-test as it starts: its token
reads project 170 (the `ALERT_PROJECTS` default), a GET, which passes on HTTP 200 (theOrg
`alert-relay/relay.py` `delivery_selftest`, `selftest_loop`), and a pass pings the check's URL, a
ping its endpoint took (`_send_ping`). So it proves that the token can read project 170 and the
path to Vikunja, not that it can write there: verify creates no task. `alert-test` (below) proves
the write. That first ping also arms the healthchecks.io check. It waits until `DELIVERY_WAIT_S`
(180 s) after `alert-relay-1`'s `.State.StartedAt` (the read may take 20 s: one call, and a second only after a 401
that a rotated token answers. A 500 on that call is not retried: the self-test fails and pings `/fail`, so
a verify that reads `selftest_failed` after a Vikunja lock points there. Its counters clear on `docker restart alert-relay-1`, as for any counted failure. An errored ping is tried again after 5, 10, 20 s ...). A
later verify reads once, and so does a heal, for which any of this is only a warning. A failed self-test, a `/fail` ping
(sent or errored) or a failed Vikunja
delivery since the start fails at once: a counter never falls. The counters cover the relay's
whole life, so once one failure is counted, every later standalone verify fails until alert-relay
starts again. A deploy no longer clears them: since asyla #1849 it recreates `alert-relay-1` only when its pin or settings
change. Once the cause is fixed, `docker restart alert-relay-1` on d06 clears them ([Restart behaviour](#restart-behaviour)).

Last, verify checks each [holder](#spiffe-holders) whose container exists, so that one that waits for its login
keeps no other check waiting. First the images (`check_holder_images`): the container's `.Config.Image` has to be the reference
in `compose.yml`, digest included. Then what the holder reads. For alert-relay, `check_tokened` and `check_relay_login` (above) have read it.
loki-gateway has no metrics: `check_gateway` (above) has already asked it.
The others each have what is left of alert-relay's wait for it, and at least `SCRAPE_GRACE_S` (75 s, one scrape and some).

emporia-collector (`check_emporia`): the trends Prometheus has to read
`emporia_collector_openbao_login_current{mode="spiffe"}` 1, `sum(emporia_collector_openbao_failure)`
0 and `count(emporia_channel_info)` 1 or more (job `emporia`, theOrg `trends/scrape/emporia.yml`).
Its `up` alone proves nothing: the collector serves its metrics before it reads OpenBao and retries
the login forever (theOrg `emporia-collector/collector.py` at 1901222). The first is 1 while it is
signed in by its SPIFFE identity. The failure gauge is 0 in every category after a login, a read or
a renewal that worked; the channel names appear only once Emporia took the login and the collector
read the channels.

scrape-proxy (`check_scrape_proxy`): it has to read `openbao_login=1 home_assistant_up=1`. Its own `up` alone proves neither, as the
proxy serves its metrics before its login too.

- `openbao_login` is `scrape_proxy_openbao_login_current{job="scrape-proxy",mode="spiffe"}` in the operations Prometheus (`9090`).
  It is 1 while the proxy is signed in by its SPIFFE identity.
- `home_assistant_up` is `up{job="asyla-home-assistant"}` in the trends Prometheus (`9107`; theOrg
  `trends/scrape/asyla-home-assistant.yml`). The proxy answers 503 when it has no token for Home Assistant, and 502 when Home
  Assistant refuses the token (theOrg `scrape-proxy/proxy.py` at 40afd21). So 1 means that Home Assistant took the token it read.

In a heal (`OBSERVABILITY_HEAL=1`, which `deploy_role.py --installed` sets) verify does not wait for a holder. It reads each
once, and one that does not work, or runs another image, is a warning. The targets check (below) leaves the holders' jobs out, up or
down. Everything else fails as ever.

`observability.sh alert-test` proves the write and the log lines, on d06 by hand: it pushes one
test line under `{job="asyla-alert-test"}` into Loki (`loki-1`'s own wget to `127.0.0.1:3100`),
adds one `info` alert with `amtool` in `alertmanager-1` whose `logql` annotation selects that
line, then waits for alert-relay's log line `alert-relay opened task <id> in project 170 (<fp>)`,
requires `alert_relay_logql_queries_total{result="lines"}` (`9111`) to have risen by then, and
waits for its `closed` line for that task (theOrg `alert-relay/relay.py`; modelled on theOrg
`scripts/alert_routing_selftest.sh` at b5bd228).
The email route matches `severity="critical"` only (theOrg `alertmanager-pieces/email/route.yml`),
so an `info` alert sends no email. From the workstation, on the LAN:

```sh
ssh -o BatchMode=yes -o ConnectTimeout=10 -i ~/.ssh/docker_rsa docker@d06 '~/scripts/d06/apps/observability/observability.sh alert-test'
```

With `ALERT_TEST_PROJECT=<name>` in the environment (switches take no arguments), the alert also
carries `alert_repo="<name>/observability"` and the task must open in that `ALERT_PROJECTS` entry's
project, not the default; a name not listed is refused, naming the entries. The theOrg proof (169,
once theorg #1277's grant is live on d06):

```sh
ssh -o BatchMode=yes -o ConnectTimeout=10 -i ~/.ssh/docker_rsa docker@d06 'ALERT_TEST_PROJECT=theOrg ~/scripts/d06/apps/observability/observability.sh alert-test'
```

The self-probes and the holders' readings count only samples taken after the containers involved
started: `timestamp(...) > S` in the query, S the later `.State.StartedAt` of the service and the
Prometheus that holds the samples (for the self-probes, `prometheus-1` and `blackbox-exporter-1`).
A new image recreates both Prometheus, and a Prometheus that stops writes no staleness markers,
so until its first scrape after the restart an instant query can return a sample from before it.

The targets check reads the operations Prometheus's active targets (`127.0.0.1:9090/api/v1/targets`)
and needs each to read health `up` at a scrape (`lastScrape`) after S, S the later
`.State.StartedAt` of `prometheus-1` and the job's service, and each job of `STACK_JOBS`
(`observability.sh`) to have a target. `STACK_JOBS` lists the jobs the prometheus image of the
running revision (R) runs here: theOrg's `prometheus/scrape-stack/*.yml` (alert-relay, alertmanager,
loki, prometheus-trends, pushgateway, scrape-proxy, vector), the three optional pieces'
(`scrape-optional/blackbox-exporter.yml`: also blackbox-selftest; `docker-state-exporter.yml`;
`cadvisor.yml`), `base_config.py`'s `prometheus`, and asyla's own `workload-identity-endpoints`
(Workload identity, above). A job whose service is not expected here (a replica's, or a tokened
service never deployed) is left out. This is theOrg's deploy step "Verify this stack's own scrape
targets are up" (#327), which reads the jobs from its checkout; d06 has only the images, so an
deploy to a new R checks `STACK_JOBS` against theOrg's `prometheus/` at R (a "no target" failure
says so). A job theOrg adds there
and `STACK_JOBS` misses is still checked (S from `prometheus-1` alone); a job it drops fails as "no
target". The trends Prometheus's targets are not checked (Known limits: three of its jobs read 0
from d06).

## Docker socket behind a read-only proxy (asyla #1844)

`docker-state-exporter-1`, `vector-1` and communications' `communications-vector-1` do not mount
`/var/run/docker.sock`. They read the Docker API through `docker-ro-proxy-1` (theOrg #1824; theOrg
observability `DEPLOY.md` at 08ae3c6, "Docker socket behind a read-only proxy"; theOrg
communications `DEPLOY.md` at 696e155, "Volumes"). Why: a socket mounted `:ro` still gives the
whole Docker API. A reader could start a container that passes for a [SPIFFE holder](#spiffe-holders)
(SPIRE selects by compose labels and image id), or act on d06 as root.

The proxy is service `docker-ro-proxy` in `compose.yml`: `ghcr.io/wollomatic/socket-proxy:1.14.0`,
upstream and unmodified, pinned by digest
(`sha256:b9e5b7e320287ea329229c9cbe9c2f78492befe408c4510c6c76cd897696fa88`) and pulled only when
missing, as the pushgateway and cadvisor are. It runs as user 65534 with the socket's group,
`DOCKER_SOCKET_GID`, which `observability.sh` reads with `stat` at each run. It is read-only, has
every capability dropped and `no-new-privileges`, and its health check is `/healthcheck`. It serves
only on `docker-ro`, an internal bridge that is external in `compose.yml`: `ensure_networks` makes
it, as it makes the other three (Networks, above). A replica runs the proxy with the exporter.

Each reader has `DOCKER_HOST=tcp://docker-ro-proxy-1:2375` and theOrg's label
`socket-proxy.allow.get`, the GET paths it may call, each with an optional `/v1.NN` prefix:

| Reader | Paths it may GET |
| --- | --- |
| `docker-state-exporter-1` | `/version`, `/containers/json`, `/containers/<id>/json` |
| `vector-1`, `communications-vector-1` | `/containers/json`, `/containers/<id>/json`, `/containers/<id>/logs`, `/events` |

Any other method answers 405 and any other GET 403. The proxy logs each at WARN as "blocked
request". Compose's `depends_on` (`service_healthy`) starts the proxy before it recreates a reader,
so each reader keeps the socket until its own recreate.

What it does not change:

- A reader still sees every container's inspect output, environment included. Vector still reads
  every container's logs.
- `cadvisor-1` keeps the socket: the operator's choice is pending on theOrg #1824. Its
  `/:/rootfs:ro` mount also exposes `/run/docker.sock`, and d06's storage is `overlayfs`, the
  containerd store ([cAdvisor](#cadvisor-asyla-1694)).
- The SPIRE agent keeps the socket: its docker attestor reads it (`d06/apps/workload-identity-agent`).

### When the proxy is down or refuses

Vector, in both stacks, starts only once `GET /containers/json` answers through the proxy
(theOrg's `vector-entrypoint.sh`). Until then it logs "waiting for the Docker API" and serves no
metrics, so `ScrapeTargetFailing` fires for job `vector` after 10 minutes. communications' Vector is
not scraped: its wait shows only in its log and as missing Loki lines (`forwarder="vector-communications"`).

docker-state-exporter still answers its scrape, with no `docker_container_*` series. So `up` stays
1 and theOrg's `DockerStateExporterDown` (`up == 0`) is quiet. `ContainerUnhealthy` cannot fire for
the proxy either, since the exporter reads through it. asyla's own `DockerStateExporterBlind`
covers this (`prometheus/rules/asyla-docker-state.yml`, test
`prometheus/tests/asyla-docker-state_test.yml`; severity `urgent`, `alert_repo`
`asyla/asyla-hosts`): `up{job="docker-state-exporter"}` is 1 with no `docker_container_running`
series for 10 minutes. Its `runbook_url` is this section. When it fires, check `docker-ro-proxy-1`
(`docker ps`, its health, `docker logs docker-ro-proxy-1` for "blocked request") and the exporter's
own log ("scrape failed"), then run `docker_ro_check.sh status` (below). The rule's test, from this
repo's root (the rule file's header):

```sh
docker run --rm -v "$PWD/d06/apps/observability/prometheus:/r:ro" -w /r/tests --entrypoint promtool prom/prometheus:v2.55.1 test rules asyla-docker-state_test.yml
```

### Limits of the proxy

- Its name filter is not anchored: no other container name on d06 may contain `docker-ro-proxy-1`.
- One malformed `socket-proxy.allow.*` label on any container on `docker-ro` makes it refuse every
  reader.
- After a reboot or a Docker restart, restart policies ignore `depends_on`, so a reader can start
  before the proxy is healthy. Vector waits (above); the exporter's scrapes are empty until the
  proxy answers.
- communications' Vector stays at 696e155 or later (Vector 0.56; since theOrg #1892 pinned by
  digest in communications' `compose.yml` at 4e83164e, `COMMS_VECTOR_TAG` before it). Vector 0.40
  never reopened its events stream after a proxy restart (`communications.sh`).

### Checks

`docker_ro_check.sh` runs on d06 with no secret. From the workstation, in this repo's root:

```sh
ssh -i ~/.ssh/docker_rsa docker@d06 bash -s -- status < d06/apps/observability/docker_ro_check.sh
```

Put `probe` or `restart` in place of `status` for the others (the script's header):

- `status [SINCE]`, read-only: who mounts the socket, each reader's settings, the `docker-ro`
  network, the exporter's series, Loki lines of both stacks and the proxy's refusals since SINCE
  (Unix time; default: when `docker-ro-proxy-1` started). It exits 1 on a failure. Only the proxy,
  the SPIRE agent and `cadvisor-1` may mount the socket.
- `probe`: a throwaway container on `docker-ro` with Vector's label asks the proxy
  `GET /containers/json` (200), `POST /containers/create` (405) and `GET /containers/<id>/export`
  (403), then is removed.
- `restart`: `docker restart docker-ro-proxy-1`, then waits for it to be healthy and for new Loki
  lines from both stacks from the moment it is healthy again (lines from before the proxy stopped
  prove nothing).

### Rollout

Observability first: it makes `docker-ro` and starts the proxy. Then communications, whose `up`
starts vector only when both `observability_observability-net` and `docker-ro` exist; otherwise it
warns and says to deploy observability first. There is nothing to do in Gitea: d04 keeps every build
that master pins
([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept)).

In one sitting ([A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy)):

1. Merge, and install the scripts on d06.
2. [Deploy](#deploy) observability.
3. Deploy communications with `build_host.py` (its `[[app]]` in `d06/host.toml`: `start = ["pull", "up"]`).
   It takes the pull token and every `start_env` value from its own environment and fails naming
   one that is unset (`scripts/build_host.py`, its "App environment" header), so the command names
   them all. The Staff workers' NATS users (`start_env_optional`) are left out: on 2026-12-05 d06's
   `users.conf` named `webhook-mq` alone, so none is provisioned, and a deploy without them changes
   no NATS user. Name a pair here once identity-platform has provisioned it (`d06/host.toml`, above
   that `[[app]]`).

   ```sh
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN COMMS_POSTGRES_PASSWORD COMMS_NATS_WEBHOOK_MQ_USERNAME COMMS_NATS_WEBHOOK_MQ_PASSWORD COMMS_CHAT_API_TOKEN COMMS_VIKUNJA_WEBHOOK_SECRET COMMS_CHAT_OIDC_CLIENT_SECRET -- python3 projects/asyla-hosts/scripts/build_host.py d06 build --only apps --app communications --apply
   ```

4. `docker_ro_check.sh status`, then `probe`, then `restart` (Checks, above).
5. `status` again after an hour.

### Back out (asyla #1844)

Back out communications first, then observability: never remove the proxy while communications'
Vector still reads through it. This lists the commits to revert, in the order of the list, with
`observability` or `communications` in place of `SERVICE` (in the root of this repo):

```sh
git log --oneline --no-merges --grep 'asyla #1844, SERVICE' -- d06 scripts
```

The general commits (asyla #1844 with no part named: the alert rule, the Gitea keep entry and
`docker_ro_check.sh`) stay. Each back-out: revert, merge, then at once install the scripts on d06
and deploy that stack. Observability: the commands in [A merge is the decision to
deploy](#a-merge-is-the-decision-to-deploy) and [Deploy](#deploy); its `up` passes
`--remove-orphans` (`observability.sh`), so it removes `docker-ro-proxy-1`. Communications: the
command in Rollout, step 3; its vector goes back to the socket and `beff7c55`'s tag.

`docker-ro` stays after a back-out: it is internal and harmless. Remove it by hand with
`docker network rm docker-ro` only when nothing is on it.

## A new version of a pinned image

A [holder](#spiffe-holders) does not follow `latest`. SPIRE gives its identity only to the image ids that d05 lists, so a `latest`
that moved by itself would lose its login. theOrg asks for the pin (observability `DEPLOY.md`, "Emporia by SPIFFE"). It is
an exception to the operator's rule of 2026-11-03 to follow `latest`. The pin is in `compose.yml` and nowhere else here:
theOrg's date-time tag (the build's UTC time, `YYYYMMDDhhmmss`, which Renovate can order; asyla #2466), and the digest of the
image's index. Docker reads only the digest. The deploy reads the commit the image was built from in its provenance, and prints
it, so a pin that stayed behind shows.

| Service | `REPOSITORY` | `PATHS` in theOrg's observability |
| --- | --- | --- |
| alert-relay | `theorg/observability-alert-relay` | `alert-relay Dockerfile.alert-relay scripts/openbao.py scripts/spiffe_identity.py scripts/alert_relay_identity.py` |
| emporia-collector | `theorg/observability-emporia-collector` | `emporia-collector scripts/openbao.py scripts/spiffe_identity.py` |
| scrape-proxy | `theorg/observability-scrape-proxy` | `scrape-proxy scripts/openbao.py scripts/spiffe_identity.py` |
| loki-gateway | `theorg/observability-loki-gateway` | `loki-gateway Dockerfile.loki-gateway` |
| prometheus-write-gateway | `theorg/observability-loki-gateway` | `loki-gateway Dockerfile.loki-gateway` |
| pushgateway-gateway | `theorg/observability-loki-gateway` | `loki-gateway Dockerfile.loki-gateway` |
| vector | `theorg/observability-vector-spiffe` | `Dockerfile.vector vector-secretspec vector-entrypoint.sh vector.toml vector-docker-logs.toml vector-docker-logs-loki.toml vector-docker-logs-gateway.toml vector-ollama-log.toml` |

The three gateways run one image at one pin (asyla #1848). So a new pin moves all three together: step 3 puts the reference at each
of them, and a new `latest` moves none of them. `deploy_role.py` takes one pin that several services name as one, and it compares whole
references (repository, tag and digest), so a service of the same repository at `latest` (after a back-out) is not mixed up with the
pin: when a heal goes on without the pin, it still checks the image at `latest`.

vector's `PATHS` are what theOrg's `Dockerfile.vector` copies into its `spiffe` target (read at 14476a2c and 5d0d4422): the Vector stage's
configs and entrypoint, and `vector-secretspec` (SecretSpec's profile and config, `spiffe-entrypoint.sh`).
alert-relay's `PATHS` are what theOrg's `Dockerfile.alert-relay` copies (read at 3572ad8). `deploy_role.py` refuses a pin whose
tag or digest is zeros, the placeholder that a change may carry before theOrg has published the image: a deploy and a heal stop then, with nothing minted.

theOrg's Renovate checks the registry every hour and opens one merge request here that moves all these pins together
(theOrg #2404). It never merges. Steps 2 and 3 are for a pin written by hand. From the workstation, with the service's values
from the table:

1. See what is new. The tag is the build's UTC time, so it is what theOrg's `main` got between the old tag's time and the new
   one's. The weekly rebuild has no new commits, only newer base images. Newest first, with the two times written as `2026-01-31T23:59:59Z` in place of `OLD` and `NEW`:

   ```sh
   git -C ~/local/theOrg/projects/observability fetch origin && git -C ~/local/theOrg/projects/observability log --first-parent --oneline --since=OLD --until=NEW origin/main -- PATHS
   ```

2. By hand only: read the digest. Put the new date-time tag in place of `TAG`. It is read-only and prints no secret, only the
   whole reference, and then the commit that the image was built from:

   ```sh
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 -c '
   import hashlib, os, sys
   sys.path.insert(0, "projects/asyla-hosts/d06/apps/observability")
   import deploy_role as d
   tag, repo, host = sys.argv[1], sys.argv[2], "gitea.asyla.org"
   reg = d.Registry(host, os.environ["THEORG_REGISTRY_PULL_TOKEN"])
   status, _, body = d.http_get(f"https://{host}/v2/{repo}/manifests/{tag}",
                                {"Authorization": "Bearer " + reg.bearer(repo), "Accept": d.INDEX_ACCEPT})
   if status != 200: sys.exit(f"HTTP {status}: no image with this tag")
   digest = "sha256:" + hashlib.sha256(body).hexdigest()
   print(f"{host}/{repo}:{tag}@{digest}", "built from", *d.revisions_of(reg, repo, digest), sep="\n")' TAG REPOSITORY
   ```

3. By hand only: put that reference in `compose.yml`, at the service (for a gateway, at all three).
4. Nothing to do in Gitea: d04 keeps an image that master pins by digest
   ([How a pinned image is kept](../../../d04/apps/gitea/README.md#how-a-pinned-image-is-kept)). Merge within a week of the image's
   publish: d04 deletes an image that no pin names once it is 7 days old.
5. Merge, install the scripts and deploy, in one sitting ([A merge is the decision to deploy](#a-merge-is-the-decision-to-deploy)).
6. Nothing to clean up: once no pin names the old image, d04 deletes it by itself when it is over 7 days old.

By hand on d06, `pull` and `update` fetch the pinned digest again and never a newer one. They fail when the registry has lost it.
After a new pin, use the deploy and not `up` by hand: once the image is on d06, `up` starts it, also when d05 does not list it. Then it gets no identity.

### Back out

To a wrapped token and `latest`, one holder at a time. secrets-vault's role `observability-d06` must still have the component of that
name. Never move only the image back: an image from before SPIFFE does not know `OPENBAO_IDENTITY`.

1. Take its move back.

   scrape-proxy or loki-gateway: revert the commits that this lists, in the order of the list. Run it in the root of this repo, with the
   service's name in place of `SERVICE`:

   ```sh
   git log --oneline --no-merges --grep 'asyla #1835, SERVICE' -- d06 scripts
   ```

   A revert of scrape-proxy conflicts in lines that name loki-gateway too, such as `SPIFFE_HOLDERS` and the lists in this README. There, take
   out scrape-proxy and keep loki-gateway.

   prometheus-write-gateway or pushgateway-gateway: the same, with the commits of asyla #1848:

   ```sh
   git log --oneline --no-merges --grep 'asyla #1848, .*SERVICE' -- d06 scripts
   ```

   It lists the service's own move and the text commit that the two share (comments and this README). That one names both: when only
   one goes back, revert it and keep the other's lines where they conflict or where it would put back the other's token. A revert
   of either conflicts in lines that name the other holders too; keep theirs.

   alert-relay: revert the commits that this lists, newest first, as it lists them. They touch `d04/apps/gitea` and d05's README too;
   in `d04/apps/gitea` keep master's lines, as nobody edits Gitea's rule any more:

   ```sh
   git log --oneline --no-merges --grep 'asyla #1849, alert-relay' -- d06 d04 d05 scripts
   ```

   Where a revert conflicts in a line that names another holder too, take out alert-relay and keep the others. In host-maintenance,
   revert dd8227f too: it puts `alert-relay-1` back into `TOKENED` (`runner/heal.py`), so that a heal looks at it again. Merge
   that together with this repo's reverts. If host-maintenance MR 5 was never merged, there is nothing to revert there.

   Any of them back to a token needs `IDENTITIES` (`deploy_role.py`) again, and the merge of MR 13 (asyla #1849) emptied it:
   deploy_role.py's token mode, the hub sign-in and the mint, comes back with its first line.

   emporia-collector: one commit by hand, as the other code of asyla #1811 is now for every holder (`git show d848523 ad36c4c`
   has its old lines):
   - `compose.yml`: the image at `${OBSERVABILITY_TAG:?}`, and `OPENBAO_WRAPPED_TOKEN` from the service's variable. Out:
     `OPENBAO_IDENTITY`, `OPENBAO_SPIFFE_ROLE` and the socket volume.
   - `observability.sh`: into `VAULT_READERS` and `token_var`, out of `SPIFFE_HOLDERS`. What `verify` reads of it asks for
     `mode="spiffe"`: that has to be `mode="wrapped"`.
   - `deploy_role.py`: into `IDENTITIES`, out of `HOLDERS`.
   - `d06/host.toml`: the variable into `start_env_optional`.
   - The tests, and this README.

   The image id on d05 may stay, and there is nothing to do in Gitea on d04.
2. Merge. Then at once install the scripts on d06 and deploy without `--installed`
   ([the commands](#a-merge-is-the-decision-to-deploy)); for alert-relay, install them on d04, d05 and d06. Do not leave this for
   the night: a heal stops as long as d06's
   scripts list a pin that master does not have, and it may stop until the deploy has pulled the service's `latest`. If d06 restarts
   before that, no alert is delivered.
3. In host-maintenance, put its container (`emporia-collector-1` or `scrape-proxy-1`) into `TOKENED` (`runner/heal.py`) again, so
   that a heal looks at it. Not for a gateway: the heal does not look at the gateways. For alert-relay, the revert of dd8227f
   (step 1) has done it.

## Known limits

- No backup yet. A lost `/mnt/docker/Observability` is lost; the app has no `restore` switch
  (`restore = false` in `host.toml`).
- `cadvisor-1` and the SPIRE agent still mount the Docker socket ([Docker socket behind a
  read-only proxy](#docker-socket-behind-a-read-only-proxy-asyla-1844)).
- Reach from d06 was read from the host, not from inside a container (2026-11-03):
  `vault.asyla.org` and `homeassistant.asyla.org` answered 200, `smtp.gmail.com:587` was open.
- The trends Prometheus starts empty on d06. theOrg re-runs its `emporia-history` to fill it.
- The Mini's emporia-collector keeps running until d06's trends writes, then theOrg turns it off.
- From d06 (10.0.0.65) the trends jobs `asyla-d03-node`, `asyla-d07-node` and `asyla-switch-snmp`
  read `up=0`. The ports they scrape admit only 10.0.0.150 (the Mini): `d03/host.toml:27`,
  `d07/host.toml:33` and `d07/host.toml:47`. A follow-up widens those allow lists to the LAN
  subnet; d03 and d07 are not changed here.
- d06's `update_all.sh` reports this app as FAIL. It runs `backup`, which this app does not have,
  and `update`, which needs the pull token from the workstation. This matches ticketing's `update`.
- theOrg has no account check for the remote-write and pushgateway modes (`loki_clients.py
  verify` is Loki's only), so `observability.sh verify` checks only their anonymous refusals.
- `VECTOR_DOCKER_LOGS` also loads theOrg's `to_memory_system` sink: `CHRONICLE_EPISODE` lines to
  `CHRONICLE_VECTOR_ADDRESS` (10.0.0.150:6000, the Mini's memory-system). On d06 it forwards none (a
  2026-11-03 read: 0 in 2 h from all 11 containers; `docker_logs` reads only project
  `observability`). A separate off switch would be theOrg's change.
