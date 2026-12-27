#!/bin/bash
# The dog-info page's confinement (personal #2290), offline: d03/apps/breeding-research/dsf-intake-firewall.sh
# against a fake iptables that keeps each chain as a file (apply, check, remove; idempotent; the jumps
# appended once each, after workload-identity's WI-METRICS), and breeding-research.sh's intake-networks,
# intake-firewall, intake-move, intake-up, images (their digest pins; the zero placeholder refused) and
# intake-confinement-check against stubs of docker, sudo and systemctl.
# intake-confinement-check's Python probes (page and backend) also run here, against fake sockets (no
# network is touched). compose.yml's mail route (#2290 phase C) and theOrg's v2 root beside it are checked
# as text and against d06 communications' copy and pinned fingerprint.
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
  # $T/n-race: another unit makes the chain just before this -N, with that file's rules (asyla #2505).
  -N) echo "iptables $*" >> "$STUB_LOG"
    [ ! -e "$T/n-fails" ] || exit 1
    [ ! -e "$T/n-race" ] || { cp "$T/n-race" "$c"; echo "iptables: Chain already exists." >&2; exit 1; }
    [ ! -e "$c" ] && : > "$c" ;;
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
# Networks are files in $T/nets holding net_state's line. Containers: postgres (pgid) and Caddy (its
# dsf-intake-edge address $STUB_CADDY_IP). `compose config --format json SERVICE` gives the image line of
# SERVICE in $T/app/compose.yml (the real file, or pin_compose's copy of it); `image inspect -f {{.Id}} REF`
# gives REF's digest as its id (Docker 29), unless REF is in $STUB_NO_NAME (not pulled here). `config
# --images` lists compose.yml's image lines. The two probes are docker exec in intake-page and intake-backend.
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
  "inspect -f "*" caddy-internal-d03") echo "${STUB_CADDY_IP:-}" ;;
  "compose "*" config --format json intake-backend" | "compose "*" config --format json intake-page")
    s="${*: -1}"
    img="$(awk -v s="  $s:" '$0 == s { f = 1; next } f && /^  [a-z]/ { f = 0 } f && /^    image:/ { print $2; exit }' "$T/app/compose.yml")"
    printf '{"services": {"%s": {"image": "%s"}}}\n' "$s" "$img" ;;
  "compose "*" config --images") awk '/^    image:/ { print $2 }' "$T/app/compose.yml" ;;
  "image inspect -f {{.Id}} "*)
    case " ${STUB_NO_NAME:-} " in *" $5 "*) exit 1 ;; esac
    [[ "$5" =~ @(sha256:[0-9a-f]{64})$ ]] || exit 1
    echo "${BASH_REMATCH[1]}" ;;
  "image inspect "*) ;;
  *" up -d --no-deps --pull never postgres intake-backend intake-page")
    echo "UP" >> "$STUB_LOG"; exit "${STUB_UP_RC:-0}" ;;
  *" up -d --no-deps --pull never intake-backend intake-page") echo "UP" >> "$STUB_LOG" ;;
  "pull -q "*) ;;
  "exec breeding-research-intake-page python -c "*)
    printf '%s' "$5" > "$T/probe.py"; printf '%b' "${STUB_PROBE_OUT:-}"; exit "${STUB_PROBE_RC:-0}" ;;
  "exec breeding-research-intake-backend python -c "*)
    printf '%s' "$5" > "$T/backend_probe.py"; printf '%b' "${STUB_BPROBE_OUT:-}"; exit "${STUB_BPROBE_RC:-0}" ;;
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
J_MAIL_IN="-A DOCKER-USER -i br-dsf-mail -j DSF-INTAKE"
J_MAIL_OUT="-A DOCKER-USER -o br-dsf-mail -j DSF-INTAKE"
J_HOST="-A INPUT -i br-dsf-+ -j DSF-INTAKE-HOST"
RELAY_RULE="-A DSF-INTAKE -d 10.0.0.65/32 -i br-dsf-mail -p tcp -m tcp --dport 2587 -m conntrack --ctstate NEW -j RETURN"
WANT_CHAIN="$(printf '%s\n' \
  "-A DSF-INTAKE -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN" \
  "-A DSF-INTAKE -d 10.0.0.150/32 -i br-dsf-egress -p tcp -m tcp --dport 8790 -m conntrack --ctstate NEW -j RETURN" \
  "$RELAY_RULE" \
  "-A DSF-INTAKE -d 10.0.0.0/8 -i br-dsf-sout -j DROP" "-A DSF-INTAKE -d 172.16.0.0/12 -i br-dsf-sout -j DROP" \
  "-A DSF-INTAKE -d 192.168.0.0/16 -i br-dsf-sout -j DROP" "-A DSF-INTAKE -d 100.64.0.0/10 -i br-dsf-sout -j DROP" \
  "-A DSF-INTAKE -d 169.254.0.0/16 -i br-dsf-sout -j DROP" "-A DSF-INTAKE -d 127.0.0.0/8 -i br-dsf-sout -j DROP" \
  "-A DSF-INTAKE -i br-dsf-sout -p tcp -m tcp --dport 443 -m conntrack --ctstate NEW -j RETURN" \
  "-A DSF-INTAKE -j DROP")"
JUMPS="$(printf '%s\n' "$J_IN" "$J_OUT" "$J_MAIL_IN" "$J_MAIL_OUT" \
  "-A DOCKER-USER -i br-dsf-sout -j DSF-INTAKE" "-A DOCKER-USER -o br-dsf-sout -j DSF-INTAKE")"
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
    && [ "$(cat "$T/chains/DOCKER-USER")" = "$(printf '%s\n' "$WI" "$JUMPS")" ] \
    && [ "$(cat "$T/chains/INPUT")" = "$J_HOST" ] && has "$LOG" "iptables-restore -w 10 --noflush"; then
  ok "apply: both chains as the plan's, the egress and mail jumps appended after WI-METRICS (still first), INPUT's jump"
else bad "apply" "$OUT | $(state)"; fi
if fw check && [ -z "$OUT" ]; then ok "check after apply: exit 0, silent"; else bad "check after apply" "$OUT"; fi
APPLIED="$(state)"

# The mail network (#2290 phase C): br-dsf-mail has one way through, a new TCP connection to the relay's
# 2587, before the DROP; nothing else names it or the relay (no other port of 10.0.0.65, no UDP, no ICMP:
# the DROP takes them), and the page's bridge has no rule to the relay. Both directions jump to the chain,
# and INPUT's br-dsf-+ covers br-dsf-mail.
chain="$(cat "$T/chains/DSF-INTAKE")"
if [ "$(grep -c -e 'br-dsf-mail' <<< "$chain")" = 1 ] && [ "$(grep -c -e '10\.0\.0\.65' <<< "$chain")" = 1 ] \
    && [ "$(grep -n -xF -e "$RELAY_RULE" <<< "$chain" | cut -d: -f1)" -lt "$(grep -n -xF -e '-A DSF-INTAKE -j DROP' <<< "$chain" | cut -d: -f1)" ] \
    && [ "$(tail -n 1 <<< "$chain")" = "-A DSF-INTAKE -j DROP" ] && ! grep -q -e '-j ACCEPT' <<< "$chain" \
    && ! grep -q -e '-i br-dsf-egress.*10\.0\.0\.65\|10\.0\.0\.65.*-i br-dsf-egress' <<< "$chain" \
    && [ "$(grep -cxF -e "$J_MAIL_IN" "$T/chains/DOCKER-USER")" = 1 ] && [ "$(grep -cxF -e "$J_MAIL_OUT" "$T/chains/DOCKER-USER")" = 1 ] \
    && in_prefix="${J_HOST#*-i }" && in_prefix="${in_prefix%%+ *}" && [[ br-dsf-mail == "$in_prefix"* ]] \
    && [ "$(cat "$T/chains/INPUT")" = "$J_HOST" ]; then
  ok "mail: br-dsf-mail reaches only 10.0.0.65 tcp/2587 (NEW), the rest dropped; the page's bridge has no relay rule"
else bad "the mail rules" "$(state)"; fi
# apply appends a missing jump, so one taken from the middle comes back last: the same rules, in another
# order (the jumps' order among themselves does not matter). same_rules compares without the order;
# jumps_in_order puts DOCKER-USER back as apply first made it, for the checks after.
same_rules() { [ "$(state | sort)" = "$(sort <<< "$APPLIED")" ]; }
jumps_in_order() { printf '%s\n' "$WI" "$JUMPS" > "$T/chains/DOCKER-USER"; }
sed -i.bak '/-i br-dsf-mail -j DSF-INTAKE/d' "$T/chains/DOCKER-USER"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "-i br-dsf-mail" && fw apply && same_rules && fw check && [ -z "$OUT" ]; then
  ok "check: a missing mail jump is an error; apply puts it back"
else bad "a missing mail jump" "$OUT | $(state)"; fi
jumps_in_order
sed -i.bak "s#--dport 2587#--dport 25#" "$T/chains/DSF-INTAKE"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "DSF-INTAKE is missing or not as it should be" && fw apply && [ "$(state)" = "$APPLIED" ]; then
  ok "check: the relay rule on another port is an error; apply restores it"
else bad "a changed relay rule" "$OUT | $(state)"; fi

if fw apply && [ "$(state)" = "$APPLIED" ] && ! has "$LOG" "iptables -A" && ! has "$LOG" "iptables -D" && ! has "$LOG" "iptables -N"; then
  ok "apply again: the same rules, no jump added or deleted (idempotent)"
else bad "apply again" "$LOG | $(state)"; fi

echo "$J_IN" >> "$T/chains/DOCKER-USER"; echo "$J_HOST" >> "$T/chains/INPUT"
if ! fw check && has "$OUT" "exactly once"; then ok "check: a jump twice is an error"; else bad "check a doubled jump" "$OUT"; fi
if fw apply && [ "$(state)" = "$APPLIED" ] && fw check; then ok "apply: a doubled jump is taken out, the first one kept"
else bad "apply a doubled jump" "$(state)"; fi

sed -i.bak '/-o br-dsf-egress/d' "$T/chains/DOCKER-USER"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "-o br-dsf-egress" && fw apply && same_rules && fw check && [ -z "$OUT" ]; then ok "a missing jump: check says it, apply puts it back"
else bad "a missing jump" "$OUT | $(state)"; fi
jumps_in_order
# The Sheets job (asyla #2472): its relay's bridge has its own jumps, and INPUT's covers the job's bridges.
sed -i.bak '/-i br-dsf-sout -j DSF-INTAKE$/d' "$T/chains/DOCKER-USER"; rm -f "$T/chains/"*.bak
if ! fw check && has "$OUT" "-i br-dsf-sout" && fw apply && same_rules; then ok "check: the Sheets relay's missing jump is an error; apply puts it back"
else bad "the Sheets relay's missing jump" "$OUT | $(state)"; fi
jumps_in_order
: > "$T/chains/INPUT"
if ! fw check && has "$OUT" "INPUT does not have the rule" && fw apply && [ "$(state)" = "$APPLIED" ]; then ok "check: INPUT's missing jump (d03 itself, every br-dsf-* bridge) is an error; apply puts it back"
else bad "INPUT's missing jump" "$OUT | $(state)"; fi

echo "-A DSF-INTAKE -j ACCEPT" >> "$T/chains/DSF-INTAKE"
if ! fw check && has "$OUT" "DSF-INTAKE is missing or not as it should be" && fw apply && [ "$(state)" = "$APPLIED" ]; then
  ok "a changed chain: check says it, apply restores it"
else bad "a changed chain" "$OUT | $(state)"; fi

# A boot: the unit runs before Docker, which has made neither DOCKER-USER nor FORWARD's jump yet.
rm -f "$T/chains/"*; : > "$T/chains/INPUT"; : > "$T/chains/FORWARD"
if fw apply && [ "$(cat "$T/chains/DOCKER-USER")" = "$JUMPS" ] && ! fw check \
    && has "$OUT" "FORWARD does not go through DOCKER-USER"; then
  ok "before Docker: apply makes DOCKER-USER with the jumps; check wants FORWARD through DOCKER-USER"
else bad "before Docker" "$OUT | $(state)"; fi

# The boot of 2026-12-23 (asyla #2505): metrics-firewall makes DOCKER-USER between our look and our -N.
boot() { rm -f "$T/chains/"*; : > "$T/chains/INPUT"; : > "$T/chains/FORWARD"; }
boot; echo "$WI" > "$T/n-race"
if fw apply && has "$LOG" "iptables -N DOCKER-USER" && [ "$(cat "$T/chains/DOCKER-USER")" = "$(printf '%s\n' "$WI" "$JUMPS")" ] \
    && [ "$(cat "$T/chains/DSF-INTAKE")" = "$WANT_CHAIN" ] && [ "$(cat "$T/chains/INPUT")" = "$J_HOST" ]; then
  ok "before Docker, DOCKER-USER made by another unit in between: apply goes on, every rule is in, WI-METRICS first"
else bad "the race for DOCKER-USER" "$OUT | $(state)"; fi
rm -f "$T/n-race"; boot; touch "$T/n-fails"
if ! fw apply && [ ! -e "$T/chains/DSF-INTAKE" ]; then ok "apply: DOCKER-USER cannot be made at all, exit 1"
else bad "DOCKER-USER cannot be made" "$OUT | $(state)"; fi
rm -f "$T/n-fails"
unit="$(cat "$APP_SRC/dsf-intake-firewall.service")"
wi_unit="$(sed -n 's/^FIREWALL_NAME=//p' "$REPO/d03/apps/workload-identity-agent/lib.sh").service"
if grep -qxF "Before=docker.service" <<< "$unit" && grep -qxF "After=$wi_unit" <<< "$unit" \
    && ! grep -qE '^(Requires|BindsTo|Requisite)=' <<< "$unit"; then
  ok "the unit starts after $wi_unit and before Docker, and does not depend on it"
else bad "the unit's order" "$unit"; fi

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
if run_br -- intake-networks && [ "$(grep -c 'docker network create' <<< "$LOG")" = 11 ] \
    && [ "$(net_line dsf-sheet-vault)" = "bridge true br-dsf-svault 10.213.3.56/29 10.213.3.57 10.213.3.60/30" ] \
    && [ "$(net_line dsf-sheet-db)" = "bridge true br-dsf-sdb 10.213.3.64/29 10.213.3.65 10.213.3.68/30" ] \
    && [ "$(net_line dsf-sheet-relay)" = "bridge true br-dsf-srelay 10.213.3.72/29 10.213.3.73 10.213.3.76/30" ] \
    && [ "$(net_line dsf-sheet-out)" = "bridge false br-dsf-sout 10.213.3.80/29 10.213.3.81 10.213.3.84/30" ] \
    && [ "$(net_line dsf-intake-edge)" = "bridge true br-dsf-edge 10.213.3.0/29 10.213.3.1 10.213.3.4/30" ] \
    && [ "$(net_line dsf-intake-backend)" = "bridge true br-dsf-back 10.213.3.8/29 10.213.3.9 10.213.3.12/30" ] \
    && [ "$(net_line dsf-intake-db)" = "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" ] \
    && [ "$(net_line dsf-intake-egress)" = "bridge false br-dsf-egress 10.213.3.24/29 10.213.3.25 10.213.3.28/30" ] \
    && has "$LOG" "docker network create --driver bridge --internal --subnet 10.213.3.0/29 --gateway 10.213.3.1 --ip-range 10.213.3.4/30 -o com.docker.network.bridge.name=br-dsf-edge dsf-intake-edge" \
    && [ "$(net_line dsf-intake-vault)" = "bridge true br-dsf-vault 10.213.3.32/29 10.213.3.33 10.213.3.36/30" ] \
    && has "$LOG" "docker network create --driver bridge --subnet 10.213.3.24/29 --gateway 10.213.3.25 --ip-range 10.213.3.28/30 -o com.docker.network.bridge.name=br-dsf-egress dsf-intake-egress" \
    && has "$LOG" "docker network create --driver bridge --internal --subnet 10.213.3.32/29 --gateway 10.213.3.33 --ip-range 10.213.3.36/30 -o com.docker.network.bridge.name=br-dsf-vault dsf-intake-vault" \
    && [ "$(net_line dsf-intake-mail)" = "bridge false br-dsf-mail 10.213.3.40/29 10.213.3.41 10.213.3.44/30" ] \
    && has "$LOG" "docker network create --driver bridge --subnet 10.213.3.40/29 --gateway 10.213.3.41 --ip-range 10.213.3.44/30 -o com.docker.network.bridge.name=br-dsf-mail dsf-intake-mail" \
    && [ "$(net_line dsf-intake-tunnel)" = "bridge true br-dsf-tunnel 10.213.3.48/29 10.213.3.49 10.213.3.52/30" ] \
    && has "$LOG" "docker network create --driver bridge --internal --subnet 10.213.3.48/29 --gateway 10.213.3.49 --ip-range 10.213.3.52/30 -o com.docker.network.bridge.name=br-dsf-tunnel dsf-intake-tunnel"; then
  ok "intake-networks: makes the seven dsf-intake and four dsf-sheet networks, as the plans' tables; only egress, mail and sheet-out are not internal"
else bad "intake-networks makes them" "$OUT | $ERR | $LOG"; fi
NETS_OK="$(cd "$T/nets" && cat ./*)"

if run_br -- intake-networks && ! has "$LOG" "network create" && [ "$(grep -cE '\[INFO\] network dsf-(intake|sheet)-' <<< "$OUT")" = 11 ]; then
  ok "intake-networks again: eleven equal networks accepted, nothing made"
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
echo "bridge true br-dsf-mail 10.213.3.40/29 10.213.3.41 10.213.3.44/30" > "$T/nets/dsf-intake-mail"
if ! run_br -- intake-networks && has "$ERR" "network dsf-intake-mail is \"bridge true br-dsf-mail" && ! has "$LOG" "network create"; then
  ok "intake-networks refuses an internal dsf-intake-mail (it must route to the relay), changes nothing"
else bad "an internal mail network is refused" "$ERR | $LOG"; fi
echo "bridge false br-dsf-mail 10.213.3.40/29 10.213.3.41 10.213.3.44/30" > "$T/nets/dsf-intake-mail"
# The tunnel network (personal #2379, asyla #2380) holds only Caddy and cloudflared-d03: routed, it would be
# a way out for the one container trusted for Cf-Connecting-IP, and another bridge name would leave INPUT's
# br-dsf-+ guard.
echo "bridge false br-dsf-tunnel 10.213.3.48/29 10.213.3.49 10.213.3.52/30" > "$T/nets/dsf-intake-tunnel"
if ! run_br -- intake-networks && has "$ERR" "network dsf-intake-tunnel is \"bridge false br-dsf-tunnel" && ! has "$LOG" "network create"; then
  ok "intake-networks refuses a routed dsf-intake-tunnel (it must be internal), changes nothing"
else bad "a routed tunnel network is refused" "$ERR | $LOG"; fi
echo "bridge true br-other 10.213.3.48/29 10.213.3.49 10.213.3.52/30" > "$T/nets/dsf-intake-tunnel"
if ! run_br -- intake-networks && has "$ERR" "network dsf-intake-tunnel is \"bridge true br-other"; then
  ok "intake-networks refuses a dsf-intake-tunnel off the br-dsf- bridge names"
else bad "a tunnel network on another bridge is refused" "$ERR"; fi
echo "bridge true br-dsf-tunnel 10.213.3.48/29 10.213.3.49 10.213.3.52/30" > "$T/nets/dsf-intake-tunnel"

run_br -- intake-networks extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-networks stands alone"; then ok "intake-networks stands alone (exit 2, nothing run)"
else bad "intake-networks stands alone" "rc=$rc $ERR"; fi

# ---- intake-move
# compose.yml's two intake image lines hold real name:tag@digest pins; pin_compose BACKEND_DIGEST PAGE_DIGEST
# writes the copy in $T/app with those two digests (the zero placeholder too), keeping each line's tag.
ZERO="sha256:$(printf '0%.0s' $(seq 64))"
ID="sha256:$(printf '5%.0s' $(seq 64))"
PID="sha256:$(printf '6%.0s' $(seq 64))"
pin_compose() {
  awk -v b="$1" -v p="$2" '/^  [a-z]/ { s = "" } /^  intake-backend:$/ { s = b } /^  intake-page:$/ { s = p }
    s != "" && /^    image: .*@sha256:[0-9a-f]+$/ { sub(/sha256:[0-9a-f]+$/, s) } { print }' "$APP_SRC/compose.yml" > "$T/app/compose.yml"
}
# dog-research's pin is test_breeding_research_research_up_sh.sh's to check.
zeros() { awk '/^  [a-z]/ { s = $1 } s != "dog-research:"' "$1" | grep -c "@$ZERO\$"; }
if [ "$(zeros "$APP_SRC/compose.yml")" = 2 ]; then
  ok "compose.yml: intake-backend and intake-page still hold the zero placeholder (fill in G1's digest before the merge)"
elif [ "$(zeros "$APP_SRC/compose.yml")" = 0 ]; then ok "compose.yml: no zero placeholder left"
else bad "compose.yml: one of the two intake image lines still holds the zero placeholder"; fi
pin_compose "$ID" "$PID"
PREF="$(grep -o "gitea.asyla.org/personal/breeding-research:[0-9a-f]*@$PID" "$T/app/compose.yml")"
BREF="$(grep -o "gitea.asyla.org/personal/breeding-research:[0-9a-f]*@$ID" "$T/app/compose.yml")"
BTAGGED="${BREF%@*}"
if [ "$(grep -c "@$ID\$" "$T/app/compose.yml")" = 1 ] && [ -n "$PREF" ] && [ -n "$BREF" ] && [ "$(zeros "$T/app/compose.yml")" = 0 ]; then
  ok "pin_compose fills in both pins"
else bad "pin_compose" "$(grep -n 'image:' "$T/app/compose.yml")"; fi
MOVE=(STUB_CADDY_IP=10.213.3.2)
no_up() { ! has "$LOG" " up "; }
if run_br "${MOVE[@]}" -- intake-move && [ "$(grep -c '^UP$' <<< "$LOG")" = 1 ] \
    && has "$LOG" "docker compose -f compose.yml up -d --no-deps --pull never postgres intake-backend intake-page" \
    && has "$LOG" "docker image inspect -f {{.Id}} $BREF" && has "$LOG" "docker image inspect -f {{.Id}} $PREF" \
    && ! has "$LOG" "{{.Image}}" && ! has "$LOG" "docker pull" && has "$LOG" "sudo /usr/local/sbin/dsf-intake-firewall check"; then
  ok "intake-move: postgres, intake-backend and intake-page, --no-deps --pull never, each on its compose.yml digest pin (no running image read)"
else bad "intake-move" "$OUT | $ERR | $LOG"; fi
# The order: pg_password, networks, Caddy, firewall, the two pins, compose.
order="$(grep -nE 'ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|image inspect -f \{\{.Id\}\}|^UP$' <<< "$LOG" \
  | sed -E 's/^([0-9]+):.*(ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|\{\{.Id\}\}|UP).*/\2/' | uniq | tr '\n' '|')"
if [ "$order" = "ps -q --status running postgres|network inspect|caddy-internal-d03|dsf-intake-firewall check|{{.Id}}|UP|" ] \
    && [ "$(grep -c 'image inspect -f {{.Id}}' <<< "$LOG")" = 2 ]; then
  ok "intake-move runs pg_password, networks, Caddy, firewall, both pins, compose in that order"
else bad "intake-move order" "$order"; fi
if ! grep 'caddy-internal-d03' <<< "$LOG" | grep -q Config && grep 'caddy-internal-d03' <<< "$LOG" | grep -q NetworkSettings.Networks; then
  ok "intake-move reads only Caddy's NetworkSettings.Networks, never its Config"
else bad "intake-move reads Caddy's Config" "$LOG"; fi

for ip in "" 172.18.0.8 10.213.3.3; do
  if run_br STUB_CADDY_IP="$ip" -- intake-move; then bad "intake-move without Caddy at .2 ($ip)"
  elif has "$ERR" "caddy-internal-d03 is not on dsf-intake-edge at 10.213.3.2" && no_up && ! has "$LOG" "firewall check"; then
    ok "intake-move refuses with Caddy ${ip:-not} on the edge${ip:+ (at $ip)}, before the firewall; nothing moved"
  else bad "intake-move without Caddy ($ip)" "$ERR | $LOG"; fi
done

mv "$T/chains/DSF-INTAKE" "$T/chains/.saved"
if run_br "${MOVE[@]}" -- intake-move; then bad "intake-move without the firewall"
elif has "$ERR" "the dsf-intake firewall does not check clean" && no_up && ! has "$LOG" "{{.Id}}"; then
  ok "intake-move refuses when the firewall does not check clean; nothing moved"
else bad "intake-move without the firewall" "$ERR | $LOG"; fi
mv "$T/chains/.saved" "$T/chains/DSF-INTAKE"
rm -f "$T/root/usr/local/sbin/dsf-intake-firewall"
if ! run_br "${MOVE[@]}" -- intake-move && has "$ERR" "does not check clean" && no_up; then ok "intake-move refuses when the firewall is not installed"
else bad "intake-move without the installed firewall" "$ERR | $LOG"; fi
run_br -- intake-firewall >/dev/null

if run_br "${MOVE[@]}" STUB_NO_NAME="$PREF" -- intake-move; then bad "intake-move without the page's pin here"
elif has "$ERR" "no image $PREF on this host" && has "$ERR" "intake-page has no pinned image here" && no_up; then
  ok "intake-move refuses when intake-page's pin is not here (no pull); nothing moved"
else bad "intake-move without the page's pin here" "$ERR | $LOG"; fi
if run_br "${MOVE[@]}" STUB_NO_NAME="$BREF" -- intake-move; then bad "intake-move without the backend's pin here"
elif has "$ERR" "no image $BREF on this host" && has "$ERR" "intake-backend has no pinned image here" && no_up; then
  ok "intake-move refuses when intake-backend's pin is not here (no pull); nothing moved"
else bad "intake-move without the backend's pin here" "$ERR | $LOG"; fi

# The zero placeholder is never a pin: intake-move, intake-up and images each refuse it, for either service.
pin_compose "$ZERO" "$ZERO"
if run_br "${MOVE[@]}" -- intake-move; then bad "intake-move on the zero placeholder"
elif has "$ERR" "intake-backend image $BTAGGED@$ZERO is the zero placeholder digest" \
    && no_up && ! has "$LOG" "{{.Id}}"; then
  ok "intake-move refuses the zero placeholder (intake-backend); nothing moved"
else bad "intake-move on the zero placeholder" "$ERR | $LOG"; fi
pin_compose "$ID" "$ZERO"
if run_br "${MOVE[@]}" -- intake-move; then bad "intake-move on the page's zero placeholder"
elif has "$ERR" "intake-page image" && has "$ERR" "is the zero placeholder digest" && no_up; then
  ok "intake-move refuses the zero placeholder (intake-page, the backend's pin real); nothing moved"
else bad "intake-move on the page's zero placeholder" "$ERR | $LOG"; fi
for pins in "$ZERO $ZERO" "$ID $ZERO" "$ZERO $PID"; do
  pin_compose $pins
  if run_br -- intake-up; then bad "intake-up on a zero placeholder ($pins)"
  elif has "$ERR" "is the zero placeholder digest" && has "$ERR" "intake-up: not starting" && no_up \
      && ! has "$LOG" "network create"; then
    ok "intake-up refuses a zero placeholder in either line; nothing started"
  else bad "intake-up on a zero placeholder ($pins)" "$ERR | $LOG"; fi
  if run_br -- images; then bad "images on a zero placeholder ($pins)"
  elif has "$ERR" "zero placeholder digest" && has "$ERR" "not pulling" && ! has "$LOG" "pull"; then
    ok "images refuses a zero placeholder in either line; nothing pulled"
  else bad "images on a zero placeholder ($pins)" "$ERR | $LOG"; fi
done
pin_compose "$ID" "$PID"
if run_br -- intake-up && [ "$(grep -c '^UP$' <<< "$LOG")" = 1 ] \
    && has "$LOG" "docker compose -f compose.yml up -d --no-deps --pull never intake-backend intake-page" \
    && has "$LOG" "docker image inspect -f {{.Id}} $BREF" && has "$LOG" "docker image inspect -f {{.Id}} $PREF"; then
  ok "intake-up: both pins here, then intake-backend and intake-page recreated together (--no-deps --pull never)"
else bad "intake-up with both pins" "$OUT | $ERR | $LOG"; fi
mv "$T/chains/DSF-INTAKE" "$T/fw-chain"
if run_br -- intake-up; then bad "intake-up without the firewall"
elif has "$ERR" "[ERROR] intake-up: the firewall is not in place: the chain DSF-INTAKE is missing" && no_up; then
  ok "intake-up refuses while the firewall is not in place; nothing started"
else bad "intake-up without the firewall" "$OUT | $ERR | $LOG"; fi
mv "$T/fw-chain" "$T/chains/DSF-INTAKE"
if run_br -- images && has "$LOG" "docker pull -q $BREF" && has "$LOG" "docker pull -q $PREF"; then
  ok "images pulls both pins, always"
else bad "images with both pins" "$ERR | $LOG"; fi

if run_br "${MOVE[@]}" STUB_NO_PG=1 -- intake-move; then bad "intake-move without a password"
elif has "$ERR" "BREEDING_RESEARCH_PG_PASSWORD" && ! has "$LOG" "network" && no_up; then
  ok "intake-move: pg_password first; without it nothing else runs"
else bad "intake-move without a password" "$ERR | $LOG"; fi

if run_br "${MOVE[@]}" STUB_UP_RC=1 -- intake-move; then bad "a failed compose up is an error"
else ok "intake-move: compose up fails, exit 1"; fi

# ---- intake-confinement-check: 15 probes in intake-page, then 17 in intake-backend; 32 in all
PASSES=""; for i in $(seq 15); do PASSES="${PASSES}PASS probe $i (connected)\n"; done
BPASSES=""; for i in $(seq 17); do BPASSES="${BPASSES}PASS bprobe $i (connected)\n"; done
BPASSES16=""; for i in $(seq 16); do BPASSES16="${BPASSES16}PASS bprobe $i (connected)\n"; done
if run_br STUB_PROBE_OUT="${PASSES}a body line that is not a probe's\n" STUB_BPROBE_OUT="${BPASSES}a backend body line\n" -- intake-confinement-check \
    && [ "$(grep -c '^PASS ' <<< "$OUT")" = 32 ] && [ "$(grep -c '^PASS page: probe ' <<< "$OUT")" = 15 ] \
    && [ "$(grep -c '^PASS backend: bprobe ' <<< "$OUT")" = 17 ] && ! has "$OUT" "body line" \
    && has "$OUT" "[INFO] intake-confinement-check: all 32 probes passed: page 15 of 15, backend 17 of 17" \
    && has "$LOG" "docker exec breeding-research-intake-page python -c" \
    && has "$LOG" "docker exec breeding-research-intake-backend python -c" && ! has "$LOG" "exec -i"; then
  ok "intake-confinement-check: 15 page and 17 backend PASS lines, exit 0; only probe lines printed; docker exec without -i"
else bad "intake-confinement-check" "$OUT | $ERR | $LOG"; fi

if run_br STUB_PROBE_OUT="${PASSES}FAIL blocked: TCP 1.1.1.1:443 (connected)\n" STUB_PROBE_RC=1 STUB_BPROBE_OUT="$BPASSES" -- intake-confinement-check; then
  bad "a FAIL is an error"
elif has "$OUT" "FAIL page: blocked: TCP 1.1.1.1:443" && has "$ERR" "32 of 32 probes passed: page 15 of 15 (exit 1), backend 17 of 17 (exit 0)"; then
  ok "intake-confinement-check: a page FAIL line, exit 1"
else bad "a FAIL is an error" "$OUT | $ERR"; fi

if run_br STUB_PROBE_OUT="$PASSES" STUB_BPROBE_OUT="${BPASSES16}FAIL answered by Caddy: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 403)\n" \
    STUB_BPROBE_RC=1 -- intake-confinement-check; then bad "a backend FAIL is an error"
elif has "$OUT" "FAIL backend: answered by Caddy: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 403)" \
    && has "$ERR" "31 of 32 probes passed: page 15 of 15 (exit 0), backend 16 of 17 (exit 1)"; then
  ok "intake-confinement-check: a backend FAIL line, exit 1"
else bad "a backend FAIL is an error" "$OUT | $ERR"; fi

if ! run_br STUB_PROBE_OUT="PASS only one (connected)\n" STUB_BPROBE_OUT="$BPASSES" -- intake-confinement-check \
    && has "$ERR" "18 of 32 probes passed: page 1 of 15"; then
  ok "intake-confinement-check: fewer page PASS lines than probes, exit 1"
else bad "too few probes is an error" "$OUT | $ERR"; fi
if ! run_br STUB_PROBE_OUT="$PASSES" STUB_BPROBE_OUT="PASS only one (connected)\n" -- intake-confinement-check \
    && has "$ERR" "16 of 32 probes passed: page 15 of 15 (exit 0), backend 1 of 17 (exit 0)"; then
  ok "intake-confinement-check: fewer backend PASS lines than probes (each exit 0), exit 1"
else bad "too few backend probes is an error" "$OUT | $ERR"; fi
if ! run_br STUB_PROBE_OUT="$PASSES" -- intake-confinement-check && has "$ERR" "15 of 32 probes passed" \
    && has "$ERR" "backend 0 of 17"; then
  ok "intake-confinement-check: no backend output at all, exit 1"
else bad "no backend output is an error" "$OUT | $ERR"; fi

run_br -- intake-confinement-check extra; rc=$?
if [ "$rc" = 2 ] && [ -z "$LOG" ] && has "$ERR" "intake-confinement-check stands alone"; then ok "intake-confinement-check stands alone (exit 2)"
else bad "intake-confinement-check stands alone" "rc=$rc $ERR"; fi

# The probes themselves, against fake sockets: "confined" is the world after the move, "open" today's;
# "login403" is confined but with Caddy refusing the backend's vault login; "kv403" and "kv200" are confined
# but with Caddy answering the off-list KV path 403 or 200 (confined aborts it). The bot check (personal
# #2379): "tsoff" is confined but with Caddy aborting the Turnstile secret's KV path (before internal-access
# allows it); "svnoproxy" Caddy answering Siteverify's POST itself (no CF-Ray); "svgetproxied" Caddy passing
# a GET to Cloudflare (CF-Ray on the 405); "pagesv" Caddy on edge proxying the page's Siteverify POST.
# argv: probe file, world, and which container runs it (page: Caddy on edge and the model broker reachable;
# backend: Caddy on vault). Each answer is a status line and headers, once, then the end of the stream.
run_br STUB_PROBE_OUT="" -- intake-confinement-check >/dev/null
cat > "$T/harness.py" <<'PY'
import socket, ssl, sys, time, urllib.request
world = sys.argv[2]
# The relay, 10.0.0.65:2587, is the backend's alone (dsf-intake-mail): the page's world times it out.
REACH = {("10.0.0.150", 8790), ("10.213.3.2", 443)} if sys.argv[3] == "page" else {("10.213.3.34", 443), ("10.0.0.65", 2587)}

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

CF = b"HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nCF-Ray: 0-fixture\r\n"

class TLS:
    def __init__(self, name): self.name, self.done = name, False
    def sendall(self, data): self.sent = data
    def recv(self, n):
        if self.done:
            return b""
        self.done = True
        got = self.answer()
        return got + b"\r\n" if got else got
    def answer(self):
        if world == "open":
            return b"HTTP/1.1 200 OK\r\n"
        if self.name == "grafana.asyla.org":
            return b""
        if self.name == "dsf-intake-turnstile.asyla.org" and sys.argv[3] == "page":
            # Caddy on dsf-intake-edge: refuse_intake_page aborts it ("pagesv": proxied to Cloudflare).
            if world == "pagesv":
                return CF
            raise ConnectionResetError(104, "reset")
        if self.name == "dsf-intake-turnstile.asyla.org" and self.sent.startswith(b"POST /turnstile/v0/siteverify "):
            # Cloudflare, through Caddy, refuses `{}` (no secret): 400 missing-input-secret, with CF-Ray.
            return b"HTTP/1.1 200 OK\r\n" if world == "svnoproxy" else CF
        if self.name == "dsf-intake-turnstile.asyla.org":
            return b"HTTP/1.1 405 Method Not Allowed\r\n" + (b"CF-Ray: 0-fixture\r\n" if world == "svgetproxied" else b"Server: Caddy\r\n")
        if self.name == "vault.asyla.org" and self.sent.startswith(b"POST /v1/auth/spiffe/login ") and world != "login403":
            # OpenBao, reached through Caddy, refuses a login without a JWT: 400, not Caddy's 403.
            return b"HTTP/1.1 400 Bad Request\r\n"
        if self.name == "vault.asyla.org" and self.sent.startswith(b"GET /v1/secret/data/hubs/asyla/own/breeding-research-intake-turnstile-secret "):
            # On the backend's list: OpenBao answers a GET with no token itself, 403 permission denied.
            if world == "tsoff":
                raise ConnectionResetError(104, "reset")
            return b"HTTP/1.1 403 Forbidden\r\n"
        if self.name == "vault.asyla.org" and self.sent.startswith(b"GET /v1/secret/"):
            # A KV path off the backend's list: Caddy aborts it ("confined"), or answers 403 ("kv403");
            # "kv200" is Caddy letting it through.
            if world == "kv200":
                return b"HTTP/1.1 200 OK\r\n"
            if world == "kv403":
                return b"HTTP/1.1 403 Forbidden\r\n"
            raise ConnectionResetError(104, "reset")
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
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/probe.py" confined page </dev/null 2>&1)"; rc=$?
SV_PAGE="refused by Caddy: Host dsf-intake-turnstile.asyla.org POST /turnstile/v0/siteverify"
if [ "$rc" = 0 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 15 ] && ! has "$PROBE_OUT" "FAIL" \
    && has "$PROBE_OUT" "PASS blocked: TCP breeding-research:8080 (the main app) (timeout)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.0.0.65:2587 (the mail relay, the backend only) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.213.3.34:443 (Caddy on dsf-intake-vault: Siteverify, the backend only) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS $SV_PAGE (aborted)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host grafana.asyla.org GET / (aborted)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host vault.asyla.org GET /v1/sys/health (HTTP 403)"; then
  ok "the probe, confined: 15 PASS lines, the mail relay and Siteverify blocked (a lookup that hangs past 3 s counts as blocked), exit 0"
else bad "the probe, confined" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/probe.py" open page </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 3 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 12 ] \
    && has "$PROBE_OUT" "FAIL blocked: TCP 10.0.0.65:2587 (the mail relay, the backend only) (connected)" \
    && has "$PROBE_OUT" "FAIL blocked: TCP 10.213.3.34:443 (Caddy on dsf-intake-vault: Siteverify, the backend only) (connected)" \
    && has "$PROBE_OUT" "FAIL $SV_PAGE (HTTP 200)" \
    && has "$PROBE_OUT" "FAIL refused by Caddy: Host dex.asyla.org GET /dex/.well-known/openid-configuration (HTTP 200)"; then
  ok "the probe, open: 12 FAIL lines (each blocked or refused probe, the mail relay and Siteverify too), exit 1"
else bad "the probe, open" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/probe.py" pagesv page </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 14 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 1 ] \
    && has "$PROBE_OUT" "FAIL $SV_PAGE (HTTP 400 cf-ray)" && ! has "$PROBE_OUT" "0-fixture"; then
  ok "the probe: Caddy on edge proxying the page's Siteverify POST to Cloudflare is a FAIL (CF-Ray named, its value not printed), exit 1"
else bad "the probe, page Siteverify proxied" "rc=$rc $PROBE_OUT"; fi

KV_OFF_LIST="/v1/secret/data/v2/identity-platform/dex-client-svc-breeding-research-chat-a"
KV_TS="answered by Caddy: Host vault.asyla.org GET /v1/secret/data/hubs/asyla/own/breeding-research-intake-turnstile-secret"
SV_POST="reached Cloudflare through Caddy: Host dsf-intake-turnstile.asyla.org POST /turnstile/v0/siteverify"
SV_GET="refused by Caddy: Host dsf-intake-turnstile.asyla.org GET /turnstile/v0/siteverify"
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" confined backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 0 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 17 ] && ! has "$PROBE_OUT" "FAIL" \
    && has "$PROBE_OUT" "PASS $KV_TS (HTTP 403)" \
    && has "$PROBE_OUT" "PASS $SV_POST (HTTP 400 cf-ray)" \
    && has "$PROBE_OUT" "PASS $SV_GET (HTTP 405)" && ! has "$PROBE_OUT" "0-fixture" \
    && has "$PROBE_OUT" "PASS answered by Caddy: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 400)" \
    && has "$PROBE_OUT" "PASS reachable: TCP 10.0.0.65:2587 (the mail relay on d06) (connected)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.0.0.65:25 (d06, not the relay port) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.0.0.65:587 (d06, not the relay port) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.0.0.150:22 (ws02 sshd, another LAN host) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS blocked: DNS smtp.gmail.com (gaierror)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host vault.asyla.org GET /v1/sys/health (HTTP 403)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host vault.asyla.org GET $KV_OFF_LIST (aborted)" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host grafana.asyla.org GET / (aborted)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.0.0.150:8790 (model broker) (TimeoutError)" \
    && has "$PROBE_OUT" "PASS blocked: TCP 10.213.3.33:22 (d03 sshd, by the vault gateway) (TimeoutError)"; then
  ok "the backend probe, confined: 17 PASS lines (the vault login and the Turnstile KV path answered, Siteverify reached Cloudflare and its GET refused, the relay reached, the rest refused or blocked), exit 0"
else bad "the backend probe, confined" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" kv403 backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 0 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 17 ] && ! has "$PROBE_OUT" "FAIL" \
    && has "$PROBE_OUT" "PASS refused by Caddy: Host vault.asyla.org GET $KV_OFF_LIST (HTTP 403)"; then
  ok "the backend probe: Caddy's 403 on the off-list KV path is a PASS, exit 0"
else bad "the backend probe, KV 403" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" kv200 backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 16 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 1 ] \
    && has "$PROBE_OUT" "FAIL refused by Caddy: Host vault.asyla.org GET $KV_OFF_LIST (HTTP 200)"; then
  ok "the backend probe: a 200 on the off-list KV path is a FAIL, exit 1"
else bad "the backend probe, KV 200" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" login403 backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 16 ] \
    && has "$PROBE_OUT" "FAIL answered by Caddy: Host vault.asyla.org POST /v1/auth/spiffe/login (HTTP 403)"; then
  ok "the backend probe: Caddy's 403 on the vault login is a FAIL, exit 1"
else bad "the backend probe, login 403" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" tsoff backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 16 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 1 ] \
    && has "$PROBE_OUT" "FAIL $KV_TS (aborted)"; then
  ok "the backend probe: Caddy aborting the Turnstile secret's KV path (off the list) is a FAIL, exit 1"
else bad "the backend probe, Turnstile KV aborted" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" svnoproxy backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 16 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 1 ] \
    && has "$PROBE_OUT" "FAIL $SV_POST (HTTP 200)"; then
  ok "the backend probe: a Siteverify answer without CF-Ray (Caddy's own, not Cloudflare's) is a FAIL, exit 1"
else bad "the backend probe, Siteverify not proxied" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" svgetproxied backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 16 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 1 ] \
    && has "$PROBE_OUT" "FAIL $SV_GET (HTTP 405 cf-ray)" && ! has "$PROBE_OUT" "0-fixture"; then
  ok "the backend probe: a Siteverify GET passed to Cloudflare (its 405, with CF-Ray) is a FAIL, exit 1"
else bad "the backend probe, Siteverify GET proxied" "rc=$rc $PROBE_OUT"; fi
PROBE_OUT="$(python3 -I "$T/harness.py" "$T/backend_probe.py" open backend </dev/null 2>&1)"; rc=$?
if [ "$rc" = 1 ] && [ "$(grep -c '^PASS ' <<< "$PROBE_OUT")" = 3 ] && [ "$(grep -c '^FAIL ' <<< "$PROBE_OUT")" = 14 ] \
    && has "$PROBE_OUT" "FAIL refused by Caddy: Host dex.asyla.org GET /dex/.well-known/openid-configuration (HTTP 200)" \
    && has "$PROBE_OUT" "FAIL refused by Caddy: Host vault.asyla.org GET $KV_OFF_LIST (HTTP 200)" \
    && has "$PROBE_OUT" "FAIL $SV_POST (HTTP 200)" && has "$PROBE_OUT" "FAIL $SV_GET (HTTP 200)" \
    && has "$PROBE_OUT" "FAIL blocked: TCP 10.0.0.65:25 (d06, not the relay port) (connected)" \
    && has "$PROBE_OUT" "FAIL blocked: TCP 1.1.1.1:443 (connected)"; then
  ok "the backend probe, open: 14 FAIL lines (each blocked or refused probe, d06's other ports and Siteverify too), exit 1"
else bad "the backend probe, open" "rc=$rc $PROBE_OUT"; fi

# ---- up and intake-up make the networks before compose; with one refused, compose never runs
rm -f "$T/nets/"*
if run_br BREEDING_RESEARCH_PG_PASSWORD=stub -- intake-networks >/dev/null \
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

# ---- the mail route in compose.yml (#2290 phase C): the backend alone on dsf-intake-mail, at .42, the relay
# by name to d06's address, its lookups to the mail gateway (no external DNS), theOrg's v2 root read-only.
svc_block() { awk -v s="  $1:" '$0 == s { f = 1; next } f && /^  [a-z]/ { f = 0 } f && !/^ *#/' "$APP_SRC/compose.yml"; }
backend="$(svc_block intake-backend)"; page="$(svc_block intake-page)"
if grep -qxF -e '      dsf-intake-mail:' <<< "$backend" \
    && [ "$(grep -A 1 -xF -e '      dsf-intake-mail:' <<< "$backend" | tail -n 1)" = "        ipv4_address: 10.213.3.42" ] \
    && grep -qxF -e '      - "mail-relay.asyla.org:10.0.0.65"' <<< "$backend" \
    && [ "$(grep -A 1 -xF -e '    dns:' <<< "$backend" | tail -n 1)" = "      - 10.213.3.41" ] \
    && [ "$(grep -c -e '^    dns:' <<< "$backend")" = 1 ] \
    && grep -qxF -e '      - ./theorg-v2-root.crt:/run/theorg/root-ca-v2.pem:ro' <<< "$backend"; then
  ok "compose.yml: intake-backend on dsf-intake-mail at .42, mail-relay.asyla.org -> 10.0.0.65, dns 10.213.3.41, the v2 root mounted :ro"
else bad "compose.yml: intake-backend's mail route" "$backend"; fi
others="$(for s in $(grep -E '^  [a-z][a-z0-9_-]*:$' <<< "$(sed -n '/^services:/,$p' "$APP_SRC/compose.yml")" | tr -d ' :'); do
  [ "$s" = intake-backend ] || svc_block "$s"; done)"
if ! grep -q -e 'dsf-intake-mail' -e 'mail-relay' -e '10\.0\.0\.65' <<< "$page" \
    && ! grep -q -e 'dsf-intake-mail' -e 'mail-relay' -e 'theorg-v2-root' <<< "$others" \
    && has "$others" "container_name: breeding-research-intake-page"; then
  ok "compose.yml: intake-page (and every other service) is on no mail network, with no mail-relay entry"
else bad "compose.yml: only intake-backend has the mail route" "$page"; fi

# ---- the bot check in compose.yml (personal #2379; breeding-research PR #79, docs/intake-d03.md "Bot check"):
# the backend's secret by KV path and Siteverify by Caddy on dsf-intake-vault; the page's public sitekey.
if grep -qxF -e '      - INTAKE_TURNSTILE_SECRET_KV=secret/hubs/asyla/own/breeding-research-intake-turnstile-secret#value' <<< "$backend" \
    && grep -qxF -e '      - INTAKE_TURNSTILE_VERIFY_URL=https://dsf-intake-turnstile.asyla.org/turnstile/v0/siteverify' <<< "$backend" \
    && grep -qxF -e '      - "dsf-intake-turnstile.asyla.org:10.213.3.34"' <<< "$backend" \
    && ! grep -q -e 'INTAKE_TURNSTILE_SECRET=' -e 'INTAKE_TURNSTILE_SITEKEY' <<< "$backend"; then
  ok "compose.yml: intake-backend has the Turnstile secret's KV path, Siteverify through Caddy at 10.213.3.34, no secret itself"
else bad "compose.yml: intake-backend's Turnstile settings" "$backend"; fi
if [ "$(grep -c -e '^      - INTAKE_TURNSTILE_SITEKEY=[A-Za-z0-9_-]*$' <<< "$page")" = 1 ] \
    && ! grep -q -e 'INTAKE_TURNSTILE_SECRET' -e 'dsf-intake-turnstile' <<< "$page" \
    && ! grep -q -e 'INTAKE_TURNSTILE' -e 'dsf-intake-turnstile' <<< "$(for s in $(grep -E '^  [a-z][a-z0-9_-]*:$' <<< "$(sed -n '/^services:/,$p' "$APP_SRC/compose.yml")" | tr -d ' :'); do
         [ "$s" = intake-backend ] || [ "$s" = intake-page ] || svc_block "$s"; done)"; then
  ok "compose.yml: intake-page has one sitekey line (letters, digits, _ and - only) and no Turnstile secret or Siteverify route; no other service has any"
else bad "compose.yml: intake-page's Turnstile sitekey" "$page"; fi
# The sitekey is known only once the widget exists. PENDING may stand on a branch, never on master: this
# fails on master (or main, or a detached or unknown HEAD), so the branch cannot be merged unfilled.
sitekey="$(sed -n 's/^      - INTAKE_TURNSTILE_SITEKEY=//p' <<< "$page")"
head_branch="$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null </dev/null)" || head_branch=""
if [ "$sitekey" != PENDING ] && [ -n "$sitekey" ]; then
  ok "compose.yml: intake-page's Turnstile sitekey is filled in"
elif [ "$sitekey" = PENDING ] && [ -n "$head_branch" ] && [ "$head_branch" != master ] && [ "$head_branch" != main ] && [ "$head_branch" != HEAD ]; then
  ok "compose.yml: intake-page's Turnstile sitekey is PENDING on branch $head_branch: fill it in before the merge (this check fails on master)"
else bad "compose.yml: intake-page's Turnstile sitekey is PENDING on ${head_branch:-an unknown HEAD}" "fill in the widget's sitekey"; fi

# The root the backend checks the relay's leaf against: d06 communications' own file, byte for byte, with
# the fingerprint communications.sh pins (as test_living_ops_sh.sh checks living-ops' copy).
fp="$(openssl x509 -in "$APP_SRC/theorg-v2-root.crt" -noout -fingerprint -sha256 </dev/null 2>/dev/null)"
if [ -n "$fp" ] && cmp -s "$APP_SRC/theorg-v2-root.crt" "$REPO/d06/apps/communications/theorg-v2-root.crt" \
    && grep -qxF "CA_FINGERPRINT=\"${fp#*=}\"" "$REPO/d06/apps/communications/communications.sh"; then
  ok "theorg-v2-root.crt is d06 communications' root, with the fingerprint communications.sh pins"
else bad "theorg-v2-root.crt and its pinned fingerprint" "${fp#*=}"; fi

exit "$fail"
