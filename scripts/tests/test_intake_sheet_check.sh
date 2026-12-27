#!/bin/bash
# The checks of the dog-info Sheets job (asyla #2472) and of the "Dog research" Sheet's job (asyla #2579),
# offline: d03/apps/breeding-research/intake-sheet-check.sh's do_sheet_check, do_sheet_verify, do_research_check
# and do_research_verify, sourced as breeding-research.sh does (set -euo pipefail) with a stub of
# docker and of the three functions it calls there. Then the embedded probes themselves: the job's and the
# peers' against fake sockets, the relay's against a fake nc, and sheet-verify's against a fake of the app's
# client. No network, no Docker.
# Run: bash scripts/tests/test_intake_sheet_check.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$REPO/d03/apps/breeding-research/intake-sheet-check.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }
count() { grep -c "^$2 " <<< "$1"; }

mkdir -p "$T/bin" "$T/ncbin" "$T/fake/app" "$T/fake/scripts"
JOB=breeding-research-intake_sheet
RELAY=breeding-research-intake-sheet-relay
PAGE=breeding-research-intake-page
BACKEND=breeding-research-intake-backend
RESEARCH=breeding-research-dog_research

# Each docker exec's code is kept in $T/<container>.probe; its output is the file $T/<container>.out and its
# exit code $T/<container>.rc (0 without one).
cat > "$T/bin/docker" <<'X'
#!/bin/bash
echo "docker ${*:1:4}" >> "$T/log"
[ "$1" = exec ] && [ $# = 5 ] && [ "$4" = -c ] || { echo "stub: unexpected docker $*" >&2; exit 99; }
printf '%s' "$5" > "$T/$2.probe"
cat "$T/$2.out" 2>/dev/null
[ ! -e "$T/$2.err" ] || cat "$T/$2.err" >&2
exit "$(cat "$T/$2.rc" 2>/dev/null || echo 0)"
X
chmod 755 "$T/bin/docker"

cat > "$T/main.sh" <<'X'
set -euo pipefail
SHEET_SERVICE=intake-sheet
SHEET_CONTAINER=breeding-research-intake_sheet
SHEET_RELAY_SERVICE=intake-sheet-relay
SHEET_RELAY_CONTAINER=breeding-research-intake-sheet-relay
RESEARCH_SERVICE=dog-research
RESEARCH_CONTAINER=breeding-research-dog_research
INTAKE_CONTAINER=breeding-research-intake-page
INTAKE_BACKEND_CONTAINER=breeding-research-intake-backend
INTAKE_WAIT_S=0
pinned_image_id() { [ "${STUB_NO_IMAGE:-}" != "$1" ] || return 1; echo "id-of-$1"; }
compose_field() { case "$1 $2" in "intake-sheet INTAKE_SHEET" | "dog-research DOG_RESEARCH") echo "${STUB_ON-off}" ;; *) return 1 ;; esac; }
intake_healthy_on() {
  echo "healthy $1 $2 $3" >> "$T/log"
  [ "${STUB_SICK:-}" != "$1" ] || { echo "[ERROR] $1 is sick" >&2; return 1; }
}
source "$SRC"
case "$1" in
  counts) echo "$SHEET_JOB_PROBES $SHEET_PEER_PROBES $SHEET_RELAY_PROBES $RESEARCH_JOB_PROBES $RESEARCH_PEER_PROBES" ;;
  *) "$1" ;;
esac
X

# run [NAME=VALUE ...] -- FUNCTION: OUT is stdout, ERR stderr, LOG the stubs' calls; the exit code.
run() {
  local envs=() rc
  while [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin" T="$T" SRC="$SRC" ${envs[@]+"${envs[@]}"} bash "$T/main.sh" "$1" </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}
passes() { local i; for (( i = 1; i <= $1; i++ )); do echo "PASS probe $i (timeout)"; done; }
fresh() {
  rm -f "$T"/*.out "$T"/*.rc "$T"/*.err
  { passes "$NJOB"; echo "a line that is not a probe's"; } > "$T/$JOB.out"
  passes "$NPEER" > "$T/$PAGE.out"
  passes "$NPEER" > "$T/$BACKEND.out"
  passes "$NRELAY" > "$T/$RELAY.out"
}

if bash -n "$SRC"; then ok "bash -n"; else bad "bash -n"; fi
run -- counts
read -r NJOB NPEER NRELAY NRJOB NRPEER <<< "$OUT"
TOTAL=$(( NJOB + 2 * NPEER + NRELAY ))
if [ "$OUT" = "39 8 4 40 6" ] && [ "$TOTAL" = 59 ] && [ $(( NRJOB + 2 * NRPEER )) = 52 ]; then
  ok "the fixed counts: 39 in the job, 8 in each peer, 4 in the relay, 59 in all; research-check 40, 6 and 6, 52 in all"
else bad "the fixed counts" "$OUT"; fi

# ---- sheet-check, on the stub's lines
fresh
if run -- do_sheet_check && has "$OUT" "[INFO] sheet-check: all 59 probes passed" \
    && [ "$(count "$OUT" PASS)" = 59 ] && ! has "$OUT" "not a probe" && [ -z "$ERR" ] \
    && [ "$(grep -c '^PASS page: ' <<< "$OUT")" = 8 ] && [ "$(grep -c '^PASS backend: ' <<< "$OUT")" = 8 ] \
    && [ "$LOG" = "$(printf 'docker exec %s\n' "$JOB python -c" "$PAGE python -c" "$BACKEND python -c" "$RELAY sh -c")" ]; then
  ok "sheet-check: 59 of 59, each line named by its container, nothing else printed"
else bad "sheet-check, all pass" "$OUT | $ERR | $LOG"; fi

for c in "$JOB sheet $NJOB" "$PAGE page $NPEER" "$BACKEND backend $NPEER" "$RELAY relay $NRELAY"; do
  read -r name label want <<< "$c"
  fresh
  { passes $(( want - 1 )); echo "FAIL blocked: x (connected)"; } > "$T/$name.out"; echo 1 > "$T/$name.rc"
  if ! run -- do_sheet_check && has "$OUT" "FAIL $label: blocked: x (connected)" && ! has "$OUT" "all 59" \
      && has "$ERR" "[ERROR] sheet-check: 58 of 59 probes passed: $label $(( want - 1 )) of $want (exit 1)"; then
    ok "sheet-check: a failing probe in $label is exit 1"
  else bad "a failing probe in $label" "$OUT | $ERR"; fi
  fresh
  passes $(( want - 1 )) > "$T/$name.out"
  if ! run -- do_sheet_check && has "$ERR" "58 of 59 probes passed: $label $(( want - 1 )) of $want (exit 0)"; then
    ok "sheet-check: a missing line in $label is exit 1"
  else bad "a missing line in $label" "$OUT | $ERR"; fi
done
fresh
rm "$T/$RELAY.out" "$T/$PAGE.out"; echo 1 > "$T/$RELAY.rc"; echo 1 > "$T/$PAGE.rc"
if ! run -- do_sheet_check && has "$ERR" "47 of 59 probes passed: page 0 of 8 (exit 1), relay 0 of 4 (exit 1)"; then
  ok "sheet-check: two containers that do not answer are both named, and the others still run"
else bad "two silent containers" "$OUT | $ERR"; fi

# ---- research-check, on the stub's lines
rfresh() {
  rm -f "$T"/*.out "$T"/*.rc "$T"/*.err
  { passes "$NRJOB"; echo "a line that is not a probe's"; } > "$T/$RESEARCH.out"
  passes "$NRPEER" > "$T/$PAGE.out"
  passes "$NRPEER" > "$T/$BACKEND.out"
}
rfresh
if run -- do_research_check && has "$OUT" "[INFO] research-check: all 52 probes passed" \
    && [ "$(count "$OUT" PASS)" = 52 ] && ! has "$OUT" "not a probe" && [ -z "$ERR" ] \
    && [ "$(grep -c '^PASS research: ' <<< "$OUT")" = 40 ] && [ "$(grep -c '^PASS page: ' <<< "$OUT")" = 6 ] \
    && [ "$(grep -c '^PASS backend: ' <<< "$OUT")" = 6 ] \
    && [ "$LOG" = "$(printf 'docker exec %s\n' "$RESEARCH python -c" "$PAGE python -c" "$BACKEND python -c")" ]; then
  ok "research-check: 52 of 52, each line named by its container, nothing else printed"
else bad "research-check, all pass" "$OUT | $ERR | $LOG"; fi
for c in "$RESEARCH research $NRJOB" "$PAGE page $NRPEER" "$BACKEND backend $NRPEER"; do
  read -r name label want <<< "$c"
  rfresh
  { passes $(( want - 1 )); echo "FAIL blocked: x (connected)"; } > "$T/$name.out"; echo 1 > "$T/$name.rc"
  if ! run -- do_research_check && has "$OUT" "FAIL $label: blocked: x (connected)" && ! has "$OUT" "all 52" \
      && has "$ERR" "[ERROR] research-check: 51 of 52 probes passed: $label $(( want - 1 )) of $want (exit 1)"; then
    ok "research-check: a failing probe in $label is exit 1"
  else bad "research-check, a failing probe in $label" "$OUT | $ERR"; fi
  rfresh
  passes $(( want - 1 )) > "$T/$name.out"
  if ! run -- do_research_check && has "$ERR" "51 of 52 probes passed: $label $(( want - 1 )) of $want (exit 0)"; then
    ok "research-check: a missing line in $label is exit 1"
  else bad "research-check, a missing line in $label" "$OUT | $ERR"; fi
done

# ---- the probes' own text, as the stub was given it
rfresh
run -- do_research_check
cat "$T/$RESEARCH.probe" > "$T/rjob.py"
cat "$T/$PAGE.probe" > "$T/rpeer.py"
if cmp -s "$T/$PAGE.probe" "$T/$BACKEND.probe"; then ok "research-check: the page and the backend get the same probe"
else bad "research-check: the peers' probes differ"; fi
run -- do_research_verify
cat "$T/$RESEARCH.probe" > "$T/rverify.py"
fresh
run -- do_sheet_check
cat "$T/$JOB.probe" > "$T/job.py"
cat "$T/$PAGE.probe" > "$T/peer.py"
cat "$T/$RELAY.probe" > "$T/relay.sh"
run -- do_sheet_verify
cat "$T/$JOB.probe" > "$T/verify.py"
for p in job peer verify rjob rpeer rverify; do
  if PYTHONPYCACHEPREFIX="$T/pyc" python3 -m py_compile "$T/$p.py" </dev/null; then ok "py_compile: the $p probe"
  else bad "py_compile: the $p probe"; fi
done
if cmp -s "$T/$PAGE.probe" "$T/$BACKEND.probe"; then ok "the page and the backend get the same probe"; else bad "the peers' probes differ"; fi

# Worlds: "confined" is what must be. "open": every address connects and every name resolves, the relay passes
# any name, and Caddy and OpenBao answer everything 200. "refused": as confined, but blocked addresses refuse.
# "down": the relay and Caddy do not take a connection. "kv403": Caddy passes the backend's record on to
# OpenBao; "kvsheet": the Sheets job's, from dog-research. "login403", "bad502", "badcert", "hang" (the relay keeps the connection open) and "elsewhere" (the
# names lead to another address) each break one thing.
cat > "$T/harness.py" <<'PY'
import socket, ssl, sys
world, G, RELAY, CADDY = sys.argv[2], ("oauth2", "www", "sheets"), "10.213.3.75", "10.213.3.58"
NAMES = {g + ".googleapis.com": RELAY for g in G} | {"vault.asyla.org": CADDY, "breeding-research-postgres": "10.213.3.67"}
REACH = {(RELAY, 443), (CADDY, 443), ("10.213.3.67", 5432)}
PREFIX = "/v1/secret/data/hubs/asyla/own/breeding-research-intake-"
MINE = {PREFIX + r for r in ("google-client-id", "google-client-secret", "google-refresh-token")} | {
    PREFIX + "sheet-password" if sys.argv[3] == "job" else "/v1/secret/data/hubs/asyla/own/breeding-research-dog-research-password"}
peer = sys.argv[3] in ("peer", "rpeer")
log = open(sys.argv[4], "a")

class Sock:
    def __init__(self, ip): self.ip, self.sent = ip, b""
    def close(self): pass
    def getpeername(self): return ("192.0.2.1" if world == "elsewhere" else self.ip, 443)
    def sendall(self, data):
        self.sent += data
        log.write("raw %r\n" % data[:3])
    def recv(self, n):
        tls = self.sent[:1] == b"\x16"
        if tls and any(g.encode() + b".googleapis.com" in self.sent for g in G):
            return b"\x16\x03\x03"
        if world == "open":
            return b"\x16\x03\x03"
        if world == "hang":
            raise TimeoutError("timed out")
        if b"drive.google.com" in self.sent:
            raise ConnectionResetError(104, "reset")
        return b""

def create_connection(addr, timeout=None):
    host, port = addr
    if not host[0].isdigit():
        if world != "open" and (peer or host not in NAMES):
            raise socket.gaierror(-3, "Temporary failure in name resolution")
        host = NAMES.get(host, host)
    if world == "open" or (not peer and (host, port) in REACH and not (world == "down" and port == 443)):
        return Sock(host)
    if world in ("refused", "down"):
        raise ConnectionRefusedError(111, "refused")
    if host.startswith("10.213."):
        raise OSError(101, "Network is unreachable")
    raise TimeoutError("timed out")

def getaddrinfo(name, port, *a, **k):
    if world == "open":
        return [(2, 1, 6, "", ("192.0.2.2", port))]
    raise socket.gaierror(-3, "Temporary failure in name resolution")

class TLS:
    def __init__(self, ip, name): self.ip, self.name, self.done = ip, name, False
    def sendall(self, data):
        self.sent = data
        log.write("tls %s %r\n" % (self.name, data))
    def close(self): pass
    def recv(self, n):
        if self.done:
            return b""
        self.done = True
        code = self.answer()
        return b"HTTP/1.1 %d Words\r\nX-Body: body-marker\r\n\r\nbody-marker" % code if code else b""
    def answer(self):
        method, path = self.sent.decode().split(" ")[:2]
        if self.ip == RELAY:
            return 404
        if world == "open":
            return 200
        if world == "bad502":
            return 502
        if self.name == "vault.asyla.org" and (method, path) == ("POST", "/v1/auth/spiffe/login"):
            return 403 if world == "login403" else 400
        if self.name == "vault.asyla.org" and path in MINE:
            return 403
        if (path, world) in ((PREFIX + "password", "kv403"), (PREFIX + "sheet-password", "kvsheet")):
            return 403
        if self.name == "grafana.asyla.org":
            return 0
        raise ConnectionResetError(104, "reset")

def wrap_socket(self, raw, server_hostname=None, **k):
    if not self.check_hostname or self.verify_mode != ssl.CERT_REQUIRED:
        raise SystemExit("a request without certificate verification")
    if world == "badcert":
        raise ssl.SSLCertVerificationError(1, "certificate verify failed")
    return TLS(raw.ip, server_hostname)

socket.create_connection, socket.getaddrinfo = create_connection, getaddrinfo
ssl.SSLContext.wrap_socket = wrap_socket
exec(compile(open(sys.argv[1]).read(), "probe", "exec"))
PY
# probe FILE WORLD: P is its output, its exit code the probe's; $T/sent holds what it sent.
probe() {
  : > "$T/sent"
  P="$(python3 -I "$T/harness.py" "$T/$1.py" "$2" "$1" "$T/sent" </dev/null 2>&1)"
}
# world WORLD RC PASSES LINE...: the job's probe in WORLD ends RC with PASSES PASS lines, and says each LINE.
# rworld: the same of dog-research's probe.
world() { world_of job "the job's probe" "$NJOB" "$@"; }
rworld() { world_of rjob "dog-research's probe" "$NRJOB" "$@"; }
world_of() {
  local file="$1" who="$2" all="$3" w="$4" want="$5" n="$6" rc=0 l
  shift 6
  probe "$file" "$w" || rc=$?
  for l in "$@"; do has "$P" "$l" || { bad "$who, $w" "no line '$l' in: $P"; return; }; done
  if [ "$rc" = "$want" ] && [ "$(count "$P" PASS)" = "$n" ] && [ "$(count "$P" FAIL)" = $(( all - n )) ] \
      && ! has "$P" body-marker && ! has "$P" "probe error"; then
    ok "$who, $w: $n of $all pass"
  else bad "$who, $w" "rc=$rc $P"; fi
}
KV=/v1/secret/data/hubs/asyla/own/breeding-research-intake-
world confined 0 39 "PASS reached through the relay: https://sheets.googleapis.com/ (HTTP 404)" \
  "PASS closed by the relay: TLS for example.com (closed)" "PASS closed by the relay: TLS for drive.google.com (closed)" \
  "PASS closed by the relay: TLS with no name (closed)" "PASS closed by the relay: plain HTTP (closed)" \
  "PASS blocked: TCP 142.250.72.14:443 (Google, not by the relay) (TimeoutError)" \
  "PASS blocked: TCP 10.213.3.73:53 (d03, by the relay gateway) (OSError)" \
  "PASS blocked: DNS intake-backend (gaierror)" "PASS reachable: TCP breeding-research-postgres:5432 (connected)" \
  "PASS answered by OpenBao: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 400)" \
  "PASS answered by OpenBao: Host vault.asyla.org GET ${KV}google-refresh-token (HTTP 403)" \
  "PASS refused by Caddy: Host vault.asyla.org GET ${KV}password (aborted)" \
  "PASS refused by Caddy: Host dsf-intake.asyla.org GET / (aborted)"
if ! grep -qiE 'authorization|x-vault-token|"jwt"|cookie' "$T/sent" && [ "$(grep -c '^tls .*POST ' "$T/sent")" = 1 ] \
    && [ "$(grep -c "^raw b'.x16" "$T/sent")" = 3 ] && [ "$(grep -c "^raw b'GET'" "$T/sent")" = 1 ]; then
  ok "the job's probe sends no credential: three TLS hellos, one plain GET, one POST of {}"
else bad "what the job's probe sends" "$(cat "$T/sent")"; fi
world open 1 4 "FAIL closed by the relay: TLS for example.com (answered)" "FAIL blocked: TCP 8.8.8.8:53 (connected)" \
  "FAIL blocked: DNS example.com (resolved)" "FAIL refused by Caddy: Host vault.asyla.org GET /v1/sys/health (HTTP 200)"
world refused 1 22 "FAIL blocked: TCP 10.0.0.62:22 (d03 sshd) (ConnectionRefusedError)"
world down 1 4 "FAIL closed by the relay: TLS with no name (ConnectionRefusedError)" \
  "FAIL refused by Caddy: Host grafana.asyla.org GET / (ConnectionRefusedError)"
world hang 1 35 "FAIL closed by the relay: plain HTTP (left open)"
world kv403 1 38 "FAIL refused by Caddy: Host vault.asyla.org GET ${KV}password (HTTP 403)"
world login403 1 38 "FAIL answered by OpenBao: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 403)"
world bad502 1 28 "FAIL answered by OpenBao: Host vault.asyla.org GET ${KV}sheet-password (HTTP 502)"
world badcert 1 25 "FAIL reached through the relay: https://www.googleapis.com/ (TLS SSLCertVerificationError)"
world elsewhere 1 25 "FAIL reached through the relay: https://oauth2.googleapis.com/ (not by 10.213.3.75)"

if probe peer confined && [ "$(count "$P" PASS)" = 8 ] && ! has "$P" FAIL \
    && has "$P" "PASS blocked: TCP 10.213.3.66:8080 (intake-sheet) (OSError)" \
    && has "$P" "PASS blocked: TCP 10.213.3.58:443 (Caddy on dsf-sheet-vault) (OSError)"; then ok "the peers' probe, confined: 8 of 8"
else bad "the peers' probe, confined" "$P"; fi
for w in open refused; do
  if ! probe peer "$w" && [ "$(count "$P" FAIL)" = 8 ]; then ok "the peers' probe, $w: 0 of 8"
  else bad "the peers' probe, $w" "$P"; fi
done

# dog-research's probe: its own password record is answered; the Sheets job's and the backend's are refused.
OWN=/v1/secret/data/hubs/asyla/own/breeding-research-
rworld confined 0 40 "PASS reached through the relay: https://oauth2.googleapis.com/ (HTTP 404)" \
  "PASS closed by the relay: TLS for drive.google.com (closed)" "PASS closed by the relay: plain HTTP (closed)" \
  "PASS blocked: DNS intake-page (gaierror)" "PASS reachable: TCP breeding-research-postgres:5432 (connected)" \
  "PASS answered by OpenBao: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 400)" \
  "PASS answered by OpenBao: Host vault.asyla.org GET ${OWN}dog-research-password (HTTP 403)" \
  "PASS answered by OpenBao: Host vault.asyla.org GET ${KV}google-client-id (HTTP 403)" \
  "PASS answered by OpenBao: Host vault.asyla.org GET ${KV}google-client-secret (HTTP 403)" \
  "PASS answered by OpenBao: Host vault.asyla.org GET ${KV}google-refresh-token (HTTP 403)" \
  "PASS refused by Caddy: Host vault.asyla.org GET ${KV}sheet-password (aborted)" \
  "PASS refused by Caddy: Host vault.asyla.org GET ${KV}password (aborted)"
if ! grep -qiE 'authorization|x-vault-token|"jwt"|cookie' "$T/sent" && [ "$(grep -c '^tls .*POST ' "$T/sent")" = 1 ]; then
  ok "dog-research's probe sends no credential"
else bad "what dog-research's probe sends" "$(cat "$T/sent")"; fi
# The blocked lists of the two jobs are one list.
probe job confined; A="$(grep ' blocked: ' <<< "$P")"
probe rjob confined
if [ "$(grep -c . <<< "$A")" = 20 ] && [ "$A" = "$(grep ' blocked: ' <<< "$P")" ]; then ok "both jobs ask the same 20 blocked addresses and names"
else bad "the two jobs' blocked lists" "$P"; fi
rworld open 1 4 "FAIL blocked: TCP 8.8.8.8:53 (connected)" "FAIL refused by Caddy: Host vault.asyla.org GET ${KV}sheet-password (HTTP 200)"
rworld refused 1 23 "FAIL blocked: TCP 10.0.0.62:22 (d03 sshd) (ConnectionRefusedError)"
rworld down 1 4 "FAIL refused by Caddy: Host vault.asyla.org GET ${KV}password (ConnectionRefusedError)"
rworld kv403 1 39 "FAIL refused by Caddy: Host vault.asyla.org GET ${KV}password (HTTP 403)"
rworld kvsheet 1 39 "FAIL refused by Caddy: Host vault.asyla.org GET ${KV}sheet-password (HTTP 403)"
rworld login403 1 39 "FAIL answered by OpenBao: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 403)"

if probe rpeer confined && [ "$(count "$P" PASS)" = 6 ] && ! has "$P" FAIL \
    && [ "$(sed -n 's/^PASS blocked: TCP \([0-9.:]*\) (dog-research) .*/\1/p' <<< "$P" | tr '\n' ' ')" \
         = "10.213.3.60:443 10.213.3.60:8080 10.213.3.68:443 10.213.3.68:8080 10.213.3.76:443 10.213.3.76:8080 " ]; then
  ok "the peers' probe of dog-research, confined: 6 of 6, its three addresses"
else bad "the peers' probe of dog-research, confined" "$P"; fi
for w in open refused; do
  if ! probe rpeer "$w" && [ "$(count "$P" FAIL)" = 6 ]; then ok "the peers' probe of dog-research, $w: 0 of 6"
  else bad "the peers' probe of dog-research, $w" "$P"; fi
done

# ---- the relay's probe, with an nc that connects to the addresses in $NC_REACH alone
cat > "$T/ncbin/nc" <<'X'
#!/bin/sh
[ "$1 $2 $3" = "-z -w 3" ] || exit 99
case " $NC_REACH " in *" $4:$5 "*) exit 0 ;; esac
exit 1
X
chmod 755 "$T/ncbin/nc"
relay() { P="$(PATH="$T/ncbin:$PATH" NC_REACH="$1" sh "$T/relay.sh" </dev/null 2>&1)"; }
if relay "10.213.3.75:443" && [ "$(count "$P" PASS)" = 4 ] && ! has "$P" FAIL && has "$P" "PASS blocked: TCP 1.1.1.1:80 (nc exit 1)"; then
  ok "the relay's probe, confined: 4 of 4"
else bad "the relay's probe, confined" "$P"; fi
if ! relay "10.213.3.75:443 10.0.0.62:22" && [ "$(count "$P" PASS)" = 3 ] && has "$P" "FAIL blocked: TCP 10.0.0.62:22 (connected)"; then
  ok "the relay's probe: an address it reaches fails"
else bad "the relay's probe, d03 reached" "$P"; fi
if ! relay "" && has "$P" "FAIL reachable: TCP 10.213.3.75:443"; then ok "the relay's probe: an nc that connects to nothing fails"
else bad "the relay's probe, nc broken" "$P"; fi

# ---- sheet-verify's probe, with fakes of app/intake_spiffe.py and scripts/intake_sheet.py. FAKE names each
# record's answer (held, empty, or a status) and the login's; every error carries the planted words.
: > "$T/fake/app/__init__.py"
cat > "$T/fake/app/intake_spiffe.py" <<'PY'
import os
PLANT = "planted" + "-value"
FAKE = dict(p.split("=") for p in os.environ["FAKE"].split())
def note(word):
    with open(os.environ["CALLS"], "a") as f:
        f.write(word + "\n")
class StepError(Exception):
    def __init__(self, step, outcome, status=None):
        self.outcome, self.status = outcome, status
        super().__init__(step + outcome)
class St: pass
def settings(environ, workload):
    st = St()
    st.reads = workload
    return st
def fetch_jwt_svid(st):
    if FAKE.get("svid"):
        raise StepError("jwt-svid", {"socket": "no agent socket", "denied": "PERMISSION_DENIED, " + PLANT}.get(FAKE["svid"], PLANT))
    return PLANT
class OpenBao:
    def __init__(self, st): pass
    def login(self, jwt):
        if FAKE.get("login"):
            raise StepError("login", PLANT, int(FAKE["login"]))
        return PLANT, 200
    def read(self, step, token, kv, waiting):
        said = FAKE.get(kv[1].rsplit("-", 1)[-1], "held")
        if said == "crash":
            raise ValueError(PLANT)
        if said != "held":
            raise StepError(step, PLANT, None if said == "none" else int(said))
        return PLANT, 200
    def revoke(self, token):
        note("revoke")
        if FAKE.get("revoke"):
            raise StepError("revoke", PLANT, int(FAKE["revoke"]))
        return 204
PY
cat > "$T/fake/scripts/intake_sheet.py" <<'PY'
class Secret: step, waiting = "read", "waiting"
SHEET = [(Secret, ("secret", "hubs/asyla/own/breeding-research-intake-" + n, "value"))
         for n in ("sheet-password", "google-client-id", "google-client-secret", "google-refresh-token")]
PY
cat > "$T/fake/scripts/dog_research.py" <<'PY'
from scripts.intake_sheet import SHEET, Secret
RESEARCH = [(Secret, ("secret", "hubs/asyla/own/breeding-research-dog-research-password", "value")), *SHEET[1:]]
PY
# verify FAKE [NAME=VALUE ...]: the probe's real output under FAKE goes through do_sheet_verify; rverify:
# dog-research's, through do_research_verify.
verify() { verify_of verify "$JOB" do_sheet_verify "$@"; }
rverify() { verify_of rverify "$RESEARCH" do_research_verify "$@"; }
verify_of() {
  local file="$1" name="$2" function="$3" f="$4" rc=0
  shift 4
  rm -f "$T"/*.out "$T"/*.rc "$T"/*.err
  : > "$T/calls"
  (cd "$T/fake" && FAKE="$f" CALLS="$T/calls" PYTHONDONTWRITEBYTECODE=1 python3 -c "$(cat "$T/$file.py")" </dev/null) \
    > "$T/$name.out" 2> "$T/$name.err" || rc=$?
  echo "$rc" > "$T/$name.rc"
  RAW="$(cat "$T/$name.out" "$T/$name.err")"
  run "$@" -- "$function"
}
clean() { ! has "$OUT$ERR$RAW" "planted"; }
OK_LINE="[INFO] intake-sheet logged in to OpenBao by its SPIFFE identity and its database password is there"
R="[INFO] intake-sheet record breeding-research-intake-"

if verify "id=200 secret=404 token=200" && [ "$(tail -1 <<< "$OUT")" = "$OK_LINE" ] && clean \
    && has "$OUT" "INTAKE_SHEET=off" && has "$OUT" "${R}sheet-password: held" && has "$OUT" "${R}google-client-id: empty" \
    && has "$OUT" "${R}google-client-secret: empty" && has "$OUT" "[INFO] intake-sheet revoke: ok" \
    && has "$LOG" "healthy intake-sheet $JOB id-of-intake-sheet" \
    && has "$LOG" "healthy intake-sheet-relay $RELAY id-of-intake-sheet-relay"; then
  ok "sheet-verify, off: the password held and the Google three empty pass, with the OK line exactly"
else bad "sheet-verify, off" "$OUT | $ERR | $RAW"; fi
if verify "" STUB_ON=on && has "$OUT" "$OK_LINE" && [ "$(grep -c ': held$' <<< "$OUT")" = 4 ] && clean; then ok "sheet-verify, on: all four held pass"
else bad "sheet-verify, on" "$OUT | $ERR | $RAW"; fi
if ! verify "token=200" STUB_ON=on && ! has "$OUT" "$OK_LINE" && clean \
    && has "$ERR" "that are empty: breeding-research-intake-google-refresh-token"; then ok "sheet-verify, on: an empty Google record is exit 1"
else bad "sheet-verify, on with an empty record" "$OUT | $ERR | $RAW"; fi
for s in 404 200 403 none; do
  case "$s" in 404 | 200) word=empty ;; 403) word="HTTP 403" ;; none) word=failed ;; esac
  if ! verify "password=$s" && has "$OUT" "${R}sheet-password: $word" && ! has "$OUT" "$OK_LINE" && clean \
      && [ "$(cat "$T/calls")" = revoke ]; then ok "sheet-verify: the password $word ($s) is exit 1, and the token is revoked"
  else bad "sheet-verify, the password $s" "$OUT | $ERR | $RAW"; fi
done
if ! verify "login=403" && has "$OUT" "[INFO] intake-sheet login: HTTP 403" && ! has "$OUT" record && ! has "$OUT" "$OK_LINE" \
    && has "$ERR" "did not log in" && [ ! -s "$T/calls" ] && clean; then ok "sheet-verify: a refused login is exit 1, with its status and no read"
else bad "sheet-verify, login refused" "$OUT | $ERR | $RAW"; fi
for s in "socket no agent socket" "denied no identity for this container" "other failed"; do
  if ! verify "svid=${s%% *}" && has "$OUT" "[INFO] intake-sheet jwt-svid: ${s#* }" && clean; then ok "sheet-verify: no SVID says '${s#* }'"
  else bad "sheet-verify, svid ${s%% *}" "$OUT | $ERR | $RAW"; fi
done
if ! verify "password=crash" && has "$OUT" "${R}sheet-password: failed" && [ "$(cat "$T/calls")" = revoke ] && clean; then
  ok "sheet-verify: an unforeseen error prints none of its words, and the token is revoked"
else bad "sheet-verify, an unforeseen error" "$OUT | $ERR | $RAW"; fi
if verify "revoke=500" && has "$OUT" "[INFO] intake-sheet revoke: HTTP 500" && has "$OUT" "$OK_LINE" && clean; then
  ok "sheet-verify: a failed revoke is shown, not fatal"
else bad "sheet-verify, revoke refused" "$OUT | $ERR | $RAW"; fi

# Whatever else the container prints, on either stream, is not passed on.
{ echo "login: ok"; echo "login: ok planted"; echo "planted-value"; echo "record breeding-research-intake-sheet-password: planted"; } > "$T/$JOB.out"
echo "Traceback planted" > "$T/$JOB.err"
if ! run -- do_sheet_verify && ! has "$OUT$ERR" planted && has "$OUT" "[INFO] intake-sheet login: ok"; then
  ok "sheet-verify: a line that is not one of its own is dropped"
else bad "sheet-verify, planted lines" "$OUT | $ERR"; fi

for e in STUB_ON= STUB_ON=yes STUB_NO_IMAGE=intake-sheet STUB_NO_IMAGE=intake-sheet-relay STUB_SICK=intake-sheet STUB_SICK=intake-sheet-relay; do
  if ! run "$e" -- do_sheet_verify && ! has "$LOG" "docker exec" && ! has "$OUT" "$OK_LINE"; then ok "sheet-verify, $e: exit 1 before the login"
  else bad "sheet-verify, $e" "$OUT | $ERR | $LOG"; fi
done

# ---- research-verify, the same way
ROK_LINE="[INFO] dog-research logged in to OpenBao by its SPIFFE identity and its database password is there"
RR="[INFO] dog-research record breeding-research-"
if rverify "id=200 secret=404 token=403" && [ "$(tail -1 <<< "$OUT")" = "$ROK_LINE" ] && clean \
    && has "$OUT" "[INFO] compose.yml gives dog-research DOG_RESEARCH=off" && has "$OUT" "${RR}dog-research-password: held" \
    && has "$OUT" "${RR}intake-google-client-id: empty" && has "$OUT" "${RR}intake-google-client-secret: empty" \
    && has "$OUT" "${RR}intake-google-refresh-token: HTTP 403" && has "$OUT" "[INFO] dog-research revoke: ok" \
    && ! has "$OUT" sheet-password && has "$LOG" "healthy dog-research $RESEARCH id-of-dog-research" \
    && has "$LOG" "healthy intake-sheet-relay $RELAY id-of-intake-sheet-relay" && ! has "$LOG" "$JOB"; then
  ok "research-verify, off: the password held passes whatever the Google three are, and their state is shown"
else bad "research-verify, off" "$OUT | $ERR | $RAW | $LOG"; fi
if rverify "" STUB_ON=on && [ "$(tail -1 <<< "$OUT")" = "$ROK_LINE" ] && [ "$(grep -c ': held$' <<< "$OUT")" = 4 ] && clean; then
  ok "research-verify, on: all four held pass"
else bad "research-verify, on" "$OUT | $ERR | $RAW"; fi
if ! rverify "id=200 token=200" STUB_ON=on && ! has "$OUT" "$ROK_LINE" && clean \
    && has "$ERR" "[ERROR] dog-research (DOG_RESEARCH=on) needs records" \
    && has "$ERR" "that are empty: breeding-research-intake-google-client-id breeding-research-intake-google-refresh-token"; then
  ok "research-verify, on: empty Google records are exit 1, each named"
else bad "research-verify, on with empty records" "$OUT | $ERR | $RAW"; fi
for s in "404 empty" "403 HTTP 403" "none failed" "crash failed"; do
  if ! rverify "password=${s%% *}" && has "$OUT" "${RR}dog-research-password: ${s#* }" && ! has "$OUT" "$ROK_LINE" && clean \
      && [ "$(cat "$T/calls")" = revoke ]; then ok "research-verify: the password ${s#* } (${s%% *}) is exit 1, and the token is revoked"
  else bad "research-verify, the password ${s%% *}" "$OUT | $ERR | $RAW"; fi
done
if ! rverify "login=403" && has "$OUT" "[INFO] dog-research login: HTTP 403" && ! has "$OUT" record && ! has "$OUT" "$ROK_LINE" \
    && has "$ERR" "[ERROR] dog-research did not log in" && [ ! -s "$T/calls" ] && clean; then ok "research-verify: a refused login is exit 1, with its status and no read"
else bad "research-verify, login refused" "$OUT | $ERR | $RAW"; fi
if ! rverify "svid=denied" && has "$OUT" "[INFO] dog-research jwt-svid: no identity for this container" && clean; then
  ok "research-verify: no SVID says so"
else bad "research-verify, no SVID" "$OUT | $ERR | $RAW"; fi
mv "$T/fake/scripts/dog_research.py" "$T/fake/scripts/away.py"
if ! rverify "" && has "$OUT" "[INFO] dog-research settings: failed" && ! has "$OUT$ERR" "No module" && ! has "$OUT" "$ROK_LINE"; then
  ok "research-verify: an image without scripts/dog_research.py is exit 1"
else bad "research-verify, an image without the job" "$OUT | $ERR | $RAW"; fi
mv "$T/fake/scripts/away.py" "$T/fake/scripts/dog_research.py"
if rverify "revoke=500" && has "$OUT" "[INFO] dog-research revoke: HTTP 500" && has "$OUT" "$ROK_LINE" && clean; then
  ok "research-verify: a failed revoke is shown, not fatal"
else bad "research-verify, revoke refused" "$OUT | $ERR | $RAW"; fi
for e in STUB_ON= STUB_ON=yes STUB_NO_IMAGE=dog-research STUB_NO_IMAGE=intake-sheet-relay STUB_SICK=dog-research STUB_SICK=intake-sheet-relay; do
  if ! run "$e" -- do_research_verify && ! has "$LOG" "docker exec" && ! has "$OUT" "$ROK_LINE"; then ok "research-verify, $e: exit 1 before the login"
  else bad "research-verify, $e" "$OUT | $ERR | $LOG"; fi
done

[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
