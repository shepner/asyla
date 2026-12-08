#!/bin/bash
# theOrg's Living Ops on d06 (asyla #1948, theOrg #1635): the collector, which reads Prometheus
# through Grafana by its SPIFFE identity and writes data.json every 60 s, the one-shot hub-data copy
# it reads its structure from, oauth2-proxy, which reads its two secrets from OpenBao by its own
# SPIFFE identity and answers the edge's sign-in check, and the TLS edge (web) that serves the page
# on 10.0.0.65:3042 only, behind that sign-in.
# From theOrg living-ops DEPLOY.md, docker-compose.yml, scripts/deploy.sh and scripts/smoke.sh at
# 97cc077 (97cc077e4243effa4ea2dfa12d04e8ca86fba31e); asyla's changes are listed at the top of
# compose.yml.
# Usage: living-ops.sh [switch ...]: pull|images|up|down|verify; switches can be combined
# (`pull up verify`). `logs [SERVICE]` and `image-id SERVICE` (the id of the image here that
# compose.yml names for it: d05 lists the collector's and oauth2-proxy's, living_ops_holder.py)
# stand alone.
# No backup: nothing here is stateful (data.json is rewritten every 60 s, the hub files are copied
# anew at every up, the TLS leaf is the deployer's, sessions live in people's cookies). No secret on
# the host: the registry pull token reaches only this process's environment
# (LIVING_OPS_REGISTRY_PULL_TOKEN, build_host.py pull_token_env) and Docker through
# docker-credential-living-ops-env in a throwaway DOCKER_CONFIG; the collector's and oauth2-proxy's
# identities are the JWT-SVIDs d06's SPIRE agent answers them at run time, and oauth2-proxy's
# launcher (its image's entrypoint) reads its secrets from OpenBao in-process: nothing here sees them.
# `up` refuses, touching no container, until the TLS leaf for living-ops.asyla.org is in volume
# living-ops-tls-certs (theOrg #1634): there is no self-signed fallback.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
REGISTRY="gitea.asyla.org"

# compose.yml's container names and volumes (theOrg's fixed names).
COLLECTOR_CONTAINER="living-ops-collector-1"
PROXY_CONTAINER="living-ops-oauth2-proxy-1"
WEB_CONTAINER="living-ops-nginx-1"
# The SPIRE agent's socket directory: the workload-identity-agent app makes it. Never made here: an
# empty one would give the collector and oauth2-proxy no identity and hide that the agent is missing.
SOCKET_VOLUME="workload-identity-agent-socket"
# The TLS leaf for living-ops.asyla.org (cert.pem with its chain, key.pem, root_ca.crt): the
# deployer's (theOrg #1634). Never made here: `docker run -v` or compose would make it empty.
TLS_VOLUME="living-ops-tls-certs"
TLS_NAME="living-ops.asyla.org"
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
# 97cc077; DEPLOY.md, The launcher's flow): fixed text, no value.
PROXY_READ_LINE="secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy"
# The collector's log lines about its JWT-SVID (theOrg collector/svid.py GrafanaSvid.token at
# 97cc077, unchanged since 044cc56): a miss is logged once per reason, a recovery once.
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

run_compose() {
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
  pull_missing || return
  check_leaf || return
  run_compose up -d --no-build --force-recreate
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
# checks it: / answers 302 to /oauth2/start (relative), /data.json 401, /oauth2/start 302 to the
# issuer's authorization endpoint (oauth2-proxy has its config). The Location of /oauth2/start is
# compared, never printed (state and a PKCE challenge); of the others only the status is printed.
check_web() {
  local ids health deadline ports got rc=0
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
  if got="$(edge_answer "$RUN_TMP/root_ca.crt" /data.json)" && [ "${got%% *}" = 401 ]; then
    echo "[INFO] https://$TLS_NAME/data.json without a session: 401"
  else
    echo "[ERROR] https://$TLS_NAME/data.json without a session answered status '${got%% *}' (want 401): the gate is not shut, or TLS failed" >&2
    rc=1
  fi
  if got="$(edge_answer "$RUN_TMP/root_ca.crt" /oauth2/start)" && [[ "$got" == "302 $SIGNIN_PREFIX"* ]]; then
    echo "[INFO] https://$TLS_NAME/oauth2/start: 302 to ${SIGNIN_PREFIX%\?}"
  else
    echo "[ERROR] https://$TLS_NAME/oauth2/start answered status '${got%% *}', not 302 to ${SIGNIN_PREFIX%\?}; docker logs $PROXY_CONTAINER names the reason" >&2
    rc=1
  fi
  return "$rc"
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
      run_compose down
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
  echo "             only, / 302 to /oauth2/start, /data.json 401, /oauth2/start 302 to Keycloak" >&2
  echo "  logs     - logs [SERVICE], alone: follow the logs" >&2
  echo "  image-id - image-id SERVICE, alone: the id of the image here that compose.yml names for it" >&2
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
