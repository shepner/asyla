#!/bin/bash
# d06/apps/living-ops/living-ops.sh against docker and curl stubs (asyla #1948, theOrg #1635):
# `up` refused, touching no container, without the SPIRE agent's socket volume, without the TLS
# volume, without the leaf in it, or on a Docker fault in the leaf check (the volume never made);
# with the leaf, one `up` of every service; missing images pulled through a throwaway
# DOCKER_CONFIG whose helper reads the token from the environment; `images` (the list alone on
# stdout); `image-id` for the collector and oauth2-proxy; and verify: a pass, then each failure of
# the collector (not healthy, another image, data.json older than its start, HTTP 403, svid
# unavailable, Prometheus unavailable, the last SVID log line a miss; a miss then "fetched again"
# only warns), of oauth2-proxy (not healthy, another image, no launcher line, no container) and of
# the web (absent, unhealthy, published elsewhere too, no root_ca.crt, a TLS failure, the gate
# open, /oauth2/start elsewhere), the sign-in Location never printed. Last, compose.yml's pins,
# its one LAN port, oauth2-proxy's settings, and the credential helper. Nothing here reaches a
# registry, the vault, Keycloak or a host; the token is a random stand-in made at run time.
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
PROXY_IMG="$(img_of oauth2-proxy)"
WEB_IMG="$(img_of web)"
SEED_IMG="$(img_of hub-data)"
ID="sha256:$(printf 'c%.0s' $(seq 64))"
PROXY_ID="sha256:$(printf 'e%.0s' $(seq 64))"
OTHER_ID="sha256:$(printf 'd%.0s' $(seq 64))"
STARTED="2026-12-07T14:00:00.123456789Z"
PROXY_STARTED="2026-12-07T14:00:05.5Z"
# A stand-in pull token made at run time (as test_communications_sh.sh's fresh), never a literal.
fresh() { python3 -c 'import secrets; print(secrets.token_hex(10))'; }
PULLV="standin$(fresh)"
# The sign-in Location's query (state, PKCE challenge in real life): a marker that must never print.
STATEMARK="statemark$(fresh)"
SIGNIN="https://id.asyla.org/realms/theorg/protocol/openid-connect/auth?client_id=living-ops&state=$STATEMARK"

# docker: logs each call (paths shortened; the multi-line probe as PROBE). `compose config
# --images` lists the four images, `--format json` names them per service; `image inspect` fails
# when STUB_MISSING; the collector's image id is STUB_IMAGE_ID (running STUB_RUNNING_ID),
# oauth2-proxy's STUB_PROXY_IMAGE_ID (running STUB_PROXY_RUNNING_ID); the socket volume is absent
# when STUB_NO_SOCKET, the TLS volume present when STUB_TLS_VOLUME; the leaf check exits
# STUB_LEAF_RC; the collector's State is STUB_COLL_STATE/STUB_COLL_HEALTH (no container when
# STUB_NO_COLLECTOR), its data.json STUB_DATA_JSON (the probe runs for real with this python), its
# log STUB_COLL_LOGS; oauth2-proxy's health STUB_PROXY_HEALTH (no container when STUB_NO_PROXY),
# its log STUB_PROXY_LOGS (both logs on stderr, as python logs); the web exists when STUB_WEB, with
# STUB_WEB_HEALTH and STUB_WEB_PORTS, and its root_ca.crt is "STUB ROOT" unless STUB_NO_ROOT. A pull
# records its DOCKER_CONFIG and whether the helper answered (never the value).
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
line="$*"
case "$line" in *"python3 -c "*) line="${line%%python3 -c *}python3 -c PROBE ${*: -2}" ;; esac
echo "docker $line" | sed -E "s# -f [^ ]*/compose.yml##; s# --project-directory [^ ]*##" >> "$STUB_LOG"
case "$*" in
  "compose "*" config --images") printf '%s\n%s\n%s\n%s\n' "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_PROXY_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" config --format json")
    printf '{"services":{"hub-data":{"image":"%s"},"collector":{"image":"%s"},"oauth2-proxy":{"image":"%s"},"web":{"image":"%s"}}}\n' \
      "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_PROXY_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" pull")
    helper=no
    if [ "$(echo gitea.asyla.org | docker-credential-living-ops-env get 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Username"])' 2>/dev/null)" = theorg-registry ]; then helper=yes; fi
    echo "PULL config=$(cat "$DOCKER_CONFIG/config.json") helper=$helper" >> "$STUB_LOG" ;;
  "compose "*" up "*) exit "${STUB_UP_RC:-0}" ;;
  "compose "*) ;;
  "image inspect -f {{.Id}} $STUB_PROXY_IMG") echo "${STUB_PROXY_IMAGE_ID:-}"; [ -n "${STUB_PROXY_IMAGE_ID:-}" ] ;;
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
  "inspect -f {{.State.Status}} {{.State.StartedAt}} "*" living-ops-oauth2-proxy-1")
    [ -z "${STUB_NO_PROXY:-}" ] || exit 1
    echo "running $STUB_PROXY_STARTED ${STUB_PROXY_HEALTH-healthy}" ;;
  "inspect -f {{.Image}} living-ops-oauth2-proxy-1") echo "${STUB_PROXY_RUNNING_ID:-}" ;;
  "logs --since $STUB_PROXY_STARTED living-ops-oauth2-proxy-1") cat "$STUB_PROXY_LOGS" >&2 ;;
  "ps -aq --filter name=^living-ops-nginx-1\$") if [ -n "${STUB_WEB:-}" ]; then echo abc123; fi ;;
  "inspect -f {{.State.Status}}:"*" living-ops-nginx-1") echo "${STUB_WEB_HEALTH:-running:healthy}" ;;
  "port living-ops-nginx-1") printf '%b' "${STUB_WEB_PORTS:-443/tcp -> 10.0.0.65:3042\n}" ;;
  "exec living-ops-nginx-1 cat /etc/nginx/tls/root_ca.crt") [ -z "${STUB_NO_ROOT:-}" ] || exit 1; echo "STUB ROOT" ;;
  *) echo "UNEXPECTED docker $*" >> "$STUB_LOG"; exit 99 ;;
esac
EOF
chmod +x "$T/bin/docker"

# curl: logs the name, address and format it was given (never what it answers); a TLS failure
# (exit 60, "000 ") unless --cacert is the edge's root ("STUB ROOT") or when STUB_TLS_FAIL; then
# answers each path as STUB_ANS_ROOT / STUB_ANS_DATA / STUB_ANS_START (default: the gate shut).
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
cacert="" connect="" fmt="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    --cacert) cacert="$2"; shift ;;
    --connect-to) connect="$2"; shift ;;
    -w) fmt="$2"; shift ;;
    -o|--max-time) shift ;;
    -*) ;;
    *) url="$1" ;;
  esac
  shift
done
echo "curl connect-to=$connect fmt=$fmt url=$url" >> "$STUB_LOG"
if [ -n "${STUB_TLS_FAIL:-}" ] || [ "$(cat "$cacert" 2>/dev/null)" != "STUB ROOT" ]; then
  echo "curl: (60) SSL certificate problem: unable to get local issuer certificate" >&2
  printf '000 '
  exit 60
fi
case "$url" in
  https://living-ops.asyla.org/) printf '%s' "${STUB_ANS_ROOT-302 /oauth2/start}" ;;
  https://living-ops.asyla.org/data.json) printf '%s' "${STUB_ANS_DATA-401 }" ;;
  https://living-ops.asyla.org/oauth2/start) printf '%s' "${STUB_ANS_START-302 $STUB_SIGNIN}" ;;
  *) echo "UNEXPECTED curl $url" >> "$STUB_LOG"; exit 99 ;;
esac
EOF
chmod +x "$T/bin/curl"

# data.json stand-ins (theOrg collect.py's live part) and the collector's and oauth2-proxy's logs.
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
# theOrg oauth2-proxy/launcher.py at 97cc077: its format and its line once it has the secrets.
printf '%s\n' "2026-12-07 14:00:06,000 living-ops-oauth2-proxy launcher: secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy; starting oauth2-proxy with its config on stdin" > "$T/proxy-good"
printf '%s\n' "2026-12-07 14:00:06,000 living-ops-oauth2-proxy launcher: no secrets yet, trying again (every 60 s at most): OpenBao auth/spiffe/login (role spiffe-living-ops-oauth2-proxy): HTTP 403" > "$T/proxy-none"

# Runs `living-ops.sh SWITCHES` (word-split) in a clean environment plus the NAME=value words given;
# sets OUT (stdout and stderr) and LOG, returns its exit code.
run_lo() {
  local args="$1" rc
  shift
  : > "$T/log"
  # shellcheck disable=SC2086
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_SEED_IMG="$SEED_IMG" STUB_COLLECTOR_IMG="$COLL_IMG" STUB_PROXY_IMG="$PROXY_IMG" STUB_WEB_IMG="$WEB_IMG" \
    STUB_STARTED="$STARTED" STUB_PROXY_STARTED="$PROXY_STARTED" STUB_SIGNIN="$SIGNIN" \
    STUB_IMAGE_ID="$ID" STUB_RUNNING_ID="$ID" STUB_PROXY_IMAGE_ID="$PROXY_ID" STUB_PROXY_RUNNING_ID="$PROXY_ID" \
    STUB_DATA_JSON="$T/data-good.json" STUB_COLL_LOGS="$T/logs-none" STUB_PROXY_LOGS="$T/proxy-good" STUB_WEB=1 \
    LIVING_OPS_WAIT_S=0 "$@" bash "$T/app/living-ops.sh" $args 2>&1 </dev/null)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
has() { grep -qF -- "$2" <<< "$1"; }
count() { grep -cF -- "$2" <<< "$1"; }
countx() { grep -cxF -- "$2" <<< "$1"; }
UP="docker compose up -d --no-build --force-recreate"
LEAF_RUN="docker run --rm --pull never --network none -v living-ops-tls-certs:/tls:ro --entrypoint sh $WEB_IMG -c "

# ---- the images compose.yml pins (read above): the stub needs all four
P='97cc077e4243effa4ea2dfa12d04e8ca86fba31e'
if [ "$COLL_IMG" = "gitea.asyla.org/theorg/living-ops-collector:$P@sha256:a00e76308eb6b61b243ec625e9cf098890f8bea9639d53e1d7324f6dd5bc6bcf" ] \
    && [ "$PROXY_IMG" = "gitea.asyla.org/theorg/living-ops-oauth2-proxy:$P@sha256:a5c7f295b97e2228ff27927b7d3e34948c3c99c7d486c49ebb83da600991723f" ] \
    && [ "$WEB_IMG" = "gitea.asyla.org/theorg/living-ops-nginx-tls:$P@sha256:9217c2c685a2f1b5c46cec60da03d850e52afc0afdbab6043dcd5376a96d5b8d" ] \
    && [ "$SEED_IMG" = gitea.asyla.org/theorg/hub-docs-seed:latest ]; then
  ok "compose.yml pins the collector, oauth2-proxy and the web at theOrg 97cc077 by the handed digests; hub-data is hub-docs-seed:latest"
else bad "compose.yml's images" "$COLL_IMG | $PROXY_IMG | $WEB_IMG | $SEED_IMG"; fi
if [ "$(grep -cE '^      - "?[0-9.]*:?[0-9]+:[0-9]+"?$' "$APP_DIR/compose.yml")" = 1 ] \
    && grep -qxF '      - "10.0.0.65:3042:443"' "$APP_DIR/compose.yml" && ! grep -qE '^ +build:' "$APP_DIR/compose.yml" \
    && ! grep -qF '${' "$APP_DIR/compose.yml"; then
  ok "compose.yml publishes one port, 443 on 10.0.0.65:3042, builds nothing and takes no variable"
else bad "compose.yml publishes 10.0.0.65:3042:443 only, has no build: and no variable"; fi
if awk '/^  living-ops-tls-certs:$/ {f=1; next} f && /^  [a-z]/ {exit} f && /^    external: true$/ {found=1} END {exit !found}' "$APP_DIR/compose.yml" \
    && grep -qxF '      OPENBAO_ADDR: https://vault.asyla.org' "$APP_DIR/compose.yml" \
    && grep -qxF '      LIVING_OPS_OIDC_ISSUER: https://id.asyla.org/realms/theorg' "$APP_DIR/compose.yml" \
    && grep -qxF '      LIVING_OPS_REDIRECT_URL: https://living-ops.asyla.org/oauth2/callback' "$APP_DIR/compose.yml" \
    && ! grep -qF 'OPENBAO_SPIFFE_ROLE' "$APP_DIR/compose.yml"; then
  ok "living-ops-tls-certs is external; oauth2-proxy's OpenBao, issuer and redirect are theOrg's d06 values (launcher's default role)"
else bad "compose.yml's TLS volume and oauth2-proxy settings"; fi

# ---- up
if run_lo up STUB_NO_SOCKET=1; then bad "up without the socket volume is refused"
elif has "$OUT" "workload-identity-agent-socket is absent" && [ "$LOG" = "docker volume inspect workload-identity-agent-socket" ]; then
  ok "up without the socket volume is refused, touching nothing (its inspect the only docker call)"
else bad "up without the socket volume is refused, touching nothing" "$LOG"; fi

if run_lo up; then bad "up without the TLS volume is refused"
elif has "$OUT" "no TLS leaf for living-ops.asyla.org" && has "$OUT" "the volume is absent" && has "$OUT" "#1634" \
    && [ "$LOG" = "$(printf '%s\n%s' "docker volume inspect workload-identity-agent-socket" "docker volume inspect living-ops-tls-certs")" ]; then
  ok "up without the TLS volume is refused, touching nothing (two volume inspects, no pull, no run, no create)"
else bad "up without the TLS volume is refused, touching nothing" "$OUT // $LOG"; fi

if run_lo up STUB_TLS_VOLUME=1 STUB_LEAF_RC=3; then bad "up with the TLS volume but no leaf is refused"
elif has "$LOG" "$LEAF_RUN" && has "$OUT" "lacks cert.pem or key.pem" && has "$OUT" "no self-signed fallback" \
    && ! has "$LOG" "compose up" && ! has "$LOG" "volume create"; then
  ok "up with the TLS volume but no leaf: checked offline with the web's image, refused, no container touched"
else bad "up with the TLS volume but no leaf is refused" "$OUT // $LOG"; fi

if run_lo up STUB_TLS_VOLUME=1 STUB_LEAF_RC=125; then bad "a Docker fault in the leaf check fails up"
elif ! has "$LOG" "compose up" && has "$OUT" "a Docker fault, not a missing leaf"; then ok "a Docker fault in the leaf check fails up; nothing is started"
else bad "a Docker fault in the leaf check fails up" "$OUT // $LOG"; fi

lineno() { grep -nF -- "$1" <<< "$LOG" | head -n 1 | cut -d: -f1; }   # empty when absent: the comparison is then false
if run_lo up STUB_TLS_VOLUME=1 && [ "$(countx "$LOG" "$UP")" = 1 ] && [ "$(count "$LOG" "compose up")" = 1 ] \
    && [ "$(lineno "$LEAF_RUN")" -gt 0 ] 2>/dev/null && [ "$(lineno "$LEAF_RUN")" -lt "$(lineno "$UP")" ] \
    && ! has "$LOG" "--no-deps" && ! has "$OUT" "[WARN]" && ! has "$OUT" "[ERROR]"; then
  ok "up with the leaf: the leaf check, then one up of every service (compose's order), no --no-deps"
else bad "up with the leaf" "$OUT // $LOG"; fi

if run_lo up STUB_UP_RC=1 STUB_TLS_VOLUME=1; then bad "a failed compose up (oauth2-proxy never healthy) fails up"
else ok "a failed compose up (a failed copy, oauth2-proxy never healthy) fails up"; fi

if run_lo up STUB_MISSING=1 STUB_TLS_VOLUME=1; then bad "up with images missing and no token is refused"
elif has "$OUT" "pull token comes from the workstation" && ! has "$LOG" "compose up" && ! has "$LOG" "docker run"; then
  ok "up with images missing and no token is refused before the leaf check and any start"
else bad "up with images missing and no token is refused before any start" "$OUT // $LOG"; fi

if run_lo up STUB_MISSING=1 STUB_TLS_VOLUME=1 LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" \
    && has "$LOG" 'PULL config={"credHelpers":{"gitea.asyla.org":"living-ops-env"}} helper=yes' \
    && has "$LOG" "$UP" && ! has "$OUT$LOG" "$PULLV"; then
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
  STUB_COLLECTOR_IMG="$COLL_IMG" STUB_PROXY_IMG="$PROXY_IMG" STUB_WEB_IMG="$WEB_IMG" STUB_MISSING=1 \
  LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" bash "$T/app/living-ops.sh" images 2>/dev/null </dev/null)"
if [ "$IMG_OUT" = "$(printf '%s\n%s\n%s\n%s' "$SEED_IMG" "$COLL_IMG" "$PROXY_IMG" "$WEB_IMG")" ] && grep -qF "PULL" "$T/log"; then
  ok "images pulls what is missing and prints the four images alone on stdout"
else bad "images prints the images alone on stdout" "$IMG_OUT"; fi

# ---- image-id
if run_lo "image-id collector" && [ "$OUT" = "$ID" ] && has "$LOG" "docker image inspect -f {{.Id}} $COLL_IMG"; then
  ok "image-id collector prints the local id of compose.yml's collector image"
else bad "image-id collector" "$OUT // $LOG"; fi
if run_lo "image-id oauth2-proxy" && [ "$OUT" = "$PROXY_ID" ] && has "$LOG" "docker image inspect -f {{.Id}} $PROXY_IMG"; then
  ok "image-id oauth2-proxy prints the local id of compose.yml's oauth2-proxy image"
else bad "image-id oauth2-proxy" "$OUT // $LOG"; fi
if run_lo "image-id collector" STUB_IMAGE_ID=; then bad "image-id with the image absent fails"
elif has "$OUT" "no image $COLL_IMG"; then ok "image-id with the image absent fails"; else bad "image-id with the image absent fails" "$OUT"; fi
if run_lo "image-id" || run_lo "image-id collector up" || run_lo "image-id nosuch"; then bad "image-id takes exactly one known service"
else ok "image-id takes exactly one known service"; fi

# ---- verify
VERIFY_OK="[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
VERIFY_PROXY_OK="[INFO] oauth2-proxy read its secrets from OpenBao by its SPIFFE identity"
if run_lo verify && has "$OUT" "$VERIFY_OK" && has "$OUT" "$VERIFY_PROXY_OK" && has "$OUT" "generated_at 2026-12-07T14:00:31Z" \
    && has "$OUT" '"prometheus": "real"' && has "$OUT" "data.json error: tickets: no ticket reader configured" \
    && has "$OUT" "[INFO] web healthy, publishing 443/tcp -> 10.0.0.65:3042 only" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/ without a session: 302 to /oauth2/start" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/data.json without a session: 401" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/oauth2/start: 302 to https://id.asyla.org/realms/theorg/protocol/openid-connect/auth" \
    && [ "$(count "$LOG" "curl connect-to=living-ops.asyla.org:443:10.0.0.65:3042 fmt=%{http_code} %header{location} url=https://living-ops.asyla.org/")" = 3 ] \
    && ! has "$OUT" "$STATEMARK" && ! has "$OUT" "[WARN]" && ! has "$OUT" "[ERROR]"; then
  ok "verify passes: collector, oauth2-proxy, web on 10.0.0.65:3042 only, the gate shut against the leaf's root; the Location never printed"
else bad "verify passes" "$OUT // $LOG"; fi
if run_lo verify STUB_DATA_JSON="$T/data-same-second.json" && has "$OUT" "$VERIFY_OK"; then
  ok "verify takes a data.json of the start's own second (generated_at is whole seconds)"
else bad "verify takes a data.json of the start's own second" "$OUT"; fi

vfail() {   # OKLINE NAME WANT NAME=value...
  local okline="$1" name="$2" want="$3"
  shift 3
  if run_lo verify "$@"; then bad "$name fails verify" "$OUT"
  elif [ -n "$okline" ] && has "$OUT" "$okline"; then bad "$name fails verify without its OK line" "$OUT"
  elif ! has "$OUT" "$want"; then bad "$name fails verify, saying why" "$OUT"
  elif has "$OUT" "$STATEMARK"; then bad "$name: the sign-in Location is never printed" "$OUT"
  else ok "$name fails verify"; fi
}
vfail "$VERIFY_OK" "a stale data.json (before the container's start)" "data.json not written since its start" STUB_DATA_JSON="$T/data-stale.json"
vfail "$VERIFY_OK" "HTTP 403 in live.errors" "prometheus up: HTTP 403" STUB_DATA_JSON="$T/data-403.json"
vfail "$VERIFY_OK" "svid unavailable in live.errors" "svid unavailable" STUB_DATA_JSON="$T/data-svid.json"
vfail "$VERIFY_OK" "Prometheus unavailable" "sources.prometheus is not real" STUB_DATA_JSON="$T/data-unavail.json"
vfail "$VERIFY_OK" "the last SVID log line a miss" "last SVID line since its start is a miss: 2026-12-07 14:00:02,000 WARNING no JWT-SVID for Grafana" STUB_COLL_LOGS="$T/logs-miss"
vfail "$VERIFY_OK" "a miss after a recovery" "is a miss: 2026-12-07 14:05:02,000" STUB_COLL_LOGS="$T/logs-missed-again"
vfail "$VERIFY_OK" "a collector on another image" "not compose.yml's $ID" STUB_RUNNING_ID="$OTHER_ID"
vfail "$VERIFY_OK" "an unhealthy collector" "collector is running (unhealthy), not running and healthy after 0 s" STUB_COLL_HEALTH=unhealthy
vfail "$VERIFY_OK" "no collector container" "no container living-ops-collector-1" STUB_NO_COLLECTOR=1
vfail "$VERIFY_OK" "the collector's image absent here" "no image $COLL_IMG" STUB_IMAGE_ID=
if run_lo verify STUB_COLL_LOGS="$T/logs-recovered" && has "$OUT" "$VERIFY_OK" \
    && has "$OUT" "[WARN] collector missed its JWT-SVID 1 time(s) since its start, then fetched it again"; then
  ok "a miss followed by 'fetched again' only warns"
else bad "a miss followed by 'fetched again' only warns" "$OUT"; fi
# A collector fault leaves the other checks running (each reported).
if run_lo verify STUB_COLL_HEALTH=unhealthy; then bad "a collector fault fails verify"
elif has "$OUT" "$VERIFY_PROXY_OK" && has "$OUT" "[INFO] web healthy"; then ok "a collector fault still runs the oauth2-proxy and web checks"
else bad "a collector fault still runs the oauth2-proxy and web checks" "$OUT"; fi

vfail "$VERIFY_PROXY_OK" "an unhealthy oauth2-proxy" "oauth2-proxy is running (unhealthy), not running and healthy after 0 s" STUB_PROXY_HEALTH=unhealthy
vfail "$VERIFY_PROXY_OK" "oauth2-proxy on another image" "oauth2-proxy runs the image $OTHER_ID, not compose.yml's $PROXY_ID" STUB_PROXY_RUNNING_ID="$OTHER_ID"
vfail "$VERIFY_PROXY_OK" "no launcher line in oauth2-proxy's log" "no line 'secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy'" STUB_PROXY_LOGS="$T/proxy-none"
vfail "$VERIFY_PROXY_OK" "no oauth2-proxy container" "no container living-ops-oauth2-proxy-1" STUB_NO_PROXY=1
vfail "$VERIFY_PROXY_OK" "oauth2-proxy's image absent here" "no image $PROXY_IMG" STUB_PROXY_IMAGE_ID=
if run_lo verify STUB_PROXY_LOGS="$T/proxy-none"; then bad "oauth2-proxy's log is never printed"
elif has "$OUT" "HTTP 403" || has "$OUT" "no secrets yet"; then bad "oauth2-proxy's log is never printed" "$OUT"
else ok "oauth2-proxy's log is counted, never printed"; fi

vfail "" "no web container" "no container living-ops-nginx-1" STUB_WEB=
vfail "" "an unhealthy web" "web is running:unhealthy" STUB_WEB_HEALTH=running:unhealthy
vfail "" "a web published elsewhere too" "0.0.0.0:3042" STUB_WEB_PORTS='443/tcp -> 10.0.0.65:3042\n443/tcp -> 0.0.0.0:3042\n'
vfail "" "a web on the loopback only" "not only '443/tcp -> 10.0.0.65:3042'" STUB_WEB_PORTS='443/tcp -> 127.0.0.1:3042\n'
vfail "" "no root_ca.crt beside the leaf" "no root_ca.crt beside the leaf" STUB_NO_ROOT=1
vfail "" "a TLS failure against the leaf's root" "/ without a session answered status '000'" STUB_TLS_FAIL=1
vfail "" "/ served without a session" "/ without a session answered status '200'" STUB_ANS_ROOT="200 "
vfail "" "/ redirected elsewhere" "want 302 to /oauth2/start" STUB_ANS_ROOT="302 https://elsewhere.example/"
vfail "" "/data.json served without a session" "/data.json without a session answered status '200' (want 401)" STUB_ANS_DATA="200 "
vfail "" "/oauth2/start to another issuer" "/oauth2/start answered status '302', not 302 to https://id.asyla.org/realms/theorg/protocol/openid-connect/auth" \
  STUB_ANS_START="302 https://id.example.org/realms/theorg/protocol/openid-connect/auth?state=$STATEMARK"
vfail "" "/oauth2/start failing (no config)" "/oauth2/start answered status '500'" STUB_ANS_START="500 "
if run_lo verify STUB_ANS_DATA="200 "; then bad "one open path fails verify"
elif [ "$(count "$OUT" "[INFO] https://living-ops.asyla.org/")" = 2 ] && has "$OUT" "$VERIFY_OK" && has "$OUT" "$VERIFY_PROXY_OK"; then
  ok "each gate check runs and reports on its own"
else bad "each gate check runs and reports on its own" "$OUT"; fi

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
