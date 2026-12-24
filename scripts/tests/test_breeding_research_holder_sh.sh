#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh images, `image-id SERVICE`, intake-up and intake-verify
# (breeding_research_holder.py's, asyla #2272, personal #2290) against a docker stub, for both intake
# services: images pulls what is missing, and intake-page's and intake-backend's digest pins every time,
# lists compose.yml's images once each on stdout, and refuses the zero placeholder pin; image-id prints a
# service's pinned image id only when it is that pin's digest; intake-up recreates intake-backend and
# intake-page alone (--no-deps, --pull never), with no start value, and refuses a non-digest or zero pin of
# either; intake-verify prints the page's OK line and then the backend's, each only for a healthy container
# on its pinned image, read by SPIFFE (INTAKE_SECRETS / INTAKE_BACKEND_SECRETS=spiffe) and "ready" on
# /healthz, then, for each bot check key compose sets (asyla #2410), the backend's (read from inside the
# page) and the page's public /healthz saying turnstile "on", waiting while "waiting ..." and printing no
# value; and neither verify nor refresh runs it.
# Run: bash scripts/tests/test_breeding_research_holder_sh.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/compose.yml" "$APP_SRC/breeding-research.sh" "$APP_SRC/intake-sheet-check.sh" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"
# intake-up wants the firewall in place (asyla #2505): installed as this repo's, enabled, its check clean. The
# check itself is test_breeding_research_intake_confine_sh.sh's.
mkdir -p "$T/root/usr/local/sbin" "$T/root/etc/systemd/system"
cp "$APP_SRC/dsf-intake-firewall.sh" "$APP_SRC/dsf-intake-firewall.service" "$T/app/"
cp "$APP_SRC/dsf-intake-firewall.sh" "$T/root/usr/local/sbin/dsf-intake-firewall"
cp "$APP_SRC/dsf-intake-firewall.service" "$T/root/etc/systemd/system/"
printf '#!/bin/bash\n[ "$*" = "is-enabled --quiet dsf-intake-firewall.service" ]\n' > "$T/bin/systemctl"
printf '#!/bin/bash\n[ "$*" = "%s check" ]\n' "$T/root/usr/local/sbin/dsf-intake-firewall" > "$T/bin/sudo"
chmod 755 "$T/bin/systemctl" "$T/bin/sudo"

# intake-backend's pin is the one whose digest is all d's: its id, State, image and /healthz have their own
# STUB_B* answers, good by default (unset); set to "" for none.
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
BD="sha256:$(printf 'd%.0s' $(seq 64))"
B="breeding-research-intake-backend"
case "$*" in
  # ensure_intake_networks (personal #2290): each dsf-intake network as breeding-research.sh makes it.
  "network inspect "*) case "${*: -1}" in
    dsf-intake-edge) echo "bridge true br-dsf-edge 10.213.3.0/29 10.213.3.1 10.213.3.4/30" ;;
    dsf-intake-backend) echo "bridge true br-dsf-back 10.213.3.8/29 10.213.3.9 10.213.3.12/30" ;;
    dsf-intake-db) echo "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" ;;
    dsf-intake-egress) echo "bridge false br-dsf-egress 10.213.3.24/29 10.213.3.25 10.213.3.28/30" ;;
    dsf-intake-vault) echo "bridge true br-dsf-vault 10.213.3.32/29 10.213.3.33 10.213.3.36/30" ;;
    dsf-intake-mail) echo "bridge false br-dsf-mail 10.213.3.40/29 10.213.3.41 10.213.3.44/30" ;;
    dsf-intake-tunnel) echo "bridge true br-dsf-tunnel 10.213.3.48/29 10.213.3.49 10.213.3.52/30" ;;
    # The Sheets job's (asyla #2472).
    dsf-sheet-vault) echo "bridge true br-dsf-svault 10.213.3.56/29 10.213.3.57 10.213.3.60/30" ;;
    dsf-sheet-db) echo "bridge true br-dsf-sdb 10.213.3.64/29 10.213.3.65 10.213.3.68/30" ;;
    dsf-sheet-relay) echo "bridge true br-dsf-srelay 10.213.3.72/29 10.213.3.73 10.213.3.76/30" ;;
    dsf-sheet-out) echo "bridge false br-dsf-sout 10.213.3.80/29 10.213.3.81 10.213.3.84/30" ;;
    *) exit 1 ;;
  esac ;;
  *" config --images") printf '%b' "${STUB_IMAGES:-}" ;;
  *" config --format json "*) printf '%s' "${STUB_CONF:-}" ;;
  "image inspect -f {{.Id}} "*"@$BD") id="${STUB_BID-$BD}"; [ -n "$id" ] || exit 1; echo "$id" ;;
  "image inspect -f {{.Id}} "*) [ -n "${STUB_ID:-}" ] || exit 1; echo "$STUB_ID" ;;
  "image inspect "*) case " ${STUB_HAVE:-} " in *" $3 "*) exit 0 ;; esac; exit 1 ;;
  "pull -q "*) exit "${STUB_PULL_RC:-0}" ;;
  "inspect -f {{.State.Status}}"*" $B") s="${STUB_BSTATE-running 2026-12-15T12:00:00Z healthy}"; [ -n "$s" ] || exit 1; echo "$s" ;;
  "inspect -f {{.State.Status}}"*) [ -n "${STUB_STATE:-}" ] || exit 1; echo "$STUB_STATE" ;;
  "inspect -f {{.Image}} $B") echo "${STUB_BRUN_ID-$BD}" ;;
  "inspect -f {{.Image}} "*) echo "${STUB_RUN_ID:-}" ;;
  "exec $B python -c "*) echo "${STUB_SECRETS-ready}" ;;
  # The bot check (asyla #2410): the backend's /healthz "turnstile", read from inside the page. STUB_BTS is
  # its answers in turn, "|" between them, the last one repeated; "" for none (the probe failed).
  "exec breeding-research-intake-page python -c "*"http://intake-backend:8090/healthz"*)
    n="$(cat "$STUB_LOG.bts" 2>/dev/null || echo 0)"; echo $((n + 1)) > "$STUB_LOG.bts"
    IFS='|' read -ra seq <<< "${STUB_BTS-on}"
    [ "${#seq[@]}" -gt 0 ] || exit 1
    [ "$n" -lt "${#seq[@]}" ] || n=$(( ${#seq[@]} - 1 ))
    [ -n "${seq[$n]}" ] || exit 1
    echo "${seq[$n]}" ;;
  "exec breeding-research-intake-page python -c "*) echo "${STUB_SAVING:-}" ;;
  *" up -d --no-deps --pull never intake-backend intake-page") exit "${STUB_UP_RC:-0}" ;;
  # refresh's other calls (ps, pull, up -d, ...): answered with nothing when the test allows them.
  *) [ -n "${STUB_ANY:-}" ] && exit 0; echo "stub: unexpected docker $*" >&2; exit 99 ;;
esac
EOF
# curl: logged; the page's public /healthz answers STUB_PTS as "turnstile" in turn (as STUB_BTS; "" for an
# answer that is not JSON), with HTTP STUB_PCODE (200), and a field that must never be printed.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >> "$STUB_LOG"
case "$*" in
  *"https://dsf-intake.asyla.org/healthz"*)
    n="$(cat "$STUB_LOG.pts" 2>/dev/null || echo 0)"; echo $((n + 1)) > "$STUB_LOG.pts"
    IFS='|' read -ra seq <<< "${STUB_PTS-on}"
    [ "$n" -lt "${#seq[@]}" ] || n=$(( ${#seq[@]} - 1 ))
    if [ "${#seq[@]}" -gt 0 ] && [ -n "${seq[$n]}" ]; then
      printf '{"status":"ok","saving":"ready","model":"never-printed-marker","turnstile":"%s"}' "${seq[$n]}"
    else printf '<html>Bad gateway</html>'; fi
    printf '\n%s' "${STUB_PCODE:-200}" ;;
esac
EOF
# sleep returns at once: a wait loop's turns cost nothing.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
chmod +x "$T/bin/docker" "$T/bin/curl" "$T/bin/sleep"

DIGEST="sha256:$(printf 'a%.0s' $(seq 64))"
BDIGEST="sha256:$(printf 'd%.0s' $(seq 64))"
OTHER="sha256:$(printf 'b%.0s' $(seq 64))"
ZERO="sha256:$(printf '0%.0s' $(seq 64))"
PIN="gitea.asyla.org/personal/breeding-research:$(printf 'c%.0s' $(seq 40))@$DIGEST"
BPIN="gitea.asyla.org/personal/breeding-research@$BDIGEST"
ZPIN="gitea.asyla.org/personal/breeding-research:$(printf '0%.0s' $(seq 40))@$ZERO"   # compose.yml's placeholders
ZBPIN="gitea.asyla.org/personal/breeding-research@$ZERO"
# conf PAGE_IMAGE PAGE_MODE [BACKEND_IMAGE [BACKEND_MODE [SITEKEY [SECRET_KV]]]]: compose's config of both
# intake services; the bot check keys only when given.
conf() {
  local pts="" bts=""
  [ -z "${5:-}" ] || pts=",\"INTAKE_TURNSTILE_SITEKEY\":\"$5\""
  [ -z "${6:-}" ] || bts=",\"INTAKE_TURNSTILE_SECRET_KV\":\"$6\""
  printf '{"services":{"intake-page":{"image":"%s","environment":{"INTAKE_SECRETS":"%s"%s}},"intake-backend":{"image":"%s","environment":{"INTAKE_BACKEND_SECRETS":"%s"%s}}}}' \
    "$1" "$2" "$pts" "${3:-$BPIN}" "${4:-spiffe}" "$bts"
}
GOOD_CONF="$(conf "$PIN" spiffe)"
TS_KV="secret/hubs/asyla/own/breeding-research-intake-turnstile-secret#value"
TS_CONF="$(conf "$PIN" spiffe "$BPIN" spiffe 0x4AAAAAAAstub "$TS_KV")"
TS_BOK_LINE="[INFO] intake-backend's bot check (Cloudflare Turnstile) is on (http://intake-backend:8090/healthz from inside intake-page: turnstile 'on')"
TS_OK_LINE="[INFO] intake-page's bot check (Cloudflare Turnstile) is on (https://dsf-intake.asyla.org/healthz: HTTP 200, turnstile 'on')"
OK_LINE="[INFO] intake-page read its backend key from OpenBao by its SPIFFE identity"
BOK_LINE="[INFO] intake-backend read its secrets from OpenBao by its SPIFFE identity"

# run_br [NAME=VALUE ...] -- SWITCH ...: OUT is stdout, ERR stderr, LOG the docker calls; the exit code.
run_br() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  rm -f "$T/log.bts" "$T/log.pts"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" BREEDING_RESEARCH_TEST_SYSROOT="$T/root" STUB_LOG="$T/log" \
    BREEDING_RESEARCH_INTAKE_WAIT_S=0 BREEDING_RESEARCH_TURNSTILE_WAIT_S=0 ${envs[@]+"${envs[@]}"} bash "$T/app/breeding-research.sh" "$@" \
    </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}

# ---- images
LATEST="gitea.asyla.org/personal/breeding-research:latest"
if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="postgres:17\n$BPIN\n$PIN\npostgres:17\n" STUB_HAVE="postgres:17" -- images \
    && [ "$OUT" = "$(printf 'postgres:17\n%s\n%s' "$BPIN" "$PIN")" ] && has "$LOG" "docker pull -q $PIN" \
    && has "$LOG" "docker pull -q $BPIN" && ! has "$LOG" "docker pull -q postgres:17" \
    && has "$ERR" "[INFO] Pulling $PIN (intake-page's digest pin: always, so it has its digest name here)" \
    && has "$ERR" "[INFO] Pulling $BPIN (intake-backend's digest pin: always, so it has its digest name here)"; then
  ok "images pulls only what is missing, and both pins, and lists each image once, on stdout only"
else bad "images" "$OUT | $ERR | $LOG"; fi

# d03's CI may have built a pinned image here under :latest only: both pins are pulled even when present.
if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="postgres:17\n$BPIN\n$PIN\n" STUB_HAVE="postgres:17 $PIN $BPIN" -- images \
    && [ "$(grep -cF "docker pull -q $PIN" <<< "$LOG")" = 1 ] && [ "$(grep -cF "docker pull -q $BPIN" <<< "$LOG")" = 1 ] \
    && ! has "$LOG" "docker image inspect $PIN" && ! has "$LOG" "docker image inspect $BPIN" \
    && ! has "$LOG" "docker pull -q postgres:17" && [ "$OUT" = "$(printf 'postgres:17\n%s\n%s' "$BPIN" "$PIN")" ]; then
  ok "images always pulls both intake digest pins, even when an image answers to them here"
else bad "images always pulls the pins" "$OUT | $ERR | $LOG"; fi

# Not digest pins (:latest lines): images pulls them only when missing, as any other image.
if run_br STUB_CONF="$(conf "$LATEST" spiffe "$LATEST")" STUB_IMAGES="$LATEST\n" STUB_HAVE="$LATEST" -- images \
    && ! has "$LOG" "docker pull" && [ "$OUT" = "$LATEST" ]; then
  ok "images: intake images that are not digest pins are pulled only when missing"
else bad "images with unpinned intake images" "$OUT | $ERR | $LOG"; fi

for zc in "$(conf "$ZPIN" spiffe)" "$(conf "$PIN" spiffe "$ZBPIN")"; do
  if run_br STUB_CONF="$zc" STUB_IMAGES="$PIN\n$BPIN\n$ZPIN\n$ZBPIN\n" -- images; then bad "images refuses the zero placeholder"
  elif has "$ERR" "is the zero placeholder digest" && [ -z "$OUT" ] && ! has "$LOG" "docker pull"; then
    ok "images refuses a zero placeholder pin ($(has "$zc" "$ZBPIN" && echo intake-backend || echo intake-page)), nothing pulled"
  else bad "images refuses the zero placeholder" "$OUT | $ERR | $LOG"; fi
done

if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="$PIN\n" STUB_HAVE="$PIN" STUB_PULL_RC=1 -- images; then
  bad "a failed pull of the pin is an error"
elif has "$ERR" "[ERROR] pulling $PIN failed" && [ -z "$OUT" ]; then ok "a failed pull (of the pin, present here): exit 1, no list"
else bad "a failed pull" "$OUT | $ERR"; fi

if run_br STUB_IMAGES="$PIN\n" -- images; then bad "images without compose's intake config is an error"
elif has "$ERR" "[ERROR] not pulling" && [ -z "$OUT" ] && ! has "$LOG" "docker pull"; then
  ok "images: compose's intake config unreadable, exit 1, nothing pulled"
else bad "images without compose's intake config" "$OUT | $ERR | $LOG"; fi

# ---- image-id
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- image-id intake-page && [ "$OUT" = "$DIGEST" ] \
    && has "$LOG" "docker image inspect -f {{.Id}} $PIN"; then
  ok "image-id intake-page prints its pinned image's id, the pin's digest"
else bad "image-id intake-page" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" -- image-id intake-backend && [ "$OUT" = "$BDIGEST" ] \
    && has "$LOG" "docker image inspect -f {{.Id}} $BPIN" && ! has "$LOG" "$PIN"; then
  ok "image-id intake-backend prints its own pinned image's id, its pin's digest"
else bad "image-id intake-backend" "$OUT | $ERR | $LOG"; fi

# The Sheets job (asyla #2472; breeding_research_holder.py sheet-deploy).
SDIGEST="sha256:$(printf 'e%.0s' $(seq 64))"
SPIN="gitea.asyla.org/personal/breeding-research:$(printf 'f%.0s' $(seq 40))@$SDIGEST"
if run_br STUB_CONF="{\"services\":{\"intake-sheet\":{\"image\":\"$SPIN\"}}}" STUB_ID="$SDIGEST" -- image-id intake-sheet \
    && [ "$OUT" = "$SDIGEST" ] && has "$LOG" "docker image inspect -f {{.Id}} $SPIN"; then
  ok "image-id intake-sheet prints its own pinned image's id, its pin's digest"
else bad "image-id intake-sheet" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="$BPIN\n$PIN\n$SPIN\n" -- images \
    && [ "$OUT" = "$(printf '%s\n%s\n%s' "$BPIN" "$PIN" "$SPIN")" ] && has "$LOG" "docker pull -q $SPIN"; then
  ok "images pulls intake-sheet's pin when it is missing, and lists it"
else bad "images with intake-sheet's pin" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$(conf gitea.asyla.org/personal/breeding-research:latest spiffe)" STUB_ID="$DIGEST" -- image-id intake-page; then
  bad "an unpinned image is refused"
elif has "$ERR" "is not pinned by digest" && [ -z "$OUT" ] && ! has "$LOG" "image inspect"; then
  ok "image-id refuses an image not pinned by digest, before any inspect"
else bad "an unpinned image is refused" "$OUT | $ERR | $LOG"; fi

for args in "intake-page|$(conf "$ZPIN" spiffe)" "intake-backend|$(conf "$PIN" spiffe "$ZBPIN")"; do
  if run_br STUB_CONF="${args#*|}" STUB_ID="$ZERO" STUB_BID="$ZERO" -- image-id "${args%%|*}"; then bad "image-id ${args%%|*} refuses the zero placeholder"
  elif has "$ERR" "is the zero placeholder digest, not a real pin" && [ -z "$OUT" ] && ! has "$LOG" "image inspect"; then
    ok "image-id ${args%%|*} refuses the zero placeholder pin, before any inspect"
  else bad "image-id ${args%%|*} refuses the zero placeholder" "$OUT | $ERR | $LOG"; fi
done

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" -- image-id intake-page; then bad "an id that is not the digest is refused"
elif has "$ERR" "has the id $OTHER, not its digest" && [ -z "$OUT" ]; then ok "image-id refuses an id that is not the pin's digest"
else bad "an id that is not the digest is refused" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_BID="$DIGEST" -- image-id intake-backend; then bad "the backend's id must be its own pin's digest"
elif has "$ERR" "has the id $DIGEST, not its digest" && [ -z "$OUT" ]; then ok "image-id intake-backend refuses an id that is not its pin's digest (the page's)"
else bad "the backend's id must be its own pin's digest" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" -- image-id intake-page; then bad "a missing image is an error"
elif has "$ERR" "no image $PIN on this host" && [ -z "$OUT" ]; then ok "image-id: no image here, exit 1"
else bad "a missing image is an error" "$OUT | $ERR"; fi

if run_br STUB_CONF='{"services":{}}' -- image-id postgres; then bad "an unknown service is an error"
elif has "$ERR" "compose.yml has no service postgres"; then ok "image-id: a service without an image, exit 1"
else bad "an unknown service is an error" "$ERR | $LOG"; fi

refused=0
for args in "" "intake-page web"; do
  # shellcheck disable=SC2086
  run_br -- image-id $args; rc=$?
  if [ "$rc" != 1 ] || [ -n "$LOG" ] || ! has "$ERR" "image-id takes one service name"; then
    refused=1; echo "  not refused: image-id $args (rc=$rc)"
  fi
done
if [ "$refused" = 0 ]; then ok "image-id takes exactly one service, nothing run otherwise"; else bad "image-id arguments"; fi

# ---- intake-up (deploy's start: intake-backend and intake-page alone)
UP_LINE="docker compose -f compose.yml up -d --no-deps --pull never intake-backend intake-page"
NOT_STARTING="[ERROR] intake-up: not starting intake-backend or intake-page"
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- intake-up \
    && [ "$(grep -c ' up ' <<< "$LOG")" = 1 ] && has "$LOG" "$UP_LINE" \
    && has "$OUT" "[INFO] Recreating intake-backend and intake-page alone on compose.yml's pins"; then
  ok "intake-up: one compose up, of intake-backend and intake-page only, --no-deps, --pull never"
else bad "intake-up" "$OUT | $ERR | $LOG"; fi

# No start value and no other service: no BREEDING_RESEARCH_PG_PASSWORD here (env -i), and nothing but the
# two pins' checks, the seven dsf-intake and four dsf-sheet network checks (personal #2290, #2379, asyla #2472;
# their -f format is net_state's, shown here as FMT) and that one up reaches docker (no ps for a password, no pull, no other service).
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- intake-up \
    && [ "$(sed -E 's/^docker network inspect -f .* (dsf-(intake|sheet)-[a-z]+)$/docker network inspect -f FMT \1/' <<< "$LOG")" \
         = "$(printf '%s\n' "docker compose -f compose.yml config --format json intake-backend" \
                "docker image inspect -f {{.Id}} $BPIN" \
                "docker compose -f compose.yml config --format json intake-page" \
                "docker image inspect -f {{.Id}} $PIN" \
                "docker network inspect -f FMT dsf-intake-edge" "docker network inspect -f FMT dsf-intake-backend" \
                "docker network inspect -f FMT dsf-intake-db" "docker network inspect -f FMT dsf-intake-egress" \
                "docker network inspect -f FMT dsf-intake-vault" "docker network inspect -f FMT dsf-intake-mail" \
                "docker network inspect -f FMT dsf-intake-tunnel" \
                "docker network inspect -f FMT dsf-sheet-vault" "docker network inspect -f FMT dsf-sheet-db" \
                "docker network inspect -f FMT dsf-sheet-relay" "docker network inspect -f FMT dsf-sheet-out" \
                "$UP_LINE")" ] \
    && ! has "$ERR" "BREEDING_RESEARCH_PG_PASSWORD"; then
  ok "intake-up needs no start value: no pg_password, no pull, nothing else run"
else bad "intake-up needs no start value" "$ERR | $LOG"; fi

for img in "$LATEST" "gitea.asyla.org/personal/breeding-research:$(printf 'c%.0s' $(seq 40))"; do
  if run_br STUB_CONF="$(conf "$img" spiffe)" STUB_ID="$DIGEST" -- intake-up; then bad "intake-up refuses $img"
  elif has "$ERR" "is not pinned by digest" && has "$ERR" "$NOT_STARTING" \
      && ! has "$LOG" " up " && ! has "$LOG" "{{.Id}} $img"; then
    ok "intake-up refuses a non-digest intake-page pin ($img), starts nothing"
  else bad "intake-up refuses $img" "$ERR | $LOG"; fi
  if run_br STUB_CONF="$(conf "$PIN" spiffe "$img")" STUB_ID="$DIGEST" -- intake-up; then bad "intake-up refuses backend $img"
  elif has "$ERR" "is not pinned by digest" && has "$ERR" "$NOT_STARTING" && ! has "$LOG" " up " \
      && ! has "$LOG" "image inspect"; then
    ok "intake-up refuses a non-digest intake-backend pin ($img), starts nothing"
  else bad "intake-up refuses backend $img" "$ERR | $LOG"; fi
done

for zc in "$(conf "$ZPIN" spiffe)" "$(conf "$PIN" spiffe "$ZBPIN")"; do
  if run_br STUB_CONF="$zc" STUB_ID="$DIGEST" -- intake-up; then bad "intake-up refuses the zero placeholder"
  elif has "$ERR" "is the zero placeholder digest" && has "$ERR" "$NOT_STARTING" && ! has "$LOG" " up "; then
    ok "intake-up refuses a zero placeholder pin ($(has "$zc" "$ZBPIN" && echo intake-backend || echo intake-page)), starts nothing"
  else bad "intake-up refuses the zero placeholder" "$ERR | $LOG"; fi
done

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" -- intake-up; then bad "intake-up refuses an id that is not the digest"
elif has "$ERR" "not its digest" && ! has "$LOG" " up "; then ok "intake-up refuses an intake-page image here whose id is not the pin's digest"
else bad "intake-up refuses an id that is not the digest" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_BID="$OTHER" -- intake-up; then bad "intake-up refuses a backend id that is not the digest"
elif has "$ERR" "has the id $OTHER, not its digest" && ! has "$LOG" " up "; then ok "intake-up refuses an intake-backend image here whose id is not its pin's digest"
else bad "intake-up refuses a backend id that is not the digest" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" -- intake-up; then bad "intake-up without the pinned page image here"
elif has "$ERR" "no image $PIN on this host" && ! has "$LOG" " up "; then ok "intake-up: the page's pin not here (no pull), exit 1, nothing started"
else bad "intake-up without the pinned page image here" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_BID="" -- intake-up; then bad "intake-up without the pinned backend image here"
elif has "$ERR" "no image $BPIN on this host" && ! has "$LOG" " up "; then ok "intake-up: the backend's pin not here (no pull), exit 1, nothing started"
else bad "intake-up without the pinned backend image here" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_UP_RC=1 -- intake-up; then bad "a failed compose up is an error"
else ok "intake-up: compose up fails, exit 1"; fi

run_br -- intake-up extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-up stands alone"; then ok "intake-up stands alone (exit 2, nothing run)"
else bad "intake-up stands alone" "rc=$rc $ERR"; fi

# ---- intake-verify
HEALTHY="running 2026-12-15T12:00:00Z healthy"
GOOD_PAGE=(STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready)
if run_br "${GOOD_PAGE[@]}" -- intake-verify \
    && has "$OUT" "$OK_LINE (saving ready; started 2026-12-15T12:00:00Z; image $DIGEST)" \
    && has "$OUT" "[INFO] intake-page healthy on compose.yml's image $DIGEST" \
    && has "$OUT" "$BOK_LINE (secrets ready; started 2026-12-15T12:00:00Z; image $BDIGEST)" \
    && has "$OUT" "[INFO] intake-backend healthy on compose.yml's image $BDIGEST" \
    && [ "$(grep -nF "$OK_LINE" <<< "$OUT" | cut -d: -f1)" -lt "$(grep -nF "$BOK_LINE" <<< "$OUT" | cut -d: -f1)" ]; then
  ok "intake-verify: both healthy on their pinned images and ready: the page's OK line, then the backend's"
else bad "intake-verify" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$(conf "$PIN" env)" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify; then
  bad "INTAKE_SECRETS other than spiffe is refused"
elif has "$ERR" "does not give intake-page INTAKE_SECRETS=spiffe" && ! has "$OUT" "$OK_LINE"; then
  ok "intake-verify refuses INTAKE_SECRETS other than spiffe"
else bad "INTAKE_SECRETS other than spiffe is refused" "$OUT | $ERR"; fi

if run_br STUB_CONF="$(conf "$PIN" spiffe "$BPIN" env)" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify; then
  bad "INTAKE_BACKEND_SECRETS other than spiffe is refused"
elif has "$ERR" "does not give intake-backend INTAKE_BACKEND_SECRETS=spiffe" && ! has "$OUT" "$OK_LINE" && ! has "$OUT" "$BOK_LINE"; then
  ok "intake-verify refuses INTAKE_BACKEND_SECRETS other than spiffe, before either OK line"
else bad "INTAKE_BACKEND_SECRETS other than spiffe is refused" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" STUB_STATE="$HEALTHY" STUB_RUN_ID="$OTHER" STUB_SAVING=ready -- intake-verify; then
  bad "intake-verify refuses an id that is not the digest"
elif has "$ERR" "not its digest" && ! has "$OUT" "$OK_LINE" && ! has "$LOG" "docker inspect"; then
  ok "intake-verify refuses an id that is not the pin's digest, before the container"
else bad "intake-verify refuses an id that is not the digest" "$OUT | $ERR"; fi

if run_br "${GOOD_PAGE[@]}" STUB_BID="$OTHER" -- intake-verify; then bad "intake-verify refuses a backend id that is not its digest"
elif has "$ERR" "has the id $OTHER, not its digest" && ! has "$OUT" "$OK_LINE" && ! has "$LOG" "docker inspect"; then
  ok "intake-verify refuses a backend id that is not its pin's digest, before either container"
else bad "intake-verify refuses a backend id that is not its digest" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="running 2026-12-15T12:00:00Z starting" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify; then
  bad "an unhealthy intake-page fails"
elif has "$ERR" "intake-page is running (starting), not running and healthy after 0 s" && ! has "$OUT" "$OK_LINE"; then
  ok "intake-verify: not healthy within the wait, exit 1"
else bad "an unhealthy intake-page fails" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- intake-verify; then bad "no container fails"
elif has "$ERR" "no container breeding-research-intake-page"; then ok "intake-verify: no container, exit 1"
else bad "no container fails" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$OTHER" STUB_SAVING=ready -- intake-verify; then
  bad "another running image fails"
elif has "$ERR" "runs the image $OTHER, not compose.yml's $DIGEST" && ! has "$OUT" "$OK_LINE"; then
  ok "intake-verify: a container on another image, exit 1"
else bad "another running image fails" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING="no key" -- intake-verify; then
  bad "saving not ready fails"
elif has "$ERR" "says saving 'no key', not 'ready', after 0 s" && has "$ERR" "breeding_research_holder.py" \
    && ! has "$OUT" "$OK_LINE" && ! has "$OUT" "$BOK_LINE"; then
  ok "intake-verify: /healthz saving not ready, exit 1, names the holder script"
else bad "saving not ready fails" "$OUT | $ERR"; fi

# The backend after the page: the page's OK line is printed, the backend's is not (the holder needs both).
if run_br "${GOOD_PAGE[@]}" STUB_SECRETS="no secrets" -- intake-verify; then bad "backend secrets not ready fails"
elif has "$ERR" "intake-backend's /healthz says secrets 'no secrets', not 'ready', after 0 s" \
    && has "$ERR" "breeding_research_holder.py" && has "$OUT" "$OK_LINE" && ! has "$OUT" "$BOK_LINE"; then
  ok "intake-verify: backend /healthz secrets not ready, exit 1, the page's OK line only"
else bad "backend secrets not ready fails" "$OUT | $ERR"; fi

if run_br "${GOOD_PAGE[@]}" STUB_BSTATE="running 2026-12-15T12:00:00Z starting" -- intake-verify; then bad "an unhealthy intake-backend fails"
elif has "$ERR" "intake-backend is running (starting), not running and healthy after 0 s" && ! has "$OUT" "$BOK_LINE"; then
  ok "intake-verify: backend not healthy within the wait, exit 1, no backend OK line"
else bad "an unhealthy intake-backend fails" "$OUT | $ERR"; fi

if run_br "${GOOD_PAGE[@]}" STUB_BSTATE="" -- intake-verify; then bad "no backend container fails"
elif has "$ERR" "no container breeding-research-intake-backend" && ! has "$OUT" "$BOK_LINE"; then ok "intake-verify: no backend container, exit 1"
else bad "no backend container fails" "$OUT | $ERR"; fi

if run_br "${GOOD_PAGE[@]}" STUB_BRUN_ID="$OTHER" -- intake-verify; then bad "a backend on another image fails"
elif has "$ERR" "intake-backend runs the image $OTHER, not compose.yml's $BDIGEST" && ! has "$OUT" "$BOK_LINE"; then
  ok "intake-verify: a backend container on another image, exit 1"
else bad "a backend on another image fails" "$OUT | $ERR"; fi

# ---- intake-verify: the bot check (Cloudflare Turnstile, asyla #2410)
# not_printed: neither the compose key's value nor any other /healthz field reaches the output.
not_printed() { ! has "$OUT$ERR" "$TS_KV" && ! has "$OUT$ERR" "0x4AAAAAAAstub" && ! has "$OUT$ERR" "never-printed-marker"; }
TS_PAGE=(STUB_CONF="$TS_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready)

if run_br "${GOOD_PAGE[@]}" -- intake-verify && ! has "$LOG" "intake-backend:8090" && ! has "$LOG" "dsf-intake.asyla.org" \
    && has "$OUT" "compose gives intake-backend no INTAKE_TURNSTILE_SECRET_KV: its bot check is off, not read" \
    && has "$OUT" "compose gives intake-page no INTAKE_TURNSTILE_SITEKEY: its bot check is off, not read"; then
  ok "intake-verify: no bot check key in compose: neither /healthz is read for it"
else bad "intake-verify without the bot check keys" "$OUT | $ERR | $LOG"; fi

if run_br "${TS_PAGE[@]}" -- intake-verify && has "$OUT" "$TS_BOK_LINE" && has "$OUT" "$TS_OK_LINE" \
    && has "$OUT" "$BOK_LINE" \
    && [ "$(grep -nF "$BOK_LINE" <<< "$OUT" | cut -d: -f1)" -lt "$(grep -nF "$TS_BOK_LINE" <<< "$OUT" | cut -d: -f1)" ] \
    && [ "$(grep -nF "$TS_BOK_LINE" <<< "$OUT" | cut -d: -f1)" -lt "$(grep -nF "$TS_OK_LINE" <<< "$OUT" | cut -d: -f1)" ] \
    && has "$LOG" "docker exec breeding-research-intake-page python -c" \
    && has "$LOG" "curl -s --max-time 10 -w" && has "$LOG" "https://dsf-intake.asyla.org/healthz" && not_printed; then
  ok "intake-verify: both bot checks on: the backend's line (from inside the page), then the page's public one; no value"
else bad "intake-verify: both bot checks on" "$OUT | $ERR | $LOG"; fi

if run_br "${TS_PAGE[@]}" BREEDING_RESEARCH_TURNSTILE_WAIT_S=60 STUB_BTS="|waiting for the Turnstile secret in OpenBao|on" \
    STUB_PTS="|on" -- intake-verify \
    && has "$OUT" "$TS_BOK_LINE" && has "$OUT" "$TS_OK_LINE" && [ "$(cat "$T/log.bts")" = 3 ] && [ "$(cat "$T/log.pts")" = 2 ]; then
  ok "intake-verify: no answer and 'waiting ...' are read again within the wait, then on"
else bad "intake-verify waits for the bot check" "$OUT | $ERR | $LOG"; fi

if run_br "${TS_PAGE[@]}" STUB_BTS="waiting for the Turnstile secret in OpenBao" -- intake-verify; then
  bad "a backend still waiting fails"
elif has "$ERR" "intake-backend's /healthz (from inside intake-page) says turnstile 'waiting for the Turnstile secret in OpenBao', not 'on'" \
    && has "$ERR" "every \"send code\" is refused" && has "$OUT" "$BOK_LINE" && ! has "$OUT" "$TS_BOK_LINE" \
    && ! has "$LOG" "dsf-intake.asyla.org" && not_printed; then
  ok "intake-verify: the backend still 'waiting ...' after the wait: exit 1, the page's not read"
else bad "a backend still waiting fails" "$OUT | $ERR"; fi

for w in off "misconfigured: no hostname to check tokens against (INTAKE_TURNSTILE_HOSTNAME or INTAKE_MAIL_PAGE_URL is not a hostname or https:// address)"; do
  if run_br "${TS_PAGE[@]}" BREEDING_RESEARCH_TURNSTILE_WAIT_S=60 STUB_BTS="$w|on" -- intake-verify; then
    bad "a backend saying $w fails at once"
  elif has "$ERR" "says turnstile '$w', not 'on'" && [ "$(cat "$T/log.bts")" = 1 ] && ! has "$OUT" "$TS_BOK_LINE"; then
    ok "intake-verify: the backend says '${w:0:20}...': exit 1 at once, no waiting"
  else bad "a backend saying $w fails at once" "$OUT | $ERR"; fi
done

if run_br "${TS_PAGE[@]}" STUB_BTS="" -- intake-verify; then bad "no answer from the backend fails"
elif has "$ERR" "says turnstile 'no answer', not 'on'"; then ok "intake-verify: no answer from the backend's /healthz, exit 1"
else bad "no answer from the backend fails" "$OUT | $ERR"; fi

if run_br "${TS_PAGE[@]}" BREEDING_RESEARCH_TURNSTILE_WAIT_S=60 STUB_PTS='on <b>x</b>|on' -- intake-verify; then
  bad "words outside the field's alphabet fail"
elif has "$ERR" "turnstile 'unexpected', not 'on'" && ! has "$ERR" "<b>" && [ "$(cat "$T/log.pts")" = 1 ]; then
  ok "intake-verify: the page's turnstile outside its alphabet reads 'unexpected': exit 1 at once, not shown"
else bad "words outside the field's alphabet fail" "$OUT | $ERR"; fi

if run_br "${TS_PAGE[@]}" STUB_PTS=off -- intake-verify; then bad "a page saying off fails"
elif has "$ERR" "intake-page's https://dsf-intake.asyla.org/healthz answers HTTP 200, turnstile 'off', not 'on'" \
    && has "$OUT" "$TS_BOK_LINE" && ! has "$OUT" "$TS_OK_LINE" && not_printed; then
  ok "intake-verify: the page's public /healthz says off: exit 1, after the backend's line"
else bad "a page saying off fails" "$OUT | $ERR"; fi

if run_br "${TS_PAGE[@]}" STUB_PTS="" STUB_PCODE=502 -- intake-verify; then bad "a page answering 502 fails"
elif has "$ERR" "answers HTTP 502, turnstile 'no answer', not 'on'" && ! has "$ERR" "Bad gateway"; then
  ok "intake-verify: the page's public /healthz answers 502: exit 1, its body not shown"
else bad "a page answering 502 fails" "$OUT | $ERR"; fi

if run_br "${TS_PAGE[@]}" STUB_PTS="" -- intake-verify; then bad "a page answering what is not JSON fails"
elif has "$ERR" "answers HTTP 200, turnstile 'no answer', not 'on'" && ! has "$ERR" "Bad gateway"; then
  ok "intake-verify: the page's public /healthz is not its JSON: exit 1"
else bad "a page answering what is not JSON fails" "$OUT | $ERR"; fi

if run_br STUB_CONF="$(conf "$PIN" spiffe "$BPIN" spiffe 0x4AAAAAAAstub)" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" \
    STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify \
    && has "$OUT" "compose gives intake-backend no INTAKE_TURNSTILE_SECRET_KV" && ! has "$LOG" "intake-backend:8090" \
    && has "$OUT" "$TS_OK_LINE"; then
  ok "intake-verify: only the page's key set: only the page's bot check read"
else bad "intake-verify with the page's key only" "$OUT | $ERR | $LOG"; fi

run_br -- intake-verify extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-verify stands alone"; then ok "intake-verify stands alone (exit 2, nothing run)"
else bad "intake-verify stands alone" "rc=$rc $ERR"; fi

# ---- verify and refresh (host-maintenance's weekly refresh runs both) never run the identity check
body="$(sed -n '/^do_verify() {/,/^}/p' "$APP_SRC/breeding-research.sh")"
if [ -n "$body" ] && ! has "$body" "intake_verify" && ! has "$body" "pinned_image_id"; then
  ok "verify's code does not run intake-verify"
else bad "verify's code does not run intake-verify"; fi

# Run through the dispatch: intake-verify's first docker call is compose's intake config, then the
# containers' State and /healthz; none may appear. The stub would answer them as healthy and ready.
NO_IDENTITY_CHECK=("${GOOD_PAGE[@]}")
identity_checked() { has "$LOG" "config --format json" || has "$LOG" "{{.State" || has "$LOG" "exec breeding-research-intake-" \
  || has "$OUT$ERR" "$OK_LINE" || has "$OUT$ERR" "$BOK_LINE" || has "$OUT$ERR" "intake-page healthy" \
  || has "$OUT$ERR" "intake-backend healthy"; }
if run_br "${NO_IDENTITY_CHECK[@]}" -- verify && has "$LOG" "curl -sf http://127.0.0.1:8080/healthz" && ! identity_checked; then
  ok "verify (dispatched) runs no intake-verify"
else bad "verify (dispatched) runs no intake-verify" "$OUT | $ERR | $LOG"; fi

if run_br "${NO_IDENTITY_CHECK[@]}" STUB_ANY=1 BREEDING_RESEARCH_PG_PASSWORD=stub -- refresh \
    && has "$LOG" "docker compose -f compose.yml pull" && [ "$(tail -n 1 <<< "$LOG")" = "docker compose -f compose.yml up -d" ] \
    && ! identity_checked; then
  ok "refresh (dispatched) runs to its whole-project up and runs no intake-verify"
else bad "refresh (dispatched) runs no intake-verify" "$OUT | $ERR | $LOG"; fi

exit "$fail"
