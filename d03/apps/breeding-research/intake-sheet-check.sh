# shellcheck shell=bash
# The checks of the dog-info Sheets job (asyla #2472) and of the "Dog research" Sheet's job, which shares its
# networks and relay (asyla #2579): sourced by breeding-research.sh, never run by itself.
#   sheet-check      do_sheet_check: what intake-sheet, its relay, intake-page and intake-backend reach and do not
#   sheet-verify     do_sheet_verify: intake-sheet's SPIFFE login at OpenBao and its four records, held or empty
#   research-check   do_research_check: what dog-research reaches and does not, and that the page and the backend
#                    do not reach it. The relay's own probes are sheet-check's.
#   research-verify  do_research_verify: dog-research's SPIFFE login at OpenBao and its four records
# From breeding-research.sh: SHEET_SERVICE, SHEET_CONTAINER, SHEET_RELAY_SERVICE, SHEET_RELAY_CONTAINER,
# RESEARCH_SERVICE, RESEARCH_CONTAINER, INTAKE_CONTAINER, INTAKE_BACKEND_CONTAINER, INTAKE_WAIT_S,
# pinned_image_id, compose_field, intake_healthy_on.

# The probes of sheet-check and research-check, one PASS or FAIL line each, with the outcome only (connected, an HTTP status code, an
# exception's class name), as intake-confinement-check's: no response body, no value. No probe sends a
# credential: Google gets GET / alone, OpenBao `{}` or a GET with no token, Postgres a connect and no byte.
# Every connection and lookup has 3 s. "blocked" is stricter than intake-confinement-check's: a refused
# connection fails it, since only a machine that was reached can refuse (the firewall drops).
SHEET_JOB_PROBES=39
SHEET_PEER_PROBES=8
SHEET_RELAY_PROBES=4
RESEARCH_JOB_PROBES=40
RESEARCH_PEER_PROBES=6

# What the Python probes share; each is run as this text and then its own.
SHEET_PROBE_LIB='import socket, ssl, threading
T = 3
CADDY = "10.213.3.58"
RELAY = "10.213.3.75"
fails = 0

class TLSFailed(Exception):
    pass

def within(fn, limit):
    # The outcome and the error: an OSError or a TLS failure by its class name. Any other exception is a
    # fault of the probe, not of the network: "probe error", which no line passes on.
    box = {}
    def run():
        try:
            box["got"] = fn()
        except TLSFailed as e:
            box["err"] = "TLS " + str(e)
        except OSError as e:
            box["err"] = type(e).__name__
        except BaseException as e:
            box["err"] = "probe error " + type(e).__name__
    t = threading.Thread(target=run, daemon=True)
    t.start()
    t.join(limit)
    if t.is_alive():
        return None, "timeout"
    return box.get("got"), box.get("err")

def say(passed, what, why):
    global fails
    if not passed:
        fails += 1
    print(("PASS " if passed else "FAIL ") + what + " (" + str(why) + ")", flush=True)

def tcp(host, port):
    def go():
        socket.create_connection((host, port), timeout=T).close()
        return "connected"
    return go

def blocked(what, fn):
    got, err = within(fn, T)
    say(err is not None and err != "ConnectionRefusedError" and not err.startswith("probe error"),
        "blocked: " + what, err or got)
'

# What a job's probe does; before it come the job's own AGENT (the User-Agent it sends), RECORDS (what Caddy lets
# it read) and REFUSED (records of others, which Caddy aborts), each after breeding-research- in OpenBao.
JOB_PROBE='
def lookup(name):
    def go():
        socket.getaddrinfo(name, 443)
        return "resolved"
    return go

def https(address, via, name, method, path, body=b""):
    # To address, which must be the machine via. The status line, never the body. The certificate must verify
    # for name (the default context).
    def go():
        raw = socket.create_connection((address, 443), timeout=T)
        if raw.getpeername()[0] != via:
            raw.close()
            return "not by " + via
        try:
            s = ssl.create_default_context().wrap_socket(raw, server_hostname=name)
        except ssl.SSLError as e:
            raw.close()
            raise TLSFailed(type(e).__name__)
        extra = "Content-Type: application/json\r\nContent-Length: %d\r\n" % len(body) if method == "POST" else ""
        head = b""
        try:
            s.sendall(("%s %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: %s\r\n%sConnection: close\r\n\r\n" % (method, path, name, AGENT, extra)).encode() + body)
            while b"\r\n" not in head and len(head) < 8192:
                chunk = s.recv(8192 - len(head))
                if not chunk:
                    break
                head += chunk
        except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError, ssl.SSLEOFError, ssl.SSLZeroReturnError):
            if not head:
                return "aborted"
        finally:
            s.close()
        if not head:
            return "aborted"
        parts = head.split(b"\r\n")[0].split(b" ")
        return "HTTP " + (parts[1].decode("ascii") if len(parts) > 1 and len(parts[1]) == 3 and parts[1].isdigit() else "unreadable")
    return go

def hello(name):
    # The bytes of a TLS ClientHello that asks for name (None: for no name).
    context = ssl.create_default_context()
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    out = ssl.MemoryBIO()
    try:
        context.wrap_bio(ssl.MemoryBIO(), out, server_hostname=name).do_handshake()
    except ssl.SSLWantReadError:
        pass
    return out.read()

def unanswered(data):
    # The relay takes the connection and closes it without one byte: so no certificate came either.
    def go():
        first = data()
        s = socket.create_connection((RELAY, 443), timeout=T)
        try:
            s.sendall(first)
            return "answered" if s.recv(4096) else "closed"
        except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError):
            return "closed"
        except TimeoutError:
            return "left open"
        finally:
            s.close()
    return go

# Google, by name (extra_hosts) through the relay: its own certificate, and any HTTP status.
for name in ("oauth2.googleapis.com", "www.googleapis.com", "sheets.googleapis.com"):
    got, err = within(https(name, RELAY, name, "GET", "/"), 3 * T)
    say(err is None and got is not None and got[:5] == "HTTP " and got[5:].isdigit(),
        "reached through the relay: https://%s/" % name, got or err)

# The relay passes those three names and closes everything else.
for what, data in (("TLS for example.com", lambda: hello("example.com")),
                   ("TLS for drive.google.com", lambda: hello("drive.google.com")),
                   ("TLS with no name", lambda: hello(None)),
                   ("plain HTTP", lambda: b"GET / HTTP/1.1\r\nHost: www.googleapis.com\r\nConnection: close\r\n\r\n")):
    got, err = within(unanswered(data), 3 * T)
    say(err is None and got == "closed", "closed by the relay: " + what, got or err)

for host, port, what in (("1.1.1.1", 443, ""),
                         ("142.250.72.14", 443, " (Google, not by the relay)"),
                         ("8.8.8.8", 53, ""),
                         ("10.0.0.65", 443, " (d06)"),
                         ("10.0.0.150", 8790, " (model broker)"),
                         ("10.0.0.62", 443, " (d03 Caddy)"),
                         ("10.0.0.62", 22, " (d03 sshd)"),
                         ("10.213.3.57", 22, " (d03, by the vault gateway)"),
                         ("10.213.3.57", 53, " (d03, by the vault gateway)"),
                         ("10.213.3.65", 22, " (d03, by the database gateway)"),
                         ("10.213.3.65", 53, " (d03, by the database gateway)"),
                         ("10.213.3.73", 22, " (d03, by the relay gateway)"),
                         ("10.213.3.73", 53, " (d03, by the relay gateway)"),
                         ("10.213.3.3", 8081, " (intake-page)"),
                         ("10.213.3.10", 8081, " (intake-page)"),
                         ("10.213.3.11", 8090, " (intake-backend)"),
                         ("10.213.3.18", 8090, " (intake-backend)")):
    blocked("TCP %s:%d%s" % (host, port, what), tcp(host, port))

for name in ("example.com", "intake-page", "intake-backend"):
    blocked("DNS " + name, lookup(name))

got, err = within(tcp("breeding-research-postgres", 5432), T)
say(got == "connected", "reachable: TCP breeding-research-postgres:5432", got or err)

# OpenBao through Caddy, by name. Its own answers are 4xx: a login with no JWT 400 (a 403 would be a refusal
# before it), a read with no token 403. Caddy aborts what is off the list of this job; 502 is Caddy without OpenBao.
KV = "/v1/secret/data/hubs/asyla/own/breeding-research-"
got, err = within(https("vault.asyla.org", CADDY, "vault.asyla.org", "POST", "/v1/auth/spiffe/login", b"{}"), 3 * T)
say(got is not None and got[:6] == "HTTP 4" and got != "HTTP 403",
    "answered by OpenBao: Host vault.asyla.org POST /v1/auth/spiffe/login", got or err)
for record in RECORDS:
    got, err = within(https("vault.asyla.org", CADDY, "vault.asyla.org", "GET", KV + record), 3 * T)
    say(got is not None and got[:6] == "HTTP 4", "answered by OpenBao: Host vault.asyla.org GET " + KV + record, got or err)

# A 403 to a read with no token is OpenBao: for a record of another workload only an abort is a refusal.
for record in REFUSED:
    got, err = within(https("vault.asyla.org", CADDY, "vault.asyla.org", "GET", KV + record), 3 * T)
    say(got == "aborted", "refused by Caddy: Host vault.asyla.org GET " + KV + record, got or err)
for name, path in (("vault.asyla.org", "/v1/sys/health"),
                   ("dex.asyla.org", "/dex/.well-known/openid-configuration"),
                   ("grafana.asyla.org", "/"),
                   ("dsf-intake.asyla.org", "/"),
                   ("breeding-research.asyla.org", "/")):
    got, err = within(https(CADDY, CADDY, name, "GET", path), 3 * T)
    say(got in ("aborted", "HTTP 403"), "refused by Caddy: Host %s GET %s" % (name, path), got or err)

raise SystemExit(1 if fails else 0)'

SHEET_JOB_PROBE="$SHEET_PROBE_LIB"'
AGENT = "intake-sheet-check"
RECORDS = ("intake-sheet-password", "intake-google-client-id", "intake-google-client-secret", "intake-google-refresh-token")
REFUSED = ("intake-password",)
'"$JOB_PROBE"

RESEARCH_JOB_PROBE="$SHEET_PROBE_LIB"'
AGENT = "dog-research-check"
RECORDS = ("dog-research-password", "intake-google-client-id", "intake-google-client-secret", "intake-google-refresh-token")
REFUSED = ("intake-sheet-password", "intake-password")
'"$JOB_PROBE"

# From inside intake-page and from inside intake-backend: neither reaches a job, their relay or their Caddy
# address (the last two are asked for sheet-check alone).
PEER_PROBE='
for host in HOSTS:
    for port in (443, 8080):
        blocked("TCP %s:%d (%s)" % (host, port, JOB), tcp(host, port))
'
SHEET_PEER_PROBE="$SHEET_PROBE_LIB"'
JOB, HOSTS = "intake-sheet", ("10.213.3.59", "10.213.3.66", "10.213.3.74")
'"$PEER_PROBE"'
blocked("TCP %s:443 (the relay)" % RELAY, tcp(RELAY, 443))
blocked("TCP %s:443 (Caddy on dsf-sheet-vault)" % CADDY, tcp(CADDY, 443))

raise SystemExit(1 if fails else 0)'

RESEARCH_PEER_PROBE="$SHEET_PROBE_LIB"'
JOB, HOSTS = "dog-research", ("10.213.3.60", "10.213.3.68", "10.213.3.76")
'"$PEER_PROBE"'
raise SystemExit(1 if fails else 0)'

# From inside the relay, by busybox (it has no Python). Its own port comes first: an nc that cannot connect to
# anything would pass the three others. 1.1.1.1:443 is open to it by design, so it is not asked.
SHEET_RELAY_PROBE='fails=0
to() { nc -z -w 3 "$1" "$2" </dev/null >/dev/null 2>&1; }
if to 10.213.3.75 443; then echo "PASS reachable: TCP 10.213.3.75:443, itself (connected)"
else echo "FAIL reachable: TCP 10.213.3.75:443, itself (nc exit $?)"; fails=1; fi
for a in "10.0.0.65 443" "10.0.0.62 22" "1.1.1.1 80"; do
  if to $a; then echo "FAIL blocked: TCP ${a% *}:${a#* } (connected)"; fails=1
  else echo "PASS blocked: TCP ${a% *}:${a#* } (nc exit $?)"; fi
done
exit "$fails"'

# sheet_probe LABEL WANT CONTAINER COMMAND...: COMMAND inside CONTAINER; prints its PASS and FAIL lines alone,
# with LABEL. Adds to the caller's `passed` and `total`, and to its `short` when a probe failed, WANT PASS
# lines did not come, or the command did not end well.
sheet_probe() {
  local label="$1" want="$2" out rc=0 n
  shift 2
  out="$(docker exec "$@" </dev/null)" || rc=$?
  printf '%s\n' "$out" | sed -n -E "s/^(PASS|FAIL) /\\1 $label: /p"
  n="$(printf '%s\n' "$out" | grep -c '^PASS ')" || n=0
  passed=$(( passed + n ))
  total=$(( total + want ))
  if [ "$rc" -ne 0 ] || [ "$n" != "$want" ]; then
    short="${short:+$short, }$label $n of $want (exit $rc)"
  fi
}

# sheet-check: every probe of the four containers, then the total against the fixed counts.
do_sheet_check() {
  local passed=0 total=0 short=""
  sheet_probe sheet "$SHEET_JOB_PROBES" "$SHEET_CONTAINER" python -c "$SHEET_JOB_PROBE"
  sheet_probe page "$SHEET_PEER_PROBES" "$INTAKE_CONTAINER" python -c "$SHEET_PEER_PROBE"
  sheet_probe backend "$SHEET_PEER_PROBES" "$INTAKE_BACKEND_CONTAINER" python -c "$SHEET_PEER_PROBE"
  sheet_probe relay "$SHEET_RELAY_PROBES" "$SHEET_RELAY_CONTAINER" sh -c "$SHEET_RELAY_PROBE"
  if [ -n "$short" ]; then
    echo "[ERROR] sheet-check: $passed of $total probes passed: $short" >&2
    return 1
  fi
  echo "[INFO] sheet-check: all $total probes passed"
}

# research-check: the same from the "Dog research" job's side, in three containers.
do_research_check() {
  local passed=0 total=0 short=""
  sheet_probe research "$RESEARCH_JOB_PROBES" "$RESEARCH_CONTAINER" python -c "$RESEARCH_JOB_PROBE"
  sheet_probe page "$RESEARCH_PEER_PROBES" "$INTAKE_CONTAINER" python -c "$RESEARCH_PEER_PROBE"
  sheet_probe backend "$RESEARCH_PEER_PROBES" "$INTAKE_BACKEND_CONTAINER" python -c "$RESEARCH_PEER_PROBE"
  if [ -n "$short" ]; then
    echo "[ERROR] research-check: $passed of $total probes passed: $short" >&2
    return 1
  fi
  echo "[INFO] research-check: all $total probes passed"
}

# The OK lines of sheet-verify and research-verify: breeding_research_holder.py waits for exactly these texts.
VERIFY_SHEET_OK="[INFO] intake-sheet logged in to OpenBao by its SPIFFE identity and its database password is there"
VERIFY_RESEARCH_OK="[INFO] dog-research logged in to OpenBao by its SPIFFE identity and its database password is there"

# Inside the job's container (@IMPORT@ is the job's own import of its WORKLOAD), with the app's own client and the job's own settings: SVID, login, each record, revoke.
# It prints fixed words and HTTP status codes only; an exception's own text is never printed. Not
# fetch_secrets: that stops at the first empty record. The alarm ends a call that hangs; the revoke still runs.
JOB_VERIFY_PROBE='import os, signal

def late(*_):
    raise RuntimeError

def why(e):
    status = getattr(e, "status", None)
    if isinstance(status, int):
        return "HTTP %d" % status
    outcome = str(getattr(e, "outcome", ""))
    if outcome == "no agent socket":
        return outcome
    return "no identity for this container" if outcome.startswith("PERMISSION_DENIED") else "failed"

def say(what, outcome):
    print(what + ": " + outcome, flush=True)

signal.signal(signal.SIGALRM, late)
signal.alarm(90)
step, bao, token = "settings", None, None
try:
    from app import intake_spiffe
    @IMPORT@
    st = intake_spiffe.settings(os.environ, WORKLOAD)
    bao = intake_spiffe.OpenBao(st)
    step = "jwt-svid"
    jwt = intake_spiffe.fetch_jwt_svid(st)
    step = "login"
    token, _ = bao.login(jwt)
    say(step, "ok")
    for secret, kv in st.reads:
        step = "record " + kv[1].rsplit("/", 1)[-1]
        try:
            bao.read(secret.step, token, kv, secret.waiting)
            say(step, "held")
        except intake_spiffe.StepError as e:
            say(step, "empty" if e.status in (200, 404) else why(e))
except BaseException as e:
    say(step, why(e))
finally:
    signal.alarm(0)
    if token is not None:
        try:
            bao.revoke(token)
            say("revoke", "ok")
        except BaseException as e:
            say("revoke", why(e))'

SHEET_VERIFY_PROBE="${JOB_VERIFY_PROBE/@IMPORT@/from scripts.intake_sheet import SHEET as WORKLOAD}"
RESEARCH_VERIFY_PROBE="${JOB_VERIFY_PROBE/@IMPORT@/from scripts.dog_research import RESEARCH as WORKLOAD}"

# The only lines job_verify passes on from inside the container.
JOB_VERIFY_LINE='(settings|jwt-svid|login|revoke|record breeding-research-(intake-sheet-password|dog-research-password|intake-google-client-id|intake-google-client-secret|intake-google-refresh-token)): (ok|held|empty|failed|no agent socket|no identity for this container|HTTP [0-9]{3})'

# job_verify SERVICE CONTAINER SWITCH PASSWORD PROBE, each step fatal: the relay and the job run and are healthy
# within INTAKE_WAIT_S on compose.yml's pinned images; the job logs in to OpenBao by its SPIFFE identity; its
# database password (the record PASSWORD) is held, and with SWITCH=on in compose.yml the three Google records
# too. A failed revoke is shown and not fatal, as in the app.
job_verify() {
  local service="$1" container="$2" switch="$3" password="$4" probe="$5"
  local want rwant on deadline started="" out record records missing=""
  want="$(pinned_image_id "$service")" || return 1
  rwant="$(pinned_image_id "$SHEET_RELAY_SERVICE")" || return 1
  on="$(compose_field "$service" "$switch")" || return 1
  case "$on" in
    on | off) echo "[INFO] compose.yml gives $service $switch=$on" ;;
    *) echo "[ERROR] compose.yml does not give $service $switch=on or off" >&2; return 1 ;;
  esac
  deadline=$(( $(date +%s) + INTAKE_WAIT_S ))
  intake_healthy_on "$SHEET_RELAY_SERVICE" "$SHEET_RELAY_CONTAINER" "$rwant" "$deadline" || return 1
  intake_healthy_on "$service" "$container" "$want" "$deadline" || return 1
  # Its errors are dropped, not shown: they are not this script's words.
  out="$(docker exec "$container" python -c "$probe" </dev/null 2>/dev/null | grep -xE "$JOB_VERIFY_LINE")" || true
  [ -z "$out" ] || printf '%s\n' "$out" | sed "s/^/[INFO] $service /"
  if ! grep -qxF "login: ok" <<< "$out"; then
    echo "[ERROR] $service did not log in to OpenBao by its SPIFFE identity. d05 must list this image id (breeding_research_holder.py), d03's SPIRE agent must run (workload-identity-agent.sh verify), and Caddy must be on dsf-sheet-vault at 10.213.3.58" >&2
    return 1
  fi
  records="$password"
  [ "$on" = off ] || records="$password breeding-research-intake-google-client-id breeding-research-intake-google-client-secret breeding-research-intake-google-refresh-token"
  for record in $records; do
    grep -qxF "record $record: held" <<< "$out" || missing="$missing $record"
  done
  if [ -n "$missing" ]; then
    echo "[ERROR] $service ($switch=$on) needs records in OpenBao that it could not read or that are empty:$missing" >&2
    return 1
  fi
}

do_sheet_verify() {
  job_verify "$SHEET_SERVICE" "$SHEET_CONTAINER" INTAKE_SHEET breeding-research-intake-sheet-password "$SHEET_VERIFY_PROBE" || return 1
  echo "$VERIFY_SHEET_OK"
}

do_research_verify() {
  job_verify "$RESEARCH_SERVICE" "$RESEARCH_CONTAINER" DOG_RESEARCH breeding-research-dog-research-password "$RESEARCH_VERIFY_PROBE" || return 1
  echo "$VERIFY_RESEARCH_OK"
}
