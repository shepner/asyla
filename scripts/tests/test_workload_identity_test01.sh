#!/bin/bash
# The rehearsal of workload-identity and workload-identity-agent on test01, with a real Proxmox virtual TPM
# (asyla #1745). test01 plays d05 (server and agent on one host) with d06's kind of firewall: it is its own
# Prometheus host, so its containers may read the metrics ports and nobody else may.
#
# It needs:
#   - a fresh test01: VM 901 on vmh01, Debian 13, with [vm].tpm_storage. Its own proxy, caddy-internal-test01, has
#     port 443: `standins` stops it, and `remove` and `clean` start it again;
#   - WORKLOAD_IDENTITY_CHECKOUT: a checkout of theOrg/workload-identity at the revision that our files are from
#     (it compares them), for its stand-ins: Caddy with a lab certificate, an OpenBao in memory, the holder;
#   - ssh as docker to test01 (~/.ssh/docker_rsa), and as root to vmh01 and vmh02, where it reads
#     /var/lib/swtpm-localca/issuercert.pem (a certificate) and nothing else;
#   - THEORG_REGISTRY_PULL_TOKEN for the first `up`. It goes to test01 on ssh's stdin, and not to a file.
#
# From the workstation, in about 40 minutes (12 of them are the issuer's, before an approval):
#   cd ~/local/asyla && WORKLOAD_IDENTITY_CHECKOUT=~/local/theOrg/projects/workload-identity \
#     python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \
#     projects/asyla-hosts/scripts/tests/test_workload_identity_test01.sh [STEP...]
#
# Without STEP: all of them in this order, but `clean`. Each can be run again alone, once those before it have run:
#   preflight files images up standins device firewall record enrol approve timer smoke verify second_up lock
#   replace_ca reboot status remove clean
#
# It stops at the first failure of a step that the others need, and leaves everything there to look at; after any
# failure it does not `remove`. `clean` takes out what the rehearsal made on test01. Exit 0: every check passed.
#
# It touches test01 only. Address and name are fixed here, and every command that goes there first checks, on the
# machine itself, that it is test01 with that address.
#
# Not covered: a second host, the updater and build_host.py's own run of the app, d05's real Caddy, a new TPM.
# theOrg's test01/vm.py has the copied TPM, the planned change of the CA and the loss of the issuer's record.
# shellcheck disable=SC2016,SC2319  # the single quotes are for test01; `check $?` after a condition is what is meant
set -u -o pipefail
TOKEN="${THEORG_REGISTRY_PULL_TOKEN:-}"
unset THEORG_REGISTRY_PULL_TOKEN   # not for the children: only `up` gets it, on stdin

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$TESTS/../.." && pwd)"
CHECKOUT="${WORKLOAD_IDENTITY_CHECKOUT:-}"
NAME=test01
ADDRESS=10.0.0.69
HYPERVISORS="vmh01 vmh02"
W=/home/docker/wi
ROOT=/mnt/docker/WorkloadIdentity
SERVER="$W/apps/workload-identity"
AGENT="$W/apps/workload-identity-agent"
HOST_PART="$W/on-host.sh"
HOLDER=workload-identity-lab-holder-test01-1
ISSUER=workload-identity-hostid-issuer-1
# By name: known_hosts has the key under it. GUARD then checks the address on the machine itself.
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=4
  -i "$HOME/.ssh/docker_rsa" "docker@$NAME")
GUARD="if [ \"\$(hostname -s)\" != $NAME ] || ! ip -4 -o addr show | grep -qF ' $ADDRESS/'; then echo 'REFUSED: this is not $NAME' >&2; exit 97; fi; "
# The override that lib.sh takes on test01 alone. Its own address as Prometheus' makes it d06's kind of firewall.
REHEARSAL="export WORKLOAD_IDENTITY_REHEARSAL=$NAME WORKLOAD_IDENTITY_REHEARSAL_PROMETHEUS=$ADDRESS; "

TMP="$(mktemp -d)"
POLL_PID=""
cleanup() {
  # shellcheck disable=SC2086   # several numbers
  if [ -n "$POLL_PID" ]; then kill $POLL_PID 2>/dev/null; fi
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

passes=0
failures=0
SUMMARY=""
check() {   # check RC TEXT [DETAIL]
  local word=PASS detail
  if [ "$1" = 0 ]; then passes=$((passes + 1)); else word=FAIL failures=$((failures + 1)) SUMMARY="$SUMMARY"$'\n'"  $step: $2"; fi
  detail="$(printf '%s' "${3:-}" | tr '\n' ' ' | cut -c1-600)"
  echo "$word  $2${detail:+: $detail}"
}

# on COMMAND: on test01, as docker, with nothing on stdin. Output and exit code are the command's.
on() {
  local quoted
  quoted="$(printf %q "$REHEARSAL$1")"
  "${SSH[@]}" "${GUARD}exec bash -c $quoted" </dev/null
}
host_part() { on "$HOST_PART $*"; }

# app DIRECTORY SWITCH [ENV]: one of our two scripts. `up` gets the token, for a missing image.
app() {
  local dir="$1" switch="$2" env="${3:-}" remote quoted
  remote="$REHEARSAL${env:+export $env; }IFS= read -r WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN; "
  remote="${remote}export WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN; exec $dir/${dir##*/}.sh $switch </dev/null"
  quoted="$(printf %q "$remote")"
  printf '%s\n' "$TOKEN" | "${SSH[@]}" "${GUARD}exec bash -c $quoted"
}

# wait_for SECONDS COMMAND...: until it succeeds
wait_for() {
  local end=$(($(date +%s) + $1))
  shift
  until "$@"; do
    [ "$(date +%s)" -lt "$end" ] || return 1
    sleep 5
  done
}

enrolled() { on "openssl x509 -in $ROOT/devid/devid.crt -noout 2>/dev/null"; }
serial() { on "openssl x509 -in $ROOT/devid/devid.crt -noout -serial"; }
host_time() { on "date +%s"; }
request_id() { on "grep -Eo 'request \"?[0-9a-f]{24}' $W/enrol.log | grep -Eo '[0-9a-f]{24}' | tail -n 1"; }
ports() { if enrolled; then echo "9987 9988 9989"; else echo "9987 9988"; fi; }

# From this workstation. 28 is curl's "timed out": the packet was dropped. Anything else is not our firewall.
code_from_here() { curl -q --noproxy '*' -s -m 5 -o /dev/null "http://$ADDRESS:$1/metrics"; echo $?; }
refused_from_here() {   # checks every port, and first that this workstation reaches test01 at all
  local port codes="" bad=0
  curl -q --noproxy '*' -ksS -m 10 -o /dev/null --resolve "spiffe.asyla.org:443:$ADDRESS" https://spiffe.asyla.org/
  check $? "the workstation reaches test01 (its port 443)"
  for port in $(ports); do
    codes="$codes $port:$(code_from_here "$port")"
  done
  for port in $codes; do [ "${port#*:}" = 28 ] || bad=1; done
  check "$bad" "the workstation's requests to the metrics ports are dropped" "curl's codes:$codes"
}

# --- the steps -----------------------------------------------------------------------------------

step_preflight() {
  local out f look
  look='for c in docker openssl curl python3 flock udevadm iptables; do command -v "$c" >/dev/null || sudo sh -c "command -v $c" >/dev/null || echo "no $c"; done
    test -c /dev/tpmrm0 || echo "no /dev/tpmrm0"
    . /etc/os-release; [ "$VERSION_ID" = 13 ] || echo "not Debian 13"
    docker ps --filter publish=443 --format "{{.Names}}" | grep -Ev "^(workload-identity-lab-caddy-1|caddy-internal-test01)$" | sed "s/$/ has port 443: stop it first/"
    exit 0'
  out="$(on "$look" 2>&1)" && [ -z "$out" ]
  check $? "test01 is there, with Docker and a TPM, and nothing unknown has port 443" "$out"
  [ -n "$CHECKOUT" ] && [ -f "$CHECKOUT/test01/around.yml" ] && [ -f "$CHECKOUT/lab/holder.py" ]
  check $? "WORKLOAD_IDENTITY_CHECKOUT is a checkout of theOrg/workload-identity" "${CHECKOUT:-not set}"
  out=""
  for f in deploy/d05/compose.example.yml:workload-identity/compose.yml deploy/d05/reenrol.sh:workload-identity/reenrol.sh \
    deploy/host/compose.example.yml:workload-identity-agent/compose.yml deploy/host/host-certificate.sh:workload-identity-agent/host-certificate.sh; do
    cmp -s "$CHECKOUT/${f%%:*}" "$REPO/d05/apps/${f#*:}" || out="$out ${f%%:*}"
  done
  [ -z "$out" ]
  check $? "the checkout has the files that ours are from" "$out"
}

# Our two directories as they are, but for: the settings' host and address, and theOrg's overlay for the agent,
# which makes spiffe.asyla.org this machine and the lab CA a known one. Both scripts call compose with compose.yml
# alone, so that file includes the real one and the overlay.
step_files() {
  local hv out rc a="$TMP/wi/apps/workload-identity-agent" ek="$REPO/d05/apps/workload-identity/ca/ek-ca.crt"
  rm -rf "$TMP/wi"
  mkdir -p "$TMP/wi/apps" "$TMP/wi/repo/deploy/d05" &&
    cp -R "$REPO/d05/apps/workload-identity" "$REPO/d05/apps/workload-identity-agent" "$TMP/wi/apps/" &&
    cp -R "$CHECKOUT/lab" "$CHECKOUT/test01" "$TMP/wi/repo/" &&
    cp "$CHECKOUT/deploy/d05/Caddyfile.example" "$TMP/wi/repo/deploy/d05/" &&
    cp "$TESTS/fixtures/workload-identity-test01/on-host.sh" "$TMP/wi/" || { check 1 "the files are collected"; return; }

  sed -e "s/^WORKLOAD_IDENTITY_HOST=.*/WORKLOAD_IDENTITY_HOST=$NAME/" \
    -e "s/^WORKLOAD_IDENTITY_METRICS_ADDRESS=.*/WORKLOAD_IDENTITY_METRICS_ADDRESS=$ADDRESS/" \
    "$REPO/d05/apps/workload-identity-agent/host-certificate.conf" >"$a/host-certificate.conf"
  rm -f "$a/host-certificate.env"   # `up` on test01 makes it
  mv "$a/compose.yml" "$a/compose.upstream.yml"
  printf 'name: workload-identity-agent\ninclude:\n  - path:\n      - compose.upstream.yml\n      - %s/repo/test01/agent.yml\n' "$W" >"$a/compose.yml"

  # The repo's ek-ca.crt goes to test01 as it is: the one that d05 gets is the one that is tried.
  for hv in $HYPERVISORS; do
    out="$(ssh -o BatchMode=yes -o ConnectTimeout=10 "root@$hv" 'cat /var/lib/swtpm-localca/issuercert.pem' </dev/null)" &&
      [ "$(grep -c 'BEGIN CERTIFICATE' <<<"$out")" = 1 ] && ! grep -q 'PRIVATE KEY' <<<"$out" &&
      openssl x509 -noout <<<"$out" 2>/dev/null
    rc=$?
    check "$rc" "$hv's TPM authority is one certificate and no key" "$(openssl x509 -noout -fingerprint -sha256 <<<"$out" 2>/dev/null)"
    [ "$rc" = 0 ] && tr -d '\n' <"$ek" | grep -qF -e "$(openssl x509 <<<"$out" | tr -d '\n')"
    check $? "ca/ek-ca.crt in the repo has it"
  done

  COPYFILE_DISABLE=1 tar -C "$TMP/wi" -czf "$TMP/wi.tgz" . &&
    "${SSH[@]}" "${GUARD}mkdir -p $W && exec tar -C $W -xzf - 2>/dev/null" <"$TMP/wi.tgz" &&
    on "find $W/apps $W/repo -name '._*' -delete; test -x $HOST_PART"
  check $? "our two app directories and theOrg's stand-ins are on test01, in $W"
}

step_images() {
  local out
  out="$(host_part images 2>&1)"
  check $? "the holder's image is built, and the holder is in both tables" "$out"
}

step_up() {   # with the token: the first time hostid's image is fetched
  local out
  out="$(app "$SERVER" up 2>&1)"
  check $? "workload-identity.sh up" "$out"
  out="$(on "cmp $AGENT/host-certificate.conf $AGENT/host-certificate.env" 2>&1)"
  check $? "it has made host-certificate.env, the same as host-certificate.conf" "$out"
  out="$(app "$SERVER" verify 2>&1)"
  check $? "workload-identity.sh verify" "$out"
  out="$(app "$AGENT" up 2>&1)"
  check $? "workload-identity-agent.sh up" "$out"
  if ! enrolled; then
    grep -q 'has no certificate yet, so the agent is not started' <<<"$out"
    check $? "without a certificate it starts no agent, and says so"
    out="$(app "$AGENT" verify 2>&1)" && grep -q 'not enrolled' <<<"$out"
    check $? "workload-identity-agent.sh verify: not enrolled, exit 0" "$out"
  fi
  out="$(on 'test ! -e /etc/systemd/system/host-certificate.timer && echo none')"
  enrolled || [ "$out" = none ]
  check $? "up has not installed the timer"
}

step_standins() {
  local out
  out="$(host_part standins 2>&1)"
  check $? "test01's own proxy is stopped; Caddy, OpenBao and the holder run, and the issuer answers at https://spiffe.asyla.org" "$out"
}

step_device() {
  local out
  out="$(on 'stat -c "%G %a" /dev/tpmrm0; cat /etc/udev/rules.d/60-asyla-tpmrm.rules 2>/dev/null || ls /usr/lib/udev/rules.d/60-tpm-udev.rules')"
  [ "$(head -n 1 <<<"$out")" = "tss 660" ] && [ "$(wc -l <<<"$out")" -ge 2 ]
  check $? "a udev rule gives /dev/tpmrm0 to the group tss with 660" "$out"
}

step_firewall() {
  local out port bad=0 list
  list="$(ports)"
  out="$(app "$AGENT" firewall-status 2>&1)"
  check $? "firewall-status" "$out"
  for port in $list; do on "curl -q -fsS -m 10 -o /dev/null http://$ADDRESS:$port/metrics" || bad=1; done
  check "$bad" "test01 itself reads its metrics" "$list"
  out="$(host_part from-bridge "$list" 2>&1)" && ! grep -vq ' answers$' <<<"$out"
  check $? "so do containers on another bridge and on docker0" "$out"
  refused_from_here

  # d05's kind of host for a moment: only Prometheus' address may come in, and no container here has it.
  out="$(app "$AGENT" up WORKLOAD_IDENTITY_REHEARSAL_PROMETHEUS=10.0.0.65 2>&1)" &&
    out="$(host_part from-bridge "$list" 2>&1)" && ! grep -vq ' silent$' <<<"$out"
  check $? "with d05's rules the same containers are dropped" "$out"
  refused_from_here
  out="$(app "$AGENT" up 2>&1)" && out="$(app "$AGENT" firewall-status 2>&1)" && grep -q 'containers only' <<<"$out"
  check $? "d06's rules are back" "$out"
}

step_record() {
  local tpm out rc
  if enrolled; then echo "SKIP  test01 has its certificate already"; return; fi
  tpm="$(on "cd $AGENT && ./host-certificate.sh tpm" 2>/dev/null | tail -n 1)"
  [[ "$tpm" =~ ^[0-9a-f]{64}$ ]]
  rc=$?
  check "$rc" "host-certificate.sh tpm prints 64 digits" "$tpm"
  [ "$rc" = 0 ] || return
  out="$(on "docker exec $ISSUER /hostid record-tpm $NAME $tpm" 2>&1)" && [ -z "$out" ]
  check $? "record-tpm takes them and prints nothing" "$out"
}

has_request() { [ -n "$(request_id)" ]; }

step_enrol() {
  local id out rc line
  if enrolled; then echo "SKIP  test01 has its certificate already"; return; fi
  if ! on "pgrep -f '[h]ost-certificate.sh enrol' >/dev/null"; then
    on "date +%s >$W/asked; nohup $AGENT/workload-identity-agent.sh enrol >$W/enrol.log 2>&1 </dev/null &"
  fi
  wait_for 180 has_request
  id="$(request_id)"
  [ -n "$id" ]
  rc=$?
  check "$rc" "enrol asks, prints the id of its request and waits" "${id:-$(on "tail -n 5 $W/enrol.log")}"
  [ "$rc" = 0 ] || return
  out="$(on "$SERVER/reenrol.sh show" 2>&1)"
  line="$(grep -F "$id" <<<"$out" | grep -v '^approvable:')"
  grep -q 'same TPM as recorded' <<<"$line"
  check $? "reenrol.sh show: the request has the recorded TPM" "$out"
  if [ $(($(host_time) - $(on "cat $W/asked"))) -gt 600 ]; then
    echo "SKIP  NOT YET: this request is older than 10 minutes"
    return
  fi
  grep -q 'NOT YET, wait until' <<<"$line" && ! grep '^approvable:' <<<"$out" | grep -qF "$id"
  check $? "before 12 minutes it says NOT YET and is not approvable" "$line"
  out="$(on "$SERVER/reenrol.sh approve $id" 2>&1)"
  rc=$?
  [ "$rc" = 3 ] && grep -q 'NOT YET' <<<"$out" && ! enrolled
  check $? "an approval at once is refused with 3, and gives no certificate" "exit $rc $out"
}

is_approvable() { on "$SERVER/reenrol.sh show" 2>/dev/null | grep '^approvable:' | grep -qF "$1"; }
has_attested() { on "grep -q 'the agent has attested' $W/enrol.log"; }

step_approve() {
  local id out rc waited
  if enrolled; then echo "SKIP  test01 has its certificate already"; return; fi
  id="$(request_id)"
  [ -n "$id" ] || { check 1 "there is a request" "run the step enrol first"; return; }
  echo "      waiting up to 15 minutes for the 12 of the issuer"
  wait_for 900 is_approvable "$id"
  rc=$?
  waited=$(($(host_time) - $(on "cat $W/asked")))
  [ "$rc" = 0 ] && [ "$waited" -ge 660 ]
  rc=$?
  check "$rc" "the same request is approvable after 12 minutes" "$waited s after enrol began"
  [ "$rc" = 0 ] || return
  out="$(on "$SERVER/reenrol.sh approve $id" 2>&1)"
  check $? "reenrol.sh approve" "$out"
  wait_for 240 has_attested
  check $? "enrol ends by itself: the agent has attested" "$(on "tail -n 3 $W/enrol.log")"
  out="$(host_part logins "$(host_time)" 300 2>&1)"
  check $? "the holder gets identities and logs in to OpenBao" "$out"
}

last_run() { on 'systemctl show -p ExecMainStartTimestampMonotonic --value host-certificate.service'; }
timer_ran() { local now; now="$(last_run)" && [ -n "$now" ] && [ "$now" != 0 ] && [ "$now" != "$1" ]; }
timer_idle() { [ "$(on 'systemctl show -p ActiveState --value host-certificate.service')" = inactive ]; }

step_timer() {
  local out before
  out="$(on "$AGENT/host-certificate.sh install" 2>&1)"
  check $? "host-certificate.sh install" "$out"
  wait_for 120 timer_idle   # the run that the installation itself may start
  before="$(last_run)"
  wait_for 420 timer_ran "$before" && wait_for 300 timer_idle
  check $? "the timer fires by itself" "last run at ${before:-none} us, then at $(last_run) us"
  out="$(on 'systemctl show -p Result,ExecMainStatus host-certificate.service')"
  [ "$(tr '\n' ' ' <<<"$out")" = "Result=success ExecMainStatus=0 " ]
  check $? "its run ends with 0" "$out"
}

smoke_passes() { on "$SERVER/smoke/smoke.sh --server $HOLDER" >"$TMP/smoke" 2>&1; }

step_smoke() {
  wait_for 90 smoke_passes   # DEPLOY.md: give the containers a minute first
  check $? "smoke.sh --server $HOLDER" "$(grep -c '^ok ' "$TMP/smoke") ok $(grep -v '^ok ' "$TMP/smoke")"
}

step_verify() {
  local out
  out="$(app "$SERVER" verify 2>&1)"
  check $? "workload-identity.sh verify" "$out"
  out="$(app "$AGENT" verify 2>&1)" && grep -q 'the certificate is in date and renewed' <<<"$out"
  check $? "workload-identity-agent.sh verify, with certificate and timer" "$out"
}

step_second_up() {
  local before after out
  before="$(host_part containers)"
  out="$(app "$SERVER" up 2>&1 && app "$AGENT" up 2>&1)"
  check $? "up of both apps again" "$out"
  after="$(host_part containers)"
  [ "$(grep -c . <<<"$before")" = 5 ] && [ "$before" = "$after" ]
  check $? "it restarts and recreates nothing: the same 5 containers with the same start" "$(diff <(echo "$before") <(echo "$after"))"
  ! grep -Eq 'placing|restarting|Installing|pulling' <<<"$out"
  check $? "and places, installs and fetches nothing" "$(grep -E 'placing|restarting|Installing|pulling' <<<"$out")"
}

step_lock() {
  local before after out rc dir t
  before="$(host_part containers)"
  out="$(host_part hold-lock 60 2>&1)" || { check 1 "the lock is held, as by a deploy" "$out"; return; }
  for dir in "$SERVER" "$AGENT"; do
    out="$(app "$dir" up WORKLOAD_IDENTITY_LOCK_WAIT=3 2>&1)"
    rc=$?
    [ "$rc" = 1 ] && grep -q 'nothing is changed' <<<"$out"
    check $? "${dir##*/}.sh up gives up while the lock is held, and says so" "exit $rc $out"
  done
  out="$(on "$AGENT/host-certificate.sh run" 2>&1)" && grep -q 'the lock is held' <<<"$out"
  check $? "a run of the timer does nothing meanwhile, with 0" "$out"
  on "! flock -n $ROOT/host-certificate/lock true"
  check $? "the lock is still held when the waiting up starts"
  t="$(date +%s)"
  out="$(app "$AGENT" up 2>&1)"
  check $? "an up that may wait goes on when the lock is free" "after $(($(date +%s) - t)) s"
  after="$(host_part containers)"
  [ "$before" = "$after" ]
  check $? "no container was touched" "$(diff <(echo "$before") <(echo "$after"))"
}

renewed() { local now; now="$(serial)" && [ -n "$now" ] && [ "$now" != "$1" ]; }

step_replace_ca() {
  local old ca out t before after
  old="$(serial)" && [ -n "$old" ] || { check 1 "there is a certificate to renew"; return; }
  ca="$(on "sha256sum <$ROOT/ca/devid-ca.pem")"
  out="$(on "docker exec $ISSUER /hostid replace-ca" 2>&1)" && [ "$(on "sha256sum <$ROOT/ca/devid-ca.pem")" != "$ca" ] &&
    [ "$(on "grep -c 'BEGIN CERTIFICATE' $ROOT/ca/devid-ca.pem")" = 1 ]
  check $? "replace-ca: another CA, and only that one" "$out"
  t="$(host_time)"
  wait_for 660 renewed "$old"   # nobody runs it: the timer does, every 5 minutes
  check $? "the timer alone renews the certificate, with no approval" "$(($(host_time) - t)) s after replace-ca"
  wait_for 600 timer_idle
  out="$(on 'systemctl show -p Result,ExecMainStatus host-certificate.service')"
  [ "$(tr '\n' ' ' <<<"$out")" = "Result=success ExecMainStatus=0 " ]
  check $? "its run ends with 0" "$out"
  [ "$(on "$SERVER/reenrol.sh show" 2>/dev/null | tail -n 1)" = "approvable:" ]
  check $? "no request waits for a person"
  t="$(host_time)"
  out="$(host_part logins "$t" 420 2>&1)"
  check $? "the holder logs in and gets new identities" "$out"
  before="$(host_part containers)"
  old="$(last_run)"
  wait_for 420 timer_ran "$old" && wait_for 300 timer_idle
  after="$(host_part containers)"
  [ "$(grep -c ' running ' <<<"$before")" = 5 ] && [ "$before" = "$after" ]
  check $? "the timer's next run restarts nothing more" "$(diff <(echo "$before") <(echo "$after"))"
}

poll() {   # poll PORT: about every second one line with the time, the port and the HTTP code, 000 without an answer
  while :; do
    printf '%s %s %s\n' "$(date +%s)" "$1" \
      "$(curl -q --noproxy '*' -s -m 1 -o /dev/null -w '%{http_code}' "http://$ADDRESS:$1/metrics")" >>"$TMP/poll.$1"
    sleep 0.3
  done
}
rebooted() { local now; now="$(on 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null)" && [ -n "$now" ] && [ "$now" != "$1" ]; }
all_run() { [ "$(host_part running 2>/dev/null)" = "$1" ]; }

step_reboot() {
  local boot before out t up port asked answers bad=0
  boot="$(on 'cat /proc/sys/kernel/random/boot_id')" && [ -n "$boot" ] || { check 1 "test01 says which boot this is"; return; }
  before="$(host_part running)"
  # 443 is the control: it shows that the poll sees a port of test01 as soon as Docker has published it.
  for port in 443 9987 9988 9989; do
    poll "$port" &
    POLL_PID="$POLL_PID $!"
  done
  sleep 10
  t="$(date +%s)"
  on 'sudo systemctl reboot' >/dev/null 2>&1
  wait_for 400 rebooted "$boot"
  check $? "test01 is back after a reboot" "$(($(date +%s) - t)) s"
  up="$(on 'echo $(($(date +%s) - $(cut -d. -f1 /proc/uptime)))')"
  out="$(host_part logins "${up:-0}" 600 2>&1)"
  check $? "the holder logs in again, with nobody" "$out (after the start of the kernel)"
  wait_for 120 all_run "$before"
  check $? "every container is back" "$(diff <(echo "$before") <(host_part running))"
  echo "      $(host_part login-gap "${up:-0}")"
  out="$(host_part boot 2>&1)"
  check $? "the rules were there before Docker, and the device had its group and mode" "$out"
  out="$(app "$AGENT" firewall-status 2>&1)"
  check $? "firewall-status after the reboot" "$out"
  out="$(host_part from-bridge 9987 9988 9989 2>&1)" && ! grep -vq ' answers$' <<<"$out"
  check $? "containers on another bridge and on docker0 read the metrics" "$out"
  sleep 10   # the poll goes on for a while with everything up
  # shellcheck disable=SC2086   # several numbers
  kill $POLL_PID 2>/dev/null
  # shellcheck disable=SC2086
  wait $POLL_PID 2>/dev/null
  POLL_PID=""
  out=""
  for port in 9987 9988 9989; do
    asked="$(grep -c . "$TMP/poll.$port")" answers="$(grep -cv ' 000$' "$TMP/poll.$port")"
    out="$out $port: $asked requests, $answers answered;"
    [ "$asked" -ge 30 ] && [ "$answers" = 0 ] || bad=1
  done
  check "$bad" "from the workstation no metrics port answered, before, during and after" "$out"
  awk -v t="$t" '$3 != "000" { if ($1 < t) before++; else if (gone) after++ } $3 == "000" && $1 >= t { gone++ }
    END { print before + 0, "answers before,", gone + 0, "without one,", after + 0, "again after"; exit !(before && gone && after) }' "$TMP/poll.443" >"$TMP/control"
  check $? "the same poll saw 443 go and come back" "$(cat "$TMP/control")"
  refused_from_here
  wait_for 420 timer_ran none && wait_for 300 timer_idle
  step_verify
}

step_status() {
  local out
  out="$(host_part status-json 2>&1)"
  check $? "status.json is new, with exit 0, no problems and a certificate in date" "$out"
}

step_remove() {
  local out
  out="$(app "$AGENT" firewall-remove 2>&1)"
  [ $? != 0 ] && grep -q 'Run workload-identity.sh down first' <<<"$out" && app "$AGENT" firewall-status >/dev/null 2>&1
  check $? "firewall-remove refuses while the containers are there, and the rules stay" "$out"
  out="$(on "$AGENT/host-certificate.sh remove" 2>&1)" &&
    on 'test ! -e /etc/systemd/system/host-certificate.timer && ! systemctl is-active --quiet host-certificate.timer'
  check $? "host-certificate.sh remove: no timer" "$out"
  out="$(app "$AGENT" down 2>&1 && app "$SERVER" down 2>&1)"
  check $? "down of both apps" "$out"
  out="$(host_part containers)"
  [ -z "$out" ] && on 'docker volume inspect workload-identity_hostid-state >/dev/null && docker network inspect workload-identity-edge >/dev/null'
  check $? "no container is left; the record of hosts and Caddy's network are" "$out"
  out="$(app "$AGENT" firewall-remove 2>&1)" &&
    on 'rules="$(sudo iptables -S)" && ! grep -qF WI-METRICS <<<"$rules" && test ! -e /etc/systemd/system/workload-identity-metrics-firewall.service'
  check $? "firewall-remove: no rule and no unit" "$out"
  out="$(host_part own-proxy-back 2>&1)"
  check $? "the stand-ins are stopped, and test01's own proxy runs again" "$out"
}

step_clean() {
  local out
  out="$(host_part clean 2>&1)" && on "test ! -e $W && test ! -e $ROOT"
  check $? "what the rehearsal made on test01 is gone, with the app's images; the stand-ins' images stay" "$out"
}

# --- which steps ---------------------------------------------------------------------------------

ALL="preflight files images up standins device firewall record enrol approve timer smoke verify second_up lock replace_ca reboot status remove"
NEEDED=" preflight files images up standins record enrol approve timer "   # nothing after one of these can pass without it
for step in "$@"; do
  case " $ALL clean " in
    *" $step "*) ;;
    *) echo "no step '$step'. The steps: $ALL clean" >&2; exit 2 ;;
  esac
done
[ "$#" != 0 ] || set -- $ALL

step=guard
out="$(on true 2>&1)" || { echo "REFUSED or not reached: docker@$NAME has to be test01 with $ADDRESS. $out" >&2; exit 2; }
[ -n "$TOKEN" ] || echo "NOTE  no THEORG_REGISTRY_PULL_TOKEN: up works only if hostid's image is on test01"

stopped=""
for step in "$@"; do
  if [ "$step" = remove ] && [ "$#" != 1 ] && [ "$failures" != 0 ]; then
    stopped="remove was not run, because something failed"
    break
  fi
  echo "== $step ($(date -u +%H:%M:%SZ))"
  before=$failures
  declare -F "step_$step" >/dev/null || { echo "this script has no step_$step: a bug in it" >&2; exit 2; }
  "step_$step"
  if [ "$failures" != "$before" ] && [[ "$NEEDED" = *" $step "* ]]; then
    stopped="stopped after $step, which the rest needs"
    break
  fi
done

echo "== summary: $passes passed, $failures failed${stopped:+; $stopped}$SUMMARY"
[ "$failures" = 0 ]
