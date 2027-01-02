#!/bin/bash
# The dog-info Sheets job (asyla #2472) in d03/apps/breeding-research/breeding-research.sh, offline, against
# stubs of docker, sudo and systemctl: sheet-up starts intake-sheet and its relay alone and moves nothing else;
# each refusal starts and attaches nothing; postgres is joined to dsf-sheet-db live, once; Caddy missing is a
# warning with the job off and a refusal with it on; no value is read or printed. Then `jobs` for intake_sheet
# and the job-* services, the job's folder made before compose starts anything, images and image-id for its
# pins, sheet-verify's words for a wrong image, and intake-sheet-check.sh missing or broken.
# The services, their images and INTAKE_SHEET are read from the real compose.yml (or a changed copy of it).
# Run: bash scripts/tests/test_breeding_research_sheet_up_sh.sh </dev/null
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
mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1" "$T/nets" "$T/src" \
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
# prints an empty line and fails). `network connect` gives postgres the --ip asked for, or $STUB_CONNECT_IP. An
# image is here unless $STUB_NO_NAME has it and no pull has brought it; REF's digest is its id (Docker 29).
stub docker <<'X'
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
here() { case " ${STUB_NO_NAME:-} " in *" $1 "*) grep -qxF -- "$1" "$T/pulled" 2>/dev/null ;; esac; }
addr() { if [ -e "$1" ]; then cat "$1"; else echo; exit 1; fi; }
field() {   # SERVICE KEY: its image, or an environment entry, from compose.yml
  awk -v s="  $1:" -v k="$2" '$0 == s { f = 1; next } f && /^  [a-z]/ { f = 0 }
    f && k == "image" && /^    image:/ { print $2; exit }
    f && index($0, "      - " k "=") == 1 { print substr($0, length(k) + 10); exit }' "$T/app/compose.yml"
}
folder() { [ -d "$T/dl/breeding-research/jobs/intake_sheet" ] && echo "folder there" >> "$STUB_LOG"; }
case "$*" in
  "network inspect "*) cat "$T/nets/${*: -1}" 2>/dev/null ;;
  "network connect "*) echo "${STUB_CONNECT_IP:-$4}" > "$T/pg_ip"; exit "${STUB_CONNECT_RC:-0}" ;;
  *" ps -q --status running postgres") [ -n "${STUB_NO_PG:-}" ] || echo pgid ;;
  *" ps -aq "*) ;;
  "inspect -f "*'"dsf-sheet-db"'*" breeding-research-postgres") addr "$T/pg_ip" ;;
  "inspect -f "*'"dsf-sheet-vault"'*" caddy-internal-d03") addr "$T/caddy_ip" ;;
  "inspect -f {{.Image}} "*) echo "${STUB_RUNS_IMAGE:-}" ;;
  "inspect -f {{.State.Status}} "*) [ -n "${STUB_RUNS_IMAGE:-}" ] && echo "running 2026-12-22T00:00:00Z healthy" ;;
  "inspect -f "*" pgid") echo "POSTGRES_PASSWORD=$STUB_MARK" ;;
  "compose "*" config --format json "*)
    s="${*: -1}"
    printf '{"services": {"%s": {"image": "%s", "environment": {"INTAKE_SHEET": "%s", "INTAKE_SECRETS": "%s", "INTAKE_BACKEND_SECRETS": "%s"}}}}\n' \
      "$s" "$(field "$s" image)" "$(field "$s" INTAKE_SHEET)" "$(field "$s" INTAKE_SECRETS)" "$(field "$s" INTAKE_BACKEND_SECRETS)" ;;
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
    BREEDING_RESEARCH_TEST_SYSROOT="$T/root" BREEDING_RESEARCH_SRC="$T/src" ${envs[@]+"${envs[@]}"} \
    bash "$T/app/breeding-research.sh" "$@" </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}
net() { echo "bridge $2 $3 10.213.3.$4/29 10.213.3.$(($4 + 1)) 10.213.3.$(($4 + 4))/30" > "$T/nets/$1"; }
# d03 as sheet-up wants it, postgres not yet on dsf-sheet-db; the job off, as compose.yml has it.
fresh() {
  net dsf-intake-edge true br-dsf-edge 0; net dsf-intake-backend true br-dsf-back 8; net dsf-intake-db true br-dsf-db 16
  net dsf-intake-egress false br-dsf-egress 24; net dsf-intake-vault true br-dsf-vault 32; net dsf-intake-mail false br-dsf-mail 40
  net dsf-intake-tunnel true br-dsf-tunnel 48; net dsf-sheet-vault true br-dsf-svault 56; net dsf-sheet-db true br-dsf-sdb 64
  net dsf-sheet-relay true br-dsf-srelay 72; net dsf-sheet-out false br-dsf-sout 80
  echo - > "$T/pg_ip"; echo 10.213.3.58 > "$T/caddy_ip"
  cp "$APP_SRC/compose.yml" "$APP_SRC/intake-sheet-check.sh" "$T/app/"
  cp "$APP_SRC/dsf-intake-firewall.sh" "$FW_BIN"
  rm -rf "$T/dl/breeding-research" "$T/pulled"
}
# image_line SERVICE: its line in the real compose.yml.
image_line() { awk -v s="  $1:" '$0 == s { f = 1; next } f && /^    image:/ { print $2; exit }' "$APP_SRC/compose.yml"; }
JOB_PIN="$(image_line intake-sheet)"
RELAY_PIN="$(image_line intake-sheet-relay)"
ZERO="sha256:0000000000000000000000000000000000000000000000000000000000000000"

PFX="docker compose -f compose.yml"
UP="$PFX up -d --no-deps --pull never intake-sheet-relay intake-sheet"
CONNECT="docker network connect --ip 10.213.3.67 dsf-sheet-db breeding-research-postgres"
ups() { grep -E '^docker compose .* up( |$)' <<< "$LOG"; }
connects() { grep -F "docker network connect" <<< "$LOG"; }
# Nothing else is touched: no container stopped, restarted, removed or taken off a network, no orphan removed.
quiet() { ! grep -qE '(^docker|compose\.yml) (stop|restart|rm|kill|down|start|create|run|build|pull|container)( |$)|network (create|rm|disconnect)|--remove-orphans|--force-recreate' <<< "$LOG"; }
# No value is read (a container's .Config holds its environment; a network's is .IPAM.Config), given to compose
# or printed.
no_values() { ! has "$LOG" " .Config" &&! has "$LOG" "password given" && ! has "$OUT$ERR$LOG" "$MARK" && ! grep -qi "password" <<< "$OUT$ERR"; }

# ---- sheet-up
fresh
if run_br -- sheet-up && [ "$(ups)" = "$UP" ] && quiet && [ "$(connects)" = "$CONNECT" ]; then
  ok "sheet-up: one compose up, of the relay and the job alone (--no-deps, --pull never); nothing else moves"
else bad "sheet-up" "$OUT | $ERR | $LOG"; fi
if no_values && [ -z "$ERR" ]; then ok "sheet-up: no value read, given to compose or printed; no warning"
else bad "sheet-up's values" "$OUT | $ERR | $LOG"; fi
if has "$LOG" "folder there" && [ "$(ls -ld "$JOBS" "$JOBS/intake_sheet" | cut -c1-10 | tr '\n' ' ')" = "drwx------ drwxr-xr-x " ]; then
  ok "sheet-up: the job's folder is there before compose starts it, in the owner-only jobs folder"
else bad "sheet-up's folder" "$LOG | $(ls -ld "$JOBS" "$JOBS/intake_sheet" 2>&1)"; fi

if run_br -- sheet-up && [ -z "$(connects)" ] && [ "$(ups)" = "$UP" ]; then
  ok "sheet-up again: postgres already on dsf-sheet-db at .67, no second connect"
else bad "sheet-up again" "$OUT | $ERR | $LOG"; fi

fresh
if run_br BREEDING_RESEARCH_PG_PASSWORD="$MARK" -- sheet-up && no_values; then ok "sheet-up: a password in the caller's environment goes nowhere"
else bad "a password in the environment" "$OUT | $ERR | $LOG"; fi

fresh
run_br STUB_UP_RC=7 -- sheet-up; rc=$?
if [ "$rc" = 1 ]; then ok "sheet-up: compose's failure is an error"; else bad "compose's failure" "rc=$rc"; fi

if ! run_br -- sheet-up extra && [ -z "$LOG" ] && ! run_br -- sheet-up up && [ -z "$LOG" ]; then ok "sheet-up stands alone"
else bad "sheet-up stands alone" "$OUT | $ERR | $LOG"; fi

# refused WHAT WORDS [NAME=VALUE ...]: sheet-up exits 1 with WORDS, starts nothing and attaches nothing.
refused() {
  local what="$1" words="$2" rc
  shift 2
  run_br "$@" -- sheet-up; rc=$?
  if [ "$rc" = 1 ] && has "$ERR" "[ERROR] sheet-up: " && has "$ERR" "$words" && has "$ERR" "not starting intake-sheet-relay or intake-sheet" \
      && [ -z "$(ups)" ] && [ -z "$(connects)" ] && no_values; then ok "refused, nothing started or attached: $what"
  else bad "refused: $what" "rc=$rc | $OUT | $ERR | $LOG"; fi
}
fresh; refused "the firewall does not check clean" "stub: a rule is missing" STUB_FW_BAD="stub: a rule is missing"
fresh; echo "# old" >> "$FW_BIN"; refused "an old firewall script is installed" "dsf-intake-firewall is missing or old"
fresh; rm "$FW_BIN"; refused "no firewall installed" "intake-firewall installs it"
fresh; echo "bridge false br-dsf-sdb 10.213.3.64/29 10.213.3.65 10.213.3.68/30" > "$T/nets/dsf-sheet-db"
refused "a dsf-sheet network that differs" "the networks are not as they should be"
fresh; echo "bridge true br-other 10.213.3.16/29 10.213.3.17 10.213.3.20/30" > "$T/nets/dsf-intake-db"
refused "a dsf-intake network that differs" "the networks are not as they should be"
fresh; refused "postgres is not running" "breeding-research-postgres is not running" STUB_NO_PG=1
fresh; echo 10.213.3.69 > "$T/pg_ip"; refused "postgres on dsf-sheet-db at another address" "at 10.213.3.69, not at 10.213.3.67"
fresh; sed -i.bak "s#$JOB_PIN#${JOB_PIN%@*}@$ZERO#" "$T/app/compose.yml"
refused "the job's pin is the zero placeholder" "is not a real digest pin"
if ! has "$LOG" "docker pull"; then ok "the zero placeholder is not pulled"; else bad "the zero placeholder is not pulled" "$LOG"; fi
fresh; sed -i.bak "s#$RELAY_PIN#${RELAY_PIN%@*}#" "$T/app/compose.yml"; refused "the relay has no digest" "is not a real digest pin"
fresh; refused "the job's pin is not here and cannot be pulled" "pulling $JOB_PIN failed" STUB_NO_NAME="$JOB_PIN" STUB_PULL_FAILS=1
fresh; refused "the relay's pin is not here and cannot be pulled" "pulling $RELAY_PIN failed" STUB_NO_NAME="$RELAY_PIN" STUB_PULL_FAILS=1

fresh
if run_br STUB_NO_NAME="$JOB_PIN $RELAY_PIN" -- sheet-up && [ "$(ups)" = "$UP" ] \
    && [ "$(grep -F "docker pull" <<< "$LOG")" = "$(printf 'docker pull -q %s\n' "$RELAY_PIN" "$JOB_PIN")" ]; then
  ok "sheet-up pulls the two pins when they are not here, and only those"
else bad "sheet-up pulls the missing pins" "$OUT | $ERR | $LOG"; fi

# The join itself goes wrong: one try, nothing started.
fresh
if ! run_br STUB_CONNECT_RC=1 -- sheet-up && [ "$(connects)" = "$CONNECT" ] && [ -z "$(ups)" ] && has "$ERR" "cannot join" \
    && fresh && ! run_br STUB_CONNECT_IP=10.213.3.68 -- sheet-up && [ "$(connects)" = "$CONNECT" ] && [ -z "$(ups)" ]; then
  ok "a join that fails or gives another address: nothing started"
else bad "a join that fails" "$OUT | $ERR | $LOG"; fi

# Caddy's join is internal-access's: a warning with the job off, a refusal with it on.
for caddy in "-" 10.213.3.60 none; do
  fresh; echo "$caddy" > "$T/caddy_ip"; [ "$caddy" != none ] || rm "$T/caddy_ip"
  shown="$caddy"; [ "$caddy" != none ] || shown="-"
  sed -i.bak "s/- INTAKE_SHEET=on/- INTAKE_SHEET=off/" "$T/app/compose.yml"
  if run_br -- sheet-up && [ "$(ups)" = "$UP" ] && [ "$(wc -l <<< "$ERR" | tr -d ' ')" = 1 ] && has "$ERR" "[WARN] sheet-up: caddy-internal-d03" \
      && has "$ERR" "(there: $shown)"; then ok "Caddy at '$caddy' on dsf-sheet-vault, the job off: one warning line, started"
  else bad "Caddy at '$caddy', the job off" "$OUT | $ERR | $LOG"; fi
  sed -i.bak "s/- INTAKE_SHEET=off/- INTAKE_SHEET=on/" "$T/app/compose.yml"
  if ! run_br -- sheet-up && [ -z "$(ups)" ] && has "$ERR" "[ERROR] sheet-up: caddy-internal-d03" && has "$ERR" "INTAKE_SHEET='on'"; then
    ok "Caddy at '$caddy' on dsf-sheet-vault, the job on: refused"
  else bad "Caddy at '$caddy', the job on" "$OUT | $ERR | $LOG"; fi
done
fresh  # the real compose.yml has it on
if grep -q -- "- INTAKE_SHEET=on" "$T/app/compose.yml" && run_br -- sheet-up && [ -z "$ERR" ] && [ "$(ups)" = "$UP" ]; then ok "the job on and Caddy at .58: started, no warning"
else bad "the job on and Caddy there" "$OUT | $ERR | $LOG"; fi

# ---- jobs
fresh
want="$(for n in akc_fastcat akc_littermates akc_titles barn_hunt intake_purge ofa_reminder rasdata; do echo "$PFX exec -T job-$n python scripts/job_runner.py $n status"; done
  echo "$PFX exec -T intake-sheet python scripts/job_runner.py intake_sheet status"
  echo "$PFX exec -T dog-research python scripts/job_runner.py dog_research status")"
if run_br -- jobs && [ "$(grep -F " exec " <<< "$LOG" | LC_ALL=C sort)" = "$(LC_ALL=C sort <<< "$want")" ]; then
  ok "jobs asks each job-* container by its name, intake_sheet and dog_research in the services intake-sheet and dog-research, and not the relay"
else bad "jobs" "$OUT | $ERR | $LOG"; fi
for action in run resume; do
  if run_br -- jobs "$action" intake_sheet && [ "$(grep -F " exec " <<< "$LOG")" = "$PFX exec -T intake-sheet python scripts/job_runner.py intake_sheet $action" ] \
      && run_br -- jobs "$action" rasdata && [ "$(grep -F " exec " <<< "$LOG")" = "$PFX exec -T job-rasdata python scripts/job_runner.py rasdata $action" ]; then
    ok "jobs $action: intake_sheet in intake-sheet, rasdata in job-rasdata"
  else bad "jobs $action" "$OUT | $ERR | $LOG"; fi
done
run_br STUB_JOB_RC=1 -- jobs run intake_sheet; rc=$?
if [ "$rc" = 1 ]; then ok "jobs run intake_sheet: job_runner.py's refusal is the exit code"; else bad "jobs run intake_sheet refused" "rc=$rc"; fi
if run_br -- jobs up intake_sheet && [ "$(ups)" = "$UP" ] && [ "$(connects)" = "$CONNECT" ] && quiet && no_values; then
  ok "jobs up intake_sheet is sheet-up"
else bad "jobs up intake_sheet" "$OUT | $ERR | $LOG"; fi
run_br STUB_NO_PG=1 -- jobs up intake_sheet; rc=$?
if [ "$rc" = 1 ] && [ -z "$(ups)" ]; then ok "jobs up intake_sheet: sheet-up's refusal is the exit code"; else bad "jobs up intake_sheet refused" "rc=$rc | $LOG"; fi
if run_br -- jobs up rasdata && [ "$(ups)" = "$PFX up -d --no-deps job-rasdata" ] && has "$LOG" "$PFX pull job-rasdata" \
    && [ -z "$(connects)" ] && ! has "$OUT$ERR" "$MARK"; then ok "jobs up rasdata: pulled and started alone, as before"
else bad "jobs up rasdata" "$OUT | $ERR | $LOG"; fi
left=""
for name in intake-sheet intake-sheet-relay sheet; do
  run_br -- jobs run "$name"; rc=$?
  if [ "$rc" != 2 ] || has "$LOG" " exec "; then left="$left $name"; fi
done
if [ -z "$left" ]; then ok "jobs: the services' own names are not job names"; else bad "jobs takes a service's name" "$left"; fi

# ---- up and rebuild make the folder first (Docker would make it root's)
for switch in up rebuild; do
  fresh
  want="$PFX up -d"; [ "$switch" = up ] || want="$want --force-recreate"
  if run_br -- "$switch" && [ "$(ups)" = "$want" ] && line "$LOG" "folder there" && ! has "$OUT$ERR$LOG" "$MARK"; then
    ok "$switch: jobs/intake_sheet is there before compose starts anything"
  else bad "$switch: jobs/intake_sheet" "$OUT | $ERR | $LOG"; fi
done

# ---- images and image-id
fresh
if run_br STUB_NO_NAME="$JOB_PIN $RELAY_PIN" -- images && line "$LOG" "docker pull -q $JOB_PIN" && line "$LOG" "docker pull -q $RELAY_PIN" \
    && line "$OUT" "$JOB_PIN" && line "$OUT" "$RELAY_PIN" && [ -z "$(ups)" ]; then ok "images pulls the job's and the relay's missing pins and lists both"
else bad "images pulls the sheet pins" "$OUT | $ERR | $LOG"; fi
# `images` always pulls the page's and the backend's pins (for their digest names): the job's too, then, when it is the same one.
always() { [ "$1" = "$(image_line intake-page)" ] || [ "$1" = "$(image_line intake-backend)" ]; }
if run_br -- images && { always "$JOB_PIN" || ! has "$LOG" "docker pull -q $JOB_PIN"; } && ! has "$LOG" "docker pull -q $RELAY_PIN"; then ok "images: the two pins already here are not pulled again"
else bad "images pulls the sheet pins again" "$LOG"; fi
if ! run_br STUB_NO_NAME="$JOB_PIN" STUB_PULL_FAILS=1 -- images; then ok "images: a pull that fails is an error"; else bad "images: a failed pull" "$OUT"; fi
if run_br -- image-id intake-sheet && [ "$OUT" = "${JOB_PIN##*@}" ] && [ -z "$ERR" ]; then ok "image-id intake-sheet prints the pin's digest alone"
else bad "image-id intake-sheet" "$OUT | $ERR"; fi

# ---- sheet-verify's words for a wrong image or no container name sheet-up; the page's and backend's stay
if ! run_br STUB_RUNS_IMAGE="$ZERO" -- sheet-verify && has "$ERR" "[ERROR] intake-sheet-relay runs the image $ZERO, not compose.yml's ${RELAY_PIN##*@}: sheet-up recreates it"; then
  ok "sheet-verify: a wrong image, sheet-up recreates it"
else bad "sheet-verify on a wrong image" "$OUT | $ERR"; fi
if ! run_br -- sheet-verify && has "$ERR" "no container breeding-research-intake-sheet-relay (sheet-up starts it)"; then
  ok "sheet-verify: no container, sheet-up starts it"
else bad "sheet-verify with no container" "$OUT | $ERR"; fi
PAGE_PIN="$(image_line intake-page)"
if ! run_br STUB_RUNS_IMAGE="$ZERO" -- intake-verify && has "$ERR" "[ERROR] intake-page runs the image $ZERO, not compose.yml's ${PAGE_PIN##*@}: intake-up recreates it" \
    && ! run_br -- intake-verify && has "$ERR" "[ERROR] intake-page: no container breeding-research-intake-page (up starts it)"; then
  ok "intake-verify's words are as they were"
else bad "intake-verify's words" "$OUT | $ERR"; fi

# ---- intake-sheet-check.sh missing or broken: every other command works, the two that need it say why
for state in missing empty broken cut; do
  fresh
  case "$state" in
    missing) rm "$T/app/intake-sheet-check.sh" ;;
    empty) : > "$T/app/intake-sheet-check.sh" ;;
    broken) echo 'if then' > "$T/app/intake-sheet-check.sh" ;;
    cut) printf 'do_other() {\n  echo "cut off here\n' > "$T/app/intake-sheet-check.sh" ;;
  esac
  why=""
  for switch in sheet-check sheet-verify; do
    run_br -- "$switch"; rc=$?
    if [ "$rc" != 1 ] || ! has "$ERR" "[ERROR] $switch: " || ! has "$ERR" "intake-sheet-check.sh is missing or broken" || [ -n "$LOG" ]; then
      why="$why | $switch rc=$rc $ERR"
    fi
  done
  for args in "sheet-up" "jobs" "images" "image-id intake-sheet" "image-id intake-page" "intake-networks" "intake-up" "up"; do
    # shellcheck disable=SC2086
    run_br -- $args || why="$why | $args: $ERR"
  done
  if [ -z "$why" ]; then ok "intake-sheet-check.sh $state: sheet-check and sheet-verify say so, the other commands work"
  else bad "intake-sheet-check.sh $state" "$why"; fi
done

exit "$fail"
