#!/usr/bin/env bash
# Offline test of breeding-research.sh's page_logins (the OFA and Capture dog pages' logins to dsf) with a stand-in docker:
#   bash scripts/tests/test_breeding_research_ofa_login_sh.sh
# Passwords are made up. Nothing is contacted, started or changed.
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

# The app's and Postgres's container each have an id until `down`. `up` writes down what compose was given.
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
  # as docker's template does: only the variable it names
  "inspect "*appid) grep "^$(sed -n 's/.*0) "\([A-Z_]*\)".*/\1/p' <<<"$*")=" "$T/app_env" 2>/dev/null ;;
  "image inspect "*) exit 0 ;;
  *" down"*) touch "$T/down" ;;
  *" up "*) printf '%s' "${DSF_OFA_DATABASE_URL-unset}" >"$T/given"
             printf '%s' "${DSF_CAPTURE_DATABASE_URL-unset}" >"$T/given_capture" ;;
esac
exit 0
D
chmod +x "$TMP/bin/docker"

# run COMMAND [NAME=VALUE...]: what compose got is in $TMP/given, all output in $TMP/out
run() {
  local cmd="$1"; shift
  rm -f "$TMP/down" "$TMP/given" "$TMP/given_capture" "$TMP/argv"
  env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" T="$TMP" DOCKER_DL="$TMP/dl" "$@" \
    bash "$TMP/app/breeding-research.sh" "$cmd" >"$TMP/out" 2>&1 </dev/null
}
given() { cat "$TMP/given" 2>/dev/null || echo "compose up not reached"; }
shown() { cat "$TMP/out" "$TMP/argv" | grep -c "$1"; }
old=kept-madeup; new=new-madeup; odd=bad@madeup  # none is a real value
KEPT="postgresql://breeding_research_ofa:$old@breeding-research-postgres:5432/dsf"
NEW="postgresql://breeding_research_ofa:$new@breeding-research-postgres:5432/dsf"

run up
check "no password, none in the container: up works, empty" "$?/$(given)" "0/"
check "  and says so once, naming the variable" "$(grep -c '^\[WARN\] BREEDING_RESEARCH_OFA_PASSWORD' "$TMP/out")" 1

printf 'DSF_OFA_DATABASE_URL=%s\n' "$KEPT" >"$TMP/app_env"
for cmd in up refresh restart; do
  run "$cmd"
  check "$cmd without a password keeps the container's" "$?/$(given)" "0/$KEPT"
  check "  never shown" "$(shown "$old")" 0
done

run up BREEDING_RESEARCH_OFA_PASSWORD="$new"
check "a deploy's password wins" "$?/$(given)" "0/$NEW"
check "  never shown" "$(shown "$new")" 0

run up BREEDING_RESEARCH_OFA_PASSWORD="$odd"
check "a password that needs encoding is not used, up works" "$?/$(given)" "0/"
check "  never shown" "$(shown "$odd")" 0

# The Capture dog page's login, beside the OFA page's
capture() { cat "$TMP/given_capture" 2>/dev/null || echo "compose up not reached"; }
c_old=kept-capture-madeup; c_new=new-capture-madeup
C_KEPT="postgresql://breeding_research_dogs_global:$c_old@breeding-research-postgres:5432/dsf"
C_NEW="postgresql://breeding_research_dogs_global:$c_new@breeding-research-postgres:5432/dsf"
run up BREEDING_RESEARCH_DOGS_GLOBAL_PASSWORD="$c_new"
check "Capture dog: the first deploy gives its login and keeps OFA's" "$?/$(capture)/$(given)" "0/$C_NEW/$KEPT"
check "  never shown" "$(shown "$c_new")" 0
printf 'DSF_CAPTURE_DATABASE_URL=%s\n' "$C_KEPT" >>"$TMP/app_env"
for cmd in up refresh restart; do
  run "$cmd"
  check "$cmd without passwords keeps both" "$?/$(capture)/$(given)" "0/$C_KEPT/$KEPT"
done
run up BREEDING_RESEARCH_OFA_PASSWORD="$new"
check "OFA's new password leaves Capture dog's" "$?/$(capture)/$(given)" "0/$C_KEPT/$NEW"

[ "$fails" = 0 ] && echo "all cases passed"
exit "$((fails > 0))"
