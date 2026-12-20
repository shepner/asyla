#!/bin/bash
# d01/deploy.sh (asyla #2407): cloudflared keeps no secret on d01, so the workstation deploy restarts
# it only with D01_TUNNEL_TOKEN, sent on the ssh stdin exactly as build_host.py's start_env sends it;
# without it the cloudflared restart is skipped with a [WARN] and the other restarts go on.
# ssh is stubbed on PATH: it logs its arguments, then runs the remote command locally against a fake
# HOME whose app scripts log what they were called with and whether the token reached them (never
# its value). internal-access's deploy-host.sh is a stub too. Nothing here reaches a host.
# Run: bash scripts/tests/test_d01_deploy_sh.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }

# Plainly fake stand-ins, built from parts.
parts=(STANDIN tunnel value)
TOK="${parts[0]}-${parts[1]}-${parts[2]}"

mkdir -p "$T/bin" "$T/remote/scripts/d01/apps/cloudflared" "$T/remote/scripts/d01/apps/internal-access" \
  "$T/remote/scripts/d01/apps/media" "$T/ia/scripts"
# Each stub logs one line: what ran, and the D01_TUNNEL_TOKEN state it saw (absent, expected, other).
seen='d=absent; [ -n "${D01_TUNNEL_TOKEN+x}" ] && d=other; [ "${D01_TUNNEL_TOKEN:-}" = "${STUB_EXPECT:-}" ] && d=expected'
for app in cloudflared internal-access media; do
  printf '%s\n' '#!/bin/bash' "$seen" "echo \"$app \$* [d01=\$d]\" >>\"\$STUB_LOG\"" \
    >"$T/remote/scripts/d01/apps/$app/$app.sh"
  chmod +x "$T/remote/scripts/d01/apps/$app/$app.sh"
done
printf '%s\n' '#!/bin/bash' "$seen" 'n=$(wc -l | tr -d " ")' \
  'echo "update_scripts stdin-lines=$n [d01=$d]" >>"$STUB_LOG"' >"$T/remote/update_scripts.sh"
chmod +x "$T/remote/update_scripts.sh"
printf '%s\n' '#!/bin/bash' "$seen" 'echo "deploy-host $* [d01=$d]" >>"$STUB_LOG"' >"$T/ia/scripts/deploy-host.sh"
chmod +x "$T/ia/scripts/deploy-host.sh"
# ssh HOST COMMAND: log the argv, then run COMMAND as the remote login shell would, stdin passed on.
printf '%s\n' '#!/bin/bash' 'printf "ssh"  >>"$STUB_ARGV"; printf " [%s]" "$@" >>"$STUB_ARGV"; echo >>"$STUB_ARGV"' \
  'echo "ssh-host $1" >>"$STUB_LOG"' 'shift' 'HOME="$STUB_REMOTE" exec bash -c "$*"' >"$T/bin/ssh"
chmod +x "$T/bin/ssh"
: >"$T/allargv"
: >"$T/allout"

dep() {  # [VAR=value ...] -- [host]; sets rc, output in $T/out, stub calls in $T/calls, ssh argv in $T/argv
  local vars=()
  while [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  : >"$T/calls"
  : >"$T/argv"
  env -u D01_TUNNEL_TOKEN -u ASYLA_HOSTS_DEPLOY_USER -u ASYLA_HOSTS_DEPLOY_TOKEN PATH="$T/bin:$PATH" \
    STUB_LOG="$T/calls" STUB_ARGV="$T/argv" STUB_REMOTE="$T/remote" STUB_EXPECT="$TOK" \
    INTERNAL_ACCESS_REPO="$T/ia" DOCKER_HOST=unix:///nonexistent ${vars[@]+"${vars[@]}"} \
    bash "$REPO/d01/deploy.sh" "$@" >"$T/out" 2>&1 </dev/null
  rc=$?
  cat "$T/argv" >>"$T/allargv"
  cat "$T/out" >>"$T/allout"
}

# The command build_host.py sends for this app's start (env_command + app_script), for comparison.
BH_CMD="$(cd "$REPO/scripts" && python3 -c '
import build_host as b
print(b.env_command([("D01_TUNNEL_TOKEN", "x")], b.app_script("d01", "cloudflared") + " restart")[0])' </dev/null)"
check "build_host.py's cloudflared restart command was computed" '[ -n "$BH_CMD" ]'

# No token: cloudflared skipped with a [WARN] naming the redeploy; internal-access and media go on.
dep --
check "tunnel token unset,exit 0" '[ $rc = 0 ]'
check "tunnel token unset,cloudflared not called" '! grep -q "^cloudflared " "$T/calls"'
check "tunnel token unset,[WARN] names the build_host redeploy command" \
  'grep -q "^\[WARN\] D01_TUNNEL_TOKEN is not set, so cloudflared was not restarted" "$T/out" &&
   grep -qF "credentials.py exec D01_TUNNEL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d01 build --only apps --app cloudflared --apply" "$T/out"'
check "tunnel token unset,internal-access deployed and restarted, media restarted" \
  'grep -qx "deploy-host d01 \[d01=absent\]" "$T/calls" && grep -qx "internal-access restart verify \[d01=absent\]" "$T/calls" &&
   grep -qx "media restart \[d01=absent\]" "$T/calls"'
check "no deploy credential: update_scripts skipped with a WARN" \
  '! grep -q "^update_scripts" "$T/calls" && grep -q "WARN: no ASYLA_HOSTS_DEPLOY_USER" "$T/out"'

# Token set: cloudflared restart gets it on stdin, in build_host.py's form; nothing else sees it.
dep D01_TUNNEL_TOKEN="$TOK" ASYLA_HOSTS_DEPLOY_USER=dummy ASYLA_HOSTS_DEPLOY_TOKEN=dummy --
check "tunnel token set,exit 0" '[ $rc = 0 ]'
check "tunnel token set,cloudflared restart saw the token" 'grep -qx "cloudflared restart \[d01=expected\]" "$T/calls"'
check "tunnel token set,the ssh command is build_host.py's, byte for byte" \
  'grep -qxF "ssh [d01] [$BH_CMD]" "$T/argv"'
check "tunnel token set,no [WARN] for cloudflared" '! grep -q "D01_TUNNEL_TOKEN is not set" "$T/out"'
check "tunnel token set,update_scripts, internal-access deploy and the other restarts never inherit it" \
  'grep -qx "update_scripts stdin-lines=2 \[d01=absent\]" "$T/calls" && grep -qx "deploy-host d01 \[d01=absent\]" "$T/calls" &&
   grep -qx "internal-access restart verify \[d01=absent\]" "$T/calls" && grep -qx "media restart \[d01=absent\]" "$T/calls"'
check "tunnel token set,order is update, deploy-host, cloudflared, internal-access, media" \
  '[ "$(grep -v "^ssh-host" "$T/calls" | cut -d" " -f1 | tr "\n" " ")" = "update_scripts deploy-host cloudflared internal-access media " ]'

dep D01_TUNNEL_TOKEN="$TOK" -- d01-alt
check "host argument: cloudflared restart goes to that host" 'grep -qxF "ssh [d01-alt] [$BH_CMD]" "$T/argv"'

# A token with a line break: refused before any step.
dep D01_TUNNEL_TOKEN="$TOK"$'\n'"x" --
check "a token with a line break: refused, nothing run" \
  '[ $rc != 0 ] && grep -q "^\[ERROR\] D01_TUNNEL_TOKEN holds a line break" "$T/out" && [ ! -s "$T/calls" ]'

check "no stand-in value in any ssh argument or any output" \
  '[ -s "$T/allargv" ] && ! grep -qF "${parts[0]}" "$T/allargv" && ! grep -qF "${parts[0]}" "$T/allout"'

# The header no longer lists the cloudflared env file as a secret store.
check "deploy.sh: no /mnt/docker/cloudflared/.env, no cloudflared.sh restart without the token" \
  '! grep -q "/mnt/docker/cloudflared/.env" "$REPO/d01/deploy.sh" &&
   ! grep -qE "^[^#]*ssh \"\\\$HOST\" \"~/scripts/d01/apps/cloudflared/cloudflared.sh restart\"" "$REPO/d01/deploy.sh"'
check "deploy.sh: the usage line names D01_TUNNEL_TOKEN" \
  'grep -q "ASYLA_HOSTS_DEPLOY_TOKEN D01_TUNNEL_TOKEN -- projects/asyla-hosts/d01/deploy.sh" "$REPO/d01/deploy.sh"'

exit "$fail"
