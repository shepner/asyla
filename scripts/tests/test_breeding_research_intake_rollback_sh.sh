#!/usr/bin/env bash
# Offline test of breeding-research.sh's intake-rollback (personal #2290 section 5a, Q3: intake-backend and
# intake-page back on their images from before the backend read its secrets by SPIFFE, the backend's login
# to dsf and its key from stdin), and that up no longer gives the backend either value, with a stand-in docker:
#   bash scripts/tests/test_breeding_research_intake_rollback_sh.sh </dev/null
# Values are made up. Nothing is contacted, started or changed.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/d03/apps/breeding-research"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2], expected [$3]"; fails=$((fails + 1)); fi; }

mkdir -p "$TMP/bin" "$TMP/home/scripts/docker" "$TMP/app/lib" "$TMP/dl"
cp "$SRC/breeding-research.sh" "$SRC/compose.yml" "$SRC/compose.intake-rollback.yml" "$TMP/app/"
cp "$SRC"/lib/docker-native-build.sh "$TMP/app/lib/" 2>/dev/null || printf 'docker_native_build() { :; }\n' >"$TMP/app/lib/docker-native-build.sh"
printf 'do_rsync_mirror_backup() { :; }\n' >"$TMP/home/scripts/docker/backup_lib.sh"

# Postgres's and the app's container each have an id until `down`. `compose ... config --format json SERVICE`
# gives SERVICE's image line from the last -f file that has one (compose.intake-rollback.yml's when it is
# given); `image inspect -f {{.Id}} REF` gives REF's digest as its id (Docker 29); `pull` fails for REF in
# $STUB_NO_PULL. `up` writes down what compose was given: the backend's two variables, unset or not.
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
    *) exit 1 ;;
  esac ;;
  "compose "*" config --format json intake-backend" | "compose "*" config --format json intake-page")
    s="${*: -1}"; img=""
    for f in $(printf '%s\n' "$@" | grep '\.yml$'); do
      i="$(awk -v s="  $s:" '$0 == s { f = 1; next } f && /^  [a-z]/ { f = 0 } f && /^    image:/ { print $2; exit }' "$f")"
      [ -z "$i" ] || img="$i"
    done
    printf '{"services": {"%s": {"image": "%s"}}}\n' "$s" "$img" ;;
  "pull -q "*) case " ${STUB_NO_PULL:-} " in *" $3 "*) exit 1 ;; esac ;;
  "image inspect -f {{.Id}} "*) [[ "$5" =~ @(sha256:[0-9a-f]{64})$ ]] || exit 1; echo "${BASH_REMATCH[1]}" ;;
  *" ps "*postgres) [ -e "$T/down" ] || echo pgid ;;
  *" ps "*breeding-research) [ -e "$T/down" ] || echo appid ;;
  "inspect "*pgid) echo "POSTGRES_PASSWORD=stub" ;;
  "inspect "*) : ;;
  "image inspect "*) exit 0 ;;
  *" down"*) touch "$T/down" ;;
  *" up "*) printf '%s|%s' "${DSF_INTAKE_DATABASE_URL-unset}" "${INTAKE_BACKEND_KEY-unset}" >"$T/given"; exit "${STUB_UP_RC:-0}" ;;
esac
exit 0
D
chmod +x "$TMP/bin/docker"

# run COMMAND [NAME=VALUE...]: stdin is $TMP/stdin when it exists (else /dev/null); the exit code; all
# output in $TMP/out, the docker argv in $TMP/argv.
run() {
  local cmd="$1" in=/dev/null; shift
  [ -e "$TMP/stdin" ] && in="$TMP/stdin"
  rm -f "$TMP/down" "$TMP/given" "$TMP/argv"
  env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" T="$TMP" DOCKER_DL="$TMP/dl" "$@" \
    bash "$TMP/app/breeding-research.sh" "$cmd" >"$TMP/out" 2>&1 <"$in"
}
given() { cat "$TMP/given" 2>/dev/null || echo "compose up not reached"; }
# shown VALUE: how often VALUE is in the output, the docker argv, or any file the run left behind.
shown() {
  local a b
  a="$(cat "$TMP/out" "$TMP/argv" 2>/dev/null | grep -cF -- "$1")"
  b="$(grep -rlF -- "$1" "$TMP/app" "$TMP/home" "$TMP/dl" 2>/dev/null | wc -l | tr -d ' ')"
  echo "$((a + b))"
}
composes() { cat "$TMP/argv" 2>/dev/null | grep -c '^compose ' || true; }
pw=madeup-pw-1234; key=madeup-key-0123456789abcdef; oddpw=bad@madeup; oddkey='bad key madeup 0123456789'
shortkey=short-madeup  # none is a real value
URL="postgresql://breeding_research_intake:$pw@breeding-research-postgres:5432/dsf"
OLD_BACKEND="gitea.asyla.org/personal/breeding-research@sha256:5d20dfd87124bfd66672dde52c9d5b5c2af1996eefda13f149c65921b2db8a7c"
OLD_PAGE="gitea.asyla.org/personal/breeding-research:22884f907b61b24ef67023fd29e22cf9f53bf387@sha256:fd52de1f9a3cc107de03d6eaee4d30fc21b8c846b4c6fbc748205c7f6621ab8f"

# ---- up no longer gives intake-backend a login or a key (it reads both by SPIFFE)
for cmd in up refresh restart; do
  rm -f "$TMP/stdin"
  run "$cmd" BREEDING_RESEARCH_INTAKE_PASSWORD="$pw" BREEDING_RESEARCH_INTAKE_BACKEND_KEY="$key"
  check "$cmd: compose gets neither DSF_INTAKE_DATABASE_URL nor INTAKE_BACKEND_KEY, even with both values set" "$?/$(given)" "0/unset|unset"
  check "  no INTAKE warning, nothing shown" "$(grep -c 'INTAKE' "$TMP/out")/$(( $(shown "$pw") + $(shown "$key") ))" "0/0"
done
backend="$(awk '/^  intake-backend:$/ { f = 1; next } f && /^  [a-z]/ { f = 0 } f' "$SRC/compose.yml")"
check "compose.yml: intake-backend names neither DSF_INTAKE_DATABASE_URL nor INTAKE_BACKEND_KEY" \
  "$(grep -v '^ *#' <<< "$backend" | grep -cE '(DSF_INTAKE_DATABASE_URL|INTAKE_BACKEND_KEY)([^A-Z_]|$)')" 0
check "compose.intake-rollback.yml: the backend takes both by name, with no value" \
  "$(grep -cxE '      - (DSF_INTAKE_DATABASE_URL|INTAKE_BACKEND_KEY)' "$SRC/compose.intake-rollback.yml")" 2
check "d03/host.toml: intake-rollback's switch_env sends the password, then the key" \
  "$(grep -cF 'switch_env = { "intake-rollback" = ["BREEDING_RESEARCH_INTAKE_PASSWORD", "BREEDING_RESEARCH_INTAKE_BACKEND_KEY"] }' "$ROOT/d03/host.toml")" 1

# ---- intake-rollback: both values present
printf '%s\n%s\n' "$pw" "$key" >"$TMP/stdin"
run intake-rollback
check "both values: exit 0, compose up given the login URL and the key" "$?/$(given)" "0/$URL|$key"
upline="$(grep ' up ' "$TMP/argv")"
check "  one compose up, with compose.yml and compose.intake-rollback.yml, the two services alone" \
  "$(grep -c ' up ' "$TMP/argv")/$(sed -E 's#-f [^ ]*/(compose[a-z.-]*\.yml)#-f \1#g; s# --project-directory [^ ]*##' <<< "$upline")" \
  "1/compose -f compose.yml -f compose.intake-rollback.yml up -d --no-deps --pull never intake-backend intake-page"
check "  never --remove-orphans" "$(grep -c 'remove-orphans' "$TMP/argv")" 0
check "  both rollback pins pulled, then their ids read" \
  "$(grep -cxF -e "pull -q $OLD_BACKEND" -e "pull -q $OLD_PAGE" -e "image inspect -f {{.Id}} $OLD_BACKEND" -e "image inspect -f {{.Id}} $OLD_PAGE" "$TMP/argv")" 4
check "  the networks checked before compose up" \
  "$(grep -n -e 'network inspect' -e ' up ' "$TMP/argv" | tail -1 | grep -c ' up ')" 1
check "  neither value shown, in argv or any file" "$(( $(shown "$pw") + $(shown "$key") ))" 0
check "  says what is next (revert and install before the weekly refresh)" \
  "$(grep -c 'revert the 5a commits' "$TMP/out")" 1

# ---- intake-rollback: a missing or bad value exits 3 and runs no compose
refused() {  # refused WHAT LINE1 LINE2|-: LINE2 "-" means stdin has only one line
  if [ "$3" = - ]; then printf '%s\n' "$2" >"$TMP/stdin"; else printf '%s\n%s\n' "$2" "$3" >"$TMP/stdin"; fi
  run intake-rollback
  check "$1: exit 3, no compose, nothing given" "$?/$(composes)/$(given)" "3/0/compose up not reached"
  check "  says nothing changed" "$(grep -c '^\[ERROR\] intake-rollback: refused: .*nothing changed' "$TMP/out")" 1
  local v n=0
  for v in "$2" "$3"; do
    if [ -n "$v" ] && [ "$v" != - ]; then n=$((n + $(shown "$v"))); fi
  done
  check "  no value shown" "$n" 0
}
: >"$TMP/stdin"; run intake-rollback
check "no stdin at all: exit 3, no compose" "$?/$(composes)/$(given)" "3/0/compose up not reached"
refused "an empty password line" "" "$key"
refused "no key line" "$pw" -
refused "an empty key line" "$pw" ""
refused "a password that needs encoding" "$oddpw" "$key"
refused "a key with a character outside A-Za-z0-9._~-" "$pw" "$oddkey"
refused "a key shorter than 24 characters" "$pw" "$shortkey"
rm -f "$TMP/stdin"; run intake-rollback
check "stdin /dev/null: exit 3, no compose" "$?/$(composes)" "3/0"

# ---- intake-rollback: a pin that cannot be pulled, or a failed compose up, is an error (exit 1)
printf '%s\n%s\n' "$pw" "$key" >"$TMP/stdin"
run intake-rollback STUB_NO_PULL="$OLD_PAGE"
check "the page's rollback pin cannot be pulled: exit 1, no compose up" "$?/$(given)" "1/compose up not reached"
check "  no value shown" "$(( $(shown "$pw") + $(shown "$key") ))" 0
run intake-rollback STUB_UP_RC=1
check "compose up fails: exit 1" "$?" 1
check "  no value shown" "$(( $(shown "$pw") + $(shown "$key") ))" 0
rm -f "$TMP/stdin"
env -i PATH="$TMP/bin:$PATH" HOME="$TMP/home" T="$TMP" bash "$TMP/app/breeding-research.sh" intake-rollback extra \
  >"$TMP/out" 2>&1 </dev/null
check "intake-rollback stands alone (exit 2)" "$?/$(grep -c 'intake-rollback stands alone' "$TMP/out")" "2/1"

grep -q 'breeding-research | intake-backend | job-\*' "$TMP/app/breeding-research.sh"
check "dbrestore stops intake-backend" "$?" 0

[ "$fails" = 0 ] && echo "all cases passed"
exit "$((fails > 0))"
