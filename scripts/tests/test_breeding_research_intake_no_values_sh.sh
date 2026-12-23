#!/usr/bin/env bash
# Offline test that breeding-research.sh's up, refresh and restart give intake-backend neither its login to
# dsf nor its key (it reads both by SPIFFE; personal #2290 section 5a), with a stand-in docker:
#   bash scripts/tests/test_breeding_research_intake_no_values_sh.sh </dev/null
# Values are made up. Nothing is contacted, started or changed.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/d03/apps/breeding-research"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], expected [$3]"; fails=$((fails + 1)); fi; }

mkdir -p "$TMP/bin" "$TMP/home/scripts/docker" "$TMP/app/lib" "$TMP/dl"
cp "$SRC/breeding-research.sh" "$SRC/compose.yml" "$TMP/app/"
cp "$SRC"/lib/docker-native-build.sh "$TMP/app/lib/" 2>/dev/null || printf 'docker_native_build() { :; }\n' >"$TMP/app/lib/docker-native-build.sh"
printf 'do_rsync_mirror_backup() { :; }\n' >"$TMP/home/scripts/docker/backup_lib.sh"

# Postgres's and the app's container each have an id until `down`. `up` writes down what compose was given:
# the backend's two variables, unset or not.
cat >"$TMP/bin/docker" <<'D'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$T/argv"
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
    dsf-sheet-vault) echo "bridge true br-dsf-svault 10.213.3.56/29 10.213.3.57 10.213.3.60/30" ;;
    dsf-sheet-db) echo "bridge true br-dsf-sdb 10.213.3.64/29 10.213.3.65 10.213.3.68/30" ;;
    dsf-sheet-relay) echo "bridge true br-dsf-srelay 10.213.3.72/29 10.213.3.73 10.213.3.76/30" ;;
    dsf-sheet-out) echo "bridge false br-dsf-sout 10.213.3.80/29 10.213.3.81 10.213.3.84/30" ;;
    *) exit 1 ;;
  esac ;;
  *" ps "*postgres) [ -e "$T/down" ] || echo pgid ;;
  *" ps "*breeding-research) [ -e "$T/down" ] || echo appid ;;
  "inspect "*pgid) echo "POSTGRES_PASSWORD=stub" ;;
  "inspect "*) : ;;
  "image inspect "*) exit 0 ;;
  *" down"*) touch "$T/down" ;;
  *" up "*) printf '%s|%s' "${DSF_INTAKE_DATABASE_URL-unset}" "${INTAKE_BACKEND_KEY-unset}" >"$T/given" ;;
esac
exit 0
D
chmod +x "$TMP/bin/docker"

# run COMMAND [NAME=VALUE...]: the exit code; all output in $TMP/out, the docker argv in $TMP/argv.
run() {
  local cmd="$1"; shift
  rm -f "$TMP/down" "$TMP/given" "$TMP/argv"
  env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" T="$TMP" DOCKER_DL="$TMP/dl" "$@" \
    bash "$TMP/app/breeding-research.sh" "$cmd" >"$TMP/out" 2>&1 </dev/null
}
given() { cat "$TMP/given" 2>/dev/null || echo "compose up not reached"; }
# shown VALUE: how often VALUE is in the output, the docker argv, or any file the run left behind.
shown() {
  local a b
  a="$(cat "$TMP/out" "$TMP/argv" 2>/dev/null | grep -cF -- "$1")"
  b="$(grep -rlF -- "$1" "$TMP/app" "$TMP/home" "$TMP/dl" 2>/dev/null | wc -l | tr -d ' ')"
  echo "$((a + b))"
}
pw=madeup-pw-1234; key=madeup-key-0123456789abcdef  # neither is a real value

for cmd in up refresh restart; do
  run "$cmd" BREEDING_RESEARCH_INTAKE_PASSWORD="$pw" BREEDING_RESEARCH_INTAKE_BACKEND_KEY="$key"
  check "$cmd: compose gets neither DSF_INTAKE_DATABASE_URL nor INTAKE_BACKEND_KEY, even with both values set" "$?/$(given)" "0/unset|unset"
  check "  no INTAKE warning, nothing shown" "$(grep -c 'INTAKE' "$TMP/out")/$(( $(shown "$pw") + $(shown "$key") ))" "0/0"
done
backend="$(awk '/^  intake-backend:$/ { f = 1; next } f && /^  [a-z]/ { f = 0 } f' "$SRC/compose.yml")"
check "compose.yml: intake-backend names neither DSF_INTAKE_DATABASE_URL nor INTAKE_BACKEND_KEY" \
  "$(grep -v '^ *#' <<< "$backend" | grep -cE '(DSF_INTAKE_DATABASE_URL|INTAKE_BACKEND_KEY)([^A-Z_]|$)')" 0

grep -q 'breeding-research | intake-backend | job-\*' "$TMP/app/breeding-research.sh"
check "dbrestore stops intake-backend" "$?" 0

[ "$fails" = 0 ] && echo "all cases passed"
exit "$((fails > 0))"
