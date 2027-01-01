#!/bin/bash
# d06/apps/ticketing/ticketing.sh against stubs (docker, hostname, getent): the start order, the tag (latest) and
# up pulling only missing images, the replica mode, the restore refusal build_host.py reads as a skip, the seeded restore, the backup host guard, and the mirror's files/.tmp exclusion.
# verify's wait for vikunja-mcp after `up` recreated it (2026-11-08 14:35Z: 000 for both, Uvicorn up
# 2 s later): sleep and date are stubs on a fake clock, so the 60 s cases take no real time.
# Nothing here reaches a registry, the vault or a host. Run: bash scripts/tests/test_ticketing_sh.sh
# TICKETING_SH=PATH tests another copy of ticketing.sh, for example the one before the wait, to see
# those cases fail.
set -uo pipefail
# A value exported in the caller's shell must not reach a case that does not set it.
unset TICKETING_MCP_WAIT_S STUB_MCP STUB_MCP_DOWN STUB_MCP_NO_CONTAINER STUB_INFO STUB_VERSION STUB_RUNNING STUB_MISSING
unset STUB_ACCT STUB_READ_FAIL STUB_CHANGE_FAIL STUB_CHANGE_NOOP STUB_CHANGE_SHARES STUB_CHANGE_ID
unset STUB_DB STUB_NOW STUB_VERIFY_DO STUB_DELETE_SQL STUB_DELETE_ALSO STUB_DELETE_FAIL

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
# backup_lib.sh's lock needs bash >= 4.1 ({fd} redirection) and flock: the hosts have both, macOS's
# bash 3.2 does not. Without them the two cases that reach the lock are skipped, and say so.
LOCK_OK=false
if command -v flock >/dev/null && bash -c '[ "${BASH_VERSINFO[0]}" -ge 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -ge 1 ]; }'; then
  LOCK_OK=true
fi
skip() { echo "skip $1 (needs bash >= 4.1 and flock; run on a host)"; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$REPO"/d06/apps/ticketing/{compose.yml,compose.vault.yml,docker-credential-ticketing-env} "$T/app/"
cp "${TICKETING_SH:-$REPO/d06/apps/ticketing/ticketing.sh}" "$T/app/ticketing.sh"
# The names the workstation hands ticketing.sh at deploy. A case sets them (to a plain stand-in
# word) by listing names in STUB_SET; no value is written here.
DEX_NAMES="TICKETING_DEPLOY_DEX_CLIENT_SECRET TICKETING_MCP_DEX_CLIENT_SECRET TICKETING_SSO_DEX_CLIENT_SECRET"
PULL_NAME="TICKETING_REGISTRY_PULL_TOKEN"

# docker: logs every call; `image inspect` says present unless STUB_MISSING; `compose ... config
# --images` names one image; a pull logs its DOCKER_CONFIG and asks the credential helper there, as
# Docker would; `exec -T vikunja-mcp` prints STUB_MCP ("200 401" by default), after its first
# STUB_MCP_DOWN tries ("never": every try) have printed "000 000" (Uvicorn not listening yet) or,
# with STUB_MCP_NO_CONTAINER, failed as an exec into a container that is not running does. Like
# compose, any compose call fails when a `${...:?}` the files use is empty: compose interpolates
# the whole file, unused services included. Each compose call also logs the tag it would use (TAG ...).
# For sso-plan: `compose ... config --format json` prints a vikunja service as compose.vault.yml
# makes it, its VAULT_DEX_CLIENT_SECRET the environment's TICKETING_SSO_DEX_CLIENT_SECRET (as compose
# would interpolate it); `inspect -f` prints a running upstream vikunja's image|id|entrypoint|cmd;
# `image inspect -f` prints an id or a revision (nothing, exit 1, with STUB_MISSING).
# For the operator-* switches (asyla #1693): `exec -T vikunja python -c` (the account read) prints the
# file STUB_ACCT, as ACCOUNT_READ would (a count, then one tab-separated line), and fails with
# STUB_READ_FAIL; `user change-status ID --disable|--enable` sets that line's status to 2 or 0
# (STUB_CHANGE_NOOP: leaves it; STUB_CHANGE_SHARES: also moves users_projects; STUB_CHANGE_ID: also
# sets the user id to that value, as if the name now read as another account; STUB_CHANGE_FAIL: exit 1).
# For operator-delete: with STUB_DB the account read is the script's own ACCOUNT_READ, run with this
# machine's python on that SQLite file (every other argument as given); `user delete ID` then runs
# STUB_DELETE_SQL on it (by default what Vikunja v2.8.0 deletes, below) and STUB_DELETE_ALSO, or with
# STUB_DELETE_FAIL only prints a line with an address and exits 1; `run --rm backup verify` runs
# STUB_VERIFY_DO (a shell command).
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
sql() { python3 -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit(); c.close()' "$STUB_DB" "$1"; }
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s#-f [^ ]*/compose.vault.yml#-f compose.vault.yml#; s# --project-directory [^ ]*##; s#-c .*#-c PROBE#" >> "$STUB_LOG"
if [ "$1" = compose ]; then
  for v in TICKETING_ROOT TICKETING_TAG; do
    [ -n "${!v:-}" ] || { echo "required variable $v is missing a value" >&2; echo "INTERPOLATION $v" >> "$STUB_LOG"; exit 1; }
  done
  echo "TAG $TICKETING_TAG" >> "$STUB_LOG"
fi
case "$*" in
  *"exec -T vikunja python -c"*)
    [ -z "${STUB_READ_FAIL:-}" ] || exit 1
    [ -n "${STUB_DB:-}" ] || { cat "$STUB_ACCT"; exit; }
    while [ "$1" != -c ]; do shift; done
    echo "READARGS ${*:3}" >> "$STUB_LOG"
    python3 -c "$2" "$3" "$STUB_DB" "${@:5}" ;;
  *" user delete "*)
    [ -z "${STUB_DELETE_FAIL:-}" ] || { echo "cannot delete op@example.invalid now" >&2; exit 1; }
    for id in "$@"; do case "$id" in ''|*[!0-9]*) ;; *) break ;; esac; done
    sql "${STUB_DELETE_SQL-DELETE FROM tasks WHERE project_id IN (SELECT id FROM projects WHERE owner_id = $id);
      DELETE FROM projects WHERE owner_id = $id; DELETE FROM users_projects WHERE user_id = $id;
      DELETE FROM webhooks WHERE created_by_id = $id; DELETE FROM api_tokens WHERE owner_id = $id;
      DELETE FROM task_assignees WHERE user_id = $id; DELETE FROM users WHERE id = $id;}
      ${STUB_DELETE_ALSO:-}"
    echo "User op@example.invalid deleted successfully." ;;
  *"run --rm backup verify"*) eval "${STUB_VERIFY_DO:-}" ;;
  *" user change-status "*)
    [ -z "${STUB_CHANGE_FAIL:-}" ] || exit 1
    case "$*" in *" --disable") s=2 ;; *" --enable") s=0 ;; *) exit 64 ;; esac
    if [ -z "${STUB_CHANGE_NOOP:-}" ]; then
      awk -F'\t' -v OFS='\t' -v s="$s" -v m="${STUB_CHANGE_SHARES:-}" -v id="${STUB_CHANGE_ID:-}" \
        'NR == 2 {$4 = s; if (m != "") $6 = $6 + 1; if (id != "") $1 = id} {print}' \
        "$STUB_ACCT" > "$STUB_ACCT.new" && mv "$STUB_ACCT.new" "$STUB_ACCT"
    fi
    echo "User status successfully changed" ;;
  *" --entrypoint python configure -c "*)   # configure-accounts: its stdin, and whether the value is in reach of compose
    IFS= read -r line; echo "ACCOUNTS_STDIN ${line:-none} ENV ${TICKETING_DEPLOY_DEX_CLIENT_SECRET:-none}" >> "$STUB_LOG"
    while [ "$1" != -c ]; do shift; done
    printf '%s' "$2" > "$STUB_LOG.py"; exit "${STUB_ACCOUNTS_RC:-0}" ;;
  *"config --images"*) echo "img:1" ;;
  *"config --format json"*)
    printf '{"name":"ticketing","services":{"vikunja":{"image":"gitea.asyla.org/theorg/ticketing-configure:%s","command":["serve"],"environment":{"OPENBAO_ADDR":"https://vault.asyla.org","VAULT_DEX_CLIENT_ID":"svc-ticketing-sso-a","VAULT_DEX_CLIENT_SECRET":"%s","VAULT_JWT_ROLE":"svc-ticketing-sso","TICKETING_KEYCLOAK_SSO":"on","VIKUNJA_SERVICE_JWTSECRET_FILE":"/secrets/vikunja-jwt-secret"}}}}\n' \
      "$TICKETING_TAG" "${TICKETING_SSO_DEX_CLIENT_SECRET:-}" ;;
  "image inspect -f"*)
    [ -z "${STUB_MISSING:-}" ] || exit 1
    case "$*" in *".Id"*) echo "sha256:target0" ;; *) echo "rev0" ;; esac ;;
  "image inspect"*) [ -z "${STUB_MISSING:-}" ] ;;
  "inspect -f"*) echo 'vikunja/vikunja:2.8.0|sha256:running0|["/app/vikunja/vikunja"]|null' ;;
  *" pull"*)
    echo "PULLCFG $DOCKER_CONFIG $(cat "$DOCKER_CONFIG/config.json" 2>/dev/null)" >> "$STUB_LOG"
    printf 'gitea.asyla.org' | docker-credential-ticketing-env get | grep -q '"Username":"theorg-registry"' \
      && echo "HELPER_OK" >> "$STUB_LOG" ;;
  *"ps -q vikunja"*) if [ -n "${STUB_RUNNING:-}" ]; then echo abc; fi ;;
  *"exec -T vikunja-mcp python -c"*)
    n=$(( $(cat "$STUB_MCP_TRIES" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_MCP_TRIES"
    echo "MCPTRY $n t=$(cat "$STUB_CLOCK")" >> "$STUB_LOG"
    if [ "${STUB_MCP_DOWN:-0}" = never ] || [ "$n" -le "${STUB_MCP_DOWN:-0}" ]; then
      if [ -n "${STUB_MCP_NO_CONTAINER:-}" ]; then echo 'service "vikunja-mcp" is not running' >&2; exit 1; fi
      echo "000 000"; exit 0
    fi
    echo "${STUB_MCP:-200 401}" ;;
esac
EOF
# sleep moves the fake clock that date +%s reads. Past 600 fake seconds it stops the script under
# test (its parent), so a wait with no bound fails the case instead of hanging the test.
cat > "$T/bin/sleep" <<'EOF'
#!/bin/bash
[ -n "${STUB_CLOCK:-}" ] || exec /bin/sleep "$@"
c=$(( $(cat "$STUB_CLOCK") + ${1%%.*} )); echo "$c" > "$STUB_CLOCK"
[ "$c" -le 600 ] || { echo "unexpected: fake clock past 600 s" >> "$STUB_LOG"; kill "$PPID"; }
EOF
# date +%s is STUB_NOW when set (a time of day for the backup's age), else the fake clock. `date -u -d
# TIME +%s` is GNU date's, done here with python, as macOS's date has no -d.
cat > "$T/bin/date" <<'EOF'
#!/bin/bash
if [ "$*" = "+%s" ] && [ -n "${STUB_NOW:-}" ]; then echo "$STUB_NOW"
elif [ "$*" = "+%s" ] && [ -n "${STUB_CLOCK:-}" ]; then cat "$STUB_CLOCK"
elif [ "$1 $2 ${4:-}" = "-u -d +%s" ]; then
  python3 -c 'import datetime, sys; print(int(datetime.datetime.strptime(sys.argv[1], "%Y-%m-%dT%H:%M:%S%z").timestamp()))' "$3" 2>/dev/null
else exec /bin/date "$@"; fi
EOF
cat > "$T/bin/hostname" <<'EOF'
#!/bin/bash
case "$1" in -s) echo "$STUB_HOST" ;; -I) echo "$STUB_IP " ;; esac
EOF
cat > "$T/bin/getent" <<'EOF'
#!/bin/bash
[ -n "${STUB_RESOLVES:-}" ] && echo "$STUB_RESOLVES  STREAM vikunja.asyla.org"
EOF
# curl: succeeds; with no -o among its args (verify's and sso-plan's read of /api/v1/info, not
# wait_ready or the public check) it prints an info JSON: STUB_INFO unset, openid_connect enabled
# with the provider keycloak; STUB_INFO=local, openid_connect off with no provider (serve's
# local-only start after a failed vault read). Its version is "v" plus STUB_VERSION (default 2.8.0,
# compose.yml's vikunja/vikunja pin; another value stands in for ticketing-configure's binary
# differing from that pin).
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
for a in "$@"; do [ "$a" = -o ] && exit 0; done
v="v${STUB_VERSION:-2.8.0}"
case "${STUB_INFO:-keycloak}" in
  local) printf '{"version":"%s","auth":{"local":{"enabled":true},"openid_connect":{"enabled":false,"providers":null}}}\n' "$v" ;;
  *) printf '{"version":"%s","auth":{"local":{"enabled":true},"openid_connect":{"enabled":true,"providers":[{"name":"theOrg sign-in","key":"keycloak","auth_url":"https://id.asyla.org/realms/theorg","client_id":"vikunja","scope":"openid profile email theorg-groups"}]}}}\n' "$v" ;;
esac
exit 0
EOF
chmod +x "$T/bin/"*
# bash skips a file on PATH it cannot run (a noexec temp dir) and takes the next one: the real
# docker would then act on this machine. Refuse to run then.
for s in docker hostname getent curl sleep date; do
  [ "$(PATH="$T/bin:$PATH" command -v "$s")" = "$T/bin/$s" ] || { echo "stub $s not runnable in $T/bin" >&2; exit 2; }
done

run() {   # run HOST SWITCH...: output in $OUT, docker calls in $T/log, status returned;
          # vikunja-mcp probes in $MCP_TRIES and the fake clock in $CLOCK, read after
  : > "$T/log"; echo 0 > "$T/clock"; rm -f "$T/mcptries"
  local set=() n rc
  for n in ${STUB_SET:-}; do set+=("$n=stand-in"); done
  OUT="$(env ${set[@]+"${set[@]}"} HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_HOST="$1" \
    STUB_CLOCK="$T/clock" STUB_MCP_TRIES="$T/mcptries" \
    TICKETING_VERIFY_WAIT_S=0 bash "$T/app/ticketing.sh" "${@:2}" 2>&1)"
  rc=$?
  MCP_TRIES="$(cat "$T/mcptries" 2>/dev/null || echo 0)"
  CLOCK="$(cat "$T/clock")"
  return "$rc"
}

# Start order on d06: DEPLOY.md 1-4, configure before vikunja-mcp, with the vault file.
STUB_SET="$DEX_NAMES" STUB_IP=10.0.0.65 run d06 up; rc=$?
calls="$(grep -E 'run --rm configure|up -d' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.vault.yml //')"
want="--profile ops run --rm configure jwt-secret
up -d vikunja
--profile ops run --rm configure
up -d vikunja-mcp"
[ "$rc" -eq 0 ] && [ "$calls" = "$want" ] && ok "up on d06: DEPLOY.md's start order, with compose.vault.yml" || bad "up on d06" "rc=$rc; $calls"
echo "$OUT" | grep -q 'vector not started' && ok "up without Loki/chronicle addresses warns that vector is off" \
  || bad "vector warning" "$OUT"
# That up had every image present: no pull (a rollback's re-tagged image stays), and the tag is latest.
tags="$(awk '/^TAG / {print $2}' "$T/log" | sort -u)"
! grep -q ' pull' "$T/log" && [ "$tags" = latest ] \
  && ok "up with every image present: no pull; the default tag is latest" || bad "up no pull" "tags=[$tags]; $(cat "$T/log")"
# The deploy's start (d06/host.toml: pull up): pulls through the helper first, then the start order.
STUB_SET="$DEX_NAMES $PULL_NAME" STUB_IP=10.0.0.65 run d06 pull up; rc=$?
first="$(grep -m1 -E ' pull$|run --rm configure|up -d' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.vault.yml //')"
[ "$rc" -eq 0 ] && [ "$first" = "--profile ops pull" ] && grep -q HELPER_OK "$T/log" && grep -q 'up -d vikunja-mcp' "$T/log" \
  && ok "pull up on d06 (the deploy's start): pulls first, then starts" || bad "pull up" "rc=$rc; first=[$first]; $(cat "$T/log")"
# A pin by hand: TICKETING_TAG_OVERRIDE is the tag of every compose call.
TICKETING_TAG_OVERRIDE=pin0 STUB_SET="$DEX_NAMES" STUB_IP=10.0.0.65 run d06 up; rc=$?
tags="$(awk '/^TAG / {print $2}' "$T/log" | sort -u)"
[ "$rc" -eq 0 ] && [ "$tags" = pin0 ] && ok "TICKETING_TAG_OVERRIDE pins the tag" || bad "tag override" "rc=$rc; tags=[$tags]"

# d06 without every Dex value in its environment: up, restart and configure refuse before any docker call.
for sw in up restart configure; do
  STUB_SET="TICKETING_MCP_DEX_CLIENT_SECRET" STUB_IP=10.0.0.65 run d06 "$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'come from OpenBao at deploy' && [ ! -s "$T/log" ] \
    && ok "$sw on d06 with one Dex value missing: refused before anything stops" || bad "d06 $sw without Dex" "rc=$rc; $OUT; $(cat "$T/log")"
done
# asyla #1693: the deploy and mcp values alone are not enough. Without the SSO one, vikunja's serve
# would exit 1 in a restart loop (an outage), so the start is refused before any docker call.
for sw in up restart configure; do
  STUB_SET="TICKETING_DEPLOY_DEX_CLIENT_SECRET TICKETING_MCP_DEX_CLIENT_SECRET" STUB_IP=10.0.0.65 run d06 "$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'come from OpenBao at deploy' && echo "$OUT" | grep -q TICKETING_SSO_DEX_CLIENT_SECRET \
    && [ ! -s "$T/log" ] && ! echo "$OUT" | grep -q stand-in \
    && ok "$sw on d06 with only the deploy and mcp Dex values: refused before any docker call" \
    || bad "d06 $sw without the SSO Dex value" "rc=$rc; $OUT; $(cat "$T/log")"
done

# Replica: compose.yml alone, vikunja only, no configure, no Dex values needed.
STUB_IP=10.0.0.69 run test01 up; rc=$?
[ "$rc" -eq 0 ] && grep -q 'compose.yml up -d --no-deps vikunja' "$T/log" && ! grep -q 'configure\|compose.vault.yml' "$T/log" \
  && ok "up on a replica: compose.yml alone, vikunja only, no configure" || bad "replica up" "rc=$rc; $(cat "$T/log")"
# Replica with a missing image: pulled after a registry login.
STUB_SET="$PULL_NAME" STUB_MISSING=1 STUB_IP=10.0.0.69 run test01 up; rc=$?
[ "$rc" -eq 0 ] && ! grep -q INTERPOLATION "$T/log" && grep -q HELPER_OK "$T/log" \
  && grep -q 'compose.yml --profile ops pull' "$T/log" && grep -q 'up -d --no-deps vikunja' "$T/log" \
  && ok "replica with a missing image: pulls through the credential helper, starts vikunja" \
  || bad "replica pull" "rc=$rc; $OUT; $(cat "$T/log")"
# The pull config held only the helper's name, and was removed when the script ended.
cfg="$(awk '/^PULLCFG/ {print $2; exit}' "$T/log")"
grep -qF '{"credHelpers":{"gitea.asyla.org":"ticketing-env"}}' "$T/log" && [ -n "$cfg" ] && [ ! -e "$cfg" ] \
  && ok "pulls use a throwaway DOCKER_CONFIG naming only the helper, removed afterwards" || bad "pull config" "[$cfg] $(cat "$T/log")"
# Missing images and no pull token in the environment: a failure naming where it comes from.
STUB_MISSING=1 STUB_IP=10.0.0.69 run test01 up; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'images missing; the pull token comes from the workstation' \
  && ! grep -q 'pull\|up -d' "$T/log" && ok "missing images with no pull token: fails before any pull or start" \
  || bad "missing images no token" "rc=$rc; $OUT; $(cat "$T/log")"
# The helper alone: get answers only with a plain value; store, erase and list refuse; no value is printed on stderr.
HELPER="$T/app/docker-credential-ticketing-env"
[ "$(stat -f %Lp "$REPO/d06/apps/ticketing/docker-credential-ticketing-env" 2>/dev/null || stat -c %a "$REPO/d06/apps/ticketing/docker-credential-ticketing-env")" = 755 ] \
  && ok "the helper is executable (755)" || bad "helper mode"
got="$(printf 'gitea.asyla.org\n' | env "$PULL_NAME=stand-in" "$HELPER" get)"; rc=$?
want="$(printf '{"ServerURL":"%s","Username":"%s","Secret":"%s"}' gitea.asyla.org theorg-registry stand-in)"
[ "$rc" -eq 0 ] && [ "$got" = "$want" ] \
  && ok "helper get: the server, the user and the environment's value as JSON" || bad "helper get" "rc=$rc"
err="$(printf 'gitea.asyla.org' | env -u "$PULL_NAME" "$HELPER" get 2>&1 >/dev/null)"; rc=$?
[ "$rc" -ne 0 ] && echo "$err" | grep -q 'not in this process' && ok "helper get with the value unset: exit 1, says why" || bad "helper unset" "rc=$rc"
err="$(printf 'gitea.asyla.org' | env "$PULL_NAME=stand in\"x" "$HELPER" get 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && echo "$err" | grep -q 'outside' && ! echo "$err" | grep -q 'stand in' \
  && ok "helper get with a value outside [A-Za-z0-9_.-]: refused, value not shown" || bad "helper bad value" "rc=$rc"
hrc=0
for c in store erase list; do echo '{}' | "$HELPER" "$c" 2>/dev/null && hrc=1; done
[ "$hrc" -eq 0 ] && ok "helper store, erase and list refuse" || bad "helper write ops"
# images (build_host.py's replica guard): pull missing with the login, image names alone on stdout.
: > "$T/log"
IMGS="$(env "$PULL_NAME=stand-in" HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_HOST=test01 STUB_MISSING=1 bash "$T/app/ticketing.sh" images 2>/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && [ "$IMGS" = "img:1" ] && grep -q HELPER_OK "$T/log" \
  && ok "images on a replica: pulls through the credential helper, prints only image names" || bad "images" "rc=$rc; [$IMGS]"
STUB_SET="$DEX_NAMES" STUB_IP=10.0.0.69 run test01 configure; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'never on a replica' && ok "configure refused on a replica" \
  || bad "replica configure" "rc=$rc; $OUT"

# verify on d06: vikunja-mcp checked inside its container (it has no published port).
STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && grep -q 'compose.vault.yml exec -T vikunja-mcp python -c' "$T/log" && echo "$OUT" | grep -q '(401)' \
  && ok "verify on d06: vikunja-mcp /metrics 200 and /mcp 401 from inside its container" || bad "verify d06" "rc=$rc; $OUT"
[ "$MCP_TRIES" -eq 1 ] && [ "$CLOCK" -eq 0 ] && ! echo "$OUT" | grep -q 'answered after' \
  && ok "verify on d06: vikunja-mcp answering at once is one probe, no wait" || bad "verify d06 no wait" "tries=$MCP_TRIES clock=$CLOCK; $OUT"
# asyla #1693: verify on d06 checks Keycloak sign-in in /api/v1/info. serve starts Vikunja
# local-only when its vault read fails (one ERROR line in its log, nothing else): verify fails then.
echo "$OUT" | grep -qF '[INFO] vikunja lists the OpenID provider keycloak' && ! echo "$OUT" | grep -q ERROR \
  && ok "verify on d06: /api/v1/info lists the provider keycloak: passes" || bad "verify d06 keycloak" "rc=$rc; $OUT"
STUB_INFO=local STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "[ERROR] vikunja's /api/v1/info lists no OpenID provider keycloak (openid_connect enabled: false, providers: none)" \
  && echo "$OUT" | grep -qF '[INFO] vikunja-mcp /metrics OK' \
  && ok "verify on d06: Vikunja local-only (no provider keycloak): fails with an ERROR naming it" \
  || bad "verify d06 local-only" "rc=$rc; $OUT"
# The ERROR names both causes (serve's failed vault read; Vikunja dropping the provider after a
# failed Keycloak discovery at its start) and the fix, a restart of vikunja.
err="$(echo "$OUT" | grep -F "lists no OpenID provider keycloak")"
echo "$err" | grep -qF "Keycloak sign-in is OFF for this start" && echo "$err" | grep -qF "Keycloak discovery failed" \
  && echo "$err" | grep -qF "GetAllProviders" && echo "$err" | grep -qF "ticketing.sh restart" \
  && echo "$err" | grep -qF "id.asyla.org" \
  && ok "verify on d06: the no-keycloak ERROR names both causes and the restart" || bad "verify d06 keycloak causes" "$err"
STUB_INFO=local STUB_IP=10.0.0.69 run test01 verify; rc=$?
[ "$rc" -eq 0 ] && ! echo "$OUT" | grep -q ERROR \
  && ok "verify on a replica: no Keycloak sign-in there, not checked" || bad "verify replica local-only" "rc=$rc; $OUT"

# On d06 the Vikunja binary is ticketing-configure's, not compose.yml's vikunja/vikunja pin (2.8.0):
# verify compares /api/v1/info's version with the pin and warns, never fails, on a difference.
STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -qF "[INFO] vikunja runs 2.8.0, the version compose.yml's vikunja/vikunja pin names" \
  && ! echo "$OUT" | grep -q WARN \
  && ok "verify on d06: live version equals compose.yml's pin: INFO, no warning" || bad "verify d06 version same" "rc=$rc; $OUT"
STUB_VERSION=2.9.1 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -F '[WARN] vikunja on d06 runs 2.9.1' | grep -qF 'names 2.8.0: they differ' \
  && ! echo "$OUT" | grep -q ERROR \
  && ok "verify on d06: live 2.9.1 against the 2.8.0 pin: a WARN naming both, still passes" || bad "verify d06 version differs" "rc=$rc; $OUT"
STUB_VERSION=2.9.1 STUB_IP=10.0.0.69 run test01 verify; rc=$?
[ "$rc" -eq 0 ] && ! echo "$OUT" | grep -q WARN \
  && ok "verify on a replica: no version comparison" || bad "verify replica version" "rc=$rc; $OUT"

# compose.vault.yml: the vikunja service sets GODEBUG=multipathtcp=0 (upstream's image sets it,
# ticketing-configure's does not), and configure has a /dev/shm big enough for converge's db copy.
service_block() {   # service_block NAME: that service's lines in compose.vault.yml
  awk -v s="  $1:" '$0 == s {on=1; next} on && /^  [^ #]/ {exit} on && /^[^ ]/ {exit} on' "$REPO/d06/apps/ticketing/compose.vault.yml"
}
service_block vikunja | grep -qE '^ +GODEBUG: "multipathtcp=0"$' \
  && ok "compose.vault.yml: vikunja sets GODEBUG multipathtcp=0" || bad "vikunja GODEBUG" "$(service_block vikunja)"
service_block configure | grep -qE '^ +shm_size: "128m"$' \
  && ok "compose.vault.yml: configure has shm_size 128m" || bad "configure shm_size" "$(service_block configure)"
STUB_MCP="200 200" STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'answered 200, not 401' && ok "verify on d06: an open /mcp fails" || bad "verify open mcp" "rc=$rc; $OUT"
[ "$MCP_TRIES" -eq 1 ] && [ "$CLOCK" -eq 0 ] && ! echo "$OUT" | grep -q 'waited' \
  && ok "verify on d06: a wrong answer (not 000) is judged at once, no wait" || bad "verify wrong answer waits" "tries=$MCP_TRIES clock=$CLOCK; $OUT"
STUB_MCP="503 401" STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && [ "$MCP_TRIES" -eq 1 ] && echo "$OUT" | grep -qF '[ERROR] vikunja-mcp /metrics answered 503, not 200' \
  && ok "verify on d06: /metrics 503 fails at once" || bad "verify metrics 503" "rc=$rc tries=$MCP_TRIES; $OUT"

# 2026-11-08 14:35Z: `up` recreated vikunja-mcp and verify probed it before Uvicorn listened (000
# for both); it answered 2 s later. verify now asks again while an answer is 000, up to 60 s.
STUB_MCP_DOWN=2 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && [ "$MCP_TRIES" -eq 3 ] && [ "$CLOCK" -eq 4 ] && echo "$OUT" | grep -qF '[INFO] vikunja-mcp answered after 4s, try 3 (starting up)' \
  && echo "$OUT" | grep -qF '[INFO] vikunja-mcp /metrics OK' && echo "$OUT" | grep -q '(401)' && ! echo "$OUT" | grep -q ERROR \
  && ok "verify on d06: vikunja-mcp answers 4 s after up (2026-11-08): waits, passes" || bad "verify mcp late" "rc=$rc tries=$MCP_TRIES clock=$CLOCK; $OUT"
STUB_MCP_DOWN=2 STUB_MCP_NO_CONTAINER=1 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && [ "$MCP_TRIES" -eq 3 ] && ! echo "$OUT" | grep -q ERROR \
  && ok "verify on d06: exec fails while vikunja-mcp is not running yet: waits, passes" || bad "verify mcp no container" "rc=$rc tries=$MCP_TRIES; $OUT"
STUB_MCP_DOWN=29 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -eq 0 ] && [ "$MCP_TRIES" -eq 30 ] && [ "$CLOCK" -eq 58 ] \
  && ok "verify on d06: vikunja-mcp answers at 58 s, inside the 60 s wait" || bad "verify mcp 58 s" "rc=$rc tries=$MCP_TRIES clock=$CLOCK; $OUT"
# Still 000 at the deadline: fatal, as before, and the error says how long it waited.
STUB_MCP_DOWN=never STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && [ "$CLOCK" -ge 60 ] && [ "$CLOCK" -le 62 ] \
  && echo "$OUT" | grep -qF '[ERROR] vikunja-mcp /metrics answered 000, not 200 (waited 60s)' \
  && echo "$OUT" | grep -qF '[ERROR] vikunja-mcp /mcp with no bearer answered 000, not 401 (waited 60s)' \
  && ! grep -q '^unexpected' "$T/log" \
  && ok "verify on d06: vikunja-mcp never answers: fails after the 60 s wait" || bad "verify mcp never" "rc=$rc tries=$MCP_TRIES clock=$CLOCK; $OUT"
STUB_MCP_DOWN=never TICKETING_MCP_WAIT_S=10 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && [ "$CLOCK" -ge 10 ] && [ "$CLOCK" -le 12 ] && echo "$OUT" | grep -qF '(waited 10s)' \
  && ok "verify on d06: TICKETING_MCP_WAIT_S=10 waits 10 s" || bad "verify mcp wait 10" "rc=$rc clock=$CLOCK; $OUT"
# One answer 000 is still no answer: asked again; once both answer, judged as before.
STUB_MCP_DOWN=1 STUB_MCP="200 000" TICKETING_MCP_WAIT_S=4 STUB_IP=10.0.0.65 run d06 verify; rc=$?
[ "$rc" -ne 0 ] && [ "$MCP_TRIES" -eq 3 ] && echo "$OUT" | grep -qF '[INFO] vikunja-mcp /metrics OK' \
  && echo "$OUT" | grep -qF 'answered 000, not 401 (waited 4s)' \
  && ok "verify on d06: /mcp alone 000 is asked again, fatal at the deadline" || bad "verify mcp half" "rc=$rc tries=$MCP_TRIES; $OUT"
STUB_IP=10.0.0.69 run test01 verify; rc=$?
[ "$rc" -eq 0 ] && ! grep -q 'exec' "$T/log" && ok "verify on a replica: vikunja only" || bad "verify replica" "rc=$rc; $OUT"

# sso-plan (asyla #1693): read-only. With every Dex name set (compose config then holds the SSO
# stand-in): no compose up, run, down or pull, no container environment read, no value printed.
STUB_RUNNING=1 STUB_SET="$DEX_NAMES $PULL_NAME" STUB_IP=10.0.0.65 run d06 sso-plan; rc=$?
writes="$(grep -E '^docker compose .* (up|run|down|pull)( |$)' "$T/log")"
[ "$rc" -eq 0 ] && [ -z "$writes" ] && ! grep -qF '.Config.Env' "$T/log" && grep -q 'config --format json' "$T/log" \
  && ok "sso-plan on d06: no compose up, run, down or pull; no .Config.Env read" || bad "sso-plan writes" "rc=$rc; $OUT; $(cat "$T/log")"
! echo "$OUT" | grep -q stand-in \
  && ok "sso-plan on d06 with every Dex name set: no value in its output" || bad "sso-plan value shown" "$OUT"
echo "$OUT" | grep -qF '[PLAN] running vikunja: image vikunja/vikunja:2.8.0 (revision rev0)' \
  && echo "$OUT" | grep -qF '[PLAN] target vikunja: image gitea.asyla.org/theorg/ticketing-configure:latest; command ["serve"]; TICKETING_KEYCLOAK_SSO on' \
  && echo "$OUT" | grep -q '^\[PLAN\] target vikunja environment names: .*VAULT_DEX_CLIENT_SECRET' \
  && echo "$OUT" | grep -qF '[PLAN] live /api/v1/info: openid_connect enabled true; providers keycloak' \
  && echo "$OUT" | grep -qF '[PLAN] an up would: recreate vikunja: vikunja/vikunja:2.8.0 null -> gitea.asyla.org/theorg/ticketing-configure:latest ["serve"]' \
  && ok "sso-plan on d06: running and target image and command, env names, live sign-in, the change" \
  || bad "sso-plan content" "$OUT"
echo "$OUT" | grep -qF "[PLAN] vikunja version: live 2.8.0 (/api/v1/info); compose.yml's vikunja/vikunja pin 2.8.0" \
  && ok "sso-plan on d06: prints the live and pinned Vikunja versions" || bad "sso-plan versions" "$OUT"
STUB_VERSION=2.9.1 STUB_IP=10.0.0.65 run d06 sso-plan; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -qF "[PLAN] vikunja version: live 2.9.1 (/api/v1/info); compose.yml's vikunja/vikunja pin 2.8.0" \
  && ok "sso-plan on d06: a live version other than the pin is shown beside it" || bad "sso-plan versions differ" "rc=$rc; $OUT"
STUB_IP=10.0.0.65 run d06 sso-plan; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -qF '[PLAN] running vikunja: none' && echo "$OUT" | grep -q '^\[PLAN\] an up would: start vikunja' \
  && ok "sso-plan on d06 with no Dex name set: rc 0 (needs none)" || bad "sso-plan without Dex" "rc=$rc; $OUT"
STUB_IP=10.0.0.69 run test01 sso-plan; rc=$?
[ "$rc" -eq 0 ] && ! grep -q 'compose.vault.yml' "$T/log" && echo "$OUT" | grep -q '^\[PLAN\] replica of d06' \
  && ok "sso-plan on a replica: compose.yml alone" || bad "sso-plan replica" "rc=$rc; $OUT"

# operator-status, operator-disable, operator-enable (asyla #1693; theOrg ticketing DEPLOY.md
# "Retiring the operator's local account", step 2). The account read is stubbed from STUB_ACCT:
# acct COUNT [ROW]: ROW is id username issuer status owned users_projects team_members bots identities.
export STUB_ACCT="$T/acct"
acct() { { echo "$1"; [ -z "${2:-}" ] || echo "$2" | tr ' ' '\t'; } > "$STUB_ACCT"; }
ACTIVE="27 shepner local 0 3 5 1 0 0"
changes() { grep -c ' user change-status ' "$T/log"; }
writes_re='^docker compose .* (up|run|down|pull|restart|stop)( |$)'

acct 1 "$ACTIVE"
STUB_IP=10.0.0.65 run d06 operator-status; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -qxF '[ACCOUNT] user id 27, username shepner, issuer local, status 0 (active)' \
  && echo "$OUT" | grep -qxF '[ACCOUNT] holds: owned projects 3, users_projects 5, team_members 1, owned bots 0, linked identities 0' \
  && grep -q 'compose.vault.yml exec -T vikunja python -c PROBE' "$T/log" && [ "$(changes)" -eq 0 ] \
  && ! grep -qE "$writes_re" "$T/log" \
  && ok "operator-status on d06: id, username, issuer, status and holdings; read only, no CLI" \
  || bad "operator-status" "rc=$rc; $OUT; $(cat "$T/log")"
STUB_IP=10.0.0.69 run test01 operator-status; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q "replica's copy" && ! grep -q compose.vault.yml "$T/log" \
  && ok "operator-status on a replica: reads the replica's copy, says so" || bad "operator-status replica" "rc=$rc; $OUT"

# disable on d06 (the name resolves here): read, change-status 27 --disable in vikunja, read back.
acct 1 "$ACTIVE"
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
seq="$(grep -E 'python -c|change-status' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.vault.yml //')"
want="exec -T vikunja python -c PROBE
exec -T -w /app/vikunja vikunja /app/vikunja/vikunja user change-status 27 --disable
exec -T vikunja python -c PROBE"
[ "$rc" -eq 0 ] && [ "$seq" = "$want" ] && ! grep -qE "$writes_re" "$T/log" \
  && echo "$OUT" | grep -qF 'shepner (user id 27) is now disabled (status 2); what it holds is unchanged' \
  && echo "$OUT" | grep -qxF '[ACCOUNT] user id 27, username shepner, issuer local, status 2 (disabled)' \
  && ok "operator-disable on d06: read, change-status 27 --disable in the running vikunja, read back disabled" \
  || bad "operator-disable" "rc=$rc; [$seq]; $OUT"
# Again: already disabled, nothing to do, no change-status.
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
[ "$rc" -eq 0 ] && [ "$(changes)" -eq 0 ] && echo "$OUT" | grep -q 'already disabled; nothing to do' \
  && ok "operator-disable when already disabled: a no-op" || bad "operator-disable no-op" "rc=$rc; $OUT"
# enable: the reverse, from disabled.
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-enable; rc=$?
[ "$rc" -eq 0 ] && grep -q 'vikunja /app/vikunja/vikunja user change-status 27 --enable$' "$T/log" && [ "$(changes)" -eq 1 ] \
  && echo "$OUT" | grep -qF 'is now active (status 0)' \
  && ok "operator-enable on d06: change-status 27 --enable, read back active" || bad "operator-enable" "rc=$rc; $OUT"
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-enable; rc=$?
[ "$rc" -eq 0 ] && [ "$(changes)" -eq 0 ] && echo "$OUT" | grep -q 'already active; nothing to do' \
  && ok "operator-enable when already active: a no-op" || bad "operator-enable no-op" "rc=$rc; $OUT"
# enable re-enables a disabled account only: locked (3) or awaiting email confirmation (1) is refused.
for st in 1 3; do
  acct 1 "27 shepner local $st 3 5 1 0 0"
  STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-enable; rc=$?
  [ "$rc" -ne 0 ] && [ "$(changes)" -eq 0 ] && echo "$OUT" | grep -q 're-enables a disabled account only' \
    && ok "operator-enable on status $st: refused, nothing changed" || bad "operator-enable status $st" "rc=$rc; $OUT"
done

# Refusals before any read: a replica, and a host the name does not resolve to.
for sw in operator-disable operator-enable; do
  acct 1 "$ACTIVE"
  STUB_IP=10.0.0.69 STUB_RESOLVES=10.0.0.65 run test01 "$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'never on a replica' && [ ! -s "$T/log" ] \
    && ok "$sw on a replica: refused before any docker call" || bad "$sw replica" "rc=$rc; $OUT; $(cat "$T/log")"
  STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.62 run d06 "$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'not to this host' && echo "$OUT" | grep -q 'not changing the account' \
    && [ ! -s "$T/log" ] && ok "$sw where vikunja.asyla.org resolves elsewhere: refused before any docker call" \
    || bad "$sw serving host" "rc=$rc; $OUT; $(cat "$T/log")"
  STUB_IP=10.0.0.65 run d06 "$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'does not resolve' && [ ! -s "$T/log" ] \
    && ok "$sw where the name does not resolve: refused" || bad "$sw unresolved" "rc=$rc; $OUT"
done

# Refusals after the read, before any change: not exactly one local shepner, or not id 27.
refused_case() {   # refused_case LABEL GREP COUNT [ROW]: disable refused, no change-status, GREP in output
  acct "$3" "${4:-}"
  STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
  [ "$rc" -ne 0 ] && [ "$(changes)" -eq 0 ] && echo "$OUT" | grep -qF "$2" \
    && ok "operator-disable, $1: refused, nothing changed" || bad "operator-disable $1" "rc=$rc; $OUT"
}
refused_case "no such account" "no Vikunja account named shepner" 0
refused_case "two accounts case folded" "2 Vikunja accounts are named shepner (case folded), not one" 2
refused_case "a Keycloak user" "is not the local user shepner (username shepner, issuer https://id.asyla.org/realms/theorg)" \
  1 "27 shepner https://id.asyla.org/realms/theorg 0 3 5 1 0 0"
refused_case "another case of the name" "is not the local user shepner (username Shepner" 1 "27 Shepner local 0 3 5 1 0 0"
refused_case "user id 28" "shepner is user id 28, not 27" 1 "28 shepner local 0 3 5 1 0 0"
refused_case "an owned bot" "owned bots 1, linked identities 0: both must be 0" 1 "27 shepner local 0 3 5 1 1 0"
refused_case "a linked identity" "owned bots 0, linked identities 1: both must be 0" 1 "27 shepner local 0 3 5 1 0 1"
refused_case "an unreadable database" "reading Vikunja's users failed (OperationalError)" "unreadable OperationalError"
refused_case "a malformed line" "unexpected line" 1 "27 shepner local x 3 5 1 0 0"
acct 1 "$ACTIVE"
STUB_READ_FAIL=1 STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
[ "$rc" -ne 0 ] && [ "$(changes)" -eq 0 ] && echo "$OUT" | grep -q 'is vikunja running' \
  && ok "operator-disable when the read fails (vikunja not running): refused" || bad "operator-disable read fails" "rc=$rc; $OUT"
# operator-status fails too when it is not one local user (it is the verify step).
acct 1 "27 shepner https://id.asyla.org/realms/theorg 0 3 5 1 0 0"
STUB_IP=10.0.0.65 run d06 operator-status; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'is not the local user' \
  && ok "operator-status on a non-local account: fails" || bad "operator-status non-local" "rc=$rc; $OUT"

# The read back: change-status that changes nothing, fails, or moves a share fails the switch.
acct 1 "$ACTIVE"
STUB_CHANGE_NOOP=1 STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "status is 0 (active) after change-status, not 2 (disabled)" \
  && ok "operator-disable whose status did not change: fails" || bad "operator-disable no change" "rc=$rc; $OUT"
acct 1 "$ACTIVE"
STUB_CHANGE_FAIL=1 STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "change-status 27 --disable failed" \
  && ok "operator-disable whose change-status fails: fails" || bad "operator-disable cli fails" "rc=$rc; $OUT"
acct 1 "$ACTIVE"
STUB_CHANGE_SHARES=1 STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-disable; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "what shepner holds changed: before: owned projects 3, users_projects 5" \
  && echo "$OUT" | grep -qF "after: owned projects 3, users_projects 6" \
  && ok "operator-disable after which a share moved: fails, naming both" || bad "operator-disable shares" "rc=$rc; $OUT"
# The read back names another user id (status and holdings as wanted): fails on the id.
for sw in disable enable; do
  if [ "$sw" = disable ]; then acct 1 "$ACTIVE"; else acct 1 "27 shepner local 2 3 5 1 0 0"; fi
  STUB_CHANGE_ID=28 STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 "operator-$sw"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "after change-status, shepner reads as user id 28, not 27" \
    && ! echo "$OUT" | grep -q 'is now ' \
    && ok "operator-$sw whose read back is another user id: fails on the id" || bad "operator-$sw id" "rc=$rc; $OUT"
done
unset STUB_ACCT

# operator-delete (asyla #1693; DEPLOY.md step 3). Here the account read is the script's own
# ACCOUNT_READ on a real SQLite file (STUB_DB) that the stubbed `user delete` changes. del_db [SQL]
# makes it anew, with the state before the delete (user 27 disabled, owning the empty project 175)
# and then SQL, and a backup taken at $TAKEN with its finished mirror.
export STUB_DB="$T/del/vikunja.db"
TAKEN="2026-12-11T09:50:47Z"
AT="$("$T/bin/date" -u -d "$TAKEN" +%s)"
NOW=$((AT + 3600))
BK="$T/dl/Ticketing/backup" MIRROR="$T/d1/Ticketing/mirror"
del_sql() { python3 -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit(); c.close()' "$STUB_DB" "$1"; }
del_db() {
  rm -rf "$T/del" "$BK" "$MIRROR"; mkdir -p "$T/del" "$BK" "$MIRROR"
  echo "OK $TAKEN" > "$BK/STATUS"; echo "OK $TAKEN" > "$MIRROR/STATUS"
  echo "OK 2026-12-11T03:50:50-06:00 from d06:$BK" > "$MIRROR/.backup-status"
  del_sql "
CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT, email TEXT, password TEXT, status INTEGER DEFAULT 0,
                    issuer TEXT, subject TEXT, bot_owner_id INTEGER);
CREATE TABLE projects (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, owner_id INTEGER, parent_project_id INTEGER);
CREATE TABLE tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, project_id INTEGER);
CREATE TABLE users_projects (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, project_id INTEGER);
CREATE TABLE team_projects (id INTEGER PRIMARY KEY AUTOINCREMENT, team_id INTEGER, project_id INTEGER);
CREATE TABLE link_shares (id INTEGER PRIMARY KEY AUTOINCREMENT, hash TEXT, project_id INTEGER);
CREATE TABLE team_members (id INTEGER PRIMARY KEY AUTOINCREMENT, team_id INTEGER, user_id INTEGER);
CREATE TABLE user_identities (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER, issuer TEXT, subject TEXT);
CREATE TABLE webhooks (id INTEGER PRIMARY KEY AUTOINCREMENT, target_url TEXT, project_id INTEGER, created_by_id INTEGER);
CREATE TABLE api_tokens (id INTEGER PRIMARY KEY AUTOINCREMENT, token_hash TEXT, owner_id INTEGER);
CREATE TABLE task_assignees (id INTEGER PRIMARY KEY AUTOINCREMENT, task_id INTEGER, user_id INTEGER);
INSERT INTO webhooks VALUES (3, 'https://hook.example.invalid', 1, 54), (5, 'https://hook.example.invalid', 168, 60);
INSERT INTO api_tokens VALUES (2, 'HASHVALUE', 54);
INSERT INTO task_assignees VALUES (7, 1, 54), (8, 2, 60);
INSERT INTO users VALUES (27, 'shepner', 'op@example.invalid', 'HASHVALUE', 2, 'local', 'SUBJECTVALUE', NULL),
  (54, 'stephen', 'op@example.invalid', NULL, 0, 'https://id.example.invalid', 'SUB2', NULL), (60, 'bot-x', NULL, NULL, 0, 'local', NULL, 54);
INSERT INTO projects VALUES (1, 'Homelab', 54, NULL), (168, 'Money', 54, 0), (175, 'Inbox', 27, NULL), (275, 'Inbox', 54, NULL);
INSERT INTO tasks VALUES (1, 'a', 1), (2, 'b', 1), (9, 'c', 168);
INSERT INTO users_projects VALUES (1, 27, 168), (2, 27, 1);
${1:-}"
}
del_run() { STUB_NOW="${STUB_NOW:-$NOW}" STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 operator-delete; }
deletes() { grep -c ' user delete ' "$T/log"; }
leaks() { echo "$OUT" | grep -qE 'HASHVALUE|SUBJECTVALUE|SUB2|example\.invalid|LINKHASH'; }
INBOX='[PROJECT] id 175, title "Inbox", tasks 0 (child projects 0, user shares 0, team shares 0, link shares 0, parent 0)'
OTHERS="other users' webhooks 2 (up to 5), API tokens 1 (up to 2), task assignments 2 (up to 8)"
BEFORE="[INFO] before: users 3 (ids up to 60), projects 4 (up to 275), tasks 3 (up to 9); $OTHERS"
AFTER="[INFO] after: users 2 (ids up to 60), projects 3 (up to 275), tasks 3 (up to 9); $OTHERS"
BEFORE_IDS='[INFO] before: ids of the 1 project(s) shepner owns, to be gone after: 175'
RERUN='a rerun proves only that the account is gone, not that nothing else was lost: compare with the [INFO] before: lines printed above'

# Success: read, the backup's verify, read again, the delete by id, the read back with the bounds and
# the owned project's id.
del_db; del_run; rc=$?
seq="$(grep -E '^docker compose .*(python -c|user delete|backup verify)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.vault.yml //')"
want="exec -T vikunja python -c PROBE
--profile ops run --rm backup verify
exec -T vikunja python -c PROBE
exec -T -w /app/vikunja vikunja /app/vikunja/vikunja user delete 27 --now --confirm
exec -T vikunja python -c PROBE"
reads="$(grep '^READARGS' "$T/log")"
wantreads="READARGS shepner /db/vikunja.db /dev/shm /proc/self/mounts 27
READARGS shepner /db/vikunja.db /dev/shm /proc/self/mounts 27
READARGS shepner /db/vikunja.db /dev/shm /proc/self/mounts 27 60 275 9 5 2 8 175"
[ "$rc" -eq 0 ] && [ "$seq" = "$want" ] && [ "$reads" = "$wantreads" ] \
  && ! grep -E "$writes_re" "$T/log" | grep -qv 'run --rm backup verify$' \
  && ok "operator-delete on d06: read, verify the backup, read again, user delete 27 --now --confirm, read back; nothing else" \
  || bad "operator-delete calls" "rc=$rc; [$seq] [$reads]; $OUT"
echo "$OUT" | grep -qxF "$INBOX" \
  && echo "$OUT" | grep -qxF "[BACKUP] $BK, mirrored to $MIRROR: taken $TAKEN (60 min ago), verified now" \
  && echo "$OUT" | grep -qxF '[ACCOUNT] also holds: webhooks 0, API tokens 0, task assignments 0' \
  && echo "$OUT" | grep -qxF "$BEFORE" && echo "$OUT" | grep -qxF "$BEFORE_IDS" && echo "$OUT" | grep -qxF "$AFTER" \
  && echo "$OUT" | grep -qF "shepner (user id 27) is deleted, with the 1 project(s) it owned. Compared before and after: the counts of users, projects, tasks, and other users' webhooks, API tokens and task assignments" \
  && ok "operator-delete prints what it holds, the project it owns, the backup's path and time, the values before and after, and what was compared" \
  || bad "operator-delete output" "$OUT"
! leaks && echo "$OUT" | grep -qF 'User [address] deleted successfully.' \
  && ok "operator-delete prints no email, subject or hash (the CLI's address is masked)" || bad "operator-delete leaks" "$OUT"
# Again: already gone, so nothing to do. The backup is not looked at: an old or missing one is no error.
rm "$BK/STATUS"; del_run; rc=$?
[ "$rc" -eq 0 ] && [ "$(deletes)" -eq 0 ] && echo "$OUT" | grep -qF 'shepner (user id 27) is already gone; nothing to do' \
  && ! grep -q 'backup verify' "$T/log" && ok "operator-delete when already gone: says so, exit 0, no delete" || bad "operator-delete no-op" "rc=$rc; $OUT"
# Two owned projects; none; a row added to each compared table while it runs; a backup one second under 24 h.
del_ok() {   # del_ok LABEL GREP [SQL]
  del_db "${3:-}"; del_run; rc=$?
  [ "$rc" -eq 0 ] && [ "$(deletes)" -eq 1 ] && echo "$OUT" | grep -qF "$2" && ! leaks \
    && ok "operator-delete, $1: deleted" || bad "operator-delete $1" "rc=$rc; $OUT"
}
del_ok "two empty owned projects" "with the 2 project(s) it owned" "INSERT INTO projects VALUES (300, 'Mail op@example.invalid', 27, NULL);"
echo "$OUT" | grep -qF '[PROJECT] id 300, title "Mail [address]", tasks 0 ' && grep -q '^READARGS .* 27 60 300 9 5 2 8 175 300$' "$T/log" \
  && echo "$OUT" | grep -qxF '[INFO] before: ids of the 2 project(s) shepner owns, to be gone after: 175 300' \
  && ok "operator-delete: each owned project printed (an address in a title masked) and looked for after" || bad "operator-delete two projects" "$OUT"
del_ok "no owned project" "with the 0 project(s) it owned" "DELETE FROM projects WHERE id = 175;"
STUB_DELETE_ALSO="INSERT INTO tasks (title, project_id) VALUES ('new', 1); INSERT INTO projects (title, owner_id) VALUES ('new', 54); INSERT INTO users (username) VALUES ('new');
  INSERT INTO webhooks (created_by_id) VALUES (54); INSERT INTO api_tokens (owner_id) VALUES (54); INSERT INTO task_assignees (task_id, user_id) VALUES (9, 54);" \
  del_ok "a ticket, project, user, webhook, token and assignment added meanwhile" "$AFTER"
STUB_NOW=$((AT + 86399)) del_ok "a backup one second under 24 hours old" "taken $TAKEN (1439 min ago)"

# Refusals before any read: a replica, and a host the name does not resolve to.
del_db
STUB_NOW=$NOW STUB_IP=10.0.0.69 STUB_RESOLVES=10.0.0.69 run test01 operator-delete; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'never on a replica' && [ ! -s "$T/log" ] \
  && ok "operator-delete on a replica: refused before any docker call" || bad "operator-delete replica" "rc=$rc; $OUT"
STUB_NOW=$NOW STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.62 run d06 operator-delete; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'not to this host' && echo "$OUT" | grep -q 'not deleting the account' && [ ! -s "$T/log" ] \
  && ok "operator-delete where vikunja.asyla.org resolves elsewhere: refused before any docker call" || bad "operator-delete serving host" "rc=$rc; $OUT"
STUB_NOW=$NOW STUB_IP=10.0.0.65 run d06 operator-delete; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'does not resolve' && [ ! -s "$T/log" ] \
  && ok "operator-delete where the name does not resolve: refused" || bad "operator-delete unresolved" "rc=$rc; $OUT"

# Refusals after the read. Each: a non-zero exit, no `user delete` call, GREP in the output, and no
# email, subject or hash in it.
del_refused_now() {   # del_refused_now LABEL GREP, on the database and backup as they are
  del_run; rc=$?
  [ "$rc" -ne 0 ] && [ "$(deletes)" -eq 0 ] && echo "$OUT" | grep -qF "$2" && ! leaks \
    && ok "operator-delete, $1: refused, no delete" || bad "operator-delete $1" "rc=$rc; deletes $(deletes); $OUT"
}
del_refused() { del_db "${3:-}"; del_refused_now "$1" "$2"; }   # del_refused LABEL GREP SQL
del_refused "user id 28" "shepner is user id 28, not 27" "UPDATE users SET id = 28 WHERE id = 27; UPDATE projects SET owner_id = 28 WHERE id = 175;"
del_refused "user id 27 under another name" "user id 27 exists under another name" "UPDATE users SET username = 'other' WHERE id = 27;"
del_refused "two accounts case folded" "2 Vikunja accounts are named shepner (case folded), not one" "UPDATE users SET username = 'Shepner' WHERE id = 60;"
del_refused "a Keycloak user" "is not the local user shepner" "UPDATE users SET issuer = 'https://id.asyla.org/realms/theorg' WHERE id = 27;"
for st in 0 1 3; do
  del_refused "status $st" "operator-delete deletes a disabled account only" "UPDATE users SET status = $st WHERE id = 27;"
done
del_refused "an owned bot" "owned bots 1, linked identities 0, team_members 0: all must be 0" "UPDATE users SET bot_owner_id = 27 WHERE id = 60;"
del_refused "a linked identity" "owned bots 0, linked identities 1, team_members 0: all must be 0" "INSERT INTO user_identities VALUES (1, 27, 'https://id.example.invalid', 'SUB2');"
del_refused "a team membership" "owned bots 0, linked identities 0, team_members 1: all must be 0" "INSERT INTO team_members VALUES (1, 9, 27);"
# What the delete would remove with the account: one of each is printed with it, then refused.
del_holds() {   # del_holds LABEL COUNTS SQL
  del_refused "$1" "[ERROR] $2: all must be 0 before a delete, which would remove them; nothing changed" "$3"
  echo "$OUT" | grep -qxF "[ACCOUNT] also holds: $2" && ! grep -q 'backup verify' "$T/log" || bad "operator-delete holds line, $1" "$OUT"
}
del_holds "a webhook it made" "webhooks 1, API tokens 0, task assignments 0" "INSERT INTO webhooks VALUES (9, 'https://hook.example.invalid', 1, 27);"
del_holds "an API token" "webhooks 0, API tokens 1, task assignments 0" "INSERT INTO api_tokens VALUES (9, 'HASHVALUE', 27);"
del_holds "a task assignment" "webhooks 0, API tokens 0, task assignments 1" "INSERT INTO task_assignees VALUES (9, 9, 27);"
del_refused "a table that cannot be read" "gave no counts of users, projects, tasks, webhooks, API tokens and task assignments" "DROP TABLE webhooks;"
# An owned project that is not empty: its line is printed first, then the refusal.
del_project() {   # del_project LABEL LINE SQL
  del_refused "an owned project with $1" "project 175 is not an empty, unshared, top-level project" "$3"
  echo "$OUT" | grep -A1 -xF "[PROJECT] id 175, title \"Inbox\", $2" | grep -q '^\[ERROR\] project 175 ' \
    && ! grep -q 'backup verify' "$T/log" || bad "operator-delete project line, $1" "$OUT"
}
del_project "a task" "tasks 1 (child projects 0, user shares 0, team shares 0, link shares 0, parent 0)" "INSERT INTO tasks VALUES (10, 'd', 175);"
del_project "a child project" "tasks 0 (child projects 1, user shares 0, team shares 0, link shares 0, parent 0)" "UPDATE projects SET parent_project_id = 175 WHERE id = 168;"
del_project "a user share" "tasks 0 (child projects 0, user shares 1, team shares 0, link shares 0, parent 0)" "INSERT INTO users_projects VALUES (3, 54, 175);"
del_project "a team share" "tasks 0 (child projects 0, user shares 0, team shares 1, link shares 0, parent 0)" "INSERT INTO team_projects VALUES (1, 9, 175);"
del_project "a link share" "tasks 0 (child projects 0, user shares 0, team shares 0, link shares 1, parent 0)" "INSERT INTO link_shares VALUES (1, 'LINKHASH', 175);"
del_project "a parent" "tasks 0 (child projects 0, user shares 0, team shares 0, link shares 0, parent 1)" "UPDATE projects SET parent_project_id = 1 WHERE id = 175;"
# One empty and one not: both printed, refused.
del_refused "a second owned project with a task" "project 300 is not an empty" "INSERT INTO projects VALUES (300, 'Old', 27, NULL); INSERT INTO tasks VALUES (10, 'd', 300);"
echo "$OUT" | grep -qxF "$INBOX" && echo "$OUT" | grep -qF '[PROJECT] id 300, title "Old", tasks 1 ' \
  && ok "operator-delete: every owned project's id, title and task count printed before the refusal" || bad "operator-delete prints all" "$OUT"
del_refused "an unreadable database" "reading Vikunja's users failed (OperationalError)" "DROP TABLE users;"
del_refused "a project line that cannot be read" "shepner owns 1 project(s) but 0 were read" "DROP TABLE link_shares;"
del_db; STUB_READ_FAIL=1 del_refused_now "when the read fails (vikunja not running)" "is vikunja running"

# The backup: each refused before the delete.
del_db; rm "$BK/STATUS"; del_refused_now "no backup STATUS" "STATUS is not OK (no completed backup)"
del_db; echo "IN PROGRESS" > "$BK/STATUS"; del_refused_now "a backup not OK" "STATUS is not OK (no completed backup)"
del_db; echo "OK yesterday" > "$BK/STATUS"; del_refused_now "a backup with no time" "has no time that can be read"
del_db; STUB_NOW=$((AT + 86400)) del_refused_now "a backup 24 hours old" "was taken $TAKEN, not within the last 24 hours"
del_db; STUB_NOW=$((AT - 60)) del_refused_now "a backup from the future" "not within the last 24 hours"
del_db; echo "FAILED (rsync exit 23)" > "$MIRROR/.backup-status"; del_refused_now "a mirror not complete" "is not complete"
del_db; echo "OK 2026-12-10T09:50:47Z" > "$MIRROR/STATUS"; del_refused_now "a mirror with an older copy" "does not hold the copy taken $TAKEN"
del_db; STUB_VERIFY_DO='exit 1' del_refused_now "a backup that fails verify" "does not pass theOrg's verify"
del_db; STUB_VERIFY_DO="echo 'OK 2026-12-11T10:50:00Z' > '$BK/STATUS'" del_refused_now "a backup that started during the check" "changed during the check"
# The account or a project changed between the two reads.
del_db; STUB_VERIFY_DO="sql \"INSERT INTO tasks VALUES (10, 'd', 175);\"" del_refused_now "a task filed in its project during the checks" "changed during the checks"
del_db; STUB_VERIFY_DO="sql 'UPDATE users SET status = 0 WHERE id = 27;'" del_refused_now "re-enabled during the checks" "changed during the checks"
del_db; STUB_VERIFY_DO="sql 'INSERT INTO task_assignees VALUES (9, 9, 27);'" del_refused_now "assigned a task during the checks" "changed during the checks"

# The delete fails, or the read back is not as expected: one delete call, a non-zero exit, no "is
# deleted", and the values to compare with printed, with what a rerun does not prove.
del_fails() {   # del_fails LABEL GREP
  del_db; del_run; rc=$?
  [ "$rc" -ne 0 ] && [ "$(deletes)" -eq 1 ] && echo "$OUT" | grep -qF "$2" && ! echo "$OUT" | grep -q 'is deleted, with' && ! leaks \
    && echo "$OUT" | grep -qxF "$BEFORE" && echo "$OUT" | grep -qxF "$BEFORE_IDS" && echo "$OUT" | grep '^\[ERROR\] ' | grep -qF "$RERUN" \
    && ok "operator-delete, $1: fails" || bad "operator-delete $1" "rc=$rc; deletes $(deletes); $OUT"
}
RESTORE_LAST='[ERROR] find out what went before restoring: a restore loses every change made since the backup.'
STUB_DELETE_FAIL=1 del_fails "whose CLI call fails" "vikunja user delete 27 failed"
echo "$OUT" | grep -qxF 'cannot delete [address] now' && ok "operator-delete: a failing CLI's output is passed on, masked" || bad "operator-delete cli output" "$OUT"
[ "$(echo "$OUT" | sed '/^cannot delete/,$d' | grep -cxF -e "$BEFORE" -e "$BEFORE_IDS")" -eq 2 ] && echo "$OUT" | grep -qxF "[ERROR] if it is gone, $RERUN" \
  && ok "operator-delete: the values to compare with are printed before the delete runs" || bad "operator-delete values first" "$OUT"
STUB_DELETE_ALSO="DELETE FROM webhooks WHERE id = 5;" del_fails "after which another user's webhook is gone" "[ERROR] other users' webhooks went from 2 to 1, not unchanged"
echo "$OUT" | grep -qF "$RESTORE_LAST" && echo "$OUT" | grep -qxF "[ERROR] the read back after the delete is not as expected; $RERUN" \
  && ok "operator-delete: a read back that fails says to find out what went before restoring" || bad "operator-delete restore wording" "$OUT"
STUB_DELETE_ALSO="DELETE FROM api_tokens WHERE id = 2;" del_fails "after which another user's API token is gone" "[ERROR] other users' API tokens went from 1 to 0, not unchanged"
STUB_DELETE_ALSO="DELETE FROM task_assignees WHERE id = 7; INSERT INTO task_assignees (task_id, user_id) VALUES (1, 60);" \
  del_fails "after which another user's task assignment is gone and a new one made" "[ERROR] other users' task assignments went from 2 to 1, not unchanged"
STUB_DELETE_SQL="" del_fails "that deleted nothing" "user id 27 is still there after the delete"
STUB_DELETE_ALSO="UPDATE users SET username = 'shepner' WHERE id = 54;" del_fails "after which the name is still there" "1 account(s) named shepner after the delete, not 0"
STUB_DELETE_ALSO="DELETE FROM users WHERE id = 60;" del_fails "after which another user is gone" "users went from 3 to 1, not down by 1"
STUB_DELETE_ALSO="DELETE FROM projects WHERE id = 168;" del_fails "after which another project is gone" "projects went from 4 to 2, not down by the 1 it owned"
STUB_DELETE_ALSO="DELETE FROM tasks WHERE id = 9;" del_fails "after which a task is gone" "tasks went from 3 to 2, not unchanged"
# The counts alone look right here: its project was handed to another user and another project went.
STUB_DELETE_SQL="UPDATE projects SET owner_id = 54 WHERE id = 175; DELETE FROM projects WHERE id = 275; DELETE FROM users WHERE id = 27;" \
  del_fails "after which its project is there and another went" "1 of the 1 project(s) it owned are still there (175)"
STUB_DELETE_ALSO="DROP TABLE users;" del_fails "that cannot be read back" "the delete ran but could not be read back"
# A new row does not hide a lost one.
STUB_DELETE_ALSO="DELETE FROM tasks WHERE id = 9; INSERT INTO tasks (title, project_id) VALUES ('new', 1);" \
  del_fails "after which a task is gone and a new one filed" "tasks went from 3 to 2, not unchanged"
rm -rf "$T/dl/Ticketing" "$T/d1/Ticketing"
unset STUB_DB

# configure-accounts (theOrg #2738): one run of the configure image, the value on its stdin only.
STUB_IP=10.0.0.65 STUB_SET="$DEX_NAMES" run d06 configure-accounts <<< "stdin-value"; rc=$?
[ "$rc" -eq 0 ] && grep -qxF 'ACCOUNTS_STDIN stdin-value ENV none' "$T/log" \
  && [ "$(grep -c '^docker ' "$T/log")" -eq 1 ] && grep -q -- '--profile ops run --rm --no-deps -T --entrypoint python configure -c' "$T/log" \
  && ! grep '^docker ' "$T/log" | grep -q 'stdin-value' && ! echo "$OUT" | grep -q 'stdin-value' \
  && ok "configure-accounts: one compose run, the value on stdin only, no other call" || bad "configure-accounts" "rc=$rc; $OUT; $(cat "$T/log")"
# The program it runs, with a stand-in for theOrg's script.
mkdir -p "$T/fake"
echo 'import os, sys; print(sys.argv[1:], os.environ["VAULT_DEX_CLIENT_SECRET"] == "stdin-value")' > "$T/fake/ticketing_configure.py"
sed "s#/app/scripts#$T/fake#g" "$T/log.py" > "$T/run.py"
[ "$(python3 "$T/run.py" <<< "stdin-value")" = "['accounts'] True" ] && ! python3 "$T/run.py" < /dev/null 2>/dev/null \
  && ok "configure-accounts: runs the accounts step alone with the value; refuses an empty stdin" || bad "configure-accounts program" "$(cat "$T/run.py")"
STUB_IP=10.0.0.65 STUB_ACCOUNTS_RC=1 run d06 configure-accounts <<< "stdin-value"; rc=$?
[ "$rc" -eq 1 ] && ok "configure-accounts: a failed step fails" || bad "configure-accounts rc" "rc=$rc"
STUB_IP=10.0.0.65 run d06 configure-accounts < /dev/null; rc=$?
[ "$rc" -ne 0 ] && ! grep -q '^docker ' "$T/log" && ok "configure-accounts: no value, nothing run" || bad "configure-accounts empty" "rc=$rc; $(cat "$T/log")"
STUB_IP=10.0.0.69 run test01 configure-accounts <<< "stdin-value"; rc=$?
[ "$rc" -ne 0 ] && ! grep -q '^docker ' "$T/log" && ok "configure-accounts: never on a replica" || bad "configure-accounts replica" "rc=$rc"

# The usage names the four switches, and says what operator-delete is.
STUB_IP=10.0.0.65 run d06 no-such-switch
for sw in operator-status operator-disable operator-enable operator-delete; do
  echo "$OUT" | grep -q "^  $sw " || bad "usage $sw" "$OUT"
done
echo "$OUT" | grep -q '^  operator-delete .*CANNOT BE UNDONE' && echo "$OUT" | grep -qF -- '--confirm skips' \
  && ok "usage lists the four operator switches; operator-delete's says it cannot be undone and passes --confirm" || bad "usage operator-delete" "$OUT"

# d06/host.toml: app_switch.sh may run exactly configure-accounts (one VAR), sso-plan and the four operator switches (none).
got="$(python3 -c "
import sys, tomllib
apps = [a for a in tomllib.load(open(sys.argv[1], 'rb'))['app'] if a['name'] == 'ticketing']
print(sorted(apps[0]['switch_env'].items()), apps[0].get('switch_args'))
" "$REPO/d06/host.toml")"
[ "$got" = "[('configure-accounts', ['TICKETING_DEPLOY_DEX_CLIENT_SECRET']), ('operator-delete', []), ('operator-disable', []), ('operator-enable', []), ('operator-status', []), ('sso-plan', [])] None" ] \
  && ok "d06/host.toml ticketing switch_env: configure-accounts with its one VAR; sso-plan and the four operator switches with none; no ARG" \
  || bad "host.toml switch_env" "$got"

# ACCOUNT_READ itself, against SQLite databases with Vikunja 2.8.0's columns: the count, one line
# with no subject, email or hash, the database unchanged, and no -wal or -shm made beside it (with
# a -wal, only a tmpfs copy is opened, and removed).
code="$(sed -n "/^ACCOUNT_READ='$/,/^'$/p" "$REPO/d06/apps/ticketing/ticketing.sh" | sed '1d;$d')"
mkdb() {   # mkdb PATH [wal]
  python3 - "$1" "${2:-}" <<'PY'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1])
if sys.argv[2] == "wal":
    c.execute("PRAGMA journal_mode=wal")
c.executescript("""
CREATE TABLE users (id INTEGER PRIMARY KEY, username TEXT, email TEXT, password TEXT, status INTEGER DEFAULT 0,
                    issuer TEXT, subject TEXT, bot_owner_id INTEGER);
CREATE TABLE projects (id INTEGER PRIMARY KEY, owner_id INTEGER);
CREATE TABLE users_projects (id INTEGER PRIMARY KEY, user_id INTEGER, project_id INTEGER);
CREATE TABLE team_members (id INTEGER PRIMARY KEY, team_id INTEGER, user_id INTEGER);
CREATE TABLE user_identities (id INTEGER PRIMARY KEY, user_id INTEGER, issuer TEXT, subject TEXT);
INSERT INTO users VALUES (27, 'shepner', 'op@example.invalid', 'HASHVALUE', 0, 'local', 'SUBJECTVALUE', NULL);
INSERT INTO users VALUES (54, 'stephen', 'op@example.invalid', NULL, 0, 'https://id.example.invalid', 'SUB2', NULL);
INSERT INTO users VALUES (60, 'bot-x', NULL, NULL, 0, 'local', NULL, 54);
INSERT INTO projects VALUES (1, 27), (2, 27), (3, 54);
INSERT INTO users_projects VALUES (1, 27, 3), (2, 54, 1);
INSERT INTO team_members VALUES (1, 9, 27);
""")
c.commit()
c.close()
PY
}
mkdir -p "$T/db1" "$T/db2"
mkdb "$T/db1/vikunja.db"
sum1="$(cksum < "$T/db1/vikunja.db")"
got="$(python3 -c "$code" shepner "$T/db1/vikunja.db")"
[ "$got" = "$(printf '1\n27\tshepner\tlocal\t0\t2\t1\t1\t0\t0')" ] && [ "$(cksum < "$T/db1/vikunja.db")" = "$sum1" ] \
  && [ "$(ls "$T/db1")" = vikunja.db ] \
  && ok "ACCOUNT_READ (no WAL, immutable): count and one line; database unchanged, no -wal or -shm made" \
  || bad "ACCOUNT_READ immutable" "[$got] $(ls "$T/db1")"
echo "$got" | grep -qE 'HASHVALUE|SUBJECTVALUE|example.invalid' && bad "ACCOUNT_READ leaks" "$got" \
  || ok "ACCOUNT_READ prints no subject, email or hash"
got="$(python3 -c "$code" SHEPNER "$T/db1/vikunja.db" | head -1)"
[ "$got" = 1 ] && ok "ACCOUNT_READ matches the name case folded (the switch then refuses another case)" || bad "ACCOUNT_READ case" "$got"
got="$(python3 -c "$code" nobody "$T/db1/vikunja.db")"
[ "$got" = 0 ] && ok "ACCOUNT_READ: no such account prints 0" || bad "ACCOUNT_READ none" "$got"
# With a -wal file the live database is never opened: it and its -wal are copied into a fresh
# directory under the copy directory (argv 3), which must be a tmpfs in the mount table (argv 4),
# and removed after. Here a fake mount table makes $T/shm a tmpfs; macOS has no /proc/self/mounts.
mkdir -p "$T/shm" "$T/db3" "$T/db4"
shm_real="$(cd "$T/shm" && pwd -P)"
printf '/dev/disk1s1 / apfs rw 0 0\ntmpfs %s tmpfs rw,nosuid,nodev 0 0\n' "$shm_real" > "$T/mounts"
printf '/dev/disk1s1 / apfs rw 0 0\n' > "$T/mounts.disk"
# A WAL database whose last write is still in the -wal file, its writer open (Vikunja running): the
# copy sees the write. Then db3 gets a copy of that database and its -wal with no -shm: a live
# open, even mode=ro, would make a -shm beside it.
mkdb "$T/db2/vikunja.db" wal
python3 - "$T/db2/vikunja.db" "$code" "$T/shm" "$T/mounts" "$T/db3" > "$T/walout" 2>&1 <<'PY'
import shutil, sqlite3, subprocess, sys
db, code, shm, mounts, db3 = sys.argv[1:6]
w = sqlite3.connect(db)
w.execute("PRAGMA wal_autocheckpoint=0")
w.execute("UPDATE users SET status = 2 WHERE id = 27")
w.commit()
# The writer stays open, as a running Vikunja does, so the change is only in vikunja.db-wal.
out = subprocess.run([sys.executable, "-c", code, "shepner", db, shm, mounts], capture_output=True, text=True).stdout
print(out.splitlines()[1].split("\t")[3] if len(out.splitlines()) > 1 else "none:" + out)
shutil.copyfile(db, db3 + "/vikunja.db")
shutil.copyfile(db + "-wal", db3 + "/vikunja.db-wal")
w.close()
PY
[ "$(cat "$T/walout")" = 2 ] && [ -z "$(ls -A "$T/shm")" ] \
  && ok "ACCOUNT_READ (WAL, Vikunja running): the copy reads the uncheckpointed status; the copy is removed" \
  || bad "ACCOUNT_READ wal" "$(cat "$T/walout") [$(ls -A "$T/shm")]"
# The live directory: no -shm made, the database and -wal unchanged (a live mode=ro open makes a -shm).
sum3="$(cat "$T/db3/vikunja.db" "$T/db3/vikunja.db-wal" | cksum)"
got="$(python3 -c "$code" shepner "$T/db3/vikunja.db" "$T/shm" "$T/mounts")"
[ "$(echo "$got" | sed -n 2p | cut -f4)" = 2 ] && [ "$(ls -A "$T/db3" | tr '\n' ' ')" = "vikunja.db vikunja.db-wal " ] \
  && [ "$(cat "$T/db3/vikunja.db" "$T/db3/vikunja.db-wal" | cksum)" = "$sum3" ] && [ -z "$(ls -A "$T/shm")" ] \
  && ok "ACCOUNT_READ (WAL, no -shm): reads the -wal's write; no -shm beside the live database, nothing changed there" \
  || bad "ACCOUNT_READ live open" "[$got] [$(ls -A "$T/db3")] [$(ls -A "$T/shm")]"
# A copy directory that is not a tmpfs (or a mount table that cannot be read): refused, nothing copied.
got="$(python3 -c "$code" shepner "$T/db3/vikunja.db" "$T/shm" "$T/mounts.disk")"
[ "$got" = "unreadable $T/shm is not a tmpfs (apfs): the database is not copied to a disk" ] && [ -z "$(ls -A "$T/shm")" ] \
  && ok "ACCOUNT_READ: a copy directory that is not a tmpfs is refused" || bad "ACCOUNT_READ not tmpfs" "[$got]"
got="$(python3 -c "$code" shepner "$T/db3/vikunja.db" "$T/shm" "$T/no-such-mounts")"
case "$got" in "unreadable $T/shm is not a tmpfs (absent)"*) ok "ACCOUNT_READ: an unreadable mount table is refused" ;;
  *) bad "ACCOUNT_READ no mount table" "[$got]" ;; esac
# A database error on the copy (a database with no users table, a -wal beside it): unreadable, and
# the copy still removed.
python3 -c "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute('CREATE TABLE x (id INTEGER)'); c.commit(); c.close()" \
  "$T/db4/broken.db"
: > "$T/db4/broken.db-wal"
got="$(python3 -c "$code" shepner "$T/db4/broken.db" "$T/shm" "$T/mounts")"
[ "$got" = "unreadable OperationalError" ] && [ -z "$(ls -A "$T/shm")" ] \
  && ok "ACCOUNT_READ: a database error on the copy is unreadable; the copy is removed even so" \
  || bad "ACCOUNT_READ error cleanup" "[$got] [$(ls -A "$T/shm")]"
# operator-delete's lines, with a -wal beside the database (as on d06): the rows up to each bound and
# one line per owned project; then, with bounds and ids given, the rows of then and which are left.
mkdir -p "$T/db5" "$T/db6"
python3 - "$T/db5/vikunja.db" "$T/db6" <<'PY'
import shutil, sqlite3, sys
w = sqlite3.connect(sys.argv[1])
w.execute("PRAGMA journal_mode=wal")
w.execute("PRAGMA wal_autocheckpoint=0")
w.executescript("""
CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT, status INTEGER, issuer TEXT, bot_owner_id INTEGER);
CREATE TABLE projects (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, owner_id INTEGER, parent_project_id INTEGER);
CREATE TABLE tasks (id INTEGER PRIMARY KEY AUTOINCREMENT, project_id INTEGER);
CREATE TABLE users_projects (user_id INTEGER, project_id INTEGER);
CREATE TABLE team_projects (project_id INTEGER);
CREATE TABLE link_shares (project_id INTEGER);
CREATE TABLE team_members (user_id INTEGER);
CREATE TABLE user_identities (user_id INTEGER);
CREATE TABLE webhooks (id INTEGER PRIMARY KEY AUTOINCREMENT, created_by_id INTEGER);
CREATE TABLE api_tokens (id INTEGER PRIMARY KEY AUTOINCREMENT, owner_id INTEGER);
CREATE TABLE task_assignees (id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER);
INSERT INTO webhooks VALUES (4, 54), (6, 27);
INSERT INTO api_tokens VALUES (3, 27);
INSERT INTO task_assignees VALUES (1, 54), (2, 54), (8, 27);
INSERT INTO users VALUES (27, 'shepner', 2, 'local', NULL), (54, 'stephen', 0, 'x', NULL);
INSERT INTO projects VALUES (1, 'Home', 54, 0), (2, 'A	b
c op@example.invalid', 27, 1), (3, NULL, 27, NULL), (4, 'Sub', 54, 2);
INSERT INTO tasks VALUES (1, 2), (2, 2), (7, 1);
INSERT INTO users_projects VALUES (54, 2);
INSERT INTO team_projects VALUES (2), (2);
INSERT INTO link_shares VALUES (3);
""")
w.commit()
for suffix in ("", "-wal"):
    shutil.copyfile(sys.argv[1] + suffix, sys.argv[2] + "/vikunja.db" + suffix)
w.close()
PY
got="$(python3 -c "$code" shepner "$T/db6/vikunja.db" "$T/shm" "$T/mounts" 27)"
[ "$got" = "$(printf '1\n27\tshepner\tlocal\t2\t2\t0\t0\t0\t0\nrows\t2\t4\t3\t1\t0\t2\t54\t4\t7\t6\t3\t8\t1\t0\nheld\t1\t1\t1\nproject\t2\t1\t2\t1\t1\t2\t0\tA b c [address]\nproject\t3\t0\t0\t0\t0\t0\t1\t-')" ] \
  && [ -z "$(ls -A "$T/shm")" ] && [ "$(ls -A "$T/db6" | tr '\n' ' ')" = "vikunja.db vikunja.db-wal " ] \
  && ok "ACCOUNT_READ with a user id: the rows (others' webhooks, tokens and assignments), the highest ids, its own, and each owned project's tasks, children and shares" \
  || bad "ACCOUNT_READ rows" "[$got]"
got="$(python3 -c "$code" nobody "$T/db6/vikunja.db" "$T/shm" "$T/mounts" 99 27 3 2 5 3 1 2 3 88)"
[ "$got" = "$(printf '0\nrows\t1\t3\t2\t1\t1\t1\t27\t3\t2\t5\t3\t1\t0\t2\nheld\t0\t0\t0')" ] \
  && ok "ACCOUNT_READ with bounds and project ids: rows up to each bound, the user gone, 2 of the 3 projects left" \
  || bad "ACCOUNT_READ bounds" "[$got]"
got="$(python3 -c "$code" shepner "$T/db1/missing.db")"
case "$got" in unreadable*) ok "ACCOUNT_READ on a missing database: unreadable" ;; *) bad "ACCOUNT_READ missing" "$got" ;; esac

# Restore: a db with data is refused with the marker build_host.py reads as a skip.
mkdir -p "$T/dl/Ticketing/db" && touch "$T/dl/Ticketing/db/vikunja.db"
STUB_IP=10.0.0.65 run d06 restore; rc=$?
marker="$(python3 -c "import sys; sys.path.insert(0, '$REPO/scripts'); import build_host; print(build_host.RESTORE_NOT_EMPTY)")"
[ "$rc" -ne 0 ] && echo "$OUT" | grep -qF "$marker" && ! grep -q 'run --rm backup' "$T/log" \
  && ok "restore over a db with data: refused with build_host's skip marker" || bad "restore refusal" "rc=$rc; $OUT"
rm -rf "$T/dl/Ticketing"

# Restore with no backup in the mirror: fails before theOrg's restore runs.
STUB_IP=10.0.0.65 run d06 restore; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'No backup at' && ! grep -q 'run --rm backup' "$T/log" \
  && ok "restore with no mirror: a failure, not a skip" || bad "restore no mirror" "rc=$rc; $OUT"

# Restore from an OK mirror into an empty db: staging copied (old staging overwritten), then theOrg's restore.
mkdir -p "$T/d1/Ticketing/mirror" "$T/dl/Ticketing/backup"
echo "OK test" > "$T/d1/Ticketing/mirror/.backup-status"
echo new > "$T/d1/Ticketing/mirror/vikunja.db"
echo stale > "$T/dl/Ticketing/backup/old"
if $LOCK_OK; then
  STUB_IP=10.0.0.65 run d06 restore; rc=$?
  [ "$rc" -eq 0 ] && grep -q -- '--profile ops run --rm backup restore' "$T/log" \
    && [ "$(cat "$T/dl/Ticketing/backup/vikunja.db")" = new ] && [ ! -e "$T/dl/Ticketing/backup/old" ] \
    && ok "restore from an OK mirror: staging replaced, then theOrg's restore" || bad "restore" "rc=$rc; $OUT"
else
  skip "restore from an OK mirror"
fi
STUB_RUNNING=1 STUB_IP=10.0.0.65 run d06 restore; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'vikunja is running' && ok "restore refused while vikunja runs" \
  || bad "restore while running" "rc=$rc; $OUT"
rm -rf "$T/dl/Ticketing" "$T/d1/Ticketing"

# Seeded restore (backup/SEED from seed_ticketing.py): backup/ as it stands, no mirror read, SEED removed.
# No mirror exists here, so a mirror rsync would fail the case; the seeded path takes no lock.
mkdir -p "$T/dl/Ticketing/backup"
echo "OK 2026-10-18T00:00:00Z" > "$T/dl/Ticketing/backup/STATUS"
echo "SEED 2026-10-18T00:00:00Z from the Mini (OK 2026-10-18T00:00:00Z)" > "$T/dl/Ticketing/backup/SEED"
echo seeded > "$T/dl/Ticketing/backup/vikunja.db"
STUB_IP=10.0.0.65 run d06 restore; rc=$?
[ "$rc" -eq 0 ] && grep -q -- '--profile ops run --rm backup restore' "$T/log" && [ ! -e "$T/dl/Ticketing/backup/SEED" ] \
  && [ "$(cat "$T/dl/Ticketing/backup/vikunja.db")" = seeded ] && [ ! -e "$T/d1/Ticketing/mirror" ] \
  && ! echo "$OUT" | grep -q 'No backup at' && echo "$OUT" | grep -q 'restored from the seeded copy (SEED)' \
  && ok "seeded restore: theOrg's restore without the mirror, SEED removed" || bad "seeded restore" "rc=$rc; $OUT"
# SEED with a STATUS that is not OK: refused before any backup-image call, SEED kept.
echo "SEED 2026-10-18T00:00:00Z from the Mini (FAIL x)" > "$T/dl/Ticketing/backup/SEED"
echo "FAIL x" > "$T/dl/Ticketing/backup/STATUS"
STUB_IP=10.0.0.65 run d06 restore; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q "seeded copy's STATUS is not OK" && ! grep -q 'run --rm backup' "$T/log" \
  && [ -f "$T/dl/Ticketing/backup/SEED" ] && ok "seeded restore with STATUS not OK: refused, SEED kept" \
  || bad "seeded restore not OK" "rc=$rc; $OUT"
# No SEED: the mirror path (here no mirror, so its failure shows the mirror was used).
rm "$T/dl/Ticketing/backup/SEED"
echo "OK 2026-10-18T00:00:00Z" > "$T/dl/Ticketing/backup/STATUS"
STUB_IP=10.0.0.65 run d06 restore; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'No backup at' && ! grep -q 'run --rm backup' "$T/log" \
  && ok "restore without SEED: from the mirror, even with backup/STATUS OK" || bad "restore without SEED" "rc=$rc; $OUT"
rm -rf "$T/dl/Ticketing"

# Backup only on the host the name resolves to.
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.62 run d06 _backup; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'not to this host' && ! grep -q 'run --rm backup' "$T/log" \
  && ok "backup refused while the name reaches another host (before the cutover)" || bad "backup guard" "rc=$rc; $OUT"
STUB_IP=10.0.0.65 run d06 _backup; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'does not resolve' && ok "backup refused when the name does not resolve" \
  || bad "backup unresolved" "rc=$rc; $OUT"

# Backup on the serving host: backup, verify, then the mirror (STATUS OK written by the stubbed image here).
mkdir -p "$T/dl/Ticketing/backup" && echo "OK 2026-10-18T00:00:00Z" > "$T/dl/Ticketing/backup/STATUS"
if $LOCK_OK; then
  STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 _backup; rc=$?
  [ "$rc" -eq 0 ] && grep -q 'run --rm backup backup' "$T/log" && grep -q 'run --rm backup verify' "$T/log" \
    && head -1 "$T/d1/Ticketing/mirror/.backup-status" | grep -q '^OK' && [ -f "$T/d1/Ticketing/mirror/STATUS" ] \
    && ok "backup on the serving host: image backup, verify, mirror OK" || bad "backup" "rc=$rc; $OUT"
else
  skip "backup on the serving host"
fi
rm "$T/dl/Ticketing/backup/STATUS"
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 _backup; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'STATUS is not OK' && ok "no STATUS OK: not mirrored" || bad "backup status" "rc=$rc; $OUT"

# Vikunja 2.8.0's files/.tmp (root, 700 on d06; mode 000 stands in here) failed the mirror nightly
# from 2026-11-24 (asyla #1550): excluded, so the mirror is OK and holds the attachments without it.
rm -rf "$T/d1/Ticketing"
mkdir -p "$T/dl/Ticketing/backup/files/.tmp" && echo "OK 2026-11-30T00:00:00Z" > "$T/dl/Ticketing/backup/STATUS"
echo a > "$T/dl/Ticketing/backup/files/1"
printf '%064d  vikunja.db\n%064d  files/1\n' 0 0 > "$T/dl/Ticketing/backup/manifest.sha256"
chmod 000 "$T/dl/Ticketing/backup/files/.tmp"
if $LOCK_OK; then
  STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 _backup; rc=$?
  [ "$rc" -eq 0 ] && head -1 "$T/d1/Ticketing/mirror/.backup-status" | grep -q '^OK' \
    && [ -f "$T/d1/Ticketing/mirror/files/1" ] && [ ! -e "$T/d1/Ticketing/mirror/files/.tmp" ] \
    && ok "backup with an unreadable files/.tmp: excluded, mirror OK" || bad "backup files/.tmp" "rc=$rc; $OUT"
else
  skip "backup with an unreadable files/.tmp"
fi
# A copy whose manifest names a file in files/.tmp: not mirrored (theOrg's restore would miss it).
rm -rf "$T/d1/Ticketing"
printf '%064d  files/.tmp/ABC\n' 0 >> "$T/dl/Ticketing/backup/manifest.sha256"
STUB_IP=10.0.0.65 STUB_RESOLVES=10.0.0.65 run d06 _backup; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'lists a file in files/.tmp' && [ ! -e "$T/d1/Ticketing/mirror" ] \
  && ok "manifest naming a files/.tmp file: not mirrored" || bad "backup manifest files/.tmp" "rc=$rc; $OUT"
chmod 700 "$T/dl/Ticketing/backup/files/.tmp"

exit "$fail"
