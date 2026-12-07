# living-ops (d06)

theOrg's Living Ops: a collector that reads Prometheus through Grafana by its SPIFFE identity and
writes `data.json` every 60 s, the one-shot `hub-data` copy of the hub's files it reads its
structure from, and a TLS edge (`web`, nginx) that serves the page and that file. asyla deploys it
here from theOrg living-ops `docker-compose.yml`, `DEPLOY.md` and `scripts/deploy.sh` at `044cc56`
(`044cc56dd2d39e20f81c085549ca0303ac7998b9`), for asyla #1948 (theOrg's hand-off, theOrg #1947).
theOrg's own `deploy.sh` does not run here.

- `compose.yml`: theOrg's file with asyla's changes listed at its top: images only (no `build:`),
  the collector and the web pinned by theOrg's commit tag and registry digest, no variables, no
  `pull_policy: always` on hub-data (the start pulls instead), the web on `127.0.0.1:3042` only.
- `living-ops.sh`: `pull`, `images`, `up`, `down`, `verify`; switches combine (`pull up verify`),
  and every one is checked before any runs. `logs [SERVICE]` and `image-id SERVICE` (the local id
  of the image compose.yml names for it; d05 lists the collector's) stand alone.
- `living_ops_holder.py`: runs on the workstation; puts the collector's image id on d05's list for
  its SPIFFE identity (below, SPIFFE identity and image digests).
- `docker-credential-living-ops-env`: a read-only Docker credential helper (a copy of
  communications') for the pulls.

`d06/host.toml` `[[app]] living-ops`: start `pull up`, verify `verify`, no restore, the pull token
only (`pull_token_env`), and `verify` alone in `switch_env` (`scripts/app_switch.sh`).

## Names, ports and images

- Compose project `living-ops`, theOrg's fixed container names `living-ops-collector-1` and
  `living-ops-nginx-1`, network `living-ops-net`. Volumes, by theOrg's fixed names:
  `living-ops-data` (data.json), `living-ops-hub` (the hub's files), `living-ops-tls-certs` (the
  TLS leaf; never made here), and `workload-identity-agent-socket` (external: the
  workload-identity-agent app owns it; `up` refuses, touching nothing, without it).
- The web publishes 443 on `127.0.0.1:3042` and nothing else, until Keycloak sign-in is in front of
  it (operator: "SSO only"; theOrg #1635, #1634). `verify` fails on any other publication.
- `living-ops-collector` and `living-ops-nginx-tls` at `044cc56`, each by the digest the registry
  gave for that tag on 2026-12-07; `hub-docs-seed:latest` for hub-data, which `pull` takes anew on
  every deploy (DEPLOY.md's default). Pulls never log in and never write a credential: a throwaway
  `DOCKER_CONFIG` names only the helper, which hands Docker the `theorg-registry` token from the
  process environment (build_host.py `pull_token_env` `THEORG_REGISTRY_PULL_TOKEN`, here as
  `LIVING_OPS_REGISTRY_PULL_TOKEN`). `up` pulls only missing images.

No secret is on the host or in a container's environment: the collector's only credential is the
JWT-SVID d06's SPIRE agent answers it at run time, and the ticket source is Null until theOrg #1638.

## SPIFFE identity and image digests

The collector calls Grafana's datasource proxy (`https://grafana.asyla.org`, datasource
`prom-reporting`) with a JWT-SVID for `spiffe://theorg.asyla.org/d06/living-ops/collector`; Grafana
maps that ID to Viewer (theOrg #1946). d05's SPIRE gives the ID only to the container of project
`living-ops`, service `collector`, on d06, while it runs an image whose id d05's
`hostid/image-digests.json` lists for it (the holder is in d05's `hostid/spiffe-roles.json`, from
secrets-vault 6aa72ef). A holder's first listed image shuts out every other, so the id goes on the
list before d06 starts the image: deploy with `living_ops_holder.py deploy` (its docstring has the
steps), never a plain `build_host.py` run, for the first move and for every new pin:

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \
    python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py deploy
```

It runs `living-ops.sh images` and `image-id collector` on d06, `workload-identity.sh holder-image
add` on d05, `build_host.py d06 build --only apps --app living-ops --apply`, then `verify` on d06,
and only once verify printed its OK line, `holder-image only` on d05. A failed step stops it with
one `[ERROR]` line; `--dry-run` prints the plan and contacts nothing. `add` and `only` run alone
for a step-by-step move.

Before the first move: d05's holder table with `d06/living-ops/collector` deployed
(`build_host.py d05 build --only bootstrap --apply`, then `--only apps --app workload-identity
--apply`), and master's scripts on d06 (`build_host.py d06 build --only bootstrap --apply`).

## The TLS leaf (theOrg #1634)

The web needs the leaf for `living-ops.asyla.org` (`cert.pem` with its chain, `key.pem`) in volume
`living-ops-tls-certs`; its entrypoint exits without it. theOrg #1634 owes it, and on 2026-12-07
the volume did not exist on d06. Until it is there, `up` starts hub-data and the collector, prints
one `[WARN]` and exits 0, and `verify` warns: nothing is served. `up` checks the volume before
anything mounts it (compose or `docker run -v` would make it, empty), then the two files with the
web's own image (`--pull never`, no network): exit 3 is "no leaf" (a warning), any other exit a
Docker fault (a failure). Once the leaf is in place, `up` (or a deploy) starts the web, still on
loopback only until SSO.

## No backup

Nothing here is stateful (DEPLOY.md): `data.json` is rewritten every 60 s, the hub's files are
copied anew at every `up`, and the leaf is the deployer's. There is no `backup` or `restore` switch,
so d06's nightly backup skips the app, and `restore = false`.

## Verify

The collector, each check fatal: running and healthy within `LIVING_OPS_WAIT_S` (180 s) on the
image id compose.yml names; `data.json` written since this start, with `sources.prometheus` real and
no `HTTP 401`, `HTTP 403` or `svid unavailable` in `live.errors`; and its log since this start not
ending in a missed SVID. Then it prints `[INFO] collector reads Prometheus through Grafana by its
SPIFFE identity ...`, the line `living_ops_holder.py only` waits for. The web: absent, a warning
(the leaf); present, it must be healthy within 180 s and publish `443/tcp -> 127.0.0.1:3042` only.

Why these, and where DEPLOY.md at 044cc56 is wrong (read from theOrg's `collect.py` and `svid.py`):

- `svid unavailable` and `HTTP <code>` are never in `docker logs`, as DEPLOY.md says; they are in
  `data.json` `live.errors` (e.g. `prometheus up: HTTP 403`). The log says `no JWT-SVID for
  Grafana: <reason>` once per reason and `JWT-SVID for Grafana fetched again` on recovery. A miss
  followed by a recovery only warns; a last SVID line that is a miss fails.
- `sources.prometheus` is `real` when any one query succeeded, so verify also fails on a 401 or 403
  among the errors.
- `live.errors` always holds `tickets: no ticket reader configured ...` (the Null source): shown,
  never a failure.
- `living-ops-data` survives a recreate, so an old `data.json` proves nothing: its `generated_at`
  must be at or after the container's start (compared at whole seconds).
- DEPLOY.md is stale in two more places: its "SPIFFE identity" says the holder line is not yet
  merged (it is, secrets-vault 6aa72ef), and its "Grafana access" and Gaps 4-6 say #1946 is not live
  (it is).

## A new theOrg commit

1. Read that commit's DEPLOY.md and `docker-compose.yml`; carry any change into `compose.yml` and
   `living-ops.sh`.
2. Pin the new collector and web images in `compose.yml`: the 40-hex commit tag and the digest the
   registry gives for it (a HEAD of the manifest with the pull token). The tests check the form.
3. Merge, then install master on d06 (`build_host.py d06 build --only bootstrap --apply`).
4. `living_ops_holder.py deploy` (above): it adds the new collector image id on d05 first, deploys,
   and once verify passed runs `only`, which takes the old id off d05's list. A failed deploy leaves
   both ids listed, so either image runs.

## Not yet true

- Not deployed. The production steps (asyla #1948): merge, d05's holder table, d06's bootstrap,
  `living_ops_holder.py deploy`, then check the collector again after a `docker restart`.
- The web waits for the TLS leaf (theOrg #1634), then for SSO before any LAN exposure (#1635).
- d04's Gitea keep pattern names `044cc56` in this repo (`d04/apps/gitea/gitea.sh`
  `GITEA_THEORG_KEEP_PATTERN`), but Gitea's own rule is only what the operator saves in its web
  page: until he saves the new whole field there (`d04/apps/gitea/README.md`, Registry retention),
  theOrg's cleanup rule deletes these images once they are 7 days old, and `gitea.sh verify` warns.
  d06 keeps what it pulled; a pull after that would fail.
