#!/bin/bash
# theOrg's Living Ops on d06 (asyla #1948): the collector, which reads Prometheus through Grafana by
# its SPIFFE identity and writes data.json every 60 s, the one-shot hub-data copy it reads its
# structure from, and the TLS edge (web) that serves the page on 127.0.0.1:3042 only.
# From theOrg living-ops DEPLOY.md, docker-compose.yml and scripts/deploy.sh at 044cc56
# (044cc56dd2d39e20f81c085549ca0303ac7998b9); asyla's changes are listed at the top of compose.yml.
# Usage: living-ops.sh [switch ...]: pull|images|up|down|verify; switches can be combined
# (`pull up verify`). `logs [SERVICE]` and `image-id SERVICE` (the id of the image here that
# compose.yml names for it: d05 lists the collector's, living_ops_holder.py) stand alone.
# No backup: nothing here is stateful (data.json is rewritten every 60 s, the hub files are copied
# anew at every up, the TLS leaf is the deployer's). No secret on the host: the registry pull token
# reaches only this process's environment (LIVING_OPS_REGISTRY_PULL_TOKEN, build_host.py
# pull_token_env) and Docker through docker-credential-living-ops-env in a throwaway DOCKER_CONFIG;
# the collector's identity is the JWT-SVID d06's SPIRE agent answers it at run time.
# The web starts only once the TLS leaf for living-ops.asyla.org is in volume living-ops-tls-certs
# (theOrg #1634); until then `up` starts hub-data and the collector, warns once and exits 0.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
REGISTRY="gitea.asyla.org"

# compose.yml's container names and volumes (theOrg's fixed names).
COLLECTOR_CONTAINER="living-ops-collector-1"
WEB_CONTAINER="living-ops-nginx-1"
# The SPIRE agent's socket directory: the workload-identity-agent app makes it. Never made here: an
# empty one would give the collector no identity and hide that the agent is missing.
SOCKET_VOLUME="workload-identity-agent-socket"
# The TLS leaf for living-ops.asyla.org (cert.pem with its chain, key.pem): the deployer's, not
# yet issued (theOrg #1634). Never made here: `docker run -v` or compose would make it empty.
TLS_VOLUME="living-ops-tls-certs"
TLS_NAME="living-ops.asyla.org"
# The one publication the web may have: 443 on d06's loopback (compose.yml), until SSO (#1635).
WEB_PORT_LINE="443/tcp -> 127.0.0.1:3042"
LIVING_OPS_WAIT_S="${LIVING_OPS_WAIT_S:-180}"
# The line verify prints when the collector is proven on its SPIFFE identity; living_ops_holder.py
# waits for it before d05 drops the collector's older image ids.
VERIFY_OK="[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
# The collector's log lines about its JWT-SVID (theOrg collector/svid.py GrafanaSvid.token at
# 044cc56): a miss is logged once per reason, a recovery once.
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

# `image-id SERVICE`: what SPIRE's agent compares with d05's list before it gives the collector its
# identity (living_ops_holder.py puts it there). Local only: no pull, no token, no start.
do_image_id() {
  if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
    echo "[ERROR] image-id takes one service name" >&2
    return 1
  fi
  local_image_id "$1"
}

# One line, the web's only warning: nothing is served until the leaf is there.
warn_leaf_pending() {
  echo "[WARN] web waits for the TLS leaf for $TLS_NAME in volume $TLS_VOLUME (theOrg #1634): $1; nothing is served (the collector runs)" >&2
}

# The web, once the leaf is in its volume. The volume is inspected first (a `docker run -v` would
# make it, empty); the files are checked with the web's own image (already here: pull_missing),
# never pulled, on no network. Exit 3 is "no leaf" (a warning); any other failure is Docker's.
start_web() {
  local web_image rc=0
  if ! docker volume inspect "$TLS_VOLUME" >/dev/null 2>&1 </dev/null; then
    warn_leaf_pending "the volume is absent"
    return 0
  fi
  web_image="$(service_image web)" || return 1
  docker run --rm --pull never --network none -v "$TLS_VOLUME":/tls:ro --entrypoint sh "$web_image" \
    -c 'test -s /tls/cert.pem && test -s /tls/key.pem || exit 3' </dev/null || rc=$?
  if [ "$rc" -eq 3 ]; then
    warn_leaf_pending "the volume lacks cert.pem or key.pem"
    return 0
  elif [ "$rc" -ne 0 ]; then
    echo "[ERROR] checking the TLS leaf in $TLS_VOLUME with $web_image failed (exit $rc: a Docker fault, not a missing leaf); the web is not started" >&2
    return 1
  fi
  run_compose up -d --no-build --no-deps web
}

# DEPLOY.md's start order: hub-data copies the hub's files and exits, the collector starts once it
# exited 0 (compose.yml depends_on service_completed_successfully: compose waits, and a failed copy
# fails this up), then the web, once its leaf is there. Refused, touching nothing, without the SPIRE
# agent's socket volume.
do_up() {
  if ! docker volume inspect "$SOCKET_VOLUME" >/dev/null 2>&1 </dev/null; then
    echo "[ERROR] volume $SOCKET_VOLUME is absent: the collector reads Grafana by its SPIFFE identity, which d06's SPIRE agent answers through it. Deploy workload-identity-agent first; nothing was touched" >&2
    return 1
  fi
  pull_missing || return
  run_compose up -d --no-build --force-recreate hub-data collector || return
  start_web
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

# verify's collector check, each step fatal: healthy within LIVING_OPS_WAIT_S on the image id
# compose.yml names; data.json written since this start, Prometheus real, no 401/403 or missing
# SVID; its log since this start not ending in a missed SVID. Reads the container's State and image
# id only, never its Config (which holds its environment).
check_collector() {
  local want got st status started health deadline out prc logs last misses
  want="$(local_image_id collector)" || return 1
  deadline=$(( $(date +%s) + LIVING_OPS_WAIT_S ))
  while :; do
    st="$(docker inspect -f '{{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$COLLECTOR_CONTAINER" </dev/null 2>/dev/null)" || {
      echo "[ERROR] collector: no container $COLLECTOR_CONTAINER (up starts it)" >&2
      return 1
    }
    status="" started="" health=""
    read -r status started health <<< "$st"
    [ "$status:${health:-}" != running:healthy ] || break
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "[ERROR] collector is ${status:-unknown}${health:+ ($health)}, not running and healthy after ${LIVING_OPS_WAIT_S} s; docker logs $COLLECTOR_CONTAINER has the reason" >&2
      return 1
    fi
    sleep 5
  done
  got="$(docker inspect -f '{{.Image}}' "$COLLECTOR_CONTAINER" </dev/null 2>/dev/null)" || got=""
  if [ "$got" != "$want" ]; then
    echo "[ERROR] collector runs the image ${got:-unknown}, not compose.yml's $want: up recreates it" >&2
    return 1
  fi
  echo "[INFO] collector healthy on compose.yml's image $want (started $started)"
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

# verify's web check: absent warns (it waits for the leaf); present must be healthy within
# LIVING_OPS_WAIT_S and publish 443 on 127.0.0.1:3042 and nothing else.
check_web() {
  local ids health deadline ports
  ids="$(docker ps -aq --filter "name=^${WEB_CONTAINER}\$" </dev/null)" || {
    echo "[ERROR] web: docker ps failed: its state could not be read" >&2
    return 1
  }
  if [ -z "$ids" ]; then
    warn_leaf_pending "no container $WEB_CONTAINER"
    return 0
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
    echo "[ERROR] web publishes '$(tr '\n' ',' <<< "$ports" | sed 's/,$//')', not only '$WEB_PORT_LINE': loopback only until SSO (theOrg #1634/#1635); down it" >&2
    return 1
  fi
  echo "[INFO] web healthy, publishing $WEB_PORT_LINE only"
}

do_verify() {
  local rc=0
  check_collector || rc=1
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
  echo "  up       - Refused, touching nothing, without volume $SOCKET_VOLUME; pulls missing images," >&2
  echo "             recreates hub-data (the hub's files, copied anew) and the collector; then the web," >&2
  echo "             only when $TLS_VOLUME holds the TLS leaf for $TLS_NAME, else one [WARN], exit 0" >&2
  echo "  down     - Stop and remove the containers (the volumes stay)" >&2
  echo "  verify   - collector: healthy within LIVING_OPS_WAIT_S ($LIVING_OPS_WAIT_S s) on compose.yml's image id," >&2
  echo "             data.json written since its start with prometheus real and no HTTP 401/403 or" >&2
  echo "             svid unavailable, its last SVID log line not a miss (each fatal); web: absent warns," >&2
  echo "             else healthy and publishing $WEB_PORT_LINE only (fatal)" >&2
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
