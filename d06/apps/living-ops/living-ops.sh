#!/bin/bash
# theOrg's Living Ops on d06 (asyla #1948, theOrg #1635): the collector, which reads Prometheus
# through Grafana by its SPIFFE identity and writes data.json every 60 s, the one-shot hub-data copy
# it reads its structure from, oauth2-proxy, which reads its two secrets from OpenBao by its own
# SPIFFE identity and answers the edge's sign-in check, and the TLS edge (web) that serves the page
# on 10.0.0.65:3042 only, behind that sign-in.
# From theOrg living-ops DEPLOY.md, docker-compose.yml, scripts/deploy.sh and scripts/smoke.sh at
# aaf40a5d (aaf40a5d21084b5fb9b4670737c9b2b1b6791ace, PR #28's merge; of these two scripts only
# smoke.sh changed since 97cc077: /harness.json, then /history.json); asyla's changes are listed at the top of compose.yml.
# Usage: living-ops.sh [switch ...]: pull|images|up|down|verify; switches can be combined
# (`pull up verify`). `logs [SERVICE]`, `image-id SERVICE` (the id of the image here that
# compose.yml names for it: d05 lists the collector's and oauth2-proxy's, living_ops_holder.py) and
# `hub-refresh` (host-maintenance's nightly job: hub-data alone, pulled and run again; do_hub_refresh)
# stand alone.
# One change at a time: pull, up, down and hub-refresh take one lock ($LIVING_OPS_ROOT/living-ops.lock)
# and hold it to this run's end, so a refresh never overlaps a deploy.
# No backup: nothing here is stateful (data.json is rewritten every 60 s, the hub files are copied
# anew at every up and hub-refresh, the TLS leaf is the deployer's, sessions live in people's
# cookies). No secret on the host: the registry pull token reaches only this process's environment
# (LIVING_OPS_REGISTRY_PULL_TOKEN: build_host.py pull_token_env, or the nightly job's ssh) and
# Docker through docker-credential-living-ops-env in a throwaway DOCKER_CONFIG; the collector's and
# oauth2-proxy's identities are the JWT-SVIDs d06's SPIRE agent answers them at run time, and oauth2-proxy's
# launcher (its image's entrypoint) reads its secrets from OpenBao in-process, as the collector does
# its Vikunja reader token (theOrg #1638): nothing here sees them.
# `up` refuses, touching no container, until the TLS leaf for living-ops.asyla.org is in volume
# living-ops-tls-certs (theOrg #1634): there is no self-signed fallback.
# The TLS leaf (theOrg identity-platform DEPLOY.md, "Production on d06: Living Ops' TLS leaf
# (#1634)"): living-ops-leaf.sh and living-ops-leaf-renew.{service,timer} beside this script are
# byte-identical copies of theOrg identity-platform deploy/d06/ at cb177851 (their sha256s:
# scripts/tests/fixtures/living-ops-upstream.sha256). Each switch stands alone, and only on d06:
#   leaf-issue  reads step-ca's `living-ops` provisioner password (OpenBao secret/v2/
#               certificate-management/step-ca/provisioners/living-ops, field password; the hub's
#               LIVING_OPS_PROVISIONER_PASSWORD) as one line on its own stdin, which the workstation
#               writes (scripts/app_switch.sh, over ssh stdin), and writes it to living-ops-leaf.sh
#               issue's stdin with bash's builtin printf. It is never in an environment (refused, exit
#               3, when LIVING_OPS_PROVISIONER_PASSWORD is set in this one), an argv, a file or a log.
#               The first leaf, or one no longer valid, into living-ops-tls-certs (made when absent).
#   leaf-schedule-install  installs and enables living-ops-leaf-renew.timer (living-ops-leaf.sh renew
#               every 3 hours; no secret), once the operator has approved the schedule. Idempotent.
#               Refused until the volume holds a leaf.
#   leaf-status read-only: the leaf's subject, SAN and notAfter (cert.pem only, never key.pem), and the
#               timer's state and next run. Exit 0 when the leaf verifies for living-ops.asyla.org now.
# At start this script notes whether LIVING_OPS_PROVISIONER_PASSWORD is set in its environment and
# unsets it, without reading the value, so that no child ever inherits it (living-ops-leaf.sh refuses
# to run with the name in its environment); leaf-issue and leaf-schedule-install then refuse (exit 3).

set -euo pipefail

# LIVING_OPS_PROVISIONER_PASSWORD never belongs in an environment (the value arrives on leaf-issue's
# stdin). If it is set anyway, note that and unset it before any child runs (dirname below included),
# never copying the value: no child gets it (header).
LEAF_PW_IN_ENV=false
if [ -n "${LIVING_OPS_PROVISIONER_PASSWORD+x}" ]; then
  LEAF_PW_IN_ENV=true
fi
unset LIVING_OPS_PROVISIONER_PASSWORD

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
REGISTRY="gitea.asyla.org"

# compose.yml's container names and volumes (theOrg's fixed names).
COLLECTOR_CONTAINER="living-ops-collector-1"
PROXY_CONTAINER="living-ops-oauth2-proxy-1"
WEB_CONTAINER="living-ops-nginx-1"
HUB_DATA_CONTAINER="living-ops-hub-data-1"
# The hub's files: hub-data's /target, the collector's /hub.
HUB_VOLUME="living-ops-hub"
# The SPIRE agent's socket directory: the workload-identity-agent app makes it. Never made here: an
# empty one would give the collector and oauth2-proxy no identity and hide that the agent is missing.
SOCKET_VOLUME="workload-identity-agent-socket"
# The TLS leaf for living-ops.asyla.org (cert.pem with its chain, key.pem, root_ca.crt): the
# deployer's (theOrg #1634). Never made here: `docker run -v` or compose would make it empty.
TLS_VOLUME="living-ops-tls-certs"
TLS_NAME="living-ops.asyla.org"
# The leaf's host script and its renewer (header). The service is a template: @USER@, @SCRIPT@,
# @CA_ROOT@ and @STATE@ are filled in by leaf-schedule-install alone.
LEAF_SCRIPT="$SCRIPT_DIR/living-ops-leaf.sh"
LEAF_UNIT="living-ops-leaf-renew"
SYSTEMD_DIR="${LIVING_OPS_SYSTEMD_DIR:-/etc/systemd/system}"
# The one host the leaf is for: never a replica (test01) or another host.
LEAF_HOST="d06"
# step-ca's root, "theOrg-v2 Root CA" (expires 2036-08-29): byte-identical to
# d06/apps/communications/theorg-v2-root.crt and d05/apps/identity-platform/theorg-v2-root.crt (a
# root rotation re-pins them together). living-ops-leaf.sh's LIVING_OPS_CA_ROOT: step's --root, and
# the volume's root_ca.crt. Checked against this fingerprint before each use here.
CA_ROOT="$SCRIPT_DIR/theorg-v2-root.crt"
CA_FINGERPRINT="CD:39:1A:56:AE:00:0B:01:A4:43:3A:73:F2:2D:98:A3:73:E5:BB:08:E8:D7:75:31:DF:2D:B8:6A:4F:29:87:D3"
# living-ops-leaf.sh's LIVING_OPS_LEAF_STATE: the directory of its lock (living-ops-leaf.lock), the
# one thing it keeps on the host. No secret is ever in it.
LIVING_OPS_ROOT="${LIVING_OPS_ROOT:-/mnt/docker/LivingOps}"
LEAF_STATE="$LIVING_OPS_ROOT/leaf"
# The lock of pull, up, down and hub-refresh (take_lock), and how long one waits for another's: a
# deploy's `pull up verify` holds it for minutes. The leaf switches have their own (above).
LOCK_FILE="$LIVING_OPS_ROOT/living-ops.lock"
LIVING_OPS_LOCK_WAIT_S="${LIVING_OPS_LOCK_WAIT_S:-900}"
# hub-refresh's own bounds, shorter: the nightly CI job gives its whole ssh command 600 s and does
# not try again after that. At most 120 s for the lock, 240 s for the pull (a SIGKILL 10 s later if
# it ignores the first signal) and LIVING_OPS_WAIT_S (180 s) for the copy: 550 s, plus a few short
# docker calls (its start, inspects, two reads of .revision), which have no bound of their own.
HUB_LOCK_WAIT_S="${LIVING_OPS_HUB_LOCK_WAIT_S:-120}"
HUB_PULL_LIMIT_S="${LIVING_OPS_HUB_PULL_LIMIT_S:-240}"
# The one publication the web may have: 443 on d06's LAN address (compose.yml; DEPLOY.md, Ports).
WEB_LISTEN="10.0.0.65:3042"
WEB_PORT_LINE="443/tcp -> $WEB_LISTEN"
# Where oauth2-proxy sends a person to sign in: the issuer's authorization endpoint (compose.yml
# LIVING_OPS_OIDC_ISSUER). The Location carries state and a PKCE challenge: compared, never printed.
SIGNIN_PREFIX="https://id.asyla.org/realms/theorg/protocol/openid-connect/auth?"
LIVING_OPS_WAIT_S="${LIVING_OPS_WAIT_S:-180}"
# The line verify prints when the collector is proven on its SPIFFE identity; living_ops_holder.py
# waits for it before d05 drops the collector's older image ids.
VERIFY_OK="[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
# The line verify prints when oauth2-proxy is proven on its SPIFFE identity (it read its secrets
# from OpenBao by it); living_ops_holder.py waits for it before d05 drops oauth2-proxy's older ids.
VERIFY_PROXY_OK="[INFO] oauth2-proxy read its secrets from OpenBao by its SPIFFE identity"
# oauth2-proxy's launcher's line once it has its secrets (theOrg oauth2-proxy/launcher.py at
# aaf40a5d, unchanged since 97cc077; DEPLOY.md, The launcher's flow): fixed text, no value.
PROXY_READ_LINE="secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy"
# The collector's log lines about its JWT-SVID (theOrg collector/svid.py GrafanaSvid.token at
# aaf40a5d, unchanged since 044cc56): a miss is logged once per reason, a recovery once.
SVID_LINE="JWT-SVID for Grafana"
SVID_MISS="no JWT-SVID for Grafana"

# The temp directory of this run (the pull's DOCKER_CONFIG), removed at exit.
RUN_TMP=""
remove_run_tmp() {
  if [ -n "$RUN_TMP" ]; then rm -rf "$RUN_TMP"; fi
}
trap remove_run_tmp EXIT
run_tmp() {
  if [ -z "$RUN_TMP" ]; then RUN_TMP="$(mktemp -d)" || return; fi
}

# The exclusive lock (header), on fd 9 to the end of this run; a second call is a no-op. Waits $1
# seconds (default LIVING_OPS_LOCK_WAIT_S) for another run, then refuses. Messages to stderr
# (`images` pulls too).
LOCKED=false
take_lock() {
  local wait_s="${1:-$LIVING_OPS_LOCK_WAIT_S}"
  $LOCKED && return 0
  command -v flock >/dev/null 2>&1 \
    || { echo "[ERROR] flock (util-linux) is not on PATH: refusing to run without the lock" >&2; return 1; }
  { mkdir -p "$LIVING_OPS_ROOT" && touch "$LOCK_FILE" && exec 9>>"$LOCK_FILE"; } \
    || { echo "[ERROR] cannot open the lock file $LOCK_FILE" >&2; return 1; }
  flock -w "$wait_s" 9 \
    || { echo "[ERROR] another living-ops.sh run has held $LOCK_FILE for $wait_s s: nothing is changed" >&2; return 1; }
  LOCKED=true
}

# With PULL_LIMIT_S set (hub-refresh's pull only), coreutils' timeout ends it after that long.
run_compose() {
  ${PULL_LIMIT_S:+timeout -k 10 "$PULL_LIMIT_S"} \
    docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" "$@"
}

# Compose with a throwaway DOCKER_CONFIG whose only entry sends gitea.asyla.org to the helper
# beside this script (docker-credential-living-ops-env), which reads the token from this process's
# environment. Nothing is written but that config, which names no value.
pull_compose() {
  if [ -z "${LIVING_OPS_REGISTRY_PULL_TOKEN:-}" ]; then
    echo "[ERROR] LIVING_OPS_REGISTRY_PULL_TOKEN is not in this process's environment; the pull token comes from the workstation (build_host.py pull_token_env)" >&2
    return 1
  fi
  run_tmp || return
  mkdir -p "$RUN_TMP/docker" || return
  printf '{"credHelpers":{"%s":"living-ops-env"}}\n' "$REGISTRY" > "$RUN_TMP/docker/config.json" || return
  ( export DOCKER_CONFIG="$RUN_TMP/docker" PATH="$SCRIPT_DIR:$PATH"; run_compose "$@" )
}

# Every image of compose.yml, hub-docs-seed:latest anew included (the start is `pull up`).
do_pull() {
  take_lock || return
  pull_compose pull
}

# Pulls only images that are missing, so `up` alone does not move hub-docs-seed by itself.
pull_missing() {
  local img imgs need_pull=false
  # Not a process substitution: its failure would read as "nothing missing" and skip the pull.
  imgs="$(run_compose config --images)" \
    || { echo "[ERROR] docker compose config failed; not pulling" >&2; return 1; }
  while read -r img; do
    [ -n "$img" ] || continue
    docker image inspect "$img" >/dev/null 2>&1 </dev/null || need_pull=true
  done <<< "$imgs"
  $need_pull || return 0
  if [ -z "${LIVING_OPS_REGISTRY_PULL_TOKEN:-}" ]; then
    echo "[ERROR] images missing; the pull token comes from the workstation (build_host.py pull_token_env)" >&2
    return 1
  fi
  do_pull
}

# Pulls what is missing (to stderr), then lists compose.yml's images, one per line, on stdout only
# (build_host.py's replica guard; living_ops_holder.py looks for the collector's pin there).
do_images() {
  pull_missing >&2 || return
  run_compose config --images
}

# The image compose.yml names for service $1, as written there.
service_image() {
  local conf ref
  conf="$(run_compose config --format json </dev/null)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  ref="$(printf '%s' "$conf" | python3 -c '
import json, sys
print(json.load(sys.stdin)["services"].get(sys.argv[1], {}).get("image", ""))' "$1")" \
    || { echo "[ERROR] cannot read docker compose config" >&2; return 1; }
  if [ -z "$ref" ]; then
    echo "[ERROR] compose.yml has no service $1" >&2
    return 1
  fi
  echo "$ref"
}

# The local id of the image compose.yml names for service $1, "sha256:<64 hex>"; nothing and exit 1
# when it is not here.
local_image_id() {
  local ref id
  ref="$(service_image "$1")" || return 1
  if ! id="$(docker image inspect -f '{{.Id}}' "$ref" 2>/dev/null </dev/null)" || [[ ! "$id" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "[ERROR] image-id: no image $ref on this host (\`images\` pulls it)" >&2
    return 1
  fi
  echo "$id"
}

# `image-id SERVICE`: what SPIRE's agent compares with d05's list before it gives the collector or
# oauth2-proxy its identity (living_ops_holder.py puts it there). Local only: no pull, no token, no
# start.
do_image_id() {
  if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
    echo "[ERROR] image-id takes one service name" >&2
    return 1
  fi
  local_image_id "$1"
}

# One line: up refuses without the leaf, and no container is touched.
refuse_no_leaf() {
  echo "[ERROR] no TLS leaf for $TLS_NAME in volume $TLS_VOLUME (theOrg #1634): $1. The web has no self-signed fallback, so up starts nothing; no container was touched" >&2
}

# The leaf, before any container is touched (DEPLOY.md, scripts/deploy.sh step 1). The volume is
# inspected first (a `docker run -v` would make it, empty); the files are checked with the web's own
# image (already here: pull_missing), never pulled, on no network. Exit 3 is "no leaf"; any other
# failure is Docker's. Both refuse.
check_leaf() {
  local web_image rc=0
  web_image="$(service_image web)" || return 1
  docker run --rm --pull never --network none -v "$TLS_VOLUME":/tls:ro --entrypoint sh "$web_image" \
    -c 'test -s /tls/cert.pem && test -s /tls/key.pem || exit 3' </dev/null || rc=$?
  if [ "$rc" -eq 3 ]; then
    refuse_no_leaf "the volume lacks cert.pem or key.pem"
    return 1
  elif [ "$rc" -ne 0 ]; then
    echo "[ERROR] checking the TLS leaf in $TLS_VOLUME with $web_image failed (exit $rc: a Docker fault, not a missing leaf); no container was touched" >&2
    return 1
  fi
}

# DEPLOY.md's start order, by compose.yml's depends_on in one up: hub-data and oauth2-proxy at once;
# the collector once hub-data exited 0 (service_completed_successfully); the web once the collector
# started and oauth2-proxy is healthy (service_healthy: it read its secrets and listens). Compose
# waits, and fails this up on a failed copy or an oauth2-proxy that never turns healthy (the web is
# then created, not started: fix the cause, then up again). Refused, touching no container, without
# the SPIRE agent's socket volume or the TLS leaf.
do_up() {
  if ! docker volume inspect "$SOCKET_VOLUME" >/dev/null 2>&1 </dev/null; then
    echo "[ERROR] volume $SOCKET_VOLUME is absent: the collector (Grafana) and oauth2-proxy (OpenBao) sign in by their SPIFFE identities, which d06's SPIRE agent answers through it. Deploy workload-identity-agent first; nothing was touched" >&2
    return 1
  fi
  if ! docker volume inspect "$TLS_VOLUME" >/dev/null 2>&1 </dev/null; then
    refuse_no_leaf "the volume is absent"
    return 1
  fi
  take_lock || return
  pull_missing || return
  check_leaf || return
  run_compose up -d --no-build --force-recreate
}

do_down() {
  take_lock || return
  run_compose down
}

# hub-refresh's failure line, the last one it prints.
hub_fail() {
  echo "[ERROR] hub-refresh: $1" >&2
  return 1
}

# The .revision at $1, read with compose.yml's hub-data image ($2; here already, never pulled, no
# network) and the volume read-only at /target: the hub commit, 40 hex (theOrg
# data-images/hub-docs/Dockerfile writes it), alone on stdout. Exit 1 when it is anything else.
hub_revision() {
  local rev
  rev="$(docker run --rm --pull never --network none -v "$HUB_VOLUME":/target:ro --entrypoint cat "$2" "$1" </dev/null)" || return 1
  [[ "$rev" =~ ^[0-9a-f]{40}$ ]] || return 1
  echo "$rev"
}

# hub-refresh (asyla #2233): the hub's files anew without a deploy. Pulls hub-data's image alone
# (hub-docs-seed:latest, with the token), then runs the one-shot hub-data alone again and waits for
# its exit. --no-deps and the one service: the collector, oauth2-proxy and the web are neither
# recreated nor restarted (the collector reads /hub anew every 60 s cycle). Nothing is touched
# without the token, without the volume (no deploy yet) or when the pull fails; the image must also
# name its revision before the copy, which empties the volume first (SEED_REPLACE). OK only when a
# new hub-data container, on the pulled image, exited 0 and the volume holds that image's revision.
do_hub_refresh() {
  local ref want rev before got deadline cid img status code rc=0
  if [ -z "${LIVING_OPS_REGISTRY_PULL_TOKEN:-}" ]; then
    hub_fail "LIVING_OPS_REGISTRY_PULL_TOKEN is not in this process's environment; nothing was touched"
    return 1
  fi
  if ! docker volume inspect "$HUB_VOLUME" >/dev/null 2>&1 </dev/null; then
    hub_fail "volume $HUB_VOLUME is absent: deploy first (pull up); nothing was touched"
    return 1
  fi
  take_lock "$HUB_LOCK_WAIT_S" || { hub_fail "no lock (above); nothing was touched"; return 1; }
  PULL_LIMIT_S="$HUB_PULL_LIMIT_S" pull_compose pull hub-data </dev/null || rc=$?
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    hub_fail "the pull did not finish in $HUB_PULL_LIMIT_S s; /hub is as it was"
    return 1
  elif [ "$rc" -ne 0 ]; then
    hub_fail "the pull failed (above); /hub is as it was"
    return 1
  fi
  unset LIVING_OPS_REGISTRY_PULL_TOKEN
  { ref="$(service_image hub-data)" && want="$(local_image_id hub-data)"; } \
    || { hub_fail "the pulled image cannot be read (above); /hub is as it was"; return 1; }
  rev="$(hub_revision /hub-data/.revision "$ref")" \
    || { hub_fail "the pulled $ref has no /hub-data/.revision with a 40-hex commit; not run, /hub is as it was"; return 1; }
  before="$(docker inspect -f '{{.Id}}' "$HUB_DATA_CONTAINER" 2>/dev/null </dev/null)" || before=""
  run_compose up -d --no-build --pull never --no-deps --force-recreate hub-data </dev/null \
    || { hub_fail "hub-data did not start (above)"; return 1; }
  deadline=$(( $(date +%s) + LIVING_OPS_WAIT_S ))
  while :; do
    got="$(docker inspect -f '{{.Id}} {{.Image}} {{.State.Status}} {{.State.ExitCode}}' "$HUB_DATA_CONTAINER" 2>/dev/null </dev/null)" \
      || { hub_fail "no container $HUB_DATA_CONTAINER after its start"; return 1; }
    read -r cid img status code <<< "$got"
    [ "$status" != exited ] || break
    if [ "$(date +%s)" -ge "$deadline" ]; then
      hub_fail "hub-data is $status, not exited after ${LIVING_OPS_WAIT_S} s: /hub may be incomplete"
      return 1
    fi
    sleep 1
  done
  if [ "$cid" = "$before" ] || [ "$img" != "$want" ]; then
    hub_fail "$HUB_DATA_CONTAINER is not a new container on the pulled image $want (it runs ${img:-unknown}): the copy did not run"
    return 1
  fi
  if [ "$code" != 0 ]; then
    hub_fail "hub-data exited $code: /hub may be incomplete; docker logs $HUB_DATA_CONTAINER has the reason"
    return 1
  fi
  got="$(hub_revision /target/.revision "$ref")" || got=""
  if [ "$got" != "$rev" ]; then
    hub_fail "$HUB_VOLUME is at ${got:-no readable revision}, not the pulled image's $rev"
    return 1
  fi
  echo "[INFO] hub-refresh OK: /hub is at $rev"
}

# Inside the collector, with its own python: data.json's live part. argv: the file, the container's
# StartedAt. Prints generated_at, sources and each error (short reasons, no URL or value: theOrg
# collect.py), then the verdict. Exit 0 proven, 1 a fault, 2 not written since this start (yet).
# generated_at is whole seconds (collect.py iso), so StartedAt is compared at whole seconds too.
DATA_PROBE='
import json, sys
path, started = sys.argv[1], sys.argv[2][:19] + "Z"
try:
    with open(path, encoding="utf-8") as f:
        live = json.load(f)["live"]
    gen, sources, errors = live["generated_at"], live["sources"], live.get("errors") or []
except Exception as e:
    print("data.json unreadable: %s" % type(e).__name__)
    sys.exit(2)
print("data.json generated_at %s, sources %s" % (gen, json.dumps(sources, sort_keys=True)))
for e in errors:
    print("data.json error: %s" % str(e)[:200])
if not isinstance(gen, str) or gen < started:
    print("data.json generated_at %s is before the container started (%s)" % (gen, started))
    sys.exit(2)
faults = []
if not isinstance(sources, dict) or sources.get("prometheus") != "real":
    faults.append("sources.prometheus is not real")
denied = [str(e) for e in errors if any(m in str(e) for m in ("HTTP 401", "HTTP 403", "svid unavailable"))]
if denied:
    faults.append("%d error(s) of identity or access (HTTP 401, HTTP 403, svid unavailable)" % len(denied))
if faults:
    print("FAULT: " + "; ".join(faults))
    sys.exit(1)
'

# Service $1's container $2 running and healthy within LIVING_OPS_WAIT_S, on the image id
# compose.yml names for it (each fatal). Sets STARTED (its State.StartedAt), DEADLINE (this wait's
# end) and WANT (the image id). Reads the container's State and image id only, never its Config
# (which holds its environment).
STARTED="" DEADLINE=0 WANT=""
wait_healthy() {
  local name="$1" ctr="$2" st status health got
  WANT="$(local_image_id "$name")" || return 1
  DEADLINE=$(( $(date +%s) + LIVING_OPS_WAIT_S ))
  while :; do
    st="$(docker inspect -f '{{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$ctr" </dev/null 2>/dev/null)" || {
      echo "[ERROR] $name: no container $ctr (up starts it)" >&2
      return 1
    }
    status="" STARTED="" health=""
    read -r status STARTED health <<< "$st"
    [ "$status:${health:-}" != running:healthy ] || break
    if [ "$(date +%s)" -ge "$DEADLINE" ]; then
      echo "[ERROR] $name is ${status:-unknown}${health:+ ($health)}, not running and healthy after ${LIVING_OPS_WAIT_S} s; docker logs $ctr has the reason" >&2
      return 1
    fi
    sleep 5
  done
  got="$(docker inspect -f '{{.Image}}' "$ctr" </dev/null 2>/dev/null)" || got=""
  if [ "$got" != "$WANT" ]; then
    echo "[ERROR] $name runs the image ${got:-unknown}, not compose.yml's $WANT: up recreates it" >&2
    return 1
  fi
  echo "[INFO] $name healthy on compose.yml's image $WANT (started $STARTED)"
}

# verify's collector check, each step fatal: healthy within LIVING_OPS_WAIT_S on the image id
# compose.yml names; data.json written since this start, Prometheus real, no 401/403 or missing
# SVID; its log since this start not ending in a missed SVID.
check_collector() {
  local want started deadline out prc logs last misses
  wait_healthy collector "$COLLECTOR_CONTAINER" || return 1
  want="$WANT" started="$STARTED" deadline="$DEADLINE"
  while :; do
    prc=0
    out="$(docker exec "$COLLECTOR_CONTAINER" python3 -c "$DATA_PROBE" /data/data.json "$started" </dev/null 2>&1)" || prc=$?
    [ "$prc" -eq 2 ] || break
    if [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 5
  done
  printf '%s\n' "$out" | sed 's/^/  /'
  if [ "$prc" -eq 2 ]; then
    echo "[ERROR] collector: data.json not written since its start ($started) within ${LIVING_OPS_WAIT_S} s" >&2
    return 1
  elif [ "$prc" -ne 0 ]; then
    echo "[ERROR] collector: data.json shows no read of Prometheus by its SPIFFE identity (above); Grafana must map spiffe://theorg.asyla.org/d06/living-ops/collector to Viewer (theOrg #1946) and d05 must list this image id (living_ops_holder.py)" >&2
    return 1
  fi
  logs="$(docker logs --since "$started" "$COLLECTOR_CONTAINER" 2>&1 </dev/null)" || {
    echo "[ERROR] collector: docker logs of $COLLECTOR_CONTAINER failed" >&2
    return 1
  }
  # Fixed text and a short reason (svid.py: no value): the last such line, cut to 300 characters.
  last="$(grep -F "$SVID_LINE" <<< "$logs" | tail -n 1 | cut -c 1-300)" || last=""
  misses="$(grep -cF "$SVID_MISS" <<< "$logs")" || misses=0
  if [ -n "$last" ] && grep -qF "$SVID_MISS" <<< "$last"; then
    echo "[ERROR] collector's last SVID line since its start is a miss: $last" >&2
    return 1
  fi
  if [ "$misses" -gt 0 ]; then
    echo "[WARN] collector missed its JWT-SVID $misses time(s) since its start, then fetched it again: $last" >&2
  fi
  echo "$VERIFY_OK (data.json since its start: prometheus real, no HTTP 401/403 or svid unavailable; image $want)"
}

# verify's oauth2-proxy check, each fatal: healthy within LIVING_OPS_WAIT_S on the image id
# compose.yml names (it listens only once its launcher read both secrets from OpenBao, which needs
# its JWT-SVID), and its log since this start holds the launcher's line that it read them (a
# count of fixed text: the log itself is never printed).
check_proxy() {
  local logs
  wait_healthy oauth2-proxy "$PROXY_CONTAINER" || return 1
  logs="$(docker logs --since "$STARTED" "$PROXY_CONTAINER" 2>&1 </dev/null)" || {
    echo "[ERROR] oauth2-proxy: docker logs of $PROXY_CONTAINER failed" >&2
    return 1
  }
  if ! grep -qF "$PROXY_READ_LINE" <<< "$logs"; then
    echo "[ERROR] oauth2-proxy: no line '$PROXY_READ_LINE' in its log since its start ($STARTED): it is not proven to have read its secrets by its SPIFFE identity; docker logs $PROXY_CONTAINER names the reason" >&2
    return 1
  fi
  echo "$VERIFY_PROXY_OK (healthy since $STARTED; image $WANT)"
}

# One anonymous HTTPS request to the edge as people's browsers make it: the name is the leaf's, the
# address the edge's (--connect-to: no DNS, no d03 route), the leaf's root the only trust (file $1).
# Prints "<status> <Location>"; fails on a TLS or connection error, never on an HTTP code.
edge_answer() {
  curl -sS -o /dev/null --max-time 15 --cacert "$1" --connect-to "${TLS_NAME}:443:${WEB_LISTEN}" \
    -w '%{http_code} %header{location}' "https://${TLS_NAME}$2" </dev/null
}

# verify's web check, each fatal: the container healthy within LIVING_OPS_WAIT_S, publishing 443
# on 10.0.0.65:3042 and nothing else; then the sign-in gate shut, as theOrg's scripts/smoke.sh
# checks it: / answers 302 to /oauth2/start (relative), /data.json, /harness.json and /history.json 401,
# /oauth2/start 302 to the issuer's authorization endpoint (oauth2-proxy has its config). The Location of /oauth2/start is
# compared, never printed (state and a PKCE challenge); of the others only the status is printed.
check_web() {
  local ids health deadline ports got file rc=0
  ids="$(docker ps -aq --filter "name=^${WEB_CONTAINER}\$" </dev/null)" || {
    echo "[ERROR] web: docker ps failed: its state could not be read" >&2
    return 1
  }
  if [ -z "$ids" ]; then
    echo "[ERROR] web: no container $WEB_CONTAINER (up starts it, once the TLS leaf for $TLS_NAME is in $TLS_VOLUME, theOrg #1634)" >&2
    return 1
  fi
  deadline=$(( $(date +%s) + LIVING_OPS_WAIT_S ))
  while :; do
    health="$(docker inspect -f '{{.State.Status}}:{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$WEB_CONTAINER" </dev/null 2>/dev/null)" || health="unknown:"
    [ "$health" != running:healthy ] || break
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "[ERROR] web is $health, not running:healthy after ${LIVING_OPS_WAIT_S} s; docker logs $WEB_CONTAINER has the reason" >&2
      return 1
    fi
    sleep 5
  done
  ports="$(docker port "$WEB_CONTAINER" </dev/null 2>/dev/null)" || ports=""
  if [ "$ports" != "$WEB_PORT_LINE" ]; then
    echo "[ERROR] web publishes '$(tr '\n' ',' <<< "$ports" | sed 's/,$//')', not only '$WEB_PORT_LINE' (DEPLOY.md, Ports): down it" >&2
    return 1
  fi
  echo "[INFO] web healthy, publishing $WEB_PORT_LINE only"
  # The leaf's root (public), from the edge's own mount, as the only trust.
  run_tmp || return 1
  if ! docker exec "$WEB_CONTAINER" cat /etc/nginx/tls/root_ca.crt > "$RUN_TMP/root_ca.crt" 2>/dev/null </dev/null \
      || [ ! -s "$RUN_TMP/root_ca.crt" ]; then
    echo "[ERROR] web: no root_ca.crt beside the leaf in $TLS_VOLUME: the gate cannot be checked against the leaf's root (theOrg #1634)" >&2
    return 1
  fi
  if got="$(edge_answer "$RUN_TMP/root_ca.crt" /)" && [ "$got" = "302 /oauth2/start" ]; then
    echo "[INFO] https://$TLS_NAME/ without a session: 302 to /oauth2/start (verified against the leaf's root, via $WEB_LISTEN)"
  else
    echo "[ERROR] https://$TLS_NAME/ without a session answered status '${got%% *}' (want 302 to /oauth2/start; via $WEB_LISTEN): the gate is not shut, or TLS failed" >&2
    rc=1
  fi
  for file in /data.json /harness.json /history.json; do
    if got="$(edge_answer "$RUN_TMP/root_ca.crt" "$file")" && [ "${got%% *}" = 401 ]; then
      echo "[INFO] https://$TLS_NAME$file without a session: 401"
    else
      echo "[ERROR] https://$TLS_NAME$file without a session answered status '${got%% *}' (want 401): the gate is not shut, or TLS failed" >&2
      rc=1
    fi
  done
  if got="$(edge_answer "$RUN_TMP/root_ca.crt" /oauth2/start)" && [[ "$got" == "302 $SIGNIN_PREFIX"* ]]; then
    echo "[INFO] https://$TLS_NAME/oauth2/start: 302 to ${SIGNIN_PREFIX%\?}"
  else
    echo "[ERROR] https://$TLS_NAME/oauth2/start answered status '${got%% *}', not 302 to ${SIGNIN_PREFIX%\?}; docker logs $PROXY_CONTAINER names the reason" >&2
    rc=1
  fi
  return "$rc"
}

# ---- The TLS leaf (header). Each switch stands alone.

# Refuses (exit 1) anywhere but d06: the leaf for living-ops.asyla.org is d06's, never a replica's.
on_leaf_host() {
  local h
  h="$(hostname -s 2>/dev/null)" || h=""
  if [ "$h" != "$LEAF_HOST" ]; then
    echo "[ERROR] $1: only on $LEAF_HOST, not on ${h:-a host with no name}; the leaf for $TLS_NAME is $LEAF_HOST's" >&2
    return 1
  fi
}

# The pinned root, checked before living-ops-leaf.sh is given it (step's --root, the volume's
# root_ca.crt).
check_ca_root() {
  local fp
  fp="$(openssl x509 -in "$CA_ROOT" -noout -fingerprint -sha256 2>/dev/null </dev/null)" || fp=""
  if [ "${fp#*=}" != "$CA_FINGERPRINT" ]; then
    echo "[ERROR] $CA_ROOT is not step-ca's pinned root (theOrg-v2 Root CA, SHA-256 ${CA_FINGERPRINT:0:11}...); not using it" >&2
    return 1
  fi
}

# The step-cli image living-ops-leaf.sh pins (here once it has run): cert.pem is read with it, so
# no other image is needed. Read from that script, so the two never differ.
leaf_image() {
  sed -nE 's/^STEP_CLI_IMAGE="([^"]+)"$/\1/p' "$LEAF_SCRIPT" | head -n 1
}

# cert.pem (public: the leaf, then its chain) from the volume into $LEAF_CERT: mounted read-only, on
# no network, the image never pulled; key.pem is never read. The volume is inspected first (a
# `docker run -v` would make it, empty). 0 read; 3 no volume or no cert.pem; 1 a Docker fault.
LEAF_CERT=""
read_leaf_cert() {
  local img rc=0
  if ! docker volume inspect "$TLS_VOLUME" >/dev/null 2>&1 </dev/null; then
    echo "[ERROR] no volume $TLS_VOLUME, so no leaf: leaf-issue makes both" >&2
    return 3
  fi
  img="$(leaf_image)"
  if [ -z "$img" ]; then
    echo "[ERROR] $LEAF_SCRIPT names no STEP_CLI_IMAGE" >&2
    return 1
  fi
  run_tmp || return 1
  LEAF_CERT="$RUN_TMP/cert.pem"
  docker run --rm --pull never --network none --user 0 -v "$TLS_VOLUME:/certs:ro" --entrypoint bash "$img" \
    -c 'test -s /certs/cert.pem || exit 3; cat /certs/cert.pem' > "$LEAF_CERT" </dev/null || rc=$?
  if [ "$rc" -eq 3 ]; then
    echo "[ERROR] no cert.pem in volume $TLS_VOLUME: leaf-issue" >&2
    return 3
  elif [ "$rc" -ne 0 ]; then
    echo "[ERROR] reading cert.pem from $TLS_VOLUME with $img failed (exit $rc: a Docker fault, or the image is not here yet: leaf-issue pulls it)" >&2
    return 1
  fi
}

# leaf-status: read-only. The leaf's subject, SAN and notAfter, whether it verifies now against the
# pinned root for living-ops.asyla.org, then the renewer's timer (enabled, active, next run) and its
# service's last run. Starts, installs, creates and pulls nothing. Exit 0 when the leaf verifies, 1
# when there is none or it does not (the timer is only reported: it is installed after the first
# leaf-issue).
do_leaf_status() {
  local rc=0 subj san end
  if read_leaf_cert; then
    subj="$(openssl x509 -in "$LEAF_CERT" -noout -subject 2>/dev/null </dev/null)" || subj=""
    end="$(openssl x509 -in "$LEAF_CERT" -noout -enddate 2>/dev/null </dev/null)" || end=""
    san="$(openssl x509 -in "$LEAF_CERT" -noout -text 2>/dev/null </dev/null \
      | awk '/X509v3 Subject Alternative Name/ {getline; sub(/^[[:space:]]+/, ""); print; exit}')" || san=""
    echo "[INFO] leaf subject: ${subj#subject=}"
    echo "[INFO] leaf SAN: ${san:-none}"
    echo "[INFO] leaf notAfter: ${end#notAfter=}"
    if [ -z "$end" ]; then
      echo "[ERROR] cert.pem in $TLS_VOLUME cannot be read as a certificate: leaf-issue" >&2
      rc=1
    elif ! openssl x509 -in "$LEAF_CERT" -noout -checkend 0 >/dev/null 2>&1 </dev/null; then
      echo "[ERROR] the leaf has expired: leaf-issue (renew refuses an expired leaf)" >&2
      rc=1
    elif ! openssl verify -CAfile "$CA_ROOT" -untrusted "$LEAF_CERT" -verify_hostname "$TLS_NAME" "$LEAF_CERT" >/dev/null 2>&1 </dev/null; then
      echo "[ERROR] the leaf does not verify against $CA_ROOT for $TLS_NAME (another issuer or another name): leaf-issue" >&2
      rc=1
    else
      echo "[INFO] leaf verifies against the pinned root for $TLS_NAME"
    fi
  else
    rc=1
  fi
  leaf_timer_status
  return "$rc"
}

# Read-only: the renewer's timer (enabled, active, next run) and its service's last run.
leaf_timer_status() {
  local en act next last
  en="$(systemctl is-enabled "$LEAF_UNIT.timer" 2>/dev/null </dev/null)" || true
  act="$(systemctl is-active "$LEAF_UNIT.timer" 2>/dev/null </dev/null)" || true
  next="$(systemctl show -p NextElapseUSecRealtime --value "$LEAF_UNIT.timer" 2>/dev/null </dev/null)" || next=""
  last="$(systemctl show -p Result,ExecMainStatus,ExecMainExitTimestamp "$LEAF_UNIT.service" 2>/dev/null </dev/null | tr '\n' ' ')" || last=""
  echo "[INFO] $LEAF_UNIT.timer: ${en:-not installed}, ${act:-inactive}, next run ${next:-none}"
  echo "[INFO] $LEAF_UNIT.service last run: ${last:-unknown}"
}

# leaf-issue: the checked root, the lock's directory, then living-ops-leaf.sh issue with the value on
# its stdin alone. The value is one line on this script's own stdin (scripts/app_switch.sh writes it
# over ssh stdin), read with `IFS= builtin read -r` into a local variable that is never exported
# (xtrace and allexport off first), then this shell's stdin is pointed at /dev/null so that no later
# child holds the pipe. bash's builtin printf writes it into a pipe to living-ops-leaf.sh issue, run
# with `builtin exec` in a subshell, and the variable is unset after that run. Every command the
# value passes through is a builtin, a keyword ([[ ]]) or a program by path, never a function. Never
# an argv, an environment, a file or a log. Refused (exit 3, before any docker call) when
# LIVING_OPS_PROVISIONER_PASSWORD was set in this script's environment, when stdin is a terminal, and
# when the line read is empty; refused anywhere but d06 (exit 1). living-ops-leaf.sh refuses over a
# leaf that is still valid or while its lock is held (exit 3, kept). Then leaf-status.
do_leaf_issue() {
  if $LEAF_PW_IN_ENV; then
    echo "[ERROR] leaf-issue: refused: LIVING_OPS_PROVISIONER_PASSWORD is set in the environment; unset it and write the password as one line to leaf-issue's stdin (scripts/app_switch.sh does); not issuing" >&2
    return 3
  fi
  if [ -t 0 ]; then
    echo "[ERROR] leaf-issue: refused: stdin is a terminal; leaf-issue reads the provisioner password as one line on stdin (OpenBao secret/v2/certificate-management/step-ca/provisioners/living-ops, field password; scripts/app_switch.sh writes it); not issuing" >&2
    return 3
  fi
  { set +x; } 2>/dev/null
  set +a
  # A same-named variable exported into this script's environment would make the local exported
  # too (bash's local keeps the export flag): out of the environment first, and never exported.
  unset -v pw
  local +x pw=""
  IFS= builtin read -r pw || true
  exec </dev/null
  if [[ -z $pw ]]; then
    echo "[ERROR] leaf-issue: refused: no provisioner password read on stdin (OpenBao secret/v2/certificate-management/step-ca/provisioners/living-ops, field password); not issuing" >&2
    return 3
  fi
  if ! on_leaf_host leaf-issue; then
    unset -v pw
    return 1
  fi
  local rc=0
  { check_ca_root && mkdir -p "$LEAF_STATE"; } || rc=$?
  if [ "$rc" -eq 0 ]; then
    # `builtin exec` in its own subshell: a program, never a function, and its exit status kept
    # (bash 3.2 exits the shell under set -e when a program run by `builtin command` fails).
    builtin printf '%s\n' "$pw" | (LIVING_OPS_CA_ROOT="$CA_ROOT" LIVING_OPS_LEAF_STATE="$LEAF_STATE" builtin exec "$LEAF_SCRIPT" issue) || rc=$?
  fi
  unset -v pw
  if [ "$rc" -ne 0 ]; then
    echo "[ERROR] leaf-issue: exit $rc (3: refused by living-ops-leaf.sh, e.g. the leaf there is still valid: the timer renews it)" >&2
    return "$rc"
  fi
  do_leaf_status
}

# The renewer's service: the template with this user, living-ops-leaf.sh, the root and the lock's
# directory filled in.
render_leaf_service() {
  local esc_script esc_root esc_state
  esc_script="$(printf '%s' "$LEAF_SCRIPT" | sed 's/[&|\\]/\\&/g')"
  esc_root="$(printf '%s' "$CA_ROOT" | sed 's/[&|\\]/\\&/g')"
  esc_state="$(printf '%s' "$LEAF_STATE" | sed 's/[&|\\]/\\&/g')"
  sed -e "s|@USER@|$(id -un)|" -e "s|@SCRIPT@|$esc_script|" -e "s|@CA_ROOT@|$esc_root|" \
    -e "s|@STATE@|$esc_state|" "$SCRIPT_DIR/$LEAF_UNIT.service"
}

# leaf-schedule-install: living-ops-leaf-renew.timer (renew every 3 hours, no secret), once the
# operator has approved its schedule: never by up, a build or the updater. Refused anywhere but d06,
# with LIVING_OPS_PROVISIONER_PASSWORD in the environment, and until the volume holds a leaf (renew
# refuses without one). Idempotent: each unit is installed only when it differs from the installed
# one, and daemon-reload runs only when one changed. Run it again after an update that changes either
# unit (README). Then the timer's state.
do_leaf_schedule_install() {
  local tmp changed="" rc=0
  on_leaf_host leaf-schedule-install || return 1
  if $LEAF_PW_IN_ENV; then
    echo "[ERROR] leaf-schedule-install: renewal needs no provisioner password; refused while LIVING_OPS_PROVISIONER_PASSWORD is set" >&2
    return 3
  fi
  read_leaf_cert || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "[ERROR] leaf-schedule-install: no leaf to renew; run leaf-issue first" >&2
    return 1
  fi
  check_ca_root || return 1
  mkdir -p "$LEAF_STATE" || return 1
  tmp="$(mktemp)" || return 1
  render_leaf_service > "$tmp" || { rm -f "$tmp"; return 1; }
  if ! cmp -s "$tmp" "$SYSTEMD_DIR/$LEAF_UNIT.service"; then
    sudo -n install -m 0644 "$tmp" "$SYSTEMD_DIR/$LEAF_UNIT.service" || { rm -f "$tmp"; return 1; }
    changed="$changed $LEAF_UNIT.service"
  fi
  rm -f "$tmp"
  if ! cmp -s "$SCRIPT_DIR/$LEAF_UNIT.timer" "$SYSTEMD_DIR/$LEAF_UNIT.timer"; then
    sudo -n install -m 0644 "$SCRIPT_DIR/$LEAF_UNIT.timer" "$SYSTEMD_DIR/$LEAF_UNIT.timer" || return 1
    changed="$changed $LEAF_UNIT.timer"
  fi
  if [ -n "$changed" ]; then
    echo "[INFO] installed$changed"
    sudo -n systemctl daemon-reload || return 1
  else
    echo "[INFO] $LEAF_UNIT.service and .timer unchanged; no daemon-reload"
  fi
  sudo -n systemctl enable --now "$LEAF_UNIT.timer" || return 1
  echo "[INFO] $LEAF_UNIT.timer enabled (living-ops-leaf.sh renew every 3 hours)"
  leaf_timer_status
}

do_verify() {
  local rc=0
  check_collector || rc=1
  check_proxy || rc=1
  check_web || rc=1
  return "$rc"
}

run_cmd() {
  case "$1" in
    pull)
      do_pull
      ;;
    images)
      do_images
      ;;
    up)
      do_up
      ;;
    down)
      do_down
      ;;
    verify)
      do_verify
      ;;
    *)
      return 1
      ;;
  esac
}

usage() {
  echo "Usage: $0 [switch ...]" >&2
  echo "  Switches can be combined, e.g. pull up verify" >&2
  echo "" >&2
  echo "  pull     - Pull every image of compose.yml now, hub-docs-seed:latest anew (the token from the" >&2
  echo "             environment, LIVING_OPS_REGISTRY_PULL_TOKEN, through a throwaway DOCKER_CONFIG)" >&2
  echo "  images   - Pull missing images, then list compose.yml's images (build_host.py's replica guard)" >&2
  echo "  up       - Refused, touching no container, without volume $SOCKET_VOLUME or the TLS leaf for" >&2
  echo "             $TLS_NAME in $TLS_VOLUME; pulls missing images, then recreates every service in" >&2
  echo "             compose.yml's order (the web last, once oauth2-proxy is healthy)" >&2
  echo "  down     - Stop and remove the containers (the volumes stay)" >&2
  echo "  verify   - each fatal: collector healthy within LIVING_OPS_WAIT_S ($LIVING_OPS_WAIT_S s) on compose.yml's" >&2
  echo "             image id, data.json written since its start with prometheus real and no HTTP 401/403" >&2
  echo "             or svid unavailable, its last SVID log line not a miss; oauth2-proxy healthy on its" >&2
  echo "             image id, its log saying it read its secrets; web healthy, publishing $WEB_PORT_LINE" >&2
  echo "             only, / 302 to /oauth2/start, /data.json, /harness.json and /history.json 401, /oauth2/start 302" >&2
  echo "             to Keycloak" >&2
  echo "  logs     - logs [SERVICE], alone: follow the logs" >&2
  echo "  image-id - image-id SERVICE, alone: the id of the image here that compose.yml names for it" >&2
  echo "  hub-refresh - alone: pull hub-data's image alone (the token as for pull), run hub-data alone again" >&2
  echo "             and check $HUB_VOLUME is at that image's revision; no other container is touched. Waits" >&2
  echo "             $HUB_LOCK_WAIT_S s at most for another run's lock, $HUB_PULL_LIMIT_S s for the pull, $LIVING_OPS_WAIT_S s for the copy" >&2
  echo "  leaf-issue - alone, d06 only: the TLS leaf for $TLS_NAME into $TLS_VOLUME; step-ca's living-ops" >&2
  echo "             provisioner password as one line on stdin (scripts/app_switch.sh), never in the environment" >&2
  echo "  leaf-schedule-install - alone, d06 only: install and enable $LEAF_UNIT.timer (renew every 3 hours)" >&2
  echo "  leaf-status - alone, read-only: the leaf's subject, SAN and notAfter, the timer and its next run" >&2
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

# These take an argument, so they combine with no other switch.
case "$1" in
  logs)
    run_compose logs -f "${@:2}"
    exit
    ;;
  image-id)
    do_image_id "${@:2}" || exit 1
    exit 0
    ;;
  hub-refresh)
    if [ "$#" -ne 1 ]; then
      hub_fail "stands alone (no other switch, no argument); nothing was touched" || exit 1
    fi
    do_hub_refresh || exit 1
    exit 0
    ;;
  leaf-issue|leaf-schedule-install|leaf-status)
    if [ "$#" -ne 1 ]; then
      echo "[ERROR] $1 stands alone (no other switch, no argument)" >&2
      exit 2
    fi
    rc=0
    case "$1" in
      leaf-issue) do_leaf_issue || rc=$? ;;
      leaf-schedule-install) do_leaf_schedule_install || rc=$? ;;
      leaf-status) do_leaf_status || rc=$? ;;
    esac
    exit "$rc"
    ;;
esac

# Every switch is checked before any runs: a typo starts nothing.
for cmd in "$@"; do
  case "$cmd" in
    pull|images|up|down|verify) ;;
    *) usage; exit 1 ;;
  esac
done
for cmd in "$@"; do
  run_cmd "$cmd" || exit 1
done
