#!/bin/bash
# The "Dog research" Google Sheet job (asyla #2579) in d03/apps/breeding-research/breeding-research.sh, offline,
# against stubs of docker, sudo and systemctl: research-up starts dog-research alone and makes, joins and moves
# nothing else; each refusal starts nothing; a relay or Caddy that is wrong is a warning with the job off and a
# refusal with any other value; no value is read or printed. Then `jobs` for dog_research, the job's folder made
# before compose starts anything, image-id, research-verify's words, and the pin in compose.yml.
# The services, their images and DOG_RESEARCH are read from a copy of the real compose.yml, with a digest in
# dog-research's pin while the real one is the zero placeholder.
# Run: bash scripts/tests/test_breeding_research_research_up_sh.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }
line() { grep -qxF -- "$2" <<< "$1"; }

JOBS="$T/dl/breeding-research/jobs"
FW_BIN="$T/root/usr/local/sbin/dsf-intake-firewall"
mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1" "$T/nets" "$T/on" "$T/src" \
  "$T/root/usr/local/sbin" "$T/root/etc/systemd/system"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/breeding-research.sh" "$APP_SRC/dsf-intake-firewall.sh" "$APP_SRC/dsf-intake-firewall.service" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"
cp "$APP_SRC/dsf-intake-firewall.service" "$T/root/etc/systemd/system/"
echo "FROM scratch" > "$T/src/Dockerfile"

stub() { { echo '#!/bin/bash'; cat; } > "$T/bin/$1"; chmod 755 "$T/bin/$1"; }

stub systemctl <<'X'
echo "systemctl $*" >> "$STUB_LOG"
[ "$1" = is-enabled ]
X
# The installed firewall script's check: clean, or $STUB_FW_BAD.
stub sudo <<'X'
echo "sudo $*" | sed "s#$T/root##g" >> "$STUB_LOG"
[ "$*" = "$T/root/usr/local/sbin/dsf-intake-firewall check" ] || exit 99
[ -z "${STUB_FW_BAD:-}" ] || { echo "$STUB_FW_BAD"; exit 1; }
X
# Networks are files in $T/nets holding net_state's line. $T/pg_ip and $T/caddy_ip hold the container's address
# on its dsf-sheet network ("-": not on it; an absent file: no such container, for which `docker inspect -f`
# prints an empty line and fails), $T/relay_ip and $T/relay_state the relay's, $T/on/NETWORK the addresses and
# names of the containers on it. An image is here unless $STUB_NO_NAME has it and no pull has brought it; REF's digest is its id (Docker 29).
stub docker <<'X'
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
here() { case " ${STUB_NO_NAME:-} " in *" $1 "*) grep -qxF -- "$1" "$T/pulled" 2>/dev/null ;; esac; }
addr() { if [ -e "$1" ]; then cat "$1"; else echo; exit 1; fi; }
field() {   # SERVICE KEY: its image, or an environment entry, from compose.yml
  awk -v s="  $1:" -v k="$2" '$0 == s { f = 1; next } f && /^  [a-z]/ { f = 0 }
    f && k == "image" && /^    image:/ { print $2; exit }
    f && index($0, "      - " k "=") == 1 { print substr($0, length(k) + 10); exit }' "$T/app/compose.yml"
}
folder() { [ -d "$T/dl/breeding-research/jobs/dog_research" ] && echo "folder there" >> "$STUB_LOG"; }
case "$*" in
  "network inspect "*.Containers*) [ -z "${STUB_NO_HOLDERS:-}" ] || exit 1; cat "$T/on/${*: -1}" 2>/dev/null || true ;;
  "network inspect "*) cat "$T/nets/${*: -1}" 2>/dev/null ;;
  *" ps -q --status running postgres") [ -n "${STUB_NO_PG:-}" ] || echo pgid ;;
  *" ps -aq "*) ;;
  "inspect -f "*'"dsf-sheet-db"'*" breeding-research-postgres") addr "$T/pg_ip" ;;
  "inspect -f "*'"dsf-sheet-vault"'*" caddy-internal-d03") addr "$T/caddy_ip" ;;
  "inspect -f "*'"dsf-sheet-relay"'*" breeding-research-intake-sheet-relay") addr "$T/relay_ip" ;;
  "inspect -f "*.State.StartedAt*" breeding-research-intake-sheet-relay") echo "running 2026-12-22T00:00:00Z healthy" ;;   # research-verify's
  "inspect -f {{.Image}} breeding-research-intake-sheet-relay") field intake-sheet-relay image | sed 's/.*@//' ;;
  "inspect -f "*.State.Health.Status*" breeding-research-intake-sheet-relay") addr "$T/relay_state" ;;
  "inspect -f {{.Image}} "*) echo "${STUB_RUNS_IMAGE:-}" ;;
  "inspect -f {{.State.Status}} "*) [ -n "${STUB_RUNS_IMAGE:-}" ] && echo "running 2026-12-22T00:00:00Z healthy" ;;
  "inspect -f "*" pgid") echo "POSTGRES_PASSWORD=$STUB_MARK" ;;
  "compose "*" config --format json "*)
    s="${*: -1}"
    printf '{"services": {"%s": {"image": "%s", "environment": {"DOG_RESEARCH": "%s"}}}}\n' \
      "$s" "$(field "$s" image)" "$(field "$s" DOG_RESEARCH)" ;;
  "compose "*" config --images") awk '/^    image:/ { print $2 }' "$T/app/compose.yml" ;;
  "compose "*" config --services") awk '/^services:/ { f = 1; next } f && /^  [a-z][a-zA-Z0-9_-]*:$/ { sub(/:$/, ""); print $1 }' "$T/app/compose.yml" ;;
  "image inspect -f {{.Id}} "*)
    here "$5" && [[ "$5" =~ @(sha256:[0-9a-f]{64})$ ]] || exit 1
    echo "${BASH_REMATCH[1]}" ;;
  "image inspect "*) here "$3" ;;
  "pull -q "*) [ -z "${STUB_PULL_FAILS:-}" ] || exit 1; echo "$3" >> "$T/pulled"; echo "$3" ;;
  *" pull job-"*) ;;
  *" exec -T "*" python scripts/job_runner.py "*) exit "${STUB_JOB_RC:-0}" ;;
  "buildx "*) ;;
  *" up "*) [ -z "${POSTGRES_PASSWORD:-}" ] || echo "password given" >> "$STUB_LOG"; folder; exit "${STUB_UP_RC:-0}" ;;
  *) echo "stub: unexpected docker $*" >&2; exit 99 ;;
esac
X

# run_br [NAME=VALUE ...] -- SWITCH ...: OUT is stdout, ERR stderr, LOG the stubs' calls; the exit code.
MARK="stub-value-never-shown"
run_br() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" T="$T" STUB_LOG="$T/log" STUB_MARK="$MARK" \
    BREEDING_RESEARCH_TEST_SYSROOT="$T/root" BREEDING_RESEARCH_SRC="$T/src" BREEDING_RESEARCH_INTAKE_WAIT_S=0 ${envs[@]+"${envs[@]}"} \
    bash "$T/app/breeding-research.sh" "$@" </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}
net() { echo "bridge $2 $3 10.213.3.$4/29 10.213.3.$(($4 + 1)) 10.213.3.$(($4 + 4))/30" > "$T/nets/$1"; }
# d03 as research-up wants it; the job off, as compose.yml has it.
fresh() {
  net dsf-intake-edge true br-dsf-edge 0; net dsf-intake-backend true br-dsf-back 8; net dsf-intake-db true br-dsf-db 16
  net dsf-intake-egress false br-dsf-egress 24; net dsf-intake-vault true br-dsf-vault 32; net dsf-intake-mail false br-dsf-mail 40
  net dsf-intake-tunnel true br-dsf-tunnel 48; net dsf-sheet-vault true br-dsf-svault 56; net dsf-sheet-db true br-dsf-sdb 64
  net dsf-sheet-relay true br-dsf-srelay 72; net dsf-sheet-out false br-dsf-sout 80
  echo 10.213.3.67 > "$T/pg_ip"; echo 10.213.3.58 > "$T/caddy_ip"
  echo 10.213.3.75 > "$T/relay_ip"; echo "running healthy" > "$T/relay_state"
  printf '10.213.3.58/29 caddy-internal-d03\n10.213.3.59/29 breeding-research-intake_sheet\n' > "$T/on/dsf-sheet-vault"
  printf '10.213.3.66/29 breeding-research-intake_sheet\n10.213.3.67/29 breeding-research-postgres\n' > "$T/on/dsf-sheet-db"
  printf '10.213.3.74/29 breeding-research-intake_sheet\n10.213.3.75/29 breeding-research-intake-sheet-relay\n' > "$T/on/dsf-sheet-relay"
  sed "s#$REAL_PIN#$PIN#" "$APP_SRC/compose.yml" > "$T/app/compose.yml"
  cp "$APP_SRC/intake-sheet-check.sh" "$T/app/"
  cp "$APP_SRC/dsf-intake-firewall.sh" "$FW_BIN"
  rm -rf "$T/dl/breeding-research" "$T/pulled"
}
# image_line SERVICE: its line in the real compose.yml.
image_line() { awk -v s="  $1:" '$0 == s { f = 1; next } f && /^    image:/ { print $2; exit }' "$APP_SRC/compose.yml"; }
REAL_PIN="$(image_line dog-research)"
ZERO="sha256:0000000000000000000000000000000000000000000000000000000000000000"
PIN="$REAL_PIN"
[ "${REAL_PIN##*@}" != "$ZERO" ] || PIN="${REAL_PIN%@*}@sha256:$(printf '7%.0s' $(seq 64))"

PFX="docker compose -f compose.yml"
UP="$PFX up -d --no-deps --pull never dog-research"
ups() { grep -E '^docker compose .* up( |$)' <<< "$LOG"; }
# Nothing else is touched: no container stopped, restarted, removed or taken off a network, no orphan removed.
quiet() { ! grep -qE '(^docker|compose\.yml) (stop|restart|rm|kill|down|start|create|run|build|pull|container)( |$)|network (create|rm|connect|disconnect)|--remove-orphans|--force-recreate' <<< "$LOG"; }
# No value is read (a container's .Config holds its environment; a network's is .IPAM.Config), given to compose
# or printed.
no_values() { ! has "$LOG" " .Config" &&! has "$LOG" "password given" && ! has "$OUT$ERR$LOG" "$MARK" && ! grep -qi "password" <<< "$OUT$ERR"; }

# The one up, of dog-research alone, with nothing else moved and no value.
started() { [ "$(ups)" = "$UP" ] && quiet && no_values; }
set_mode() { sed -i.bak "s/- DOG_RESEARCH=[a-z]*/- DOG_RESEARCH=$1/" "$T/app/compose.yml"; }

# ---- the pin in the real compose.yml
if [[ "$REAL_PIN" =~ ^gitea\.asyla\.org/personal/breeding-research:[0-9a-f]{40}@sha256:[0-9a-f]{64}$ ]] && [ "${REAL_PIN##*@}" != "$ZERO" ]; then
  ok "compose.yml: dog-research has a real name:tag@digest pin"
else bad "compose.yml: dog-research's image is not a real pin (fill in its digest before the merge)" "$REAL_PIN"; fi

# ---- research-up
fresh
if run_br -- research-up && started && [ -z "$ERR" ]; then
  ok "research-up: one compose up, of dog-research alone (--no-deps, --pull never); nothing made, joined or moved, no value read, no warning"
else bad "research-up" "$OUT | $ERR | $LOG"; fi
if has "$LOG" "folder there" && [ "$(ls -ld "$JOBS" "$JOBS/dog_research" | cut -c1-10 | tr '\n' ' ')" = "drwx------ drwxr-xr-x " ] \
    && [ "$(ls "$JOBS")" = dog_research ]; then
  ok "research-up: the job's folder, and no other, is there before compose starts it, in the owner-only jobs folder"
else bad "research-up's folder" "$LOG | $(ls -l "$JOBS" 2>&1)"; fi

for n in "vault 60" "db 68" "relay 76"; do echo "10.213.3.${n#* }/29 breeding-research-dog_research" >> "$T/on/dsf-sheet-${n% *}"; done
if run_br -- research-up && started; then ok "research-up again: its own container holds the three addresses"
else bad "research-up again" "$OUT | $ERR | $LOG"; fi

fresh
if run_br BREEDING_RESEARCH_PG_PASSWORD="$MARK" -- research-up && started; then ok "research-up: a password in the caller's environment goes nowhere"
else bad "a password in the environment" "$OUT | $ERR | $LOG"; fi
fresh
run_br STUB_UP_RC=7 -- research-up; rc=$?
if [ "$rc" = 1 ]; then ok "research-up: compose's failure is an error"; else bad "compose's failure" "rc=$rc"; fi
if ! run_br -- research-up extra && [ -z "$LOG" ] && ! run_br -- research-up up && [ -z "$LOG" ]; then ok "research-up stands alone"
else bad "research-up stands alone" "$OUT | $ERR | $LOG"; fi
fresh
if run_br STUB_NO_NAME="$PIN" -- research-up && [ "$(ups)" = "$UP" ] && [ "$(grep -F "docker pull" <<< "$LOG")" = "docker pull -q $PIN" ]; then
  ok "research-up pulls its pin when it is not here, and only that"
else bad "research-up pulls the missing pin" "$OUT | $ERR | $LOG"; fi

# refused WHAT WORDS [NAME=VALUE ...]: research-up exits 1 with WORDS, and starts, makes and joins nothing.
refused() {
  local what="$1" words="$2" rc
  shift 2
  run_br "$@" -- research-up; rc=$?
  if [ "$rc" = 1 ] && has "$ERR" "[ERROR] research-up: " && has "$ERR" "$words" && has "$ERR" "not starting dog-research" \
      && [ -z "$(ups)" ] && quiet && no_values && [ ! -e "$JOBS" ]; then ok "refused, nothing started or made: $what"
  else bad "refused: $what" "rc=$rc | $OUT | $ERR | $LOG"; fi
}
# What refuses whether the job is off or on.
for mode in off on; do
  again() { fresh; set_mode "$mode"; }
  again; refused "($mode) the firewall does not check clean" "stub: a rule is missing" STUB_FW_BAD="stub: a rule is missing"
  again; rm "$FW_BIN"; refused "($mode) no firewall installed" "intake-firewall installs it"
  for n in vault db relay; do
    again; rm "$T/nets/dsf-sheet-$n"; refused "($mode) no network dsf-sheet-$n" "the networks are not as they should be"
    again; echo "bridge false br-other 10.213.9.0/29 10.213.9.1 10.213.9.4/30" > "$T/nets/dsf-sheet-$n"
    refused "($mode) a dsf-sheet-$n that differs" "the networks are not as they should be"
  done
  again; refused "($mode) postgres is not running" "breeding-research-postgres is not running" STUB_NO_PG=1
  for ip in - 10.213.3.69; do
    again; echo "$ip" > "$T/pg_ip"; refused "($mode) postgres at '$ip' on dsf-sheet-db" "not on dsf-sheet-db at 10.213.3.67 (there: $ip)"
  done
  for n in "vault 60" "db 68" "relay 76"; do
    again; echo "10.213.3.${n#* }/29 some-other" >> "$T/on/dsf-sheet-${n% *}"
    refused "($mode) .${n#* } is another container's" "10.213.3.${n#* } on dsf-sheet-${n% *} is held by some-other"
  done
  again; refused "($mode) who is on the networks cannot be read" "cannot read who is on dsf-sheet-vault" STUB_NO_HOLDERS=1
  again; sed -i.bak "s#$PIN#${PIN%@*}@$ZERO#" "$T/app/compose.yml"; refused "($mode) the pin is the zero placeholder" "is not a real digest pin"
  if ! has "$LOG" "docker pull"; then ok "($mode) the zero placeholder is not pulled"; else bad "($mode) the zero placeholder is not pulled" "$LOG"; fi
  again; sed -i.bak "s#$PIN#${PIN%@*}#" "$T/app/compose.yml"; refused "($mode) no digest" "is not a real digest pin"
done
# The failed pull is the one refusal that has called `docker pull`.
fresh
if ! run_br STUB_NO_NAME="$PIN" STUB_PULL_FAILS=1 -- research-up && has "$ERR" "pulling $PIN failed" && [ -z "$(ups)" ]; then
  ok "refused: the pin is not here and cannot be pulled"
else bad "a failed pull" "$OUT | $ERR | $LOG"; fi

# The relay and Caddy: a warning with the job off (switching off always works), a refusal with any other value.
# needs_on WHAT WORDS COMMAND...: COMMAND makes it wrong.
needs_on() {
  local what="$1" words="$2" mode
  shift 2
  fresh; "$@"; set_mode off
  if run_br -- research-up && started && has "$ERR" "[WARN] research-up: " && has "$ERR" "$words" && ! has "$ERR" "[ERROR]"; then
    ok "$what, the job off: a warning, started"
  else bad "$what, the job off" "$OUT | $ERR | $LOG"; fi
  for mode in on "" maybe; do
    fresh; "$@"; set_mode "$mode"; refused "$what, DOG_RESEARCH='$mode'" "$words"
    has "$ERR" "the job is not off (DOG_RESEARCH='$mode')" || bad "$what: the value is named" "$ERR"
  done
}
put() { echo "$2" > "$T/$1"; }
no_relay() { rm "$T/relay_ip" "$T/relay_state"; }
needs_on "no relay" "breeding-research-intake-sheet-relay is not running and healthy (not there)" no_relay
needs_on "an unhealthy relay" "is not running and healthy (running unhealthy)" put relay_state "running unhealthy"
needs_on "a stopped relay" "is not running and healthy (exited unhealthy)" put relay_state "exited unhealthy"
needs_on "the relay at another address" "not on dsf-sheet-relay at 10.213.3.75 (there: 10.213.3.77)" put relay_ip 10.213.3.77
needs_on "Caddy off dsf-sheet-vault" "caddy-internal-d03 is not on dsf-sheet-vault at 10.213.3.58 (there: -)" put caddy_ip -
needs_on "no Caddy" "caddy-internal-d03 is not on dsf-sheet-vault at 10.213.3.58 (there: -)" rm "$T/caddy_ip"
fresh; set_mode on
if run_br -- research-up && started && [ -z "$ERR" ]; then ok "the job on, everything right: started, no warning"
else bad "the job on" "$OUT | $ERR | $LOG"; fi

# ---- jobs
fresh
for action in run resume; do
  if run_br -- jobs "$action" dog_research && [ "$(grep -F " exec " <<< "$LOG")" = "$PFX exec -T dog-research python scripts/job_runner.py dog_research $action" ]; then
    ok "jobs $action: dog_research in dog-research"
  else bad "jobs $action" "$OUT | $ERR | $LOG"; fi
done
if run_br -- jobs up dog_research && started; then ok "jobs up dog_research is research-up"; else bad "jobs up dog_research" "$OUT | $ERR | $LOG"; fi
run_br STUB_NO_PG=1 -- jobs up dog_research; rc=$?
if [ "$rc" = 1 ] && [ -z "$(ups)" ]; then ok "jobs up dog_research: research-up's refusal is the exit code"; else bad "jobs up dog_research refused" "rc=$rc | $LOG"; fi
run_br -- jobs run dog-research; rc=$?
if [ "$rc" = 2 ] && ! has "$LOG" " exec "; then ok "jobs: the service's own name is not a job name"; else bad "jobs run dog-research" "rc=$rc | $LOG"; fi

# ---- up makes the folder first (Docker would make it root's)
fresh
if run_br -- up && [ "$(ups)" = "$PFX up -d" ] && line "$LOG" "folder there"; then ok "up: jobs/dog_research is there before compose starts anything"
else bad "up: jobs/dog_research" "$OUT | $ERR | $LOG"; fi

# ---- image-id, and research-verify's words
fresh
if run_br -- image-id dog-research && [ "$OUT" = "${PIN##*@}" ] && [ -z "$ERR" ]; then ok "image-id dog-research prints the pin's digest alone"
else bad "image-id dog-research" "$OUT | $ERR"; fi
if ! run_br STUB_RUNS_IMAGE="$ZERO" -- research-verify && has "$ERR" "[ERROR] dog-research runs the image $ZERO, not compose.yml's ${PIN##*@}: research-up recreates it"; then
  ok "research-verify: a wrong image, research-up recreates it"
else bad "research-verify on a wrong image" "$OUT | $ERR"; fi
if ! run_br -- research-verify && has "$ERR" "no container breeding-research-dog_research (research-up starts it)"; then
  ok "research-verify: no container, research-up starts it"
else bad "research-verify with no container" "$OUT | $ERR"; fi

# ---- without intake-sheet-check.sh research-up works, and the two that need it say why
fresh; rm "$T/app/intake-sheet-check.sh"
if run_br -- research-up && started && ! run_br -- research-check && has "$ERR" "intake-sheet-check.sh is missing or broken" \
    && ! run_br -- research-verify && has "$ERR" "intake-sheet-check.sh is missing or broken"; then ok "no intake-sheet-check.sh: research-check and research-verify say so, research-up works"
else bad "no intake-sheet-check.sh" "$OUT | $ERR | $LOG"; fi

exit "$fail"
