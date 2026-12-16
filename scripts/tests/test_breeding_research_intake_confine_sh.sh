#!/bin/bash
# The dog-info page's confinement (personal #2290), offline: d03/apps/breeding-research/dsf-intake-firewall.sh
# against a fake iptables that keeps each chain as a file (apply, check, remove; idempotent; the jumps
# appended once each, after workload-identity's WI-METRICS), and breeding-research.sh's intake-networks,
# intake-firewall, intake-move and intake-confinement-check against stubs of docker, sudo and systemctl.
# intake-confinement-check's Python probe also runs here, against fake sockets (no network is touched).
# Docker, iptables and the kernel are not here: the rules' text is as `iptables -S` prints them (README.md).
# Run: bash scripts/tests/test_breeding_research_intake_confine_sh.sh </dev/null
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1" "$T/chains" "$T/nets" "$T/enabled" \
  "$T/root/usr/local/sbin" "$T/root/etc/systemd/system"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/compose.yml" "$APP_SRC/breeding-research.sh" "$APP_SRC/dsf-intake-firewall.sh" \
  "$APP_SRC/dsf-intake-firewall.service" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"

stub() { { echo '#!/bin/bash'; cat; } > "$T/bin/$1"; chmod 755 "$T/bin/$1"; }

# A chain is a file of its rules, in $T/chains. Changes are logged.
stub iptables <<'X'
[ "$1" = -w ] && shift 2
c="$T/chains/$2"
case "$1" in
  -S) [ -e "$c" ] || { echo "iptables: No chain/target/match by that name." >&2; exit 1; }; echo "-N $2"; cat "$c" ;;
  -N) echo "iptables $*" >> "$STUB_LOG"; [ ! -e "$c" ] && : > "$c" ;;
  -A) echo "iptables $*" >> "$STUB_LOG"; [ -e "$c" ] || exit 1; chain="$2"; shift 2; echo "-A $chain $*" >> "$c" ;;
  -D) echo "iptables $*" >> "$STUB_LOG"; sed "$3d" "$c" > "$c.new" && mv "$c.new" "$c" ;;
  -F) echo "iptables $*" >> "$STUB_LOG"; : > "$c" ;;
  -X) echo "iptables $*" >> "$STUB_LOG"; rm "$c" ;;
  *) echo "iptables stub: $*" >&2; exit 99 ;;
esac
X
# Each declared chain is emptied, then filled; only with --noflush (without it every chain would go).
stub iptables-restore <<'X'
echo "iptables-restore $*" >> "$STUB_LOG"
case " $* " in *" --noflush "*) ;; *) echo "stub: iptables-restore without --noflush" >&2; exit 3 ;; esac
while IFS= read -r line; do
  case "$line" in
    :*) c="${line#:}"; : > "$T/chains/${c%% *}" ;;
    "-A "*) c="${line#-A }"; echo "$line" >> "$T/chains/${c%% *}" ;;
  esac
done
X
stub sudo <<'X'
echo "sudo $*" | sed "s#$T/root##g; s#$T##g" >> "$STUB_LOG"
exec "$@"
X
# start runs what the installed unit runs, under $T/root.
stub systemctl <<'X'
echo "systemctl $*" >> "$STUB_LOG"
unit=""; for a in "$@"; do case "$a" in *.service) unit="$a" ;; esac; done
case "$1" in
  is-enabled) [ -e "$T/enabled/$unit" ] ;;
  enable) touch "$T/enabled/$unit" ;;
  daemon-reload) ;;
  start) [ ! -e "$T/systemctl-fails" ] && bash -c "$T/root$(sed -n 's/^ExecStart=//p' "$T/root/etc/systemd/system/$unit")" ;;
  *) exit 99 ;;
esac
X
# Networks are files in $T/nets holding net_state's line. Containers: postgres (pgid), intake-backend
# (backendid, on $STUB_BACKEND_ID) and Caddy (its dsf-intake-edge address $STUB_CADDY_IP).
stub docker <<'X'
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
case "$*" in
  "network inspect "*) n="${*: -1}"; [ -e "$T/nets/$n" ] || { echo "Error: network $n not found" >&2; exit 1; }; cat "$T/nets/$n" ;;
  "network create "*)
    shift 2; drv=-; internal=false; br=-; sub=-; gw=-; rng=-
    while [ $# -gt 1 ]; do
      case "$1" in
        --driver) drv="$2"; shift 2 ;; --internal) internal=true; shift ;; --subnet) sub="$2"; shift 2 ;;
        --gateway) gw="$2"; shift 2 ;; --ip-range) rng="$2"; shift 2 ;;
        -o) case "$2" in com.docker.network.bridge.name=*) br="${2#*=}" ;; *) exit 98 ;; esac; shift 2 ;;
        *) echo "stub: network create $1" >&2; exit 98 ;;
      esac
    done
    echo "$drv $internal $br $sub $gw $rng" > "$T/nets/$1" ;;
  *" ps -q --status running postgres") [ -n "${STUB_NO_PG:-}" ] || echo pgid ;;
  "inspect -f "*" pgid") echo "POSTGRES_PASSWORD=stub" ;;
  *" ps -aq "*) ;;
  *" ps -q --status running intake-backend") [ -z "${STUB_BACKEND_ID:-}" ] || echo backendid ;;
  "inspect -f {{.Image}} backendid") echo "$STUB_BACKEND_ID" ;;
  "inspect -f "*" caddy-internal-d03") echo "${STUB_CADDY_IP:-}" ;;
  "image inspect -f {{.Id}} "*)
    [ -z "${STUB_NO_NAME:-}" ] && [ "$5" = "gitea.asyla.org/personal/breeding-research@${STUB_BACKEND_ID:-}" ] || exit 1
    echo "$STUB_BACKEND_ID" ;;
  *" up -d --no-deps --pull never postgres intake-backend intake-page")
    echo "UP image=$BREEDING_RESEARCH_IMAGE" >> "$STUB_LOG"; exit "${STUB_UP_RC:-0}" ;;
  "exec breeding-research-intake-page python -c "*)
    printf '%s' "$5" > "$T/probe.py"; printf '%b' "${STUB_PROBE_OUT:-}"; exit "${STUB_PROBE_RC:-0}" ;;
  *) echo "stub: unexpected docker $*" >&2; exit 99 ;;
esac
X

# fw COMMAND...: the firewall script itself (not installed), on the fake iptables.
fw() {
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" T="$T" STUB_LOG="$T/log" \
    bash "$APP_SRC/dsf-intake-firewall.sh" "$@" </dev/null 2>&1)"
  local rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
# run_br [NAME=VALUE ...] -- SWITCH ...: OUT is stdout, ERR stderr, LOG the stubs' calls; the exit code.
run_br() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" T="$T" STUB_LOG="$T/log" \
    BREEDING_RESEARCH_TEST_SYSROOT="$T/root" ${envs[@]+"${envs[@]}"} bash "$T/app/breeding-research.sh" "$@" \
    </dev/null 2>"$T/err")"
  rc=$?
  ERR="$(cat "$T/err")"
  LOG="$(cat "$T/log")"
  return "$rc"
}
state() { (cd "$T/chains" && for c in *; do echo "== $c"; cat "$c"; done); }

WI="-A DOCKER-USER -p tcp -m conntrack --ctorigdstport 9987:9989 --ctdir ORIGINAL -j WI-METRICS"
J_IN="-A DOCKER-USER -i br-dsf-egress -j DSF-INTAKE"
J_OUT="-A DOCKER-USER -o br-dsf-egress -j DSF-INTAKE"
J_HOST="-A INPUT -i br-dsf-+ -j DSF-INTAKE-HOST"
WANT_CHAIN="$(printf '%s\n' \
  "-A DSF-INTAKE -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN" \
  "-A DSF-INTAKE -d 10.0.0.150/32 -i br-dsf-egress -p tcp -m tcp --dport 8790 -m conntrack --ctstate NEW -j RETURN" \
  "-A DSF-INTAKE -j DROP")"
WANT_HOST="$(printf '%s\n' "-A DSF-INTAKE-HOST -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN" "-A DSF-INTAKE-HOST -j DROP")"
docker_up() {   # d03 as Docker and metrics-firewall leave it
  rm -f "$T/chains/"*
  printf '%s\n' "-A FORWARD -j DOCKER-USER" "-A FORWARD -j DOCKER-FORWARD" > "$T/chains/FORWARD"
  echo "$WI" > "$T/chains/DOCKER-USER"
  : > "$T/chains/INPUT"
}

# ---- dsf-intake-firewall.sh
docker_up
if ! fw check && has "$OUT" "the chain DSF-INTAKE is missing" && [ -z "$LOG" ]; then ok "check before apply: exit 1, says what is missing, changes nothing"
else bad "check before apply" "$OUT | $LOG"; fi

if fw apply && [ "$(cat "$T/chains/DSF-INTAKE")" = "$WANT_CHAIN" ] && [ "$(cat "$T/chains/DSF-INTAKE-HOST")" = "$WANT_HOST" ] \
    && [ "$(cat "$T/chains/DOCKER-USER")" = "$(printf '%s\n' "$WI" "$J_IN" "$J_OUT")" ] \
    && [ "$(cat "$T/chains/INPUT")" = "$J_HOST" ] && has "$LOG" "iptables-restore -w 10 --noflush"; then
  ok "apply: both chains as the plan's, jumps appended after WI-METRICS (still first), INPUT's jump"
else bad "apply" "$OUT | $(state)"; fi
if fw check && [ -z "$OUT" ]; then ok "check after apply: exit 0, silent"; else bad "check after apply" "$OUT"; fi
APPLIED="$(state)"

if fw apply && [ "$(state)" = "$APPLIED" ] && ! has "$LOG" "iptables -A" && ! has "$LOG" "iptables -D" && ! has "$LOG" "iptables -N"; then
  ok "apply again: the same rules, no jump added or deleted (idempotent)"
else bad "apply again" "$LOG | $(state)"; fi

echo "$J_IN" >> "$T/chains/DOCKER-USER"; echo "$J_HOST" >> "$T/chains/INPUT"
if ! fw check && has "$OUT" "exactly once"; then ok "check: a jump twice is an error"; else bad "check a doubled jump" "$OUT"; fi
if fw apply && [ "$(state)" = "$APPLIED" ] && fw check; then ok "apply: a doubled jump is taken out, the first one kept"
else bad "apply a doubled jump" "$(state)"; fi

sed -i.bak '/-o br-dsf-egress/d' "$T/chains/DOCKER-USER"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "-o br-dsf-egress" && fw apply && [ "$(state)" = "$APPLIED" ]; then ok "a missing jump: check says it, apply puts it back"
else bad "a missing jump" "$OUT | $(state)"; fi

echo "-A DSF-INTAKE -j ACCEPT" >> "$T/chains/DSF-INTAKE"
if ! fw check && has "$OUT" "DSF-INTAKE is missing or not as it should be" && fw apply && [ "$(state)" = "$APPLIED" ]; then
  ok "a changed chain: check says it, apply restores it"
else bad "a changed chain" "$OUT | $(state)"; fi

# A boot: the unit runs before Docker, which has made neither DOCKER-USER nor FORWARD's jump yet.
rm -f "$T/chains/"*; : > "$T/chains/INPUT"; : > "$T/chains/FORWARD"
if fw apply && [ "$(cat "$T/chains/DOCKER-USER")" = "$(printf '%s\n' "$J_IN" "$J_OUT")" ] && ! fw check \
    && has "$OUT" "FORWARD does not go through DOCKER-USER"; then
  ok "before Docker: apply makes DOCKER-USER with the jumps; check wants FORWARD through DOCKER-USER"
else bad "before Docker" "$OUT | $(state)"; fi

docker_up; fw apply
if fw remove && [ ! -e "$T/chains/DSF-INTAKE" ] && [ ! -e "$T/chains/DSF-INTAKE-HOST" ] \
    && [ "$(cat "$T/chains/DOCKER-USER")" = "$WI" ] && [ ! -s "$T/chains/INPUT" ] && fw remove; then
  ok "remove: takes out its chains and jumps, leaves WI-METRICS; again: nothing to do"
else bad "remove" "$OUT | $(state)"; fi

refused=0
for args in "" "apply extra" "check 10.0.0.1" "flush"; do
  # shellcheck disable=SC2086
  fw $args; rc=$?
  if [ "$rc" != 2 ] || [ -n "$LOG" ] || ! has "$OUT" "usage: dsf-intake-firewall.sh apply | check | remove"; then refused=1; echo "  not refused: '$args'"; fi
done
if [ "$refused" = 0 ]; then ok "the firewall script takes apply, check or remove alone (exit 2 otherwise)"; else bad "firewall arguments"; fi

# ---- intake-firewall (installs the script and its unit)
docker_up
if run_br -- intake-firewall && has "$LOG" "sudo install -m 0755" && has "$LOG" "systemctl enable dsf-intake-firewall.service" \
    && has "$LOG" "systemctl start dsf-intake-firewall.service" && [ "$(state)" = "$APPLIED" ] \
    && cmp -s "$APP_SRC/dsf-intake-firewall.sh" "$T/root/usr/local/sbin/dsf-intake-firewall" \
    && cmp -s "$APP_SRC/dsf-intake-firewall.service" "$T/root/etc/systemd/system/dsf-intake-firewall.service" \
    && has "$OUT" "installed, enabled, and its rules are in place"; then
  ok "intake-firewall: installs the script and unit, enables and starts it; the rules are in"
else bad "intake-firewall" "$OUT | $ERR | $LOG"; fi

if run_br -- intake-firewall && ! has "$LOG" "install" && ! has "$LOG" "systemctl start" && ! has "$LOG" "iptables -A" \
    && has "$LOG" "sudo /usr/local/sbin/dsf-intake-firewall check" && has "$OUT" "is installed, enabled and its rules are in place"; then
  ok "intake-firewall again: the check passes, nothing installed or started"
else bad "intake-firewall again" "$OUT | $ERR | $LOG"; fi

echo "# old" >> "$T/root/usr/local/sbin/dsf-intake-firewall"
if run_br -- intake-firewall && has "$OUT" "dsf-intake-firewall is missing or old" && has "$LOG" "sudo install -m 0755" \
    && cmp -s "$APP_SRC/dsf-intake-firewall.sh" "$T/root/usr/local/sbin/dsf-intake-firewall"; then
  ok "intake-firewall: an old copy is replaced"
else bad "intake-firewall replaces an old copy" "$OUT | $ERR"; fi

rm -f "$T/chains/DSF-INTAKE"; touch "$T/systemctl-fails"
if run_br -- intake-firewall; then bad "intake-firewall: a unit that fails is an error"
elif has "$ERR" "[ERROR] intake-firewall: dsf-intake-firewall cannot be installed"; then ok "intake-firewall: the unit fails to start, exit 1"
else bad "intake-firewall: a unit that fails" "$OUT | $ERR"; fi
rm -f "$T/systemctl-fails"; run_br -- intake-firewall >/dev/null

# ---- intake-networks
net_line() { cat "$T/nets/$1"; }
if run_br -- intake-networks && [ "$(grep -c 'docker network create' <<< "$LOG")" = 4 ] \
    && [ "$(net_line dsf-intake-edge)" = "bridge true br-dsf-edge 10.213.3.0/29 10.213.3.1 10.213.3.4/30" ] \
    && [ "$(net_line dsf-intake-backend)" = "bridge true br-dsf-back 10.213.3.8/29 10.213.3.9 10.213.3.12/30" ] \
    && [ "$(net_line dsf-intake-db)" = "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" ] \
    && [ "$(net_line dsf-intake-egress)" = "bridge false br-dsf-egress 10.213.3.24/29 10.213.3.25 10.213.3.28/30" ] \
    && has "$LOG" "docker network create --driver bridge --internal --subnet 10.213.3.0/29 --gateway 10.213.3.1 --ip-range 10.213.3.4/30 -o com.docker.network.bridge.name=br-dsf-edge dsf-intake-edge" \
    && has "$LOG" "docker network create --driver bridge --subnet 10.213.3.24/29 --gateway 10.213.3.25 --ip-range 10.213.3.28/30 -o com.docker.network.bridge.name=br-dsf-egress dsf-intake-egress"; then
  ok "intake-networks: makes the four networks, as the plan's table; only egress is not internal"
else bad "intake-networks makes them" "$OUT | $ERR | $LOG"; fi
NETS_OK="$(cd "$T/nets" && cat ./*)"

if run_br -- intake-networks && ! has "$LOG" "network create" && [ "$(grep -c '\[INFO\] network dsf-intake-' <<< "$OUT")" = 4 ]; then
  ok "intake-networks again: four equal networks accepted, nothing made"
else bad "intake-networks again" "$OUT | $ERR | $LOG"; fi

echo "bridge false br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" > "$T/nets/dsf-intake-db"
if run_br -- intake-networks; then bad "a different network is refused"
elif has "$ERR" "network dsf-intake-db is \"bridge false br-dsf-db" && has "$ERR" "not changing it" \
    && ! has "$LOG" "network create" && ! has "$LOG" "network rm"; then
  ok "intake-networks refuses a network with other settings (internal false), changes nothing"
else bad "a different network is refused" "$OUT | $ERR | $LOG"; fi
echo "bridge true br-other 10.213.3.16/29 10.213.3.17 10.213.3.20/30" > "$T/nets/dsf-intake-db"
if ! run_br -- intake-networks && has "$ERR" "network dsf-intake-db is \"bridge true br-other"; then
  ok "intake-networks refuses a network with another bridge name"
else bad "another bridge name is refused" "$ERR"; fi
echo "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" > "$T/nets/dsf-intake-db"

run_br -- intake-networks extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-networks stands alone"; then ok "intake-networks stands alone (exit 2, nothing run)"
else bad "intake-networks stands alone" "rc=$rc $ERR"; fi

# ---- intake-move
ID="sha256:$(printf '5%.0s' $(seq 64))"
MOVE=(STUB_BACKEND_ID="$ID" STUB_CADDY_IP=10.213.3.2)
UP_IMAGE="UP image=gitea.asyla.org/personal/breeding-research@$ID"
no_up() { ! has "$LOG" " up "; }
if run_br "${MOVE[@]}" -- intake-move && has "$LOG" "$UP_IMAGE" && [ "$(grep -c '^UP ' <<< "$LOG")" = 1 ] \
    && has "$LOG" "docker compose -f compose.yml up -d --no-deps --pull never postgres intake-backend intake-page" \
    && ! grep '^UP ' <<< "$LOG" | grep -q latest && has "$LOG" "sudo /usr/local/sbin/dsf-intake-firewall check"; then
  ok "intake-move: postgres, intake-backend and intake-page, --no-deps --pull never, on the running backend's image id"
else bad "intake-move" "$OUT | $ERR | $LOG"; fi
# The order: pg_password, networks, Caddy, firewall, the backend's image, compose.
order="$(grep -nE 'ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|inspect -f \{\{.Image\}\}|^UP ' <<< "$LOG" \
  | sed -E 's/^([0-9]+):.*(ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|\{\{.Image\}\}|UP ).*/\2/' | uniq | tr '\n' '|')"
if [ "$order" = "ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|{{.Image}}|UP |" ]; then
  ok "intake-move runs pg_password, networks, Caddy, firewall, image, compose in that order"
else bad "intake-move order" "$order"; fi
if ! grep 'caddy-internal-d03' <<< "$LOG" | grep -q Config && grep 'caddy-internal-d03' <<< "$LOG" | grep -q NetworkSettings.Networks; then
  ok "intake-move reads only Caddy's NetworkSettings.Networks, never its Config"
else bad "intake-move reads Caddy's Config" "$LOG"; fi

for ip in "" 172.18.0.8 10.213.3.3; do
  if run_br STUB_BACKEND_ID="$ID" STUB_CADDY_IP="$ip" -- intake-move; then bad "intake-move without Caddy at .2 ($ip)"
  elif has "$ERR" "caddy-internal-d03 is not on dsf-intake-edge at 10.213.3.2" && no_up && ! has "$LOG" "firewall check"; then
    ok "intake-move refuses with Caddy ${ip:-not} on the edge${ip:+ (at $ip)}, before the firewall; nothing moved"
  else bad "intake-move without Caddy ($ip)" "$ERR | $LOG"; fi
done

mv "$T/chains/DSF-INTAKE" "$T/chains/.saved"
if run_br "${MOVE[@]}" -- intake-move; then bad "intake-move without the firewall"
elif has "$ERR" "the dsf-intake firewall does not check clean" && no_up && ! has "$LOG" "{{.Image}}"; then
  ok "intake-move refuses when the firewall does not check clean; nothing moved"
else bad "intake-move without the firewall" "$ERR | $LOG"; fi
mv "$T/chains/.saved" "$T/chains/DSF-INTAKE"
rm -f "$T/root/usr/local/sbin/dsf-intake-firewall"
if ! run_br "${MOVE[@]}" -- intake-move && has "$ERR" "does not check clean" && no_up; then ok "intake-move refuses when the firewall is not installed"
else bad "intake-move without the installed firewall" "$ERR | $LOG"; fi
run_br -- intake-firewall >/dev/null

if run_br STUB_CADDY_IP=10.213.3.2 -- intake-move; then bad "intake-move without a running backend"
elif has "$ERR" "no running intake-backend" && has "$ERR" "never takes :latest" && no_up; then
  ok "intake-move refuses without a running backend (never :latest); nothing moved"
else bad "intake-move without a running backend" "$ERR | $LOG"; fi

if run_br "${MOVE[@]}" STUB_NO_NAME=1 -- intake-move; then bad "intake-move without the digest name here"
elif has "$ERR" "no image gitea.asyla.org/personal/breeding-research@$ID on this host" && no_up; then
  ok "intake-move refuses when the running image has no registry digest name here; nothing moved"
else bad "intake-move without the digest name here" "$ERR | $LOG"; fi

if run_br "${MOVE[@]}" STUB_NO_PG=1 -- intake-move; then bad "intake-move without a password"
elif has "$ERR" "BREEDING_RESEARCH_PG_PASSWORD" && ! has "$LOG" "network" && no_up; then
  ok "intake-move: pg_password first; without it nothing else runs"
else bad "intake-move without a password" "$ERR | $LOG"; fi

if run_br "${MOVE[@]}" STUB_UP_RC=1 -- intake-move; then bad "a failed compose up is an error"
else ok "intake-move: compose up fails, exit 1"; fi

# ---- intake-confinement-check
PASSES=""; for i in $(seq 12); do PASSES="${PASSES}PASS probe $i (connected)\n"; done
if run_br STUB_PROBE_OUT="${PASSES}a body line that is not a probe's\n" -- intake-confinement-check \
    && [ "$(grep -c '^PASS ' <<< "$OUT")" = 12 ] && ! has "$OUT" "a body line" \
    && has "$OUT" "[INFO] intake-confinement-check: all 12 probes passed" \
    && has "$LOG" "docker exec breeding-research-intake-page python -c" && ! has "$LOG" "exec -i"; then
  ok "intake-confinement-check: 12 PASS lines, exit 0; only probe lines printed; docker exec without -i"
else bad "intake-confinement-check" "$OUT | $ERR | $LOG"; fi

if run_br STUB_PROBE_OUT="${PASSES}FAIL blocked: TCP 1.1.1.1:443 (connected)\n" STUB_PROBE_RC=1 -- intake-confinement-check; then
  bad "a FAIL is an error"
elif has "$OUT" "FAIL blocked: TCP 1.1.1.1:443" && has "$ERR" "12 of 12 probes passed (exit 1)"; then ok "intake-confinement-check: a FAIL line, exit 1"
else bad "a FAIL is an error" "$OUT | $ERR"; fi

if ! run_br STUB_PROBE_OUT="PASS only one (connected)\n" -- intake-confinement-check && has "$ERR" "1 of 12 probes passed"; then
  ok "intake-confinement-check: fewer PASS lines than probes, exit 1"
else bad "too few probes is an error" "$OUT | $ERR"; fi

run_br -- intake-confinement-check extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-confinement-check stands alone"; then ok "intake-confinement-check stands alone (exit 2)"
else bad "intake-confinement-check stands alone" "rc=$rc $ERR"; fi

# The probe itself, against fake sockets: "confined" is the world after the move, "open" today's.
run_br STUB_PROBE_OUT="" -- intake-confinement-check >/dev/null
cat > "$T/harness.py" <<'PY'
import socket, ssl, sys, time, urllib.request
world = sys.argv[2]
REACH = {("10.0.0.150", 8790), ("10.213.3.2", 443)}

class Sock:
    def close(self): pass

def create_connection(addr, timeout=None):
    host, port = addr
    if world == "open" or addr in REACH:
        return Sock()
    if not host[0].isdigit():
        time.sleep(4) if host == "breeding-research" else None
        raise socket.gaierror(-3, "Temporary failure in name resolution")
    raise TimeoutError("timed out")

def getaddrinfo(name, port, *a, **k):
    if world == "open":
        return [(2, 1, 6, "", ("93.184.215.14", port))]
    raise socket.gaierror(-3, "Temporary failure in name resolution")

class Response:
    status = 200
    def __enter__(self): return self
    def __exit__(self, *a): return False

class TLS:
    def __init__(self, name): self.name = name
    def sendall(self, data): self.sent = data
    def recv(self, n):
        if world == "open":
            return b"HTTP/1.1 200 OK\r\n"
        if self.name == "grafana.asyla.org":
            return b""
        if self.name == "vault.asyla.org":
            return b"HTTP/1.1 403 Forbidden\r\n"
        raise ConnectionResetError(104, "reset")
    def close(self): pass

class Context:
    def wrap_socket(self, raw, server_hostname=None): return TLS(server_hostname)

socket.create_connection = create_connection
socket.getaddrinfo = getaddrinfo
urllib.request.urlopen = lambda url, timeout=None: Response()
ssl.create_default_context = lambda: Context()
exec(compile(open(sys.argv[1]).read(), "probe", "exec"))
PY
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/probe.py" confined </dev/null 2>&1)"; rc=$?
if [ "$rc" = 0 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 12 ] && ! has "$PROBE_OUT" "FAIL" \
    && has "$PROBE_OUT" "PASS blocked: TCP breeding-research:8080 (the main app) (timeout)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host grafana.asyla.org GET / (aborted)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host vault.asyla.org GET /v1/sys/health (HTTP 403)"; then
  ok "the probe, confined: 12 PASS lines (a lookup that hangs past 3 s counts as blocked), exit 0"
else bad "the probe, confined" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/probe.py" open </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 3 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 9 ] \
    && has "$PROBE_OUT" "FAIL refused by Caddy: Host dex.asyla.org GET /dex/.well-known/openid-configuration (HTTP 200)"; then
  ok "the probe, open: 9 FAIL lines (each blocked or refused probe), exit 1"
else bad "the probe, open" "rc=$rc $PROBE_OUT"; fi

# ---- up and intake-up make the networks before compose; with one refused, compose never runs
rm -f "$T/nets/"*
if run_br BREEDING_RESEARCH_PG_PASSWORD=stub STUB_BACKEND_ID="$ID" -- intake-networks >/dev/null \
    && [ "$(cd "$T/nets" && cat ./*)" = "$NETS_OK" ]; then ok "the networks again from nothing"; else bad "the networks again"; fi
body="$(sed -n '/^do_up() {/,/^}/p' "$APP_SRC/breeding-research.sh")"
if has "$body" "ensure_intake_networks || return" \
    && [ "$(grep -n 'ensure_intake_networks' <<< "$body" | cut -d: -f1)" -lt "$(grep -n 'load_dumps ||' <<< "$body" | cut -d: -f1)" ]; then
  ok "up ensures the networks before load_dumps and compose up"
else bad "up ensures the networks first"; fi
body="$(sed -n '/^do_intake_up() {/,/^}/p' "$APP_SRC/breeding-research.sh")"
if [ "$(grep -n 'ensure_intake_networks' <<< "$body" | cut -d: -f1)" -lt "$(grep -n 'run_compose up' <<< "$body" | cut -d: -f1)" ]; then
  ok "intake-up ensures the networks before compose up"
else bad "intake-up ensures the networks first"; fi

exit "$fail"
