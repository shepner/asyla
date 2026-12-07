#!/bin/bash
# d06/apps/living-ops/living-ops.sh against a docker stub (asyla #1948): `up` refused, touching
# nothing, without the SPIRE agent's socket volume; hub-data and the collector recreated; the web
# left waiting for the TLS leaf (theOrg #1634) when its volume is absent or holds no leaf (one
# [WARN], exit 0, the volume never made), started with --no-deps once the leaf is there, and a
# Docker fault in the leaf check fatal; missing images pulled through a throwaway DOCKER_CONFIG
# whose helper reads the token from the environment; `images` (the list alone on stdout);
# `image-id`; and verify: a pass, then each failure (not healthy, another image, data.json older
# than the container's start, HTTP 403, svid unavailable, Prometheus unavailable, the last SVID log
# line a miss) and the warning for a miss followed by "fetched again"; the web absent (warns),
# healthy on 127.0.0.1:3042 only, published elsewhere too, or unhealthy (fatal). Last, compose.yml's
# pins and loopback port, and the credential helper. Nothing here reaches a registry, the vault or
# a host; the token is a random stand-in made at run time.
# Run: bash scripts/tests/test_living_ops_sh.sh
# LIVING_OPS_SH=PATH tests another copy of living-ops.sh (a mutated one, to see cases fail).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_DIR="$REPO/d06/apps/living-ops"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }

mkdir -p "$T/home" "$T/bin" "$T/app"
cp "$APP_DIR"/{compose.yml,docker-credential-living-ops-env} "$T/app/"
cp "${LIVING_OPS_SH:-$APP_DIR/living-ops.sh}" "$T/app/living-ops.sh"

# The images as the real compose.yml writes them: what the stub's `compose config` names.
img_of() { awk -v s="  $1:" '$0 == s {f=1; next} f && /^  [a-z]/ {exit} f && /^    image: / {print $2; exit}' "$APP_DIR/compose.yml"; }
COLL_IMG="$(img_of collector)"
WEB_IMG="$(img_of web)"
SEED_IMG="$(img_of hub-data)"
ID="sha256:$(printf 'c%.0s' $(seq 64))"
OTHER_ID="sha256:$(printf 'd%.0s' $(seq 64))"
STARTED="2026-12-07T14:00:00.123456789Z"
# A stand-in pull token made at run time (as test_communications_sh.sh's fresh), never a literal.
fresh() { python3 -c 'import secrets; print(secrets.token_hex(10))'; }
PULLV="standin$(fresh)"

# docker: logs each call (paths shortened; the multi-line probe as PROBE). `compose config
# --images` lists the three images, `--format json` names them per service; `image inspect` fails
# when STUB_MISSING; the collector's image id is STUB_IMAGE_ID, the running one STUB_RUNNING_ID;
# the socket volume is absent when STUB_NO_SOCKET, the TLS volume present when STUB_TLS_VOLUME;
# the leaf check exits STUB_LEAF_RC; the collector's State is STUB_COLL_STATE/STUB_COLL_HEALTH (no
# container when STUB_NO_COLLECTOR), its data.json STUB_DATA_JSON (the probe runs for real with
# this python), its log STUB_COLL_LOGS (on stderr, as python logs); the web exists when STUB_WEB,
# with STUB_WEB_HEALTH and STUB_WEB_PORTS. A pull records its DOCKER_CONFIG and whether the helper
# answered (never the value).
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
line="$*"
case "$line" in *"python3 -c "*) line="${line%%python3 -c *}python3 -c PROBE ${*: -2}" ;; esac
echo "docker $line" | sed -E "s# -f [^ ]*/compose.yml##; s# --project-directory [^ ]*##" >> "$STUB_LOG"
case "$*" in
  "compose "*" config --images") printf '%s\n%s\n%s\n' "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" config --format json")
    printf '{"services":{"hub-data":{"image":"%s"},"collector":{"image":"%s"},"web":{"image":"%s"}}}\n' \
      "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" pull")
    helper=no
    if [ "$(echo gitea.asyla.org | docker-credential-living-ops-env get 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Username"])' 2>/dev/null)" = theorg-registry ]; then helper=yes; fi
    echo "PULL config=$(cat "$DOCKER_CONFIG/config.json") helper=$helper" >> "$STUB_LOG" ;;
  "compose "*" up "*) exit "${STUB_UP_RC:-0}" ;;
  "compose "*) ;;
  "image inspect -f {{.Id}} "*) echo "${STUB_IMAGE_ID:-}"; [ -n "${STUB_IMAGE_ID:-}" ] ;;
  "image inspect "*) [ -z "${STUB_MISSING:-}" ] ;;
  "volume inspect workload-identity-agent-socket") [ -z "${STUB_NO_SOCKET:-}" ] ;;
  "volume inspect living-ops-tls-certs") [ -n "${STUB_TLS_VOLUME:-}" ] ;;
  "volume "*) exit 1 ;;
  "run --rm --pull never --network none -v living-ops-tls-certs:/tls:ro --entrypoint sh $STUB_WEB_IMG -c "*) exit "${STUB_LEAF_RC:-0}" ;;
  "inspect -f {{.State.Status}} {{.State.StartedAt}} "*" living-ops-collector-1")
    [ -z "${STUB_NO_COLLECTOR:-}" ] || exit 1
    echo "${STUB_COLL_STATE:-running} $STUB_STARTED ${STUB_COLL_HEALTH-healthy}" ;;
  "inspect -f {{.Image}} living-ops-collector-1") echo "${STUB_RUNNING_ID:-}" ;;
  "exec living-ops-collector-1 python3 -c "*) exec python3 -c "$5" "$STUB_DATA_JSON" "$7" ;;
  "logs --since $STUB_STARTED living-ops-collector-1") cat "$STUB_COLL_LOGS" >&2 ;;
  "ps -aq --filter name=^living-ops-nginx-1\$") if [ -n "${STUB_WEB:-}" ]; then echo abc123; fi ;;
  "inspect -f {{.State.Status}}:"*" living-ops-nginx-1") echo "${STUB_WEB_HEALTH:-running:healthy}" ;;
  "port living-ops-nginx-1") printf '%b' "${STUB_WEB_PORTS:-443/tcp -> 127.0.0.1:3042\n}" ;;
  *) echo "UNEXPECTED docker $*" >> "$STUB_LOG"; exit 99 ;;
esac
EOF
chmod +x "$T/bin/docker"

# data.json stand-ins (theOrg collect.py's live part) and collector logs.
data() {   # FILE GENERATED_AT PROMETHEUS ERRORS_JSON
  printf '{"tickets": null, "live": {"generated_at": "%s", "sources": {"prometheus": "%s", "tickets": "unavailable"}, "metrics": {}, "errors": %s}}\n' "$2" "$3" "$4" > "$1"
}
TICKETS_ERR='"tickets: no ticket reader configured (theOrg #1638)"'
data "$T/data-good.json" "2026-12-07T14:00:31Z" real "[$TICKETS_ERR]"
data "$T/data-same-second.json" "2026-12-07T14:00:00Z" real "[$TICKETS_ERR]"
data "$T/data-stale.json" "2026-12-07T13:59:00Z" real "[$TICKETS_ERR]"
data "$T/data-403.json" "2026-12-07T14:00:31Z" real "[\"prometheus up: HTTP 403\", $TICKETS_ERR]"
data "$T/data-svid.json" "2026-12-07T14:00:31Z" real "[\"prometheus backlog: svid unavailable\", $TICKETS_ERR]"
data "$T/data-unavail.json" "2026-12-07T14:00:31Z" unavailable "[$TICKETS_ERR]"
: > "$T/logs-none"
printf '%s\n' "2026-12-07 14:00:01,000 INFO reading Prometheus through Grafana (datasource prom-reporting) with the JWT-SVID" \
  "2026-12-07 14:00:02,000 WARNING no JWT-SVID for Grafana: SPIRE agent: unavailable" > "$T/logs-miss"
cp "$T/logs-miss" "$T/logs-recovered"
echo "2026-12-07 14:01:02,000 INFO JWT-SVID for Grafana fetched again" >> "$T/logs-recovered"
cp "$T/logs-recovered" "$T/logs-missed-again"
echo "2026-12-07 14:05:02,000 WARNING no JWT-SVID for Grafana: SVID fetch: TimeoutError" >> "$T/logs-missed-again"

# Runs `living-ops.sh SWITCHES` (word-split) in a clean environment plus the NAME=value words given;
# sets OUT (stdout and stderr) and LOG, returns its exit code.
run_lo() {
  local args="$1" rc
  shift
  : > "$T/log"
  # shellcheck disable=SC2086
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_SEED_IMG="$SEED_IMG" STUB_COLLECTOR_IMG="$COLL_IMG" STUB_WEB_IMG="$WEB_IMG" STUB_STARTED="$STARTED" \
    STUB_IMAGE_ID="$ID" STUB_RUNNING_ID="$ID" STUB_DATA_JSON="$T/data-good.json" STUB_COLL_LOGS="$T/logs-none" \
    LIVING_OPS_WAIT_S=0 "$@" bash "$T/app/living-ops.sh" $args 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
has() { grep -qF -- "$2" <<< "$1"; }
count() { grep -cF -- "$2" <<< "$1"; }
UP_COLL="docker compose up -d --no-build --force-recreate hub-data collector"
UP_WEB="docker compose up -d --no-build --no-deps web"
LEAF_RUN="docker run --rm --pull never --network none -v living-ops-tls-certs:/tls:ro --entrypoint sh $WEB_IMG -c "

# ---- the images compose.yml pins (read above): the stub needs all three
if [[ "$COLL_IMG" =~ ^gitea\.asyla\.org/theorg/living-ops-collector:044cc56dd2d39e20f81c085549ca0303ac7998b9@sha256:[0-9a-f]{64}$ ]] \
    && [[ "$WEB_IMG" =~ ^gitea\.asyla\.org/theorg/living-ops-nginx-tls:044cc56dd2d39e20f81c085549ca0303ac7998b9@sha256:[0-9a-f]{64}$ ]] \
    && [ "$SEED_IMG" = gitea.asyla.org/theorg/hub-docs-seed:latest ]; then
  ok "compose.yml pins the collector and the web at theOrg 044cc56 by digest; hub-data is hub-docs-seed:latest"
else bad "compose.yml's images" "$COLL_IMG | $WEB_IMG | $SEED_IMG"; fi
if [ "$(grep -cE '^      - "?[0-9.]*:?[0-9]+:[0-9]+"?$' "$APP_DIR/compose.yml")" = 1 ] \
    && grep -qxF '      - "127.0.0.1:3042:443"' "$APP_DIR/compose.yml" && ! grep -qE '^ +build:' "$APP_DIR/compose.yml"; then
  ok "compose.yml publishes one port, 443 on 127.0.0.1:3042, and builds nothing"
else bad "compose.yml publishes 127.0.0.1:3042:443 only and has no build:"; fi

# ---- up
if run_lo up STUB_NO_SOCKET=1; then bad "up without the socket volume is refused"
elif has "$OUT" "workload-identity-agent-socket is absent" && [ "$LOG" = "docker volume inspect workload-identity-agent-socket" ]; then
  ok "up without the socket volume is refused, touching nothing (its inspect the only docker call)"
else bad "up without the socket volume is refused, touching nothing" "$LOG"; fi

if run_lo up && has "$LOG" "$UP_COLL" && ! has "$LOG" "--no-deps web" && ! has "$LOG" "docker run" \
    && [ "$(count "$OUT" "[WARN]")" = 1 ] && has "$OUT" "TLS leaf for living-ops.asyla.org" && has "$OUT" "#1634" \
    && ! has "$LOG" "volume create" && ! has "$LOG" "pull"; then
  ok "up without the TLS volume: hub-data and the collector, no leaf check, one [WARN] (#1634), exit 0"
else bad "up without the TLS volume" "$OUT // $LOG"; fi

if run_lo up STUB_TLS_VOLUME=1 STUB_LEAF_RC=3 && has "$LOG" "$UP_COLL" && has "$LOG" "$LEAF_RUN" \
    && ! has "$LOG" "--no-deps web" && [ "$(count "$OUT" "[WARN]")" = 1 ] && has "$OUT" "lacks cert.pem or key.pem"; then
  ok "up with the TLS volume but no leaf: checked offline with the web's image, the web waits, one [WARN], exit 0"
else bad "up with the TLS volume but no leaf" "$OUT // $LOG"; fi

lineno() { grep -nF -- "$1" <<< "$LOG" | head -n 1 | cut -d: -f1; }   # empty when absent: the comparison is then false
if run_lo up STUB_TLS_VOLUME=1 STUB_LEAF_RC=0 && ! has "$OUT" "[WARN]" \
    && [ "$(lineno "$UP_COLL")" -gt 0 ] 2>/dev/null && [ "$(lineno "$UP_COLL")" -lt "$(lineno "$LEAF_RUN")" ] \
    && [ "$(lineno "$LEAF_RUN")" -lt "$(lineno "$UP_WEB")" ] && [ "$(count "$LOG" "$UP_WEB")" = 1 ]; then
  ok "up with the leaf: the collector, then the leaf check, then the web with --no-deps; no warning"
else bad "up with the leaf" "$OUT // $LOG"; fi

if run_lo up STUB_TLS_VOLUME=1 STUB_LEAF_RC=125; then bad "a Docker fault in the leaf check fails up"
elif ! has "$LOG" "--no-deps web" && has "$OUT" "a Docker fault, not a missing leaf"; then ok "a Docker fault in the leaf check fails up; the web is not started"
else bad "a Docker fault in the leaf check fails up" "$OUT // $LOG"; fi

if run_lo up STUB_UP_RC=1 STUB_TLS_VOLUME=1; then bad "a failed hub-data/collector up fails up"
elif ! has "$LOG" "docker run" && ! has "$LOG" "--no-deps web"; then ok "a failed hub-data/collector up (a failed copy) fails up before the web"
else bad "a failed hub-data/collector up fails up before the web" "$LOG"; fi

if run_lo up STUB_MISSING=1; then bad "up with images missing and no token is refused"
elif has "$OUT" "pull token comes from the workstation" && ! has "$LOG" "compose up"; then ok "up with images missing and no token is refused before any start"
else bad "up with images missing and no token is refused before any start" "$OUT // $LOG"; fi

if run_lo up STUB_MISSING=1 LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" \
    && has "$LOG" 'PULL config={"credHelpers":{"gitea.asyla.org":"living-ops-env"}} helper=yes' \
    && has "$LOG" "$UP_COLL" && ! has "$OUT$LOG" "$PULLV"; then
  ok "up pulls missing images through a throwaway DOCKER_CONFIG whose helper answers; the token is never printed"
else bad "up pulls missing images through the helper" "$OUT // $LOG"; fi

if run_lo pull; then bad "pull without the token is refused"
elif has "$OUT" "LIVING_OPS_REGISTRY_PULL_TOKEN is not in this process's environment" && ! has "$LOG" "PULL"; then ok "pull without the token is refused"
else bad "pull without the token is refused" "$OUT"; fi

if run_lo "up bogus"; then bad "an unknown switch is refused"
elif has "$OUT" "Usage:" && [ -z "$LOG" ]; then ok "an unknown switch is refused before any switch runs"
else bad "an unknown switch is refused before any switch runs" "$LOG"; fi

# ---- images: the list alone on stdout
IMG_OUT="$(env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" STUB_LOG="$T/log" STUB_SEED_IMG="$SEED_IMG" \
  STUB_COLLECTOR_IMG="$COLL_IMG" STUB_WEB_IMG="$WEB_IMG" STUB_MISSING=1 LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" \
  bash "$T/app/living-ops.sh" images 2>/dev/null)"
if [ "$IMG_OUT" = "$(printf '%s\n%s\n%s' "$SEED_IMG" "$COLL_IMG" "$WEB_IMG")" ] && grep -qF "PULL" "$T/log"; then
  ok "images pulls what is missing and prints the three images alone on stdout"
else bad "images prints the images alone on stdout" "$IMG_OUT"; fi

# ---- image-id
if run_lo "image-id collector" && [ "$OUT" = "$ID" ] && has "$LOG" "docker image inspect -f {{.Id}} $COLL_IMG"; then
  ok "image-id collector prints the local id of compose.yml's collector image"
else bad "image-id collector" "$OUT // $LOG"; fi
if run_lo "image-id collector" STUB_IMAGE_ID=; then bad "image-id with the image absent fails"
elif has "$OUT" "no image $COLL_IMG"; then ok "image-id with the image absent fails"; else bad "image-id with the image absent fails" "$OUT"; fi
if run_lo "image-id" || run_lo "image-id collector up" || run_lo "image-id nosuch"; then bad "image-id takes exactly one known service"
else ok "image-id takes exactly one known service"; fi

# ---- verify
VERIFY_OK="[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
if run_lo verify && has "$OUT" "$VERIFY_OK" && has "$OUT" "generated_at 2026-12-07T14:00:31Z" \
    && has "$OUT" '"prometheus": "real"' && has "$OUT" "data.json error: tickets: no ticket reader configured" \
    && [ "$(count "$OUT" "[WARN]")" = 1 ] && has "$OUT" "[WARN] web waits for the TLS leaf" && ! has "$OUT" "[ERROR]"; then
  ok "verify passes: healthy, compose.yml's image, data.json since its start, real; the web's leaf pending warns"
else bad "verify passes" "$OUT"; fi
if run_lo verify STUB_DATA_JSON="$T/data-same-second.json" && has "$OUT" "$VERIFY_OK"; then
  ok "verify takes a data.json of the start's own second (generated_at is whole seconds)"
else bad "verify takes a data.json of the start's own second" "$OUT"; fi

vfail() {   # NAME WANT NAME=value...
  local name="$1" want="$2"
  shift 2
  if run_lo verify "$@"; then bad "$name fails verify" "$OUT"
  elif has "$OUT" "$VERIFY_OK"; then bad "$name fails verify without the OK line" "$OUT"
  elif ! has "$OUT" "$want"; then bad "$name fails verify, saying why" "$OUT"
  else ok "$name fails verify"; fi
}
vfail "a stale data.json (before the container's start)" "data.json not written since its start" STUB_DATA_JSON="$T/data-stale.json"
vfail "HTTP 403 in live.errors" "prometheus up: HTTP 403" STUB_DATA_JSON="$T/data-403.json"
vfail "svid unavailable in live.errors" "svid unavailable" STUB_DATA_JSON="$T/data-svid.json"
vfail "Prometheus unavailable" "sources.prometheus is not real" STUB_DATA_JSON="$T/data-unavail.json"
vfail "the last SVID log line a miss" "last SVID line since its start is a miss: 2026-12-07 14:00:02,000 WARNING no JWT-SVID for Grafana" STUB_COLL_LOGS="$T/logs-miss"
vfail "a miss after a recovery" "is a miss: 2026-12-07 14:05:02,000" STUB_COLL_LOGS="$T/logs-missed-again"
vfail "a collector on another image" "not compose.yml's $ID" STUB_RUNNING_ID="$OTHER_ID"
vfail "an unhealthy collector" "not running and healthy after 0 s" STUB_COLL_HEALTH=unhealthy
vfail "no collector container" "no container living-ops-collector-1" STUB_NO_COLLECTOR=1
vfail "the collector's image absent here" "no image $COLL_IMG" STUB_IMAGE_ID=
if run_lo verify STUB_COLL_LOGS="$T/logs-recovered" && has "$OUT" "$VERIFY_OK" \
    && has "$OUT" "[WARN] collector missed its JWT-SVID 1 time(s) since its start, then fetched it again"; then
  ok "a miss followed by 'fetched again' only warns"
else bad "a miss followed by 'fetched again' only warns" "$OUT"; fi

if run_lo verify STUB_WEB=1 && has "$OUT" "$VERIFY_OK" && has "$OUT" "[INFO] web healthy, publishing 443/tcp -> 127.0.0.1:3042 only" \
    && ! has "$OUT" "[WARN]"; then
  ok "verify: a healthy web on 127.0.0.1:3042 only passes"
else bad "verify: a healthy web on 127.0.0.1:3042 only passes" "$OUT"; fi
if run_lo verify STUB_WEB=1 STUB_WEB_PORTS='443/tcp -> 127.0.0.1:3042\n443/tcp -> 0.0.0.0:3042\n'; then bad "a web published off loopback fails verify"
elif has "$OUT" "0.0.0.0:3042" && has "$OUT" "$VERIFY_OK"; then ok "a web published off loopback too fails verify (the collector still proven)"
else bad "a web published off loopback fails verify" "$OUT"; fi
if run_lo verify STUB_WEB=1 STUB_WEB_HEALTH=running:unhealthy; then bad "an unhealthy web fails verify"
elif has "$OUT" "web is running:unhealthy"; then ok "an unhealthy web fails verify"; else bad "an unhealthy web fails verify" "$OUT"; fi

# ---- the credential helper (the stand-in token only)
H="$T/app/docker-credential-living-ops-env"
if [ "$(echo gitea.asyla.org | env -i LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" bash "$H" get)" = "{\"ServerURL\":\"gitea.asyla.org\",\"Username\":\"theorg-registry\",\"Secret\":\"$PULLV\"}" ] \
    && ! echo gitea.asyla.org | env -i bash "$H" get 2>/dev/null && ! env -i LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" bash "$H" store </dev/null 2>/dev/null \
    && ! echo 'bad host;x' | env -i LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" bash "$H" get 2>/dev/null \
    && [ -x "$APP_DIR/docker-credential-living-ops-env" ] && [ -x "$APP_DIR/living-ops.sh" ]; then
  ok "the helper answers get from LIVING_OPS_REGISTRY_PULL_TOKEN only, refuses store and a bad server name; both scripts executable"
else bad "the credential helper"; fi

# ---- build_host.py finds the switches it runs (an indented case arm), and no backup arm
for s in pull images up down verify logs image-id; do
  grep -qE "^[[:space:]]+([a-z_|-]+\|)?$s(\|[a-z_|-]+)?\)" "$APP_DIR/living-ops.sh" || bad "living-ops.sh has a case arm for $s"
done
if grep -qE '^[[:space:]]+([a-z_|-]+\|)?(backup|restore)(\|[a-z_|-]+)?\)' "$APP_DIR/living-ops.sh"; then
  bad "living-ops.sh has no backup or restore arm (backup_all.sh would run it)"
else ok "living-ops.sh has its switches as case arms, and no backup or restore"; fi

exit "$fail"
