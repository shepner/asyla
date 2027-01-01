#!/bin/bash
# d06/apps/living-ops/living-ops.sh against docker and curl stubs (asyla #1948, theOrg #1635):
# `up` refused, touching no container, without the SPIRE agent's socket volume, without the TLS
# volume, without the leaf in it, or on a Docker fault in the leaf check (the volume never made);
# with the leaf, one `up` of every service; missing images pulled through a throwaway
# DOCKER_CONFIG whose helper reads the token from the environment; `images` (the list alone on
# stdout); `image-id` for the collector and oauth2-proxy; `hub-refresh` (asyla #2233): hub-data alone
# pulled and run again in a bounded time, each failure fatal and what it leaves; flock and timeout
# are stubs (macOS has neither); and verify: a pass, then each failure of
# the collector (not healthy, another image, data.json older than its start, HTTP 403, svid
# unavailable, Prometheus unavailable, the last SVID log line a miss; a miss then "fetched again"
# only warns), of oauth2-proxy (not healthy, another image, no launcher line, no container) and of
# the web (absent, unhealthy, published elsewhere too, no root_ca.crt, a TLS failure, the gate
# open, /oauth2/start elsewhere), the sign-in Location never printed. Last, compose.yml's pins,
# its one LAN port, oauth2-proxy's settings, and the credential helper. Then the TLS leaf switches
# (theOrg #1634) against a stub living-ops-leaf.sh and hostname, systemctl and sudo stubs:
# leaf-issue refused (3) with LIVING_OPS_PROVISIONER_PASSWORD in its environment or nothing on
# stdin, and (1) on any host but d06, as leaf-schedule-install is; on d06 the stub leaf script gets
# the value on its stdin alone, the name in no child's environment; leaf-status read-only against
# openssl-made stand-in leaves; leaf-schedule-install renders and installs the renewer once; the
# vendored files match scripts/tests/fixtures/living-ops-upstream.sha256. Nothing here reaches a
# registry, the vault, Keycloak, step-ca or a host; each stand-in value is random, made at run time.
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
# records its DOCKER_CONFIG and whether the helper answered (never the value). The leaf's cert.pem
# read prints STUB_CERT (exit 3, no cert.pem, when unset). With STUB_MARKFILE, a call whose
# environment holds that file's line is logged "ENVLEAK docker" (never the value). hub-refresh: the
# pull exits STUB_PULL_RC; volume living-ops-hub is absent when STUB_NO_HUB; the image's .revision is
# STUB_REV_IMG, the volume's STUB_REV_VOL (a read of an empty one fails); hub-data's container id is
# STUB_HUB_BEFORE (no container when empty), then STUB_HUB_AFTER on image STUB_HUB_IMAGE_ID, in state
# STUB_HUB_STATUS with exit code STUB_HUB_RC, "running" at the first look when STUB_HUB_POLL names a
# file that is not there yet (the look makes it).
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
line="$*"
case "$line" in *"python3 -c "*) line="${line%%python3 -c *}python3 -c PROBE ${*: -2}" ;; esac
echo "docker $line" | sed -E "s# -f [^ ]*/compose.yml##; s# --project-directory [^ ]*##" >> "$STUB_LOG"
if [ -n "${STUB_MARKFILE:-}" ] && env | grep -qF -f "$STUB_MARKFILE"; then echo "ENVLEAK docker $1" >> "$STUB_LOG"; fi
case "$*" in
  "compose "*" config --images") printf '%s\n%s\n%s\n%s\n' "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_PROXY_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" config --format json")
    printf '{"services":{"hub-data":{"image":"%s"},"collector":{"image":"%s"},"oauth2-proxy":{"image":"%s"},"web":{"image":"%s"}}}\n' \
      "$STUB_SEED_IMG" "$STUB_COLLECTOR_IMG" "$STUB_PROXY_IMG" "$STUB_WEB_IMG" ;;
  "compose "*" pull"|"compose "*" pull hub-data")
    helper=no
    if [ "$(echo gitea.asyla.org | docker-credential-living-ops-env get 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["Username"])' 2>/dev/null)" = theorg-registry ]; then helper=yes; fi
    echo "PULL config=$(cat "$DOCKER_CONFIG/config.json") helper=$helper" >> "$STUB_LOG"
    exit "${STUB_PULL_RC:-0}" ;;
  "compose "*" up "*) exit "${STUB_UP_RC:-0}" ;;
  "compose "*) ;;
  "image inspect -f {{.Id}} $STUB_PROXY_IMG") echo "${STUB_PROXY_IMAGE_ID:-}"; [ -n "${STUB_PROXY_IMAGE_ID:-}" ] ;;
  "image inspect -f {{.Id}} "*) echo "${STUB_IMAGE_ID:-}"; [ -n "${STUB_IMAGE_ID:-}" ] ;;
  "image inspect "*) [ -z "${STUB_MISSING:-}" ] ;;
  "volume inspect workload-identity-agent-socket") [ -z "${STUB_NO_SOCKET:-}" ] ;;
  "volume inspect living-ops-tls-certs") [ -n "${STUB_TLS_VOLUME:-}" ] ;;
  "volume inspect living-ops-hub") [ -z "${STUB_NO_HUB:-}" ] ;;
  "volume "*) exit 1 ;;
  "run --rm --pull never --network none -v living-ops-hub:/target:ro --entrypoint cat $STUB_SEED_IMG /hub-data/.revision")
    echo "${STUB_REV_IMG:-}"; [ -n "${STUB_REV_IMG:-}" ] ;;
  "run --rm --pull never --network none -v living-ops-hub:/target:ro --entrypoint cat $STUB_SEED_IMG /target/.revision")
    echo "${STUB_REV_VOL:-}"; [ -n "${STUB_REV_VOL:-}" ] ;;
  "inspect -f {{.Id}} living-ops-hub-data-1") echo "${STUB_HUB_BEFORE:-}"; [ -n "${STUB_HUB_BEFORE:-}" ] ;;
  "inspect -f {{.Id}} {{.Image}} {{.State.Status}} {{.State.ExitCode}} living-ops-hub-data-1")
    [ -n "${STUB_HUB_AFTER:-}" ] || exit 1
    st="${STUB_HUB_STATUS:-exited}"
    if [ -n "${STUB_HUB_POLL:-}" ] && [ ! -e "$STUB_HUB_POLL" ]; then : > "$STUB_HUB_POLL"; st=running; fi
    echo "$STUB_HUB_AFTER ${STUB_HUB_IMAGE_ID:-} $st ${STUB_HUB_RC:-0}" ;;
  "run --rm --pull never --network none -v living-ops-tls-certs:/tls:ro --entrypoint sh $STUB_WEB_IMG -c "*) exit "${STUB_LEAF_RC:-0}" ;;
  "run --rm --pull never --network none --user 0 -v living-ops-tls-certs:/certs:ro --entrypoint bash "*)
    [ -n "${STUB_CERT:-}" ] || exit 3; cat "$STUB_CERT" ;;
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

# flock: logs its arguments; fails, as at the end of its wait, when STUB_LOCK_HELD. timeout: logs its
# limits, then runs the command, or exits 124 without it, as after its limit, when STUB_TIMED_OUT.
cat > "$T/bin/flock" <<'EOF'
#!/bin/bash
echo "flock $*" >> "$STUB_LOG"
[ -z "${STUB_LOCK_HELD:-}" ]
EOF
cat > "$T/bin/timeout" <<'EOF'
#!/bin/bash
echo "timeout $1 $2 $3" >> "$STUB_LOG"
[ -z "${STUB_TIMED_OUT:-}" ] || exit 124
shift 3
exec "$@"
EOF
chmod +x "$T/bin/flock" "$T/bin/timeout"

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
  https://living-ops.asyla.org/harness.json) printf '%s' "${STUB_ANS_HARNESS-401 }" ;;
  https://living-ops.asyla.org/history.json) printf '%s' "${STUB_ANS_HISTORY-401 }" ;;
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
data "$T/data-tickets-403.json" "2026-12-07T14:00:31Z" real '["tickets: OpenBao login: status 403"]'
data "$T/data-svid.json" "2026-12-07T14:00:31Z" real "[\"prometheus backlog: svid unavailable\", $TICKETS_ERR]"
data "$T/data-unavail.json" "2026-12-07T14:00:31Z" unavailable "[$TICKETS_ERR]"
: > "$T/logs-none"
printf '%s\n' "2026-12-07 14:00:01,000 INFO reading Prometheus through Grafana (datasource prom-reporting) with the JWT-SVID" \
  "2026-12-07 14:00:02,000 WARNING no JWT-SVID for Grafana: SPIRE agent: unavailable" > "$T/logs-miss"
cp "$T/logs-miss" "$T/logs-recovered"
echo "2026-12-07 14:01:02,000 INFO JWT-SVID for Grafana fetched again" >> "$T/logs-recovered"
cp "$T/logs-recovered" "$T/logs-missed-again"
echo "2026-12-07 14:05:02,000 WARNING no JWT-SVID for Grafana: SVID fetch: TimeoutError" >> "$T/logs-missed-again"
# theOrg oauth2-proxy/launcher.py at 8d803284 (unchanged since 97cc077): its format and its line once it has the secrets.
printf '%s\n' "2026-12-07 14:00:06,000 living-ops-oauth2-proxy launcher: secrets read from OpenBao as role spiffe-living-ops-oauth2-proxy; starting oauth2-proxy with its config on stdin" > "$T/proxy-good"
printf '%s\n' "2026-12-07 14:00:06,000 living-ops-oauth2-proxy launcher: no secrets yet, trying again (every 60 s at most): OpenBao auth/spiffe/login (role spiffe-living-ops-oauth2-proxy): HTTP 403" > "$T/proxy-none"

# Runs `living-ops.sh SWITCHES` (word-split) in a clean environment plus the NAME=value words given;
# sets OUT (stdout and stderr; stdout alone with LO_STDOUT set) and LOG, returns its exit code.
run_lo() {
  local args="$1" rc
  shift
  : > "$T/log"
  # shellcheck disable=SC2086
  OUT="$(exec 3>&1; [ -z "${LO_STDOUT:-}" ] || exec 3>/dev/null; env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_SEED_IMG="$SEED_IMG" STUB_COLLECTOR_IMG="$COLL_IMG" STUB_PROXY_IMG="$PROXY_IMG" STUB_WEB_IMG="$WEB_IMG" \
    STUB_STARTED="$STARTED" STUB_PROXY_STARTED="$PROXY_STARTED" STUB_SIGNIN="$SIGNIN" \
    STUB_IMAGE_ID="$ID" STUB_RUNNING_ID="$ID" STUB_PROXY_IMAGE_ID="$PROXY_ID" STUB_PROXY_RUNNING_ID="$PROXY_ID" \
    STUB_DATA_JSON="$T/data-good.json" STUB_COLL_LOGS="$T/logs-none" STUB_PROXY_LOGS="$T/proxy-good" STUB_WEB=1 \
    LIVING_OPS_ROOT="$T/root" LIVING_OPS_WAIT_S=0 "$@" bash "$T/app/living-ops.sh" $args 2>&3 </dev/null)"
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
# The form, not the values: Renovate moves the pins (asyla #2466). One tag: the three come from one build.
P="${COLL_IMG#*:}"; P="${P%%@*}"
D='@sha256:[0-9a-f]{64}$'
if [[ "$P" =~ ^[0-9]{14}$ && "$COLL_IMG" =~ ^gitea\.asyla\.org/theorg/living-ops-collector:$P$D \
    && "$PROXY_IMG" =~ ^gitea\.asyla\.org/theorg/living-ops-oauth2-proxy:$P$D \
    && "$WEB_IMG" =~ ^gitea\.asyla\.org/theorg/living-ops-nginx-tls:$P$D \
    && "$SEED_IMG" = gitea.asyla.org/theorg/hub-docs-seed:latest ]]; then
  ok "compose.yml pins the collector, oauth2-proxy and the web by one date-time tag and their digests; hub-data is hub-docs-seed:latest"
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

# The one-shot hub-data alone is left out of theOrg's container alerts (asyla #2473).
if [ "$(awk '/^  [a-z]/ {s=$1} /^ +observability\.throwaway: one-shot$/ {print s}' "$APP_DIR/compose.yml")" = "hub-data:" ] \
    && [ "$(grep -cE '^ +-? ?"?observability\.throwaway' "$APP_DIR/compose.yml")" = 1 ]; then
  ok "hub-data, and no other service, carries observability.throwaway: ContainerDown skips it"
else bad "observability.throwaway on hub-data only" "$(grep -n 'observability\.throwaway' "$APP_DIR/compose.yml")"; fi

# The collector's ticket settings (theOrg #1638), in its own block: the project number quoted, no token anywhere.
COLL_BLOCK="$(awk '/^  collector:$/ {f=1; next} f && /^  [a-z]/ {exit} f' "$APP_DIR/compose.yml")"
if grep -qxF '    stop_grace_period: 120s' <<< "$COLL_BLOCK" \
    && grep -qxF '      VIKUNJA_URL: https://vikunja.asyla.org' <<< "$COLL_BLOCK" \
    && grep -qxF '      VIKUNJA_PROJECT_ID: "212"' <<< "$COLL_BLOCK" \
    && grep -qxF '      TICKETS_INTERVAL: "120"' <<< "$COLL_BLOCK" \
    && grep -qxF '      OPENBAO_ADDR: https://vault.asyla.org' <<< "$COLL_BLOCK" \
    && ! grep -qiE '^ +[A-Z_]*(TOKEN|SECRET|PASSWORD)[A-Z_]*:' "$APP_DIR/compose.yml"; then
  ok "the collector reads project 212's tickets from Vikunja every 120 s by theOrg's settings; compose.yml names no token"
else bad "the collector's ticket settings" "$COLL_BLOCK"; fi

# The collector's live Staff harness settings (theOrg #2171, asyla #2238) and the memory they need.
if grep -qxF '      LIVING_OPS_HARNESS: live' <<< "$COLL_BLOCK" \
    && grep -qxF '      GRAFANA_LOKI_UID: loki-reporting' <<< "$COLL_BLOCK" \
    && grep -qxF '    mem_limit: 256m' <<< "$COLL_BLOCK"; then
  ok "the collector reads Staff's harness lines from Grafana's loki-reporting, with 256m"
else bad "the collector's harness settings" "$COLL_BLOCK"; fi

# The collector's health check is theOrg's own (theOrg #1949).
if grep -qxF '      test: ["CMD", "python3", "collector/health.py", "/data"]' <<< "$COLL_BLOCK"; then
  ok "the collector's health check is theOrg's collector/health.py"
else bad "the collector's health check" "$COLL_BLOCK"; fi
# Recorded history is on (theOrg #2521), set once and on the collector, with the 256m it needs and
# theOrg's default for the trends datasource (prom-trends, so GRAFANA_TRENDS_UID is not set).
if grep -qxF '      LIVING_OPS_HISTORY: live' <<< "$COLL_BLOCK" \
    && [ "$(grep -cE '^ +LIVING_OPS_HISTORY:' "$APP_DIR/compose.yml")" = 1 ] \
    && ! grep -qE '^ +GRAFANA_TRENDS_UID:' "$APP_DIR/compose.yml" \
    && grep -qxF '    mem_limit: 256m' <<< "$COLL_BLOCK"; then
  ok "recorded history is on: the collector has LIVING_OPS_HISTORY live, theOrg's trends uid, and 256m"
else bad "recorded history is on" "$COLL_BLOCK"; fi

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
  LIVING_OPS_ROOT="$T/root" LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" bash "$T/app/living-ops.sh" images 2>/dev/null </dev/null)"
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

# ---- hub-refresh (asyla #2233): hub-data alone, pulled and run again; HUB_LOG keeps every call of it
REV="$(printf 'a1%.0s' $(seq 20))"
REV_OLD="$(printf 'b2%.0s' $(seq 20))"
CID_OLD="$(printf '1%.0s' $(seq 64))"
CID_NEW="$(printf '2%.0s' $(seq 64))"
HUB_UP="docker compose up -d --no-build --pull never --no-deps --force-recreate hub-data"
HUB_READ="docker run --rm --pull never --network none -v living-ops-hub:/target:ro --entrypoint cat $SEED_IMG"
HUB_LOG=""
printf '%s\n' "$PULLV" > "$T/hubmark"
hub_lo() {   # hub_lo [NAME=value...]: hub-refresh as it succeeds, changed by the words given
  local rc
  run_lo hub-refresh LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" STUB_MARKFILE="$T/hubmark" STUB_REV_IMG="$REV" STUB_REV_VOL="$REV" \
    STUB_HUB_BEFORE="$CID_OLD" STUB_HUB_AFTER="$CID_NEW" STUB_HUB_IMAGE_ID="$ID" "$@"
  rc=$?
  HUB_LOG="$HUB_LOG$LOG"$'\n'
  return "$rc"
}
# hub_bad WHAT UPS PATTERN [NAME=value...]: exit 1, the last line hub-refresh's [ERROR] with PATTERN,
# no OK line, UPS starts of hub-data, the token nowhere.
hub_bad() {
  local what="$1" ups="$2" pat="$3" rc
  shift 3
  hub_lo "$@"; rc=$?
  if [ "$rc" = 1 ] && [[ "$(tail -n 1 <<< "$OUT")" == "[ERROR] hub-refresh: "*"$pat"* ]] && ! has "$OUT" "hub-refresh OK" \
      && [ "$(count "$LOG" "compose up")" = "$ups" ] && ! has "$OUT$LOG" "$PULLV" && ! has "$LOG" UNEXPECTED; then
    ok "hub-refresh, $what: exit 1, its [ERROR] line, hub-data started $ups times"
  else bad "hub-refresh, $what" "rc=$rc; $OUT // $LOG"; fi
}
HUB_OK="[INFO] hub-refresh OK: /hub is at $REV"
HUB_SEQ="$(grep -v '^ENVLEAK' <<EOF
docker volume inspect living-ops-hub
flock -w 120 9
timeout -k 10 240
docker compose pull hub-data
PULL config={"credHelpers":{"gitea.asyla.org":"living-ops-env"}} helper=yes
docker compose config --format json
docker compose config --format json
docker image inspect -f {{.Id}} $SEED_IMG
$HUB_READ /hub-data/.revision
docker inspect -f {{.Id}} living-ops-hub-data-1
$HUB_UP
docker inspect -f {{.Id}} {{.Image}} {{.State.Status}} {{.State.ExitCode}} living-ops-hub-data-1
$HUB_READ /target/.revision
EOF
)"
if hub_lo && [ "$(tail -n 1 <<< "$OUT")" = "$HUB_OK" ] && [ "$(grep -v '^ENVLEAK' <<< "$LOG")" = "$HUB_SEQ" ] && ! has "$OUT" "[ERROR]"; then
  ok "hub-refresh: the lock (120 s), the bounded pull, hub-data alone run again, the revisions compared; nothing else is called"
else bad "hub-refresh succeeds with exactly these calls" "$OUT // $LOG"; fi
if ! has "$OUT$LOG" "$PULLV" && [ "$(grep '^ENVLEAK' <<< "$LOG")" = "$(printf 'ENVLEAK docker volume\nENVLEAK docker compose')" ]; then
  ok "hub-refresh: the token is in no output and no argv, and in no docker call's environment after the pull"
else bad "hub-refresh keeps the token to the pull" "$(grep '^ENVLEAK' <<< "$LOG")"; fi
if LO_STDOUT=1 hub_lo && [ "$(tail -n 1 <<< "$OUT")" = "$HUB_OK" ]; then ok "hub-refresh's OK line is on stdout"
else bad "hub-refresh's OK line is on stdout" "$OUT"; fi
if LO_STDOUT=1 hub_lo STUB_PULL_RC=1; then bad "hub-refresh's [ERROR] line is on stderr"
elif ! has "$OUT" "[ERROR]"; then ok "hub-refresh's [ERROR] line is on stderr"; else bad "hub-refresh's [ERROR] line is on stderr" "$OUT"; fi
if hub_lo STUB_HUB_BEFORE= && [ "$(tail -n 1 <<< "$OUT")" = "$HUB_OK" ]; then ok "hub-refresh with no hub-data container before it passes"
else bad "hub-refresh with no hub-data container before it passes" "$OUT"; fi
if hub_lo STUB_HUB_POLL="$T/polled" LIVING_OPS_WAIT_S=30 && [ "$(tail -n 1 <<< "$OUT")" = "$HUB_OK" ] \
    && [ "$(count "$LOG" "{{.State.ExitCode}} living-ops-hub-data-1")" = 2 ]; then
  ok "hub-refresh waits for a hub-data that is still running"
else bad "hub-refresh waits for a hub-data that is still running" "$OUT // $LOG"; fi

hub_bad "no token" 0 "LIVING_OPS_REGISTRY_PULL_TOKEN is not in this process's environment; nothing was touched" LIVING_OPS_REGISTRY_PULL_TOKEN=
[ -z "$LOG" ] && ok "hub-refresh without the token calls nothing" || bad "hub-refresh without the token calls nothing" "$LOG"
hub_bad "no volume" 0 "volume living-ops-hub is absent" STUB_NO_HUB=1
if ! has "$LOG" flock && ! has "$LOG" compose; then ok "hub-refresh without the volume stops at its inspect"
else bad "hub-refresh without the volume stops at its inspect" "$LOG"; fi
hub_bad "the lock held by another run" 0 "no lock (above); nothing was touched" STUB_LOCK_HELD=1
if has "$OUT" "has held $T/root/living-ops.lock for 120 s" && has "$LOG" "flock -w 120 9" && ! has "$LOG" compose; then
  ok "hub-refresh waits 120 s for the lock, then pulls nothing"
else bad "hub-refresh waits 120 s for the lock, then pulls nothing" "$OUT // $LOG"; fi
hub_bad "a failed pull" 0 "the pull failed (above); /hub is as it was" STUB_PULL_RC=1
hub_bad "a pull that times out" 0 "the pull did not finish in 240 s; /hub is as it was" STUB_TIMED_OUT=1
hub_bad "the pulled image not here" 0 "the pulled image cannot be read (above)" STUB_IMAGE_ID=
hub_bad "an image without a .revision" 0 "/hub is as it was" STUB_REV_IMG=
hub_bad "an image whose .revision is no commit" 0 "has no /hub-data/.revision with a 40-hex commit" STUB_REV_IMG=unknown
hub_bad "a failed up" 1 "hub-data did not start" STUB_UP_RC=1
hub_bad "no container after up" 1 "no container living-ops-hub-data-1" STUB_HUB_AFTER=
hub_bad "a copy that does not end" 1 "hub-data is running, not exited after 0 s" STUB_HUB_STATUS=running
hub_bad "a copy that fails" 1 "hub-data exited 1: /hub may be incomplete" STUB_HUB_RC=1
hub_bad "the same container as before" 1 "is not a new container on the pulled image" STUB_HUB_AFTER="$CID_OLD"
hub_bad "a container on another image" 1 "is not a new container on the pulled image" STUB_HUB_IMAGE_ID="$OTHER_ID"
hub_bad "the volume at another revision" 1 "living-ops-hub is at $REV_OLD, not the pulled image's $REV" STUB_REV_VOL="$REV_OLD"
hub_bad "no revision in the volume" 1 "living-ops-hub is at no readable revision" STUB_REV_VOL=

for a in "hub-refresh hub-data" "hub-refresh up" "pull hub-refresh" "up hub-refresh"; do
  if run_lo "$a" LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" STUB_TLS_VOLUME=1; then bad "\`$a\` is refused"
  elif [ -z "$LOG" ] && ! has "$OUT" "$PULLV"; then ok "\`$a\` is refused before any call"; else bad "\`$a\` is refused before any call" "$OUT // $LOG"; fi
done
if [ "$(count "$HUB_LOG" "compose pull")" -gt 10 ] && ! grep -qE 'collector|oauth2|nginx|web' <<< "$HUB_LOG" \
    && ! grep -E 'compose (up|pull)' <<< "$HUB_LOG" | grep -qvxF -e "$HUB_UP" -e "docker compose pull hub-data" \
    && ! grep -qE 'docker (compose )?(restart|stop|kill|rm|down|start|create)' <<< "$HUB_LOG"; then
  ok "over every hub-refresh above, no docker call names the collector, oauth2-proxy or the web, or starts or pulls all"
else bad "hub-refresh names no other service" "$(sort -u <<< "$HUB_LOG")"; fi

# ---- the lock of a deploy
if run_lo "pull up" STUB_TLS_VOLUME=1 LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV" && [ "$(count "$LOG" "flock ")" = 1 ] \
    && [ "$(head -n 1 <<< "$LOG")" = "flock -w 900 9" ] && ! has "$LOG" "timeout"; then
  ok "pull up takes the lock once, before the pull, and waits 900 s for it"
else bad "pull up takes the lock once" "$LOG"; fi
for a in pull up down; do
  if run_lo "$a" STUB_LOCK_HELD=1 STUB_TLS_VOLUME=1 LIVING_OPS_REGISTRY_PULL_TOKEN="$PULLV"; then bad "\`$a\` with the lock held is refused"
  elif has "$OUT" "nothing is changed" && ! has "$LOG" "compose"; then ok "\`$a\` with the lock held is refused, compose never called"
  else bad "\`$a\` with the lock held is refused" "$OUT // $LOG"; fi
done

# ---- verify
VERIFY_OK="[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
VERIFY_PROXY_OK="[INFO] oauth2-proxy read its secrets from OpenBao by its SPIFFE identity"
if run_lo verify && has "$OUT" "$VERIFY_OK" && has "$OUT" "$VERIFY_PROXY_OK" && has "$OUT" "generated_at 2026-12-07T14:00:31Z" \
    && has "$OUT" '"prometheus": "real"' && has "$OUT" "data.json error: tickets: no ticket reader configured" \
    && has "$OUT" "[INFO] web healthy, publishing 443/tcp -> 10.0.0.65:3042 only" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/ without a session: 302 to /oauth2/start" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/data.json without a session: 401" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/harness.json without a session: 401" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/history.json without a session: 401" \
    && has "$OUT" "[INFO] https://living-ops.asyla.org/oauth2/start: 302 to https://id.asyla.org/realms/theorg/protocol/openid-connect/auth" \
    && [ "$(count "$LOG" "curl connect-to=living-ops.asyla.org:443:10.0.0.65:3042 fmt=%{http_code} %header{location} url=https://living-ops.asyla.org/")" = 5 ] \
    && ! has "$OUT" "$STATEMARK" && ! has "$OUT" "[WARN]" && ! has "$OUT" "[ERROR]"; then
  ok "verify passes: collector, oauth2-proxy, web on 10.0.0.65:3042 only, the gate shut against the leaf's root; the Location never printed"
else bad "verify passes" "$OUT // $LOG"; fi
if run_lo verify STUB_DATA_JSON="$T/data-tickets-403.json" && has "$OUT" "$VERIFY_OK" \
    && has "$OUT" "data.json error: tickets: OpenBao login: status 403" && ! has "$OUT" "[ERROR]"; then
  ok "verify shows a refused ticket read (theOrg's 'status 403') and passes: tickets never fail a deploy"
else bad "a refused ticket read does not fail verify" "$OUT"; fi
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
vfail "" "/harness.json served without a session" "/harness.json without a session answered status '200' (want 401)" STUB_ANS_HARNESS="200 "
vfail "" "/history.json served without a session" "/history.json without a session answered status '200' (want 401)" STUB_ANS_HISTORY="200 "
vfail "" "/oauth2/start to another issuer" "/oauth2/start answered status '302', not 302 to https://id.asyla.org/realms/theorg/protocol/openid-connect/auth" \
  STUB_ANS_START="302 https://id.example.org/realms/theorg/protocol/openid-connect/auth?state=$STATEMARK"
vfail "" "/oauth2/start failing (no config)" "/oauth2/start answered status '500'" STUB_ANS_START="500 "
if run_lo verify STUB_ANS_DATA="200 "; then bad "one open path fails verify"
elif [ "$(count "$OUT" "[INFO] https://living-ops.asyla.org/")" = 4 ] && has "$OUT" "$VERIFY_OK" && has "$OUT" "$VERIFY_PROXY_OK"; then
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

# ---- the TLS leaf (theOrg #1634): leaf-issue, leaf-schedule-install, leaf-status
# A stand-in provisioner value made at run time (fresh, as PULLV), never a literal; $T/mark holds it
# for the stubs' environment checks. The name is only ever spelled through PW_NAME.
LEAFV="standin$(fresh)"
printf '%s\n' "$LEAFV" > "$T/mark"
PW_NAME=LIVING_OPS_PROVISIONER_PASSWORD
LEAF_IMG="$(sed -nE 's/^STEP_CLI_IMAGE="([^"]+)"$/\1/p' "$APP_DIR/living-ops-leaf.sh" | head -n 1)"
# hostname -s answers STUB_HOST; systemctl logs its argv and reports the timer disabled and inactive;
# sudo logs its argv and runs the rest (after -n).
printf '%s\n' '#!/bin/bash' 'echo "$STUB_HOST"' > "$T/bin/hostname"
printf '%s\n' '#!/bin/bash' 'echo "systemctl $*" >> "$STUB_LOG"' \
  'case "$1" in is-enabled) echo disabled; exit 1 ;; is-active) echo inactive; exit 3 ;; esac' > "$T/bin/systemctl"
printf '%s\n' '#!/bin/bash' 'echo "sudo $*" >> "$STUB_LOG"' '[ "$1" != -n ] || shift' 'exec "$@"' > "$T/bin/sudo"
chmod +x "$T/bin/hostname" "$T/bin/systemctl" "$T/bin/sudo"
# leaf-status needs verify -verify_hostname, as d06's OpenSSL 3 has; macOS's LibreSSL has not.
ln -s "$(command -v openssl)" "$T/bin/openssl"
openssl verify -help 2>&1 | grep -qF -- -verify_hostname \
  || bad "this host's openssl has verify -verify_hostname (d06's OpenSSL 3 does): the leaf-status cases need it"
# living-ops-leaf.sh in the app copies is a stub with the real STEP_CLI_IMAGE line: it logs its argv,
# whether the name is set in its environment, its CA_ROOT and STATE, and "ENVLEAK leaf" when the
# value is anywhere in its environment; for issue it reads one line on stdin, as the real one does,
# keeping it in STUB_LEAF_IN (read only by the checks); exit STUB_LEAF_RC.
{ echo '#!/bin/bash'; grep -m1 '^STEP_CLI_IMAGE=' "$APP_DIR/living-ops-leaf.sh"; cat <<'EOF'
echo "LEAF $* name=${LIVING_OPS_PROVISIONER_PASSWORD+set} root=${LIVING_OPS_CA_ROOT:-} state=${LIVING_OPS_LEAF_STATE:-}" >> "$STUB_LOG"
if env | grep -qF -f "$STUB_MARKFILE"; then echo "ENVLEAK leaf" >> "$STUB_LOG"; fi
if [ "$1" = issue ]; then
  line=""
  IFS= read -r line || true
  [ -z "${STUB_LEAF_IN:-}" ] || printf '%s' "$line" > "$STUB_LEAF_IN"
fi
exit "${STUB_LEAF_RC:-0}"
EOF
} > "$T/leaf-stub.sh"
chmod +x "$T/leaf-stub.sh"
cp "$T/leaf-stub.sh" "$T/app/living-ops-leaf.sh"
cp "$APP_DIR"/{theorg-v2-root.crt,living-ops-leaf-renew.service,living-ops-leaf-renew.timer} "$T/app/"
# Stand-in leaves: a test root, a leaf for living-ops.asyla.org and one for another name under it, and
# one for living-ops.asyla.org under another root. leaf-status runs in $T/sapp, whose
# theorg-v2-root.crt is the test root (leaf-status reads no fingerprint; leaf-issue and
# leaf-schedule-install check it, so they run in $T/app with the real root).
mkdir -p "$T/c" "$T/sapp" "$T/systemd"
mk_root() {   # NAME CN
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/c/$1.key" -subj "/CN=$2" -days 30 \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -out "$T/c/$1.pem" >/dev/null 2>&1 </dev/null
}
mk_leaf() {   # NAME ROOT DNS
  openssl req -new -newkey rsa:2048 -nodes -keyout "$T/c/$1.key" -subj "/CN=$3" -out "$T/c/$1.csr" >/dev/null 2>&1 </dev/null
  printf 'subjectAltName=DNS:%s\n' "$3" > "$T/c/$1.ext"
  openssl x509 -req -in "$T/c/$1.csr" -CA "$T/c/$2.pem" -CAkey "$T/c/$2.key" -CAcreateserial -days 1 \
    -extfile "$T/c/$1.ext" -out "$T/c/$1.pem" >/dev/null 2>&1 </dev/null
}
mk_root root "Stand-in Root"
mk_root otherroot "Other Root"
mk_leaf good root living-ops.asyla.org
mk_leaf othername root other.asyla.org
mk_leaf otherissuer otherroot living-ops.asyla.org
[ -s "$T/c/good.pem" ] && [ -s "$T/c/othername.pem" ] && [ -s "$T/c/otherissuer.pem" ] || bad "openssl made the stand-in leaves"
cp "${LIVING_OPS_SH:-$APP_DIR/living-ops.sh}" "$T/sapp/living-ops.sh"
cp "$T/leaf-stub.sh" "$T/sapp/living-ops-leaf.sh"
cp "$T/c/root.pem" "$T/sapp/theorg-v2-root.crt"

# leaf_lo SWITCH [NAME=value...]: living-ops.sh SWITCH from LEAF_APP (default $T/app) in a clean
# environment on d06 (STUB_HOST), LIVING_OPS_ROOT $T/lo and the systemd dir $T/systemd, plus the
# words given; LEAF_IN, as is, on its stdin (empty when unset). Sets OUT, LOG; returns its exit code.
leaf_lo() {
  local sw="$1" rc
  shift
  : > "$T/log"
  OUT="$(printf '%s' "${LEAF_IN-}" | env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_WEB_IMG="$WEB_IMG" STUB_HOST=d06 STUB_MARKFILE="$T/mark" LIVING_OPS_ROOT="$T/lo" LIVING_OPS_SYSTEMD_DIR="$T/systemd" \
    "$@" bash "${LEAF_APP:-$T/app}/living-ops.sh" "$sw" 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
no_value() {   # the value in no output, call log or file under the host's dirs
  ! has "$OUT" "$LEAFV" && ! has "$LOG" "$LEAFV" && ! grep -rqF -- "$LEAFV" "$T/systemd" "$T/home" \
    && { [ ! -e "$T/lo" ] || ! grep -rqF -- "$LEAFV" "$T/lo"; }
}
refused() {   # refused WHAT RC PATTERN: exit RC, PATTERN in the output, no call at all, no value, nothing made
  if [ "$rc" -eq "$2" ] && has "$OUT" "$3" && [ -z "$LOG" ] && no_value && [ ! -e "$T/lo" ] && [ -z "$(ls -A "$T/systemd")" ]; then
    ok "$1: refused ($2) before any docker, leaf script, sudo or systemctl call; the value never printed"
  else bad "$1" "rc=$rc; $OUT; $LOG"; fi
}

# leaf-issue's refusals: the name in its environment (even empty), nothing on stdin, not on d06.
LEAF_IN="$LEAFV"$'\n' leaf_lo leaf-issue "$PW_NAME=$LEAFV"; rc=$?
refused "leaf-issue with the name in its environment" 3 "$PW_NAME is set in the environment"
LEAF_IN="$LEAFV"$'\n' leaf_lo leaf-issue "$PW_NAME="; rc=$?
refused "leaf-issue with the name set empty in its environment" 3 "$PW_NAME is set in the environment"
LEAF_IN= leaf_lo leaf-issue; rc=$?
refused "leaf-issue with an empty stdin" 3 "no provisioner password read on stdin"
LEAF_IN=$'\n' leaf_lo leaf-issue; rc=$?
refused "leaf-issue with an empty line on stdin" 3 "no provisioner password read on stdin"
for h in test01 d05 ""; do
  LEAF_IN="$LEAFV"$'\n' leaf_lo leaf-issue STUB_HOST="$h"; rc=$?
  refused "leaf-issue on '$h'" 1 "leaf-issue: only on d06, not on ${h:-a host with no name}"
  leaf_lo leaf-schedule-install STUB_HOST="$h" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
  refused "leaf-schedule-install on '$h'" 1 "leaf-schedule-install: only on d06, not on ${h:-a host with no name}"
done
leaf_lo leaf-schedule-install "$PW_NAME=$LEAFV" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
refused "leaf-schedule-install with the name in its environment" 3 "refused while $PW_NAME is set"

# leaf-issue on d06: the checked root and the lock's directory, then living-ops-leaf.sh issue alone
# gets the value, as one line on its stdin, with the name in no child's environment; then
# leaf-status (exit 1 here only because the stand-in leaf is not step-ca's).
LEAF_IN="$LEAFV"$'\n' leaf_lo leaf-issue STUB_LEAF_IN="$T/leafin" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
got="$(cat "$T/leafin" 2>/dev/null)"; rm -f "$T/leafin"
if [ "$rc" -eq 1 ] && [ "$got" = "$LEAFV" ] && [ "$(grep -c '^LEAF ' <<< "$LOG")" = 1 ] \
    && [ "$(countx "$LOG" "LEAF issue name= root=$T/app/theorg-v2-root.crt state=$T/lo/leaf")" = 1 ] \
    && ! has "$LOG" ENVLEAK && [ -d "$T/lo/leaf" ] && has "$OUT" "[INFO] leaf SAN: DNS:living-ops.asyla.org" \
    && has "$OUT" "does not verify against $T/app/theorg-v2-root.crt" && ! has "$LOG" "sudo "; then
  ok "leaf-issue on d06: living-ops-leaf.sh issue reads the value on its stdin; not in its environment, argv or any docker call's; then leaf-status"
else bad "leaf-issue on d06" "rc=$rc; same=$([ "$got" = "$LEAFV" ] && echo yes || echo no); $OUT; $LOG"; fi
no_value && ok "leaf-issue on d06: the value is in no output, call log or file" || bad "leaf-issue on d06 leaks the value"
LEAF_IN="$LEAFV"$'\n' leaf_lo leaf-issue STUB_LEAF_RC=3 STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
if [ "$rc" -eq 3 ] && has "$OUT" "leaf-issue: exit 3" && ! has "$LOG" "docker " && no_value; then
  ok "leaf-issue keeps living-ops-leaf.sh's exit (3: e.g. a leaf still valid), and runs no leaf-status after it"
else bad "leaf-issue keeps the leaf script's exit" "rc=$rc; $OUT; $LOG"; fi
rm -rf "$T/lo"

# leaf-status: read-only. One cert.pem read (the leaf script's image, never pulled, no network,
# read-only), the timer's state; no sudo, no write, no start or enable, no key.pem, no lock dir.
read_only() {
  ! grep -qE '^(sudo |LEAF |ENVLEAK)|volume create|docker (pull|compose|start)|key\.pem|^systemctl (enable|start|restart|daemon-reload|disable|stop)' <<< "$LOG" \
    && ! grep -vqE '^(docker volume inspect living-ops-tls-certs|docker run |systemctl (is-enabled|is-active|show) )' <<< "$LOG" \
    && [ ! -e "$T/lo" ] && [ -z "$(ls -A "$T/systemd")" ] && no_value
}
READ_RUN="docker run --rm --pull never --network none --user 0 -v living-ops-tls-certs:/certs:ro --entrypoint bash $LEAF_IMG -c "
LEAF_APP="$T/sapp" leaf_lo leaf-status STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(count "$LOG" "$READ_RUN")" = 1 ] && has "$OUT" "[INFO] leaf verifies against the pinned root for living-ops.asyla.org" \
    && has "$OUT" "[INFO] leaf SAN: DNS:living-ops.asyla.org" && has "$OUT" "living-ops-leaf-renew.timer: disabled, inactive" && read_only; then
  ok "leaf-status with a good leaf: exit 0, read-only (one :ro read with the leaf script's image, no pull, no network; no write, start or enable)"
else bad "leaf-status with a good leaf" "rc=$rc; $OUT; $LOG"; fi
# The name in its environment is unset at start: no docker call of leaf-status's has the value.
LEAF_APP="$T/sapp" leaf_lo leaf-status "$PW_NAME=$LEAFV" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
[ "$rc" -eq 0 ] && read_only && ok "leaf-status with the name in its environment: unset at start, in no docker call's environment" \
  || bad "leaf-status with the name in its environment" "rc=$rc; $OUT; $LOG"
lstatus() {   # lstatus WHAT PATTERN [NAME=value...]: exit 1, PATTERN in the output, read-only
  local what="$1" pat="$2"
  shift 2
  LEAF_APP="$T/sapp" leaf_lo leaf-status "$@"; rc=$?
  if [ "$rc" -eq 1 ] && has "$OUT" "$pat" && read_only; then ok "leaf-status with $what: exit 1, read-only"
  else bad "leaf-status with $what" "rc=$rc; $OUT; $LOG"; fi
}
lstatus "a leaf for another name" "does not verify against" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/othername.pem"
lstatus "a leaf from another issuer" "does not verify against" STUB_TLS_VOLUME=1 STUB_CERT="$T/c/otherissuer.pem"
lstatus "no cert.pem in the volume" "no cert.pem in volume living-ops-tls-certs" STUB_TLS_VOLUME=1
lstatus "no volume" "no volume living-ops-tls-certs" STUB_TLS_VOLUME=
! has "$LOG" "docker run " && ok "leaf-status with no volume: no docker run (which would make it empty)" \
  || bad "leaf-status with no volume runs a container" "$LOG"

# leaf-schedule-install on d06: refused without a leaf; then the service rendered and both units
# installed with sudo -n, daemon-reload, enable --now; a second run changes nothing.
leaf_lo leaf-schedule-install STUB_TLS_VOLUME=; rc=$?
[ "$rc" -eq 1 ] && has "$OUT" "no leaf to renew" && [ -z "$(ls -A "$T/systemd")" ] && ! has "$LOG" "sudo " \
  && ok "leaf-schedule-install with no leaf: refused, nothing installed" || bad "leaf-schedule-install with no leaf" "rc=$rc; $OUT; $LOG"
rm -rf "$T/lo"
SVC="$T/systemd/living-ops-leaf-renew.service"
leaf_lo leaf-schedule-install STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
if [ "$rc" -eq 0 ] && cmp -s "$APP_DIR/living-ops-leaf-renew.timer" "$T/systemd/living-ops-leaf-renew.timer" \
    && ! grep -qE '@(USER|SCRIPT|CA_ROOT|STATE)@' "$SVC" && grep -qxF "User=$(id -un)" "$SVC" \
    && grep -qxF "Environment=LIVING_OPS_CA_ROOT=$T/app/theorg-v2-root.crt" "$SVC" \
    && grep -qxF "Environment=LIVING_OPS_LEAF_STATE=$T/lo/leaf" "$SVC" && grep -qxF "ExecStart=$T/app/living-ops-leaf.sh renew" "$SVC" \
    && [ "$(grep -c '^sudo -n install -m 0644 ' <<< "$LOG")" = 2 ] && [ "$(countx "$LOG" "sudo -n systemctl daemon-reload")" = 1 ] \
    && [ "$(countx "$LOG" "systemctl enable --now living-ops-leaf-renew.timer")" = 1 ] && ! has "$LOG" "LEAF " && no_value; then
  ok "leaf-schedule-install: @USER@ @SCRIPT@ @CA_ROOT@ @STATE@ filled, both units installed, daemon-reload, enable --now; no leaf script run"
else bad "leaf-schedule-install" "rc=$rc; $OUT; $LOG; $(cat "$SVC" 2>/dev/null | tail -n 6)"; fi
leaf_lo leaf-schedule-install STUB_TLS_VOLUME=1 STUB_CERT="$T/c/good.pem"; rc=$?
[ "$rc" -eq 0 ] && has "$OUT" "unchanged; no daemon-reload" && ! has "$LOG" "install -m" && ! has "$LOG" daemon-reload \
  && [ "$(countx "$LOG" "systemctl enable --now living-ops-leaf-renew.timer")" = 1 ] \
  && ok "leaf-schedule-install again: idempotent (no install, no daemon-reload)" || bad "leaf-schedule-install again" "rc=$rc; $OUT; $LOG"

# The vendored leaf files are theOrg's at cb177851 (the fixture's sha256s); the root is the one
# d05 and communications pin, with the fingerprint living-ops.sh checks.
if (cd "$REPO" && shasum -a 256 -c scripts/tests/fixtures/living-ops-upstream.sha256 >/dev/null 2>&1 </dev/null) \
    && [ "$(awk '{print $2}' "$REPO/scripts/tests/fixtures/living-ops-upstream.sha256" | LC_ALL=C sort | tr '\n' ' ')" \
      = "d06/apps/living-ops/living-ops-leaf-renew.service d06/apps/living-ops/living-ops-leaf-renew.timer d06/apps/living-ops/living-ops-leaf.sh " ]; then
  ok "living-ops-leaf.sh and living-ops-leaf-renew.{service,timer} match scripts/tests/fixtures/living-ops-upstream.sha256"
else bad "the vendored leaf files match scripts/tests/fixtures/living-ops-upstream.sha256"; fi
fp="$(openssl x509 -in "$APP_DIR/theorg-v2-root.crt" -noout -fingerprint -sha256 </dev/null 2>/dev/null)"
if cmp -s "$APP_DIR/theorg-v2-root.crt" "$REPO/d06/apps/communications/theorg-v2-root.crt" \
    && cmp -s "$APP_DIR/theorg-v2-root.crt" "$REPO/d05/apps/identity-platform/theorg-v2-root.crt" \
    && grep -qxF "CA_FINGERPRINT=\"${fp#*=}\"" "$APP_DIR/living-ops.sh"; then
  ok "theorg-v2-root.crt is d05's and communications' root, with the fingerprint living-ops.sh pins"
else bad "theorg-v2-root.crt and its pinned fingerprint" "${fp#*=}"; fi
for s in leaf-issue leaf-schedule-install leaf-status; do
  grep -qE "^[[:space:]]+([a-z_|-]+\|)?$s(\|[a-z_|-]+)?\)" "$APP_DIR/living-ops.sh" || bad "living-ops.sh has a case arm for $s"
done

exit "$fail"
