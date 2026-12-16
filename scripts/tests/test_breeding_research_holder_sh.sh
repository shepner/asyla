#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh images, `image-id SERVICE`, intake-up and intake-verify
# (breeding_research_holder.py's, asyla #2272) against a docker stub: images pulls what is missing, and
# intake-page's digest pin every time, and lists compose.yml's images once each on stdout; image-id prints
# the pinned image's id only when it is the pin's digest; intake-up recreates intake-page alone
# (--no-deps, --pull never), with no start value, and refuses a non-digest pin; intake-verify prints its OK
# line only for a healthy intake-page on the pinned image, with INTAKE_SECRETS=spiffe and /healthz saving
# "ready", and neither verify nor refresh runs it.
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
cp "$APP_SRC/compose.yml" "$APP_SRC/breeding-research.sh" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"

cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
case "$*" in
  # ensure_intake_networks (personal #2290): each dsf-intake network as breeding-research.sh makes it.
  "network inspect "*) case "${*: -1}" in
    dsf-intake-edge) echo "bridge true br-dsf-edge 10.213.3.0/29 10.213.3.1 10.213.3.4/30" ;;
    dsf-intake-backend) echo "bridge true br-dsf-back 10.213.3.8/29 10.213.3.9 10.213.3.12/30" ;;
    dsf-intake-db) echo "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" ;;
    dsf-intake-egress) echo "bridge false br-dsf-egress 10.213.3.24/29 10.213.3.25 10.213.3.28/30" ;;
    *) exit 1 ;;
  esac ;;
  *" config --images") printf '%b' "${STUB_IMAGES:-}" ;;
  *" config --format json "*) printf '%s' "${STUB_CONF:-}" ;;
  "image inspect -f {{.Id}} "*) [ -n "${STUB_ID:-}" ] || exit 1; echo "$STUB_ID" ;;
  "image inspect "*) case " ${STUB_HAVE:-} " in *" $3 "*) exit 0 ;; esac; exit 1 ;;
  "pull -q "*) exit "${STUB_PULL_RC:-0}" ;;
  "inspect -f {{.State.Status}}"*) [ -n "${STUB_STATE:-}" ] || exit 1; echo "$STUB_STATE" ;;
  "inspect -f {{.Image}} "*) echo "${STUB_RUN_ID:-}" ;;
  "exec breeding-research-intake-page python -c "*) echo "${STUB_SAVING:-}" ;;
  *" up -d --no-deps --pull never intake-page") exit "${STUB_UP_RC:-0}" ;;
  # refresh's other calls (ps, pull, up -d, ...): answered with nothing when the test allows them.
  *) [ -n "${STUB_ANY:-}" ] && exit 0; echo "stub: unexpected docker $*" >&2; exit 99 ;;
esac
EOF
printf '#!/bin/sh\necho "curl $*" >> "$STUB_LOG"\n' > "$T/bin/curl"
chmod +x "$T/bin/docker" "$T/bin/curl"

DIGEST="sha256:$(printf 'a%.0s' $(seq 64))"
OTHER="sha256:$(printf 'b%.0s' $(seq 64))"
PIN="gitea.asyla.org/personal/breeding-research:$(printf 'c%.0s' $(seq 40))@$DIGEST"
conf() { printf '{"services":{"intake-page":{"image":"%s","environment":{"INTAKE_SECRETS":"%s"}}}}' "$1" "$2"; }
GOOD_CONF="$(conf "$PIN" spiffe)"
OK_LINE="[INFO] intake-page read its backend key from OpenBao by its SPIFFE identity"

# run_br [NAME=VALUE ...] -- SWITCH ...: OUT is stdout, ERR stderr, LOG the docker calls; the exit code.
run_br() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    BREEDING_RESEARCH_INTAKE_WAIT_S=0 ${envs[@]+"${envs[@]}"} bash "$T/app/breeding-research.sh" "$@" \
    </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}

# ---- images
LATEST="gitea.asyla.org/personal/breeding-research:latest"
if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="postgres:17\n$PIN\npostgres:17\n" STUB_HAVE="postgres:17" -- images \
    && [ "$OUT" = "$(printf 'postgres:17\n%s' "$PIN")" ] && has "$LOG" "docker pull -q $PIN" \
    && ! has "$LOG" "docker pull -q postgres:17" \
    && has "$ERR" "[INFO] Pulling $PIN (intake-page's digest pin: always, so it has its digest name here)"; then
  ok "images pulls only what is missing and lists each image once, on stdout only"
else bad "images" "$OUT | $ERR | $LOG"; fi

# d03's CI may have built the pinned image here under :latest only: the pin is pulled even when present.
if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="postgres:17\n$PIN\n" STUB_HAVE="postgres:17 $PIN" -- images \
    && [ "$(grep -cF "docker pull -q $PIN" <<< "$LOG")" = 1 ] && ! has "$LOG" "docker image inspect $PIN" \
    && ! has "$LOG" "docker pull -q postgres:17" && [ "$OUT" = "$(printf 'postgres:17\n%s' "$PIN")" ]; then
  ok "images always pulls intake-page's digest pin, even when an image answers to it here"
else bad "images always pulls the pin" "$OUT | $ERR | $LOG"; fi

# Not a digest pin (today's :latest line): images pulls it only when missing, as any other image.
if run_br STUB_CONF="$(conf "$LATEST" spiffe)" STUB_IMAGES="$LATEST\n" STUB_HAVE="$LATEST" -- images \
    && ! has "$LOG" "docker pull" && [ "$OUT" = "$LATEST" ]; then
  ok "images: an intake-page image that is not a digest pin is pulled only when missing"
else bad "images with an unpinned intake-page" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_IMAGES="$PIN\n" STUB_HAVE="$PIN" STUB_PULL_RC=1 -- images; then
  bad "a failed pull of the pin is an error"
elif has "$ERR" "[ERROR] pulling $PIN failed" && [ -z "$OUT" ]; then ok "a failed pull (of the pin, present here): exit 1, no list"
else bad "a failed pull" "$OUT | $ERR"; fi

if run_br STUB_IMAGES="$PIN\n" -- images; then bad "images without compose's intake-page config is an error"
elif has "$ERR" "[ERROR] not pulling" && [ -z "$OUT" ] && ! has "$LOG" "docker pull"; then
  ok "images: compose's intake-page config unreadable, exit 1, nothing pulled"
else bad "images without compose's intake-page config" "$OUT | $ERR | $LOG"; fi

# ---- image-id
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- image-id intake-page && [ "$OUT" = "$DIGEST" ] \
    && has "$LOG" "docker image inspect -f {{.Id}} $PIN"; then
  ok "image-id prints the pinned image's id, the pin's digest"
else bad "image-id" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$(conf gitea.asyla.org/personal/breeding-research:latest spiffe)" STUB_ID="$DIGEST" -- image-id intake-page; then
  bad "an unpinned image is refused"
elif has "$ERR" "is not pinned by digest" && [ -z "$OUT" ] && ! has "$LOG" "image inspect"; then
  ok "image-id refuses an image not pinned by digest, before any inspect"
else bad "an unpinned image is refused" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" -- image-id intake-page; then bad "an id that is not the digest is refused"
elif has "$ERR" "has the id $OTHER, not its digest" && [ -z "$OUT" ]; then ok "image-id refuses an id that is not the pin's digest"
else bad "an id that is not the digest is refused" "$OUT | $ERR"; fi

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

# ---- intake-up (deploy's start: intake-page alone)
UP_LINE="docker compose -f compose.yml up -d --no-deps --pull never intake-page"
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- intake-up \
    && [ "$(grep -c ' up ' <<< "$LOG")" = 1 ] && has "$LOG" "$UP_LINE" \
    && has "$OUT" "[INFO] Recreating intake-page alone on compose.yml's pin"; then
  ok "intake-up: one compose up, of intake-page only, --no-deps, --pull never"
else bad "intake-up" "$OUT | $ERR | $LOG"; fi

# No start value and no other service: no BREEDING_RESEARCH_PG_PASSWORD here (env -i), and nothing but the
# pin's checks, the four dsf-intake network checks (personal #2290; their -f format is net_state's, shown
# here as FMT) and that one up reaches docker (no ps for a password, no pull, no other service).
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" -- intake-up \
    && [ "$(sed -E 's/^docker network inspect -f .* (dsf-intake-[a-z]+)$/docker network inspect -f FMT \1/' <<< "$LOG")" \
         = "$(printf '%s\n' "docker compose -f compose.yml config --format json intake-page" \
                "docker image inspect -f {{.Id}} $PIN" \
                "docker network inspect -f FMT dsf-intake-edge" "docker network inspect -f FMT dsf-intake-backend" \
                "docker network inspect -f FMT dsf-intake-db" "docker network inspect -f FMT dsf-intake-egress" \
                "$UP_LINE")" ] \
    && ! has "$ERR" "BREEDING_RESEARCH_PG_PASSWORD"; then
  ok "intake-up needs no start value: no pg_password, no pull, nothing else run"
else bad "intake-up needs no start value" "$ERR | $LOG"; fi

for img in "$LATEST" "gitea.asyla.org/personal/breeding-research:$(printf 'c%.0s' $(seq 40))"; do
  if run_br STUB_CONF="$(conf "$img" spiffe)" STUB_ID="$DIGEST" -- intake-up; then bad "intake-up refuses $img"
  elif has "$ERR" "is not pinned by digest" && has "$ERR" "[ERROR] intake-up: not starting intake-page" \
      && ! has "$LOG" " up " && ! has "$LOG" "image inspect"; then
    ok "intake-up refuses a non-digest pin ($img), starts nothing"
  else bad "intake-up refuses $img" "$ERR | $LOG"; fi
done

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" -- intake-up; then bad "intake-up refuses an id that is not the digest"
elif has "$ERR" "not its digest" && ! has "$LOG" " up "; then ok "intake-up refuses an image here whose id is not the pin's digest"
else bad "intake-up refuses an id that is not the digest" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" -- intake-up; then bad "intake-up without the pinned image here"
elif has "$ERR" "no image $PIN on this host" && ! has "$LOG" " up "; then ok "intake-up: the pin not here (no pull), exit 1, nothing started"
else bad "intake-up without the pinned image here" "$ERR | $LOG"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_UP_RC=1 -- intake-up; then bad "a failed compose up is an error"
else ok "intake-up: compose up fails, exit 1"; fi

run_br -- intake-up extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-up stands alone"; then ok "intake-up stands alone (exit 2, nothing run)"
else bad "intake-up stands alone" "rc=$rc $ERR"; fi

# ---- intake-verify
HEALTHY="running 2026-12-15T12:00:00Z healthy"
if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify \
    && has "$OUT" "$OK_LINE (saving ready; started 2026-12-15T12:00:00Z; image $DIGEST)" \
    && has "$OUT" "[INFO] intake-page healthy on compose.yml's image $DIGEST"; then
  ok "intake-verify: healthy on the pinned image, saving ready: its OK line"
else bad "intake-verify" "$OUT | $ERR | $LOG"; fi

if run_br STUB_CONF="$(conf "$PIN" env)" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready -- intake-verify; then
  bad "INTAKE_SECRETS other than spiffe is refused"
elif has "$ERR" "does not give intake-page INTAKE_SECRETS=spiffe" && ! has "$OUT" "$OK_LINE"; then
  ok "intake-verify refuses INTAKE_SECRETS other than spiffe"
else bad "INTAKE_SECRETS other than spiffe is refused" "$OUT | $ERR"; fi

if run_br STUB_CONF="$GOOD_CONF" STUB_ID="$OTHER" STUB_STATE="$HEALTHY" STUB_RUN_ID="$OTHER" STUB_SAVING=ready -- intake-verify; then
  bad "intake-verify refuses an id that is not the digest"
elif has "$ERR" "not its digest" && ! has "$OUT" "$OK_LINE" && ! has "$LOG" "docker inspect"; then
  ok "intake-verify refuses an id that is not the pin's digest, before the container"
else bad "intake-verify refuses an id that is not the digest" "$OUT | $ERR"; fi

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
    && ! has "$OUT" "$OK_LINE"; then
  ok "intake-verify: /healthz saving not ready, exit 1, names the holder script"
else bad "saving not ready fails" "$OUT | $ERR"; fi

run_br -- intake-verify extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-verify stands alone"; then ok "intake-verify stands alone (exit 2, nothing run)"
else bad "intake-verify stands alone" "rc=$rc $ERR"; fi

# ---- verify and refresh (host-maintenance's weekly refresh runs both) never run the identity check
body="$(sed -n '/^do_verify() {/,/^}/p' "$APP_SRC/breeding-research.sh")"
if [ -n "$body" ] && ! has "$body" "intake_verify" && ! has "$body" "pinned_image_id"; then
  ok "verify's code does not run intake-verify"
else bad "verify's code does not run intake-verify"; fi

# Run through the dispatch: intake-verify's first docker call is compose's intake-page config, then the
# container's State and /healthz; none may appear. The stub would answer them as a healthy, ready page.
NO_IDENTITY_CHECK=(STUB_CONF="$GOOD_CONF" STUB_ID="$DIGEST" STUB_STATE="$HEALTHY" STUB_RUN_ID="$DIGEST" STUB_SAVING=ready)
identity_checked() { has "$LOG" "config --format json" || has "$LOG" "{{.State" || has "$LOG" "exec breeding-research-intake-page" \
  || has "$OUT$ERR" "$OK_LINE" || has "$OUT$ERR" "intake-page healthy"; }
if run_br "${NO_IDENTITY_CHECK[@]}" -- verify && has "$LOG" "curl -sf http://127.0.0.1:8080/healthz" && ! identity_checked; then
  ok "verify (dispatched) runs no intake-verify"
else bad "verify (dispatched) runs no intake-verify" "$OUT | $ERR | $LOG"; fi

if run_br "${NO_IDENTITY_CHECK[@]}" STUB_ANY=1 BREEDING_RESEARCH_PG_PASSWORD=stub -- refresh \
    && has "$LOG" "docker compose -f compose.yml pull" && [ "$(tail -n 1 <<< "$LOG")" = "docker compose -f compose.yml up -d" ] \
    && ! identity_checked; then
  ok "refresh (dispatched) runs to its whole-project up and runs no intake-verify"
else bad "refresh (dispatched) runs no intake-verify" "$OUT | $ERR | $LOG"; fi

exit "$fail"
