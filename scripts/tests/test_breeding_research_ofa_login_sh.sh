#!/usr/bin/env bash
# Offline test of breeding-research.sh's ofa_login (the OFA page's login to dsf) with a stand-in docker:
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
  *" ps "*postgres) [ -e "$T/down" ] || echo pgid ;;
  *" ps "*breeding-research) [ -e "$T/down" ] || echo appid ;;
  "inspect "*pgid) echo "POSTGRES_PASSWORD=stub" ;;
  "inspect "*appid) cat "$T/app_env" 2>/dev/null ;;
  "image inspect "*) exit 0 ;;
  *" down"*) touch "$T/down" ;;
  *" up "*) printf '%s' "${DSF_OFA_DATABASE_URL-unset}" >"$T/given" ;;
esac
exit 0
D
chmod +x "$TMP/bin/docker"

# run COMMAND [NAME=VALUE...]: what compose got is in $TMP/given, all output in $TMP/out
run() {
  local cmd="$1"; shift
  rm -f "$TMP/down" "$TMP/given" "$TMP/argv"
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

[ "$fails" = 0 ] && echo "all cases passed"
exit "$((fails > 0))"
