#!/bin/bash
# theOrg's workload-identity, the agent's side, on d03, d05 and d06 (asyla #1745; d03: asyla #2272): SPIRE's agent, and through
# theOrg's host-certificate.sh beside this file the host's certificate. No secret here; the host's key
# stays in its TPM. As the user docker:
#
#   up                place what changed, put in the firewall of the metrics ports, fetch missing images, and
#                     start the agent if this host has a certificate. Restarts only what its files changed for.
#                     With a certificate that has ended: starts the agent, says what to do, and 1
#   enrol             a new or rebuilt host: what up does, then host-certificate.sh enrol, which asks for the
#                     first certificate, waits up to 2 hours for its approval and starts the agent
#   verify            read-only: the agent, the certificate, its timer and last run, the firewall. 0 also
#                     before the first certificate, and says so
#   status            the same things to read, and no judgement
#   down              remove the agent's container. Its volumes stay, and the timer, which leaves it down
#   images            for build_host.py on a replica: fetch what is missing, under the lock
#   firewall-status   are the rules there, now and after a reboot
#   firewall-remove   take them out, and their unit. Refuses while this app or d05's workload-identity
#                     has a container, also a stopped one
#
# NOTHING HERE installs or starts host-certificate.timer. Only `./host-certificate.sh install` does, once the
# operator has approved its schedule for this host, and after enrol.
#
# On a host that is not the one in host-certificate.conf (a replica) up places files and fetches images, starts
# nothing, installs nothing and exits 0. WORKLOAD_IDENTITY_REHEARSAL=test01 makes test01 behave as a real
# host; on any other host it does nothing.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
. "$HERE/lib.sh" || exit 1

# host-certificate.sh calls it with its copy of the same settings. The name of the env file is not in what compose
# compares (Compose 5.8.1), so neither recreates the other's container.
AGENT=(docker compose --env-file "$SETTINGS" -f "$HERE/compose.yml")
CONF="$ROOT/spire/agent.conf"
CRT="$ROOT/devid/devid.crt"
STATUS="$ROOT/host-certificate/status.json"

has_certificate() { openssl x509 -in "$CRT" -noout 2>/dev/null; }

# Says when the certificate ended and what to do, or returns 1. Without a new one the agent cannot attest.
certificate_ended() {
  local end
  ! openssl x509 -in "$CRT" -noout -checkend 0 >/dev/null 2>&1 || return 1
  end="$(openssl x509 -in "$CRT" -noout -enddate 2>/dev/null)" || return 1
  echo "the certificate ended at ${end#*=}, so this host has to be approved: the run \"re-enrol hosts\" in asyla's maintenance pipeline"
}

# All that has to be there before a container starts. The lock is held afterwards.
prepare() {
  [ "$MODE" = replica ] || need_tpm
  take_lock
  [ "$MODE" = replica ] || ensure_firewall
  pull_missing "${AGENT[@]}" --profile host-certificate
  # devid/ too: Docker would make it, and then it would be root's.
  mkdir -p "$ROOT/spire" "$ROOT/devid" || fail "cannot make $ROOT/spire and $ROOT/devid"
  place "$HERE/spire/agent.conf" "$CONF"
}

do_up() {
  local ended
  prepare
  if [ "$MODE" = replica ]; then
    replica_says "the files and images are here; no agent, no firewall and no timer"
  elif ! has_certificate; then
    info "this host has no certificate yet, so the agent is not started. The next step is: workload-identity-agent.sh enrol"
  elif ended="$(certificate_ended)"; then
    # Started, because the timer restarts for the new certificate only what is up. Not waited for, and not
    # restarted for a new agent.conf: one that still runs has identities for up to an hour, and would lose them.
    "${AGENT[@]}" up -d --no-deps spire-agent || fail "spire-agent does not start, and $ended"
    fail "$ended. The agent is started and cannot attest before that. host-certificate.timer asks for the new certificate and restarts the agent for it; without the timer, run enrol"
  else
    # devid.crt is the timer's to restart for: one restart for each certificate.
    start_service spire-agent "$CONF" "${AGENT[@]}"
    info "the agent runs"
  fi
}

do_enrol() {
  local addresses
  [ "$MODE" != replica ] || fail "enrol: $(hostname -s) is not $HOST. Not on a replica"
  if [ "$MODE" = rehearsal ]; then
    addresses="$(getent ahostsv4 spiffe.asyla.org | cut -d' ' -f1 | sort -u)"
    [ "$addresses" = 127.0.0.1 ] || [ "$addresses" = "$METRICS_ADDRESS" ] ||
      fail "enrol: in a rehearsal spiffe.asyla.org has to be this machine, and it is ${addresses:-nothing}"
  fi
  prepare
  exec 9>&-   # host-certificate.sh takes the lock itself, and gives it back while it waits for a person
  "$HERE/host-certificate.sh" enrol
}

do_verify() {
  local problems=() p id state started health
  if [ "$MODE" = replica ]; then verify_replica "${AGENT[@]}"; return; fi
  if ! p="$(firewall_check)"; then problems+=("firewall: $p"); fi
  if p="$(settings_problem)"; then problems+=("$p"); fi
  if [ ! -e "$CRT" ]; then
    if [ "${#problems[@]}" = 0 ]; then
      info "not enrolled: this host has no certificate yet, and the agent does not run. The next step is: enrol"
      return
    fi
  else
    cmp -s "$HERE/spire/agent.conf" "$CONF" || problems+=("$CONF is not the repo's: run up")
    if p="$(certificate_ended)"; then
      problems+=("$p")
      # Its health and its metrics can only follow from that. But the timer starts no agent that is down.
      if ! look_at spire-agent "${AGENT[@]}"; then
        problems+=("docker does not say how spire-agent is")
      elif [ "$state" != running ] && [ "$state" != restarting ]; then
        problems+=("spire-agent is $state, and the timer leaves it so: run up")
      fi
    else
      has_certificate || problems+=("$CRT is not a certificate")
      if p="$(service_problem spire-agent "$CONF" "${AGENT[@]}")"; then problems+=("$p"); fi
      if p="$(metrics_problem 9989)"; then problems+=("$p"); fi
    fi
    if ! systemctl is-enabled --quiet host-certificate.timer 2>/dev/null || ! systemctl is-active --quiet host-certificate.timer; then
      problems+=("host-certificate.timer does not run, so the certificate ends within a day: host-certificate.sh install, once its schedule is approved")
    elif [ -z "$(find "$STATUS" -mmin -20 2>/dev/null)" ]; then
      problems+=("the timer's last run is more than 20 minutes ago, or there was none")
    elif grep -q '^  "exit": 1,$' "$STATUS"; then
      problems+=("the timer's last run failed: host-certificate.sh status")
    fi
  fi
  for p in ${problems[@]+"${problems[@]}"}; do echo "[ERROR] $p" >&2; done
  [ "${#problems[@]}" = 0 ] || fail "verify: ${#problems[@]} problem(s) on $(hostname -s)"
  info "the agent is healthy, the certificate is in date and renewed, the metrics ports are behind the firewall"
}

do_status() {
  local p
  info "$(hostname -s): $MODE, from the settings for $HOST"
  if p="$(firewall_check)"; then info "firewall: in place"; else info "firewall: $p"; fi
  if p="$(settings_problem)"; then info "settings: $p"; fi
  "${AGENT[@]}" ps -a
  if [ -e "$SETTINGS_COPY" ]; then "$HERE/host-certificate.sh" status; fi
}

do_down() {
  take_lock
  # Not `compose down`: the holders mount the agent's volume.
  "${AGENT[@]}" rm --stop --force spire-agent || fail "the agent is not removed"
  info "the agent is down until up. The timer reports it and leaves it so"
}

do_firewall_status() {
  local p
  [ "$MODE" != replica ] || { replica_says "no firewall of ours here"; return; }
  p="$(firewall_check)" || fail "firewall of the metrics ports: $p"
  info "the metrics ports 9987-9989 are open for $FIREWALL_ALLOW only, now and after a reboot"
}

do_firewall_remove() {
  local project names
  take_lock
  # Not the filter publish=: it finds running containers only (Docker 29.10.1), and a stopped or restarting one
  # has its port again at its next start.
  for project in workload-identity workload-identity-agent; do
    names="$(docker ps -a --filter "label=com.docker.compose.project=$project" --format '{{.Names}}')" ||
      fail "docker does not say which containers $project has. Nothing is removed"
    [ -z "$names" ] || fail "$project still has containers, running or not, and its metrics ports need the firewall: $(echo "$names" | xargs). Run $project.sh down first"
  done
  if [ -e "$FIREWALL_UNIT" ]; then
    sudo systemctl disable "$FIREWALL_NAME.service" || fail "$FIREWALL_NAME.service is not disabled"
  fi
  if [ -e "$FIREWALL_BIN" ]; then
    sudo "$FIREWALL_BIN" remove || fail "the rules are not removed"
  fi
  sudo rm -f "$FIREWALL_UNIT" "$FIREWALL_BIN" && sudo systemctl daemon-reload || fail "the unit's files are not removed"
  info "the firewall of the metrics ports is removed"
}

usage() {
  echo "usage: workload-identity-agent.sh up | enrol | verify | status | down | images | firewall-status | firewall-remove" >&2
  exit 2
}

[ "$#" = 1 ] || usage
case "$1" in
  up | enrol | verify | status | down | images | firewall-status | firewall-remove) need_docker_user ;;
  *) usage ;;
esac
case "$1" in
  up) do_up ;;
  enrol) do_enrol ;;
  verify) do_verify ;;
  status) do_status ;;
  down) do_down ;;
  # Nothing on stdout: build_host.py probes each name that it reads with a shell, and these images have none.
  images) { take_lock; pull_missing "${AGENT[@]}" --profile host-certificate; } >&2 ;;
  firewall-status) do_firewall_status ;;
  firewall-remove) do_firewall_remove ;;
esac
