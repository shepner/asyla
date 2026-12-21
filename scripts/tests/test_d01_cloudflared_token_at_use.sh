#!/bin/bash
# d01/apps/cloudflared (asyla #2407): the tunnel token comes at use (build_host.py start_env
# D01_TUNNEL_TOKEN), never from a file on d01. cloudflared.sh runs from a temp copy with docker
# stubbed on PATH; the stub logs its arguments and whether TUNNEL_TOKEN is set (never its value).
# Nothing here reaches a host or a docker daemon.
# Run: bash scripts/tests/test_d01_cloudflared_token_at_use.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$REPO/d01/apps/cloudflared"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# Plainly fake stand-ins, built from parts.
parts=(STANDIN tunnel value)
TOK="${parts[0]}-${parts[1]}-${parts[2]}"
FILETOK="${parts[0]}-file-${parts[2]}"

# A copy of the app, so migrate_secrets can never move anything in the repo.
cp -R "$SRC" "$T/app"
mkdir -p "$T/bin" "$T/home/scripts/docker" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf '%s\n' "DOCKER_DL=$T/dl" "DOCKER_D1=$T/d1" >"$T/home/scripts/docker/common.env"
# The stub logs the TUNNEL_TOKEN state it saw (unset, empty, expected or other) and whether D01_TUNNEL_TOKEN reached it.
printf '%s\n' '#!/bin/bash' \
  't=unset; [ -n "${TUNNEL_TOKEN+x}" ] && t=other' \
  '[ "${TUNNEL_TOKEN-x}" = "" ] && t=empty' \
  '[ -n "${TUNNEL_TOKEN:-}" ] && [ "$TUNNEL_TOKEN" = "${STUB_EXPECT:-}" ] && t=expected' \
  'd=absent; [ -n "${D01_TUNNEL_TOKEN+x}" ] && d=present' \
  'echo "docker $* [token=$t d01=$d]" >>"$STUB_LOG"' \
  '[ "$1" = ps ] && [ -n "${STUB_PS:-}" ] && echo "$STUB_PS"' 'exit 0' >"$T/bin/docker"
chmod +x "$T/bin/docker"
: >"$T/all"
: >"$T/allout"

cf() {  # [VAR=value ...] -- switches; sets rc, output in $T/out, docker calls in $T/calls
  local vars=()
  while [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  : >"$T/calls"
  env -u TUNNEL_TOKEN -u D01_TUNNEL_TOKEN HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/calls" \
    STUB_EXPECT="$TOK" DOCKER_HOST=unix:///nonexistent ${vars[@]+"${vars[@]}"} \
    bash "$T/app/cloudflared.sh" "$@" >"$T/out" 2>&1 </dev/null
  rc=$?
  cat "$T/calls" >>"$T/all"
  cat "$T/out" >>"$T/allout"
}
C="docker compose -f docker-compose.yml"

# Token mode without the token: refused before any docker call (restart: no down).
for sw in up restart refresh; do
  cf -- "$sw"
  check "$sw without D01_TUNNEL_TOKEN: refused, docker never called" \
    '[ $rc != 0 ] && grep -q "^\[ERROR\] TUNNEL_TOKEN is not in the environment" "$T/out" && [ ! -s "$T/calls" ]'
done

cf D01_TUNNEL_TOKEN="$TOK" -- up
check "up with D01_TUNNEL_TOKEN: compose up -d with the token, D01_TUNNEL_TOKEN dropped" \
  '[ $rc = 0 ] && [ "$(tail -1 "$T/calls")" = "$C up -d [token=expected d01=absent]" ] && ! grep -q "d01=present" "$T/calls"'
cf D01_TUNNEL_TOKEN="$TOK" -- restart
check "restart with the token: down, then up -d with it" \
  '[ $rc = 0 ] && grep -q "^$C down " "$T/calls" && [ "$(tail -1 "$T/calls")" = "$C up -d [token=expected d01=absent]" ]'
cf D01_TUNNEL_TOKEN="$TOK" -- refresh
check "refresh with the token: pull, then up -d with it" \
  '[ $rc = 0 ] && grep -q "^$C pull " "$T/calls" && [ "$(tail -1 "$T/calls")" = "$C up -d [token=expected d01=absent]" ]'

cf D01_TUNNEL_TOKEN="$TOK extra" -- up
check "a token with whitespace is refused, docker never called" \
  '[ $rc != 0 ] && grep -q "^\[ERROR\] TUNNEL_TOKEN holds whitespace" "$T/out" && [ ! -s "$T/calls" ]'

cf -- down
check "down needs no token" '[ $rc = 0 ] && [ "$(cat "$T/calls")" = "$C down [token=unset d01=absent]" ]'
cf -- update
check "update needs no token: pulls only" '[ $rc = 0 ] && [ "$(cat "$T/calls")" = "$C pull [token=unset d01=absent]" ]'

# verify (asyla #2419): docker ps's Status only; healthy passes, anything else fails at the wait's end.
PS="docker ps --filter name=^cloudflared-d01\$ --format {{.Status}} [token=unset d01=absent]"
cf STUB_PS="Up 3 hours (healthy)" -- verify
check "verify: healthy passes with no token and one docker ps of the Status column" \
  '[ $rc = 0 ] && grep -q "^\[OK\] cloudflared-d01: Up 3 hours (healthy)" "$T/out" && [ "$(cat "$T/calls")" = "$PS" ]'
cf STUB_PS="Up 20 seconds (health: starting)" CLOUDFLARED_VERIFY_WAIT=0 -- verify
check "verify: not yet healthy at the wait's end fails" \
  '[ $rc != 0 ] && grep -q "^\[FAIL\] cloudflared-d01: Up 20 seconds (health: starting) after 0s" "$T/out"'
cf STUB_PS="Up 2 minutes (unhealthy)" CLOUDFLARED_VERIFY_WAIT=0 -- verify
check "verify: unhealthy fails" '[ $rc != 0 ] && grep -q "^\[FAIL\] .*(unhealthy)" "$T/out"'
cf CLOUDFLARED_VERIFY_WAIT=0 -- verify
check "verify: no container fails as not running" '[ $rc != 0 ] && grep -q "^\[FAIL\] cloudflared-d01: not running" "$T/out"'
check "verify never inspects and never asks for the command line" \
  '! grep -qE "docker (container )?inspect|Command|--no-trunc" "$T/all"'

# A leftover DATA_DIR/.env with a token line: warned about, never read.
mkdir -p "$T/dl/cloudflared"
printf '%s\n' "TUNNEL_TOKEN=$FILETOK" >"$T/dl/cloudflared/.env"
cf D01_TUNNEL_TOKEN="$TOK" -- up
check "a TUNNEL_TOKEN= line in DATA_DIR/.env: [WARN], and docker sees the environment's token" \
  '[ $rc = 0 ] && grep -q "^\[WARN\] .*\.env still holds" "$T/out" && [ "$(tail -1 "$T/calls")" = "$C up -d [token=expected d01=absent]" ]'
cf -- up
check "DATA_DIR/.env is not a token source: up without D01_TUNNEL_TOKEN still refused" \
  '[ $rc != 0 ] && [ ! -s "$T/calls" ]'
printf '%s\n' "CLOUDFLARE_API_TOKEN=$FILETOK" >"$T/dl/cloudflared/.env"
cf D01_TUNNEL_TOKEN="$TOK" -- up
check "a CLOUDFLARE_API_TOKEN= line in DATA_DIR/.env: [WARN]" '[ $rc = 0 ] && grep -q "^\[WARN\] .*\.env still holds" "$T/out"'
rm "$T/dl/cloudflared/.env"

# Legacy config-file mode: no token needed, the config override file is used.
: >"$T/dl/cloudflared/config.yml"
: >"$T/dl/cloudflared/credentials.json"
cf -- up
check "legacy config mode: up needs no token and uses docker-compose.config.yml" \
  '[ $rc = 0 ] && [ "$(tail -1 "$T/calls")" = "$C -f docker-compose.config.yml up -d [token=unset d01=absent]" ]'
rm "$T/dl/cloudflared/config.yml" "$T/dl/cloudflared/credentials.json"

check "no docker call in any case passed --env-file" '[ -s "$T/all" ] && ! grep -q -- "--env-file" "$T/all"'
check "no stand-in value in any output or docker call" \
  '! grep -qF "${parts[0]}" "$T/allout" && ! grep -qF "${parts[0]}" "$T/all"'

# The compose file: the token is in the environment, never in the command's arguments.
check "compose: no TUNNEL_TOKEN in a command: line" '! grep -E "^[[:space:]]*command:.*TUNNEL_TOKEN" "$SRC/docker-compose.yml"'
check "compose: TUNNEL_TOKEN comes from the environment, empty when unset" \
  'grep -qF -- "- TUNNEL_TOKEN=\${TUNNEL_TOKEN:-}" "$SRC/docker-compose.yml"'

# d01/host.toml: the token is a start_env value; no [[secret]] installs the old .env.
check "host.toml: cloudflared start_env is D01_TUNNEL_TOKEN, start refresh, verify; no [[secret]] targets its .env" 'python3 - "$REPO/d01/host.toml" <<"PY"
import sys, tomllib
spec = tomllib.load(open(sys.argv[1], "rb"))
apps = [a for a in spec.get("app", []) if a["name"] == "cloudflared"]
assert len(apps) == 1 and apps[0].get("start_env") == ["D01_TUNNEL_TOKEN"], apps
# asyla #2419: the start pulls (the weekly redeploy applies image updates), then verify proves a connection
assert apps[0].get("start") == ["refresh"] and apps[0].get("verify") == ["verify"], apps
assert not [s for s in spec.get("secret", []) if s.get("path", "").startswith("/mnt/docker/cloudflared/")]
assert not [s for s in spec.get("secret", []) if s.get("var") == "D01_CLOUDFLARED_ENV"]
PY'

exit "$fail"
