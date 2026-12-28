#!/bin/bash
# The dog-info Sheets job's confinement (asyla #2472), offline, in d03/apps/breeding-research:
#   compose.yml               intake-sheet and intake-sheet-relay as `docker compose config` reads them (it needs
#                             no daemon), and dog-research (asyla #2579) as intake-sheet; every other service
#                             as origin/master has it (until origin/master has dog-research itself)
#   intake-sheet-relay.conf   as text; also `nginx -t` where there is an nginx
#   dsf-intake-firewall.sh    the rules for br-dsf-sout against a fake iptables that keeps each chain as a file,
#                             as in test_breeding_research_intake_confine_sh.sh, and what they let through
# Docker, iptables, nginx and Google are not here: that the relay really passes three names and closes the rest
# is for the host to show.
# Run: bash scripts/tests/test_intake_sheet_relay.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$REPO/d03/apps/breeding-research"
CONF="$APP/intake-sheet-relay.conf"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1${2:+: $2}"; fail=1; }
skip() { echo "SKIP $1"; }
has()  { grep -qF -- "$2" <<< "$1"; }

# ---- compose.yml
# A clean environment, so that a name-only entry shows as null; no daemon.
compose_json() {
  env -i PATH="$PATH" HOME="$HOME" DOCKER_HOST=unix:///nonexistent \
    docker compose -f "$1" --project-directory "$APP" config --format json </dev/null 2>"$T/compose.err"
}
cat > "$T/compose_check.py" <<'PY'
import json, re, sys

new = json.load(open(sys.argv[1]))
base = json.load(open(sys.argv[2])) if len(sys.argv) > 2 else None
app = sys.argv[3] if len(sys.argv) > 3 else None
failed = False


def check(name, got, want):
    global failed
    if got == want:
        print("ok   " + name)
    else:
        failed = True
        print(f"FAIL {name}: got {got!r}, want {want!r}")


services = new["services"]
job, relay = services["intake-sheet"], services["intake-sheet-relay"]


def addresses(service):
    return {n: (v or {}).get("ipv4_address") for n, v in service["networks"].items()}


def mounts(service):
    return sorted((m["type"], m["source"], m["target"], m.get("read_only", False)) for m in service["volumes"])


def hosts(service):
    return sorted(h.replace("=", ":", 1) for h in service.get("extra_hosts", []))


check("the four sheet networks are external, by their own names",
      {k: (v.get("name"), v.get("external")) for k, v in new["networks"].items() if k.startswith("dsf-sheet-")},
      {n: (n, True) for n in ("dsf-sheet-vault", "dsf-sheet-db", "dsf-sheet-relay", "dsf-sheet-out")})
members = {}
for name, service in services.items():
    for net, ip in addresses(service).items():
        if net.startswith("dsf-sheet-"):
            members.setdefault(net, {})[name] = ip
check("who is on the sheet networks, and where", members, {
    "dsf-sheet-vault": {"intake-sheet": "10.213.3.59", "dog-research": "10.213.3.60"},
    "dsf-sheet-db": {"intake-sheet": "10.213.3.66", "postgres": "10.213.3.67", "dog-research": "10.213.3.68"},
    "dsf-sheet-relay": {"intake-sheet": "10.213.3.74", "intake-sheet-relay": "10.213.3.75",
                        "dog-research": "10.213.3.76"},
    "dsf-sheet-out": {"intake-sheet-relay": "10.213.3.82"}})
check("the job is on three networks and no other", sorted(job["networks"]),
      ["dsf-sheet-db", "dsf-sheet-relay", "dsf-sheet-vault"])
check("the relay is on two networks and no other", sorted(relay["networks"]), ["dsf-sheet-out", "dsf-sheet-relay"])

for name, service, limits in (("intake-sheet", job, (128, 1, 256)), ("intake-sheet-relay", relay, (32, 0.5, 64))):
    check(f"{name}: hardening",
          {k: service.get(k) for k in ("read_only", "cap_drop", "security_opt", "restart", "privileged", "cap_add",
                                       "ports", "devices", "network_mode", "pid", "depends_on")},
          {"read_only": True, "cap_drop": ["ALL"], "security_opt": ["no-new-privileges:true"],
           "restart": "unless-stopped", "privileged": None, "cap_add": None, "ports": None, "devices": None,
           "network_mode": None, "pid": None, "depends_on": None})
    check(f"{name}: limits (pids, cpus, MiB)",
          (service["pids_limit"], float(service["cpus"]), int(service["mem_limit"]) // 2**20), limits)
    check(f"{name}: log rotation", service["logging"],
          {"driver": "json-file", "options": {"max-size": "10m", "max-file": "3"}})
    check(f"{name}: one tmpfs, /tmp", [t.split(":")[0] for t in service["tmpfs"]], ["/tmp"])
    check(f"{name}: image pinned by tag and digest",
          bool(re.fullmatch(r"[a-z0-9./-]+:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}", service["image"])), True)

purge = services["job-intake_purge"]
check("job: container name", job["container_name"], "breeding-research-intake_sheet")
check("job: command", job["command"], ["python", "scripts/job_runner.py", "intake_sheet"])
check("job: init, user as job-intake_purge", (job["init"], job["user"]), (purge["init"], purge["user"]))
check("job: healthcheck as job-intake_purge, on its own status file", job["healthcheck"],
      json.loads(json.dumps(purge["healthcheck"]).replace("intake_purge", "intake_sheet")))
# Exactly these: so no name-only entry (null here) and no DSF_DATABASE_URL.
check("job: environment", job["environment"],
      {"TZ": "America/Chicago", "JOBS_DIR": "/data/jobs", "INTAKE_SHEET": "on", "INTAKE_SHEET_SECRETS": "spiffe",
       "OPENBAO_ADDR": "https://vault.asyla.org"})
check("control: a name-only entry shows as null", services["postgres"]["environment"]["POSTGRES_PASSWORD"], None)
check("job: env_file, secrets, configs", [job.get(k) for k in ("env_file", "secrets", "configs")], [None] * 3)
check("job: extra_hosts", hosts(job),
      ["oauth2.googleapis.com:10.213.3.75", "sheets.googleapis.com:10.213.3.75", "vault.asyla.org:10.213.3.58",
       "www.googleapis.com:10.213.3.75"])
check("job: dns", job["dns"], ["10.213.3.73"])
check("job: its own folder and the SPIRE socket (read-only)", mounts(job),
      [("bind", "/mnt/docker/breeding-research/jobs/intake_sheet", "/data/jobs/intake_sheet", False),
       ("volume", "workload-identity-agent-socket", "/run/spire/agent/public", True)])

# The "Dog research" Sheet job (asyla #2579): intake-sheet in every setting but its names, addresses and image.
def as_research(value):
    text = json.dumps(value)
    for old, new_text in (("intake_sheet", "dog_research"), ("INTAKE_SHEET", "DOG_RESEARCH"), ("10.213.3.59", "10.213.3.60"),
                          ("10.213.3.66", "10.213.3.68"), ("10.213.3.74", "10.213.3.76")):
        text = text.replace(old, new_text)
    return json.loads(text)


research, twin = services["dog-research"], as_research(job)
twin["image"] = research["image"]
twin["environment"]["DOGS_GLOBAL_UPDATES"] = "on"  # it also keeps the Sheet "Dogs Global updates" (operator, 2026-12-28)
check("dog-research: as intake-sheet but for its names, addresses, image, and the updates Sheet", research, twin)
check("dog-research: image pinned by tag and digest",
      bool(re.fullmatch(r"gitea\.asyla\.org/personal/breeding-research:[0-9a-f]{40}@sha256:[0-9a-f]{64}", research["image"])), True)

check("relay: container name", relay["container_name"], "breeding-research-intake-sheet-relay")
check("relay: nginx itself, not root", (relay["entrypoint"], relay.get("command"), relay["user"]),
      (["nginx", "-g", "daemon off;"], None, "101:101"))
check("relay: environment, dns, extra_hosts", (relay["environment"], relay.get("dns"), hosts(relay)),
      ({"TZ": "America/Chicago"}, None, []))
check("relay: its config, read-only, and no other mount", [(m[0], m[1].rsplit("/", 1)[1], m[2], m[3]) for m in mounts(relay)],
      [("bind", "intake-sheet-relay.conf", "/etc/nginx/nginx.conf", True)])
check("relay: the healthcheck asks loopback only", relay["healthcheck"]["test"],
      ["CMD-SHELL", "nc -w 3 127.0.0.1 8081 </dev/null | grep -qx ok"])

if base:
    want = base["services"]
    got = {k: v for k, v in services.items() if k != "dog-research"}
    check("the other services are the same set as origin/master's", sorted(got), sorted(want))
    check("the other services as origin/master's",
          [k for k in got if got[k] != want.get(k)], [])
    check("the networks and the volumes as origin/master's", (new["networks"], new["volumes"]), (base["networks"], base["volumes"]))
sys.exit(failed)
PY
if ! docker compose version >/dev/null 2>&1; then
  skip "compose.yml: no docker compose here to read it"
elif ! compose_json "$APP/compose.yml" > "$T/new.json"; then
  bad "compose.yml does not parse" "$(tail -n 3 "$T/compose.err")"
else
  ok "compose.yml parses"
  base=()
  if ! git -C "$REPO" show origin/master:d03/apps/breeding-research/compose.yml > "$T/base.yml" 2>/dev/null; then
    skip "the other services against origin/master: no origin/master here"
  elif grep -q '^  dog-research:$' "$T/base.yml"; then
    skip "the other services against origin/master: it has dog-research already"
  elif compose_json "$T/base.yml" > "$T/base.json"; then base=("$T/base.json")
  else bad "origin/master's compose.yml does not parse" "$(tail -n 3 "$T/compose.err")"; fi
  python3 "$T/compose_check.py" "$T/new.json" ${base[@]+"${base[@]}"} || fail=1
fi

# ---- intake-sheet-relay.conf
cat > "$T/conf_check.py" <<'PY'
import re, sys

text = re.sub(r"(?m)(^|\s)#.*$", "", open(sys.argv[1]).read())
failed = False


def check(name, got, want):
    global failed
    if got == want:
        print("ok   " + name)
    else:
        failed = True
        print(f"FAIL {name}: got {got!r}, want {want!r}")


def all_of(directive):
    return [" ".join(v.split()) for v in re.findall(rf"(?m)^\s*{directive}\s+([^;]*);", text)]


NAMES = ("oauth2.googleapis.com", "www.googleapis.com", "sheets.googleapis.com")
maps = {m[1]: m[2] for m in re.finditer(r"map \$ssl_preread_server_name (\$\w+) \{\n(.*?)\n    \}", text, re.S)}
target = dict(line.strip().rstrip(";").split(None, 1) for line in maps["$sheet_target"].splitlines() if line.strip())
check("relay config: three names, each to itself on 443; the default closes", target,
      {"default": '""', **{n: n + ":443" for n in NAMES}})
check("relay config: Google named nowhere else", sorted(set(re.findall(r"[\w.*-]*google[\w.-]*", text))), sorted(NAMES))
check("relay config: the only way on is that map", all_of("proxy_pass"), ["$sheet_target"])
check("relay config: ssl_preread on, nothing decrypts",
      (all_of("ssl_preread"), re.findall(r"ssl_certificate|proxy_ssl|listen[^;]*\bssl\b", text)), (["on"], []))
check("relay config: listens on 443 and, for the healthcheck, on loopback", all_of("listen"), ["443", "127.0.0.1:8081"])
check("relay config: stream only", re.findall(r"(?m)^(\w+) \{", text), ["events", "stream"])
check("relay config: no upstream block, no include, no module",
      re.findall(r"\b(?:upstream|include|load_module|pass)\s", text), [])
check("relay config: Docker's resolver, IPv4 only", all_of("resolver"), ["127.0.0.11 ipv6=off"])
check("relay config: timeouts", [all_of(d) for d in ("proxy_timeout", "proxy_connect_timeout", "preread_timeout")],
      [["10m"], ["10s"], ["10s"]])
check("relay config: the pid file on /tmp", all_of("pid"), ["/tmp/nginx.pid"])
check("relay config: the log holds time, name, status and bytes", all_of("log_format"),
      ["sheet '$time_iso8601 $sheet_asked $status $bytes_received $bytes_sent'"])
check("relay config: the logs", (all_of("access_log"), all_of("error_log")),
      (["/dev/stdout sheet", "off"], ["stderr crit"]))

lines = [line.strip().rstrip(";") for line in maps["$sheet_asked"].splitlines() if line.strip()]
asked = re.fullmatch(r'"~\*(\^\(\?<sheet_safe>.*\))"\s+\$sheet_safe', lines[1])
check("relay config: a name with no safe character is logged as -", lines[0].split(), ["default", '"-"'])
if asked:
    safe = re.compile(asked[1].replace("?<", "?P<"), re.I)
    cut = [m["sheet_safe"] if (m := safe.search(s)) else "-" for s in
           ("sheets.googleapis.com", "a.example\nforged 200", "x y", "", '"', "a" * 300)]
    check("relay config: the logged name is cut to safe characters", cut,
          ["sheets.googleapis.com", "a.example", "x", "-", "-", "a" * 100])
else:
    check("relay config: the logged name's pattern", lines[1:], "one pattern")
sys.exit(failed)
PY
python3 "$T/conf_check.py" "$CONF" || fail=1
if command -v nginx >/dev/null 2>&1; then
  if out="$(nginx -t -c "$CONF" 2>&1 </dev/null)"; then ok "nginx -t"; else bad "nginx -t" "$out"; fi
else skip "nginx -t: no nginx here"; fi

# ---- dsf-intake-firewall.sh
mkdir -p "$T/bin" "$T/chains"
stub() { { echo '#!/bin/bash'; cat; } > "$T/bin/$1"; chmod 755 "$T/bin/$1"; }
stub iptables <<'X'
[ "$1" = -w ] && shift 2
c="$T/chains/$2"
case "$1" in
  -S) [ -e "$c" ] || { echo "iptables: No chain/target/match by that name." >&2; exit 1; }; echo "-N $2"; cat "$c" ;;
  -N) [ ! -e "$c" ] && : > "$c" ;;
  -A) [ -e "$c" ] || exit 1; chain="$2"; shift 2; echo "-A $chain $*" >> "$c" ;;
  -D) sed "$3d" "$c" > "$c.new" && mv "$c.new" "$c" ;;
  -F) : > "$c" ;;
  -X) rm "$c" ;;
  *) echo "iptables stub: $*" >&2; exit 99 ;;
esac
X
stub iptables-restore <<'X'
case " $* " in *" --noflush "*) ;; *) echo "stub: iptables-restore without --noflush" >&2; exit 3 ;; esac
while IFS= read -r line; do
  case "$line" in
    :*) c="${line#:}"; : > "$T/chains/${c%% *}" ;;
    "-A "*) c="${line#-A }"; echo "$line" >> "$T/chains/${c%% *}" ;;
  esac
done
X
export T
fw()    { OUT="$(PATH="$T/bin:$PATH" bash "$APP/dsf-intake-firewall.sh" "$1" 2>&1 </dev/null)"; }
state() { (cd "$T/chains" && for c in *; do echo "== $c"; cat "$c"; done); }

WI="-A DOCKER-USER -p tcp -m conntrack --ctorigdstport 9987:9989 --ctdir ORIGINAL -j WI-METRICS"
EST="-A DSF-INTAKE -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
OLD="$(printf '%s\n' \
  "-A DSF-INTAKE -d 10.0.0.150/32 -i br-dsf-egress -p tcp -m tcp --dport 8790 -m conntrack --ctstate NEW -j RETURN" \
  "-A DSF-INTAKE -d 10.0.0.65/32 -i br-dsf-mail -p tcp -m tcp --dport 2587 -m conntrack --ctstate NEW -j RETURN")"
SHEET="$(printf -- '-A DSF-INTAKE -d %s -i br-dsf-sout -j DROP\n' \
  10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8
  echo "-A DSF-INTAKE -i br-dsf-sout -p tcp -m tcp --dport 443 -m conntrack --ctstate NEW -j RETURN")"
OLD_JUMPS="$(printf '%s\n' "-A DOCKER-USER -i br-dsf-egress -j DSF-INTAKE" "-A DOCKER-USER -o br-dsf-egress -j DSF-INTAKE" \
  "-A DOCKER-USER -i br-dsf-mail -j DSF-INTAKE" "-A DOCKER-USER -o br-dsf-mail -j DSF-INTAKE")"
SHEET_JUMPS="$(printf '%s\n' "-A DOCKER-USER -i br-dsf-sout -j DSF-INTAKE" "-A DOCKER-USER -o br-dsf-sout -j DSF-INTAKE")"

# d03 as Docker and metrics-firewall leave it.
printf '%s\n' "-A FORWARD -j DOCKER-USER" > "$T/chains/FORWARD"
echo "$WI" > "$T/chains/DOCKER-USER"
: > "$T/chains/INPUT"
BEFORE="$(state)"

if fw apply && [ "$(cat "$T/chains/DSF-INTAKE")" = "$(printf '%s\n' "$EST" "$OLD" "$SHEET" "-A DSF-INTAKE -j DROP")" ]; then
  ok "apply: the older two bridges' rules unchanged; then br-dsf-sout's private ranges dropped, new tcp/443 let on; the rest dropped"
else bad "apply: the chain" "$OUT | $(state)"; fi
if [ "$(cat "$T/chains/DOCKER-USER")" = "$(printf '%s\n' "$WI" "$OLD_JUMPS" "$SHEET_JUMPS")" ]; then
  ok "apply: WI-METRICS first, the older jumps unchanged, br-dsf-sout's two after them"
else bad "apply: the jumps" "$(state)"; fi
if [ "$(cat "$T/chains/INPUT")" = "-A INPUT -i br-dsf-+ -j DSF-INTAKE-HOST" ]; then
  ok "apply: INPUT's one jump covers every br-dsf- bridge"
else bad "apply: INPUT" "$(state)"; fi
if fw check && [ -z "$OUT" ]; then ok "check after apply: exit 0, silent"; else bad "check after apply" "$OUT"; fi
APPLIED="$(state)"
if fw apply && [ "$(state)" = "$APPLIED" ]; then ok "apply again: the same rules"; else bad "apply again" "$(state)"; fi

# What a new connection meets, first match first.
cat > "$T/verdict.py" <<'PY'
import ipaddress, sys

rules = [line.split() for line in open(sys.argv[1])]


def verdict(iface, dst, proto, port):
    for r in rules:
        opt = {r[i]: r[i + 1] for i in range(0, len(r) - 1) if r[i].startswith("-")}
        if "NEW" not in opt.get("--ctstate", "NEW") or opt.get("-i", iface) != iface or opt.get("-p", proto) != proto:
            continue
        if int(opt.get("--dport", port)) != port:
            continue
        if ipaddress.ip_address(dst) in ipaddress.ip_network(opt.get("-d", "0.0.0.0/0")):
            return opt["-j"]


S, E, M = "br-dsf-sout", "br-dsf-egress", "br-dsf-mail"
wrong = [(c, got) for *c, want in [
    (S, "142.250.1.95", "tcp", 443, "RETURN"), (S, "142.250.1.95", "tcp", 80, "DROP"),
    (S, "142.250.1.95", "udp", 443, "DROP"), (S, "8.8.8.8", "udp", 53, "DROP"),
    (S, "10.0.0.62", "tcp", 443, "DROP"), (S, "10.0.0.150", "tcp", 8790, "DROP"),
    (S, "10.0.0.65", "tcp", 2587, "DROP"), (S, "172.20.0.2", "tcp", 443, "DROP"),
    (S, "192.168.1.1", "tcp", 443, "DROP"), (S, "100.100.0.1", "tcp", 443, "DROP"),
    (S, "169.254.169.254", "tcp", 443, "DROP"), (S, "127.0.0.1", "tcp", 443, "DROP"),
    (E, "142.250.1.95", "tcp", 443, "DROP"), (M, "142.250.1.95", "tcp", 443, "DROP"),
    (E, "10.0.0.150", "tcp", 8790, "RETURN"), (M, "10.0.0.65", "tcp", 2587, "RETURN"),
] if (got := verdict(*c)) != want]
print(wrong or "")
sys.exit(bool(wrong))
PY
if out="$(python3 "$T/verdict.py" "$T/chains/DSF-INTAKE" 2>&1)"; then
  ok "verdicts: br-dsf-sout reaches public addresses on tcp/443 alone; the older two bridges reach what they did, no more"
else bad "verdicts" "$out"; fi

sed -i.bak '/-d 10\.0\.0\.0\/8 /d' "$T/chains/DSF-INTAKE"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "DSF-INTAKE is missing or not as it should be" && fw apply && [ "$(state)" = "$APPLIED" ]; then
  ok "check: a missing private range is an error; apply restores it"
else bad "a missing private range" "$OUT | $(state)"; fi
for way in -i -o; do
  sed -i.bak "/$way br-dsf-sout/d" "$T/chains/DOCKER-USER"; rm -f "$T/chains/"*.bak
  if ! fw check && has "$OUT" "$way br-dsf-sout" && fw apply && fw check; then
    ok "check: a missing $way br-dsf-sout jump is an error; apply puts it back"
  else bad "a missing $way jump" "$OUT | $(state)"; fi
done
if fw remove && [ "$(state)" = "$BEFORE" ]; then ok "remove: nothing of ours is left, WI-METRICS stays"
else bad "remove" "$OUT | $(state)"; fi

[ "$fail" = 0 ] && echo "all passed" || echo "FAILED"
exit "$fail"
