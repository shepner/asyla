#!/bin/bash
# d03/apps/breeding-research/dbclient_from_workstation.sh against ssh and pbcopy stubs: refusals
# before any ssh, the tunnel's exact ssh calls (the address asked by a template that prints only it,
# a loopback-only forward), a stopped container, a busy local port (a real listener), and the
# password reaching d03 only on stdin and the clipboard only on a pipe: never argv, never printed.
# Nothing here reaches a host or the vault. The login itself: test_breeding_research_readonly_pg.sh.
# Run: bash scripts/tests/test_breeding_research_dbclient_sh.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="$REPO/d03/apps/breeding-research/dbclient_from_workstation.sh"
T="$(mktemp -d)"
listener=""
trap '[ -z "$listener" ] || kill "$listener" 2>/dev/null; rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }

mkdir -p "$T/bin"
# ssh: logs its arguments; answers the address question with STUB_IP, keeps dbreadonly's stdin.
cat > "$T/bin/ssh" <<'STUB'
#!/bin/bash
echo "ssh $*" >> "$STUB_LOG"
case "$*" in
  *"docker inspect"*) printf '%s\n' "${STUB_IP-172.18.0.3}" ;;
  *" dbreadonly") cat > "$STUB_RECEIVED" ;;
esac
exit "${STUB_SSH_RC:-0}"
STUB
printf '#!/bin/bash\necho "pbcopy $*" >> "$STUB_LOG"\ncat > "$STUB_RECEIVED"\n' > "$T/bin/pbcopy"
chmod +x "$T/bin/ssh" "$T/bin/pbcopy"

run_dc() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"; rm -f "$T/received"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T" STUB_LOG="$T/log" STUB_RECEIVED="$T/received" \
    ${envs[@]+"${envs[@]}"} bash "$HELPER" "$@" </dev/null 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
# A free port, and a throwaway value for this run.
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
VALUE="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"

# 1. Refusals, each before any ssh.
refused=0
for a in "nosuch" "tunnel 80" "tunnel 70000" "tunnel 15432x" "tunnel 1 2" "setup x" "copy-password x" "setup" "copy-password"; do
  # shellcheck disable=SC2086  # the words are the arguments
  run_dc -- $a && refused=1
  [ -z "$LOG" ] || refused=1
done
has "$OUT" "credentials.py exec BREEDING_RESEARCH_RO_PASSWORD" || refused=1
for h in "docker@d03;id" "-oProxyCommand=x" "a b"; do run_dc D03_SSH="$h" -- tunnel "$PORT" && refused=1; [ -z "$LOG" ] || refused=1; done
if [ "$refused" = 0 ]; then ok "bad arguments, a bad D03_SSH and a missing password are refused before any ssh"; else bad "refusals before any ssh" "$OUT | $LOG"; fi

# 2. The tunnel: the address, then one loopback forward to it.
want="ssh -o BatchMode=yes docker@d03 docker inspect -f '{{with index .NetworkSettings.Networks \"breeding_research_net\"}}{{.IPAddress}}{{end}}' breeding-research-postgres
ssh -o BatchMode=yes -o ControlMaster=no -o ControlPath=none -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -N -L 127.0.0.1:$PORT:172.18.0.3:5432 docker@d03"
if run_dc -- tunnel "$PORT" && [ "$LOG" = "$want" ] && has "$OUT" "host 127.0.0.1, port $PORT, user breeding_research_ro, database breeding_research"; then
  ok "tunnel: the container's address, then a loopback-only forward to it"
else bad "tunnel's ssh calls" "$OUT | $LOG"; fi
if run_dc STUB_IP=172.18.0.9 -- tunnel "$PORT" && has "$LOG" ":172.18.0.9:5432"; then ok "a new address is used at the next start"; else bad "a new address is used" "$LOG"; fi

# 3. A stopped container (no address), an answer that is not an address, and a failed ssh: no tunnel.
refused=0
for ip in "" "x;id" "1.2.3"; do run_dc STUB_IP="$ip" -- tunnel "$PORT" && refused=1; has "$LOG" " -L " && refused=1; has "$OUT" "not running" || refused=1; done
run_dc STUB_SSH_RC=255 -- tunnel "$PORT" && refused=1; has "$LOG" " -L " && refused=1; has "$OUT" "ssh failed" || refused=1
if [ "$refused" = 0 ]; then ok "no address or a failed ssh: an error that says so, no tunnel"; else bad "no address or a failed ssh" "$OUT | $LOG"; fi

# 4. A busy local port.
python3 -c 'import socket, sys, time
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(5); open(sys.argv[2], "w").close(); time.sleep(60)' "$PORT" "$T/listening" &
listener=$!; disown "$listener"
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$T/listening" ] && break; sleep 0.5; done
if run_dc -- tunnel "$PORT"; then bad "a busy port is refused"
elif has "$OUT" "already in use" && [ -z "$LOG" ]; then ok "a busy local port is refused before any ssh, with another port suggested"
else bad "a busy port is refused before any ssh" "$OUT | $LOG"; fi

# 5. setup and copy-password: the value on stdin only.
if run_dc BREEDING_RESEARCH_RO_PASSWORD="$VALUE" -- setup \
    && [ "$LOG" = "ssh -o BatchMode=yes docker@d03 ~/scripts/d03/apps/breeding-research/breeding-research.sh dbreadonly" ] \
    && [ "$(cat "$T/received")" = "$VALUE" ] && ! has "$OUT" "$VALUE"; then ok "setup: the password goes to dbreadonly on stdin, not argv or output"
else bad "setup sends the password on stdin only"; fi
if run_dc BREEDING_RESEARCH_RO_PASSWORD="$VALUE" STUB_SSH_RC=1 -- setup; then bad "setup fails when d03 fails"; else ok "setup fails when d03 fails"; fi
if run_dc BREEDING_RESEARCH_RO_PASSWORD="$VALUE" -- copy-password && [ "$LOG" = "pbcopy " ] \
    && printf '%s' "$VALUE" | cmp -s - "$T/received" && ! has "$OUT" "$VALUE"; then ok "copy-password: the exact value to pbcopy, not argv or output"
else bad "copy-password pipes the value to pbcopy only"; fi

exit "$fail"
