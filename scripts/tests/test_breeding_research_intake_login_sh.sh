#!/usr/bin/env bash
# Offline test of breeding-research.sh's intake_login (the dog-info backend's login to dsf and its key)
# with a stand-in docker:
#   bash scripts/tests/test_breeding_research_intake_login_sh.sh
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

# Postgres's, the app's and the backend's container each have an id until `down` (the backend's only
# when $T/intake_env exists). inspect answers the one variable its template names.
# `up` writes down what compose was given.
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
    *) exit 1 ;;
  esac ;;
  *" ps "*postgres) [ -e "$T/down" ] || echo pgid ;;
  # Only `ps -a` lists it: the backend stands in for a stopped container, as after a crash.
  *" ps -aq intake-backend") [ -e "$T/down" ] || [ ! -e "$T/intake_env" ] || echo intakeid ;;
  *" ps "*intake-backend) : ;;
  *" ps "*breeding-research) [ -e "$T/down" ] || echo appid ;;
  "inspect "*pgid) echo "POSTGRES_PASSWORD=stub" ;;
  "inspect "*DSF_INTAKE_DATABASE_URL*intakeid) grep '^DSF_INTAKE_DATABASE_URL=' "$T/intake_env" ;;
  "inspect "*INTAKE_BACKEND_KEY*intakeid) grep '^INTAKE_BACKEND_KEY=' "$T/intake_env" ;;
  "inspect "*) : ;;
  "image inspect "*) exit 0 ;;
  *" down"*) touch "$T/down" ;;
  *" up "*) printf '%s|%s' "${DSF_INTAKE_DATABASE_URL-unset}" "${INTAKE_BACKEND_KEY-unset}" >"$T/given" ;;
esac
exit 0
D
chmod +x "$TMP/bin/docker"

run() {
  local cmd="$1"; shift
  rm -f "$TMP/down" "$TMP/given" "$TMP/argv"
  env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" T="$TMP" DOCKER_DL="$TMP/dl" "$@" \
    bash "$TMP/app/breeding-research.sh" "$cmd" >"$TMP/out" 2>&1 </dev/null
}
given() { cat "$TMP/given" 2>/dev/null || echo "compose up not reached"; }
shown() { cat "$TMP/out" "$TMP/argv" | grep -c -- "$1"; }
oldpw=kept-madeup-pw; newpw=new-madeup-pw; oddpw=bad@madeup  # none is a real value
oldkey=kept-madeup-key-0000000000000; newkey=new-madeup-key-1111111111111; shortkey=short-madeup
KEPT="postgresql://breeding_research_intake:$oldpw@breeding-research-postgres:5432/dsf"
NEW="postgresql://breeding_research_intake:$newpw@breeding-research-postgres:5432/dsf"

run up
check "nothing set, no backend container: up works, both empty" "$?/$(given)" "0/|"
check "  and warns once for each" "$(grep -c '^\[WARN\] BREEDING_RESEARCH_INTAKE_' "$TMP/out")" 2

printf 'DSF_INTAKE_DATABASE_URL=%s\nINTAKE_BACKEND_KEY=%s\n' "$KEPT" "$oldkey" >"$TMP/intake_env"
for cmd in up refresh restart; do
  run "$cmd"
  check "$cmd without values keeps the container's" "$?/$(given)" "0/$KEPT|$oldkey"
  check "  never shown" "$(( $(shown "$oldpw") + $(shown "$oldkey") ))" 0
  check "  no warning" "$(grep -c 'INTAKE' "$TMP/out")" 0
done

run up BREEDING_RESEARCH_INTAKE_PASSWORD="$newpw" BREEDING_RESEARCH_INTAKE_BACKEND_KEY="$newkey"
check "a deploy's values win" "$?/$(given)" "0/$NEW|$newkey"
check "  never shown" "$(( $(shown "$newpw") + $(shown "$newkey") ))" 0

run up BREEDING_RESEARCH_INTAKE_PASSWORD="$oddpw" BREEDING_RESEARCH_INTAKE_BACKEND_KEY="$shortkey"
check "a password that needs encoding and a short key are not used, up works" "$?/$(given)" "0/|"
check "  never shown" "$(( $(shown "$oddpw") + $(shown "$shortkey") ))" 0

run up BREEDING_RESEARCH_INTAKE_BACKEND_KEY="$newkey"
check "only a key: the container's login is kept" "$?/$(given)" "0/$KEPT|$newkey"

rm -f "$TMP/intake_env"
grep -q 'breeding-research | intake-backend | job-\*' "$TMP/app/breeding-research.sh"
check "dbrestore stops intake-backend" "$?" 0

[ "$fails" = 0 ] && echo "all cases passed"
exit "$((fails > 0))"
