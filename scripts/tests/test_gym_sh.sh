#!/bin/bash
# d01/apps/gym (asyla #1728): gym.sh with docker and curl stubbed on PATH, and the container's
# limits in compose.yml. Nothing here reaches a host.
# Run: bash scripts/tests/test_gym_sh.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$REPO/d01/apps/gym"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

mkdir -p "$T/bin" "$T/home/scripts/docker" "$T/dl/gym/app"
echo "GYM_SITE_DIR=$T/site" >"$T/dl/gym/site.env"
echo "stand-in" >"$T/dl/gym/app/server.py"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
# Stubs: log the arguments. STUB_NET=missing: no network yet. STUB_FAIL: a pattern of calls that fail.
printf '%s\n' '#!/bin/bash' 'echo "docker $*" >>"$STUB_LOG"' \
  '[ "$1 $2" = "network inspect" ] && [ "${STUB_NET:-}" = missing ] && exit 1' \
  '[ -n "${STUB_FAIL:-}" ] && [[ "$*" == *$STUB_FAIL* ]] && exit 1' 'exit 0' >"$T/bin/docker"
printf '%s\n' '#!/bin/bash' 'echo "curl $*" >>"$STUB_LOG"' 'printf %s "${STUB_CODE:-200}"' >"$T/bin/curl"
printf '%s\n' '#!/bin/bash' 'exit 0' >"$T/bin/sleep"
chmod +x "$T/bin/"*

gym() {  # [VAR=value ...] -- switches; sets rc, output in $T/out, calls in $T/calls
  local vars=()
  while [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  : >"$T/calls"
  env HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/calls" DOCKER_DL="$T/dl" DATA1="$T/nas" \
    ${vars[@]+"${vars[@]}"} bash "$APP/gym.sh" "$@" >"$T/out" 2>&1
  rc=$?
}
C="docker compose -p gym --env-file $T/dl/gym/site.env -f $APP/compose.yml"

for f in site.env app/server.py; do
  mv "$T/dl/gym/$f" "$T/away"
  gym -- restart
  check "without $f: refused by name, nothing stopped or started" \
    '[ $rc != 0 ] && grep -q "^\[ERROR\].*$f" "$T/out" && ! grep -q "docker compose" "$T/calls"'
  mv "$T/away" "$T/dl/gym/$f"
done

gym -- up
check "up: makes the state folder, keeps the network, starts" \
  '[ $rc = 0 ] && [ -d "$T/dl/gym/state" ] && ! grep -q "network create" "$T/calls" && [ "$(tail -1 "$T/calls")" = "$C up -d" ]'
gym STUB_NET=missing -- up
check "up: makes a missing network first" \
  '[ $rc = 0 ] && [ "$(sed -n 2p "$T/calls")" = "docker network create d01_internal" ] && [ "$(tail -1 "$T/calls")" = "$C up -d" ]'
gym -- down
check "down: its own project only, volumes kept" '[ $rc = 0 ] && [ "$(cat "$T/calls")" = "$C down" ]'
gym -- update
check "update: pulls and starts nothing" '[ $rc = 0 ] && [ "$(cat "$T/calls")" = "$C pull" ]'
gym -- up nonsense
check "an unknown switch is refused before anything runs" '[ $rc != 0 ] && [ ! -s "$T/calls" ]'
gym STUB_FAIL="up -d" -- up verify
check "a failed up stops the run" '[ $rc != 0 ] && ! grep -q "docker exec" "$T/calls"'

gym -- verify
check "verify: passes, and asks Caddy on this host with no DNS lookup" \
  '[ $rc = 0 ] && grep -q "^curl .*--resolve gym.asyla.org:443:127.0.0.1" "$T/calls"'
gym STUB_CODE=000 -- verify
check "verify: a missing Caddy block is a warning" '[ $rc = 0 ] && grep -q "^\[WARN\]" "$T/out"'
gym STUB_FAIL=--health -- verify
check "verify: fails when /healthz never answers" '[ $rc != 0 ]'
gym STUB_FAIL="test -w /state" -- verify
check "verify: fails when /state is not writable" '[ $rc != 0 ]'

# The container's limits, from compose's own reading of the file (needs the docker CLI, no daemon).
if docker compose version >/dev/null 2>&1; then
  (unset GYM_SITE_DIR; docker compose -p gym --env-file /dev/null -f "$APP/compose.yml" config) >"$T/out" 2>&1
  check "compose: no GYM_SITE_DIR is an error that says so" 'grep -q "GYM_SITE_DIR.*not set in" "$T/out" && ! grep -q "^services:" "$T/out"'
  echo "GYM_SITE_DIR=/srv/example" >"$T/set.env"
  docker compose -p gym --env-file "$T/set.env" -f "$APP/compose.yml" config --format json >"$T/config.json" 2>"$T/out" || cat "$T/out"
  check "compose: read-only, no capabilities, no ports, only /state writable" 'python3 - "$T/config.json" <<"PY"
import json, sys
c = json.load(open(sys.argv[1]))
assert list(c["services"]) == ["gym"] and [n["name"] for n in c["networks"].values()] == ["d01_internal"]
s = c["services"]["gym"]
assert s["read_only"] and s["cap_drop"] == ["ALL"] and s["security_opt"] == ["no-new-privileges:true"]
assert s["user"] == "1003:1000" and s["image"] == "python:3.13-alpine" and "ports" not in s
v = {m["target"]: m for m in s["volumes"]}
assert [t for t, m in v.items() if not m.get("read_only")] == ["/state"] and v["/state"]["source"] == "/mnt/docker/gym/state"
assert v["/site"]["source"] == "/srv/example" and v["/app"]["source"] == "/mnt/docker/gym/app"
assert not any(v[t].get("bind", {}).get("create_host_path") for t in ("/site", "/app"))
PY'
else
  echo "skip compose.yml: no docker compose here"
fi
# No public name: not in the tunnel's list.
check "not in cloudflared's apps.yml" '! grep -q "gym" "$REPO/d01/apps/cloudflared/apps.yml"'

exit "$fail"
