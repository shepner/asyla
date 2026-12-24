#!/bin/bash
# The firewall of the dog-info page's networks on d03 (personal #2290; the plan's "gap 1"). Root runs a copy
# of this file, /usr/local/sbin/dsf-intake-firewall, from its unit dsf-intake-firewall.service, before each
# start of Docker (breeding-research.sh intake-firewall installs both). Model: workload-identity-agent's
# metrics-firewall.sh.
#
#   apply    put the rules in. Safe at any time, also before Docker runs
#   check    say what is missing (exit 1). Changes nothing
#   remove   take them out
#
# Two dsf-intake networks have a route out, each for one container and one destination. What they send
# that leaves d03 passes FORWARD, so DOCKER-USER, where only a new TCP connection to the one destination
# and the answers to it go on to Docker's own rules; the rest is dropped: the internet, the LAN, the other
# ports of that destination host, UDP and ICMP, d03's published ports (DNAT'd, so FORWARD too) and DNS:
#   dsf-intake-egress (bridge br-dsf-egress, intake-page alone): theOrg's model broker on ws02,
#     10.0.0.150:8790.
#   dsf-intake-mail (bridge br-dsf-mail, intake-backend alone; #2290 phase C): theOrg's mail relay on d06,
#     10.0.0.65:2587 (SMTP submission, STARTTLS and AUTH).
# A third, dsf-sheet-out (bridge br-dsf-sout, intake-sheet-relay alone; asyla #2472), goes to Google, whose
#   addresses change: a new TCP connection to port 443 of any address that is not private (the LAN, Docker,
#   the VPN, link-local, loopback). Which host names it passes is the relay's own rule (intake-sheet-relay.conf).
# No bridge reaches another's destination: each RETURN names its bridge (-i). Nothing that comes in on any
# dsf-intake or dsf-sheet bridge (br-dsf-+) reaches d03 itself (INPUT): sshd, DNS and the rest. The other
# networks (four dsf-intake, three dsf-sheet) are internal: Docker gives them no route out at all.
#
# The jumps are appended, never put first: workload-identity's metrics-firewall checks that its jump is
# DOCKER-USER's first rule. RETURN, not ACCEPT, as there: what is not dropped goes on to Docker's rules.
# The rules are written as `iptables -S` prints them, so that check compares them line by line.
set -u -o pipefail
CHAIN=DSF-INTAKE
HOST_CHAIN=DSF-INTAKE-HOST
EGRESS=br-dsf-egress
BROKER=10.0.0.150
BROKER_PORT=8790
MAIL=br-dsf-mail
RELAY=10.0.0.65
RELAY_PORT=2587
SHEET=br-dsf-sout
PRIVATE=(10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 127.0.0.0/8)
USER_JUMPS=("-A DOCKER-USER -i $EGRESS -j $CHAIN" "-A DOCKER-USER -o $EGRESS -j $CHAIN"
  "-A DOCKER-USER -i $MAIL -j $CHAIN" "-A DOCKER-USER -o $MAIL -j $CHAIN"
  "-A DOCKER-USER -i $SHEET -j $CHAIN" "-A DOCKER-USER -o $SHEET -j $CHAIN")
INPUT_JUMP="-A INPUT -i br-dsf-+ -j $HOST_CHAIN"

rules() {        # DSF-INTAKE, as `iptables -S` prints it
  local net
  echo "-A $CHAIN -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
  echo "-A $CHAIN -d $BROKER/32 -i $EGRESS -p tcp -m tcp --dport $BROKER_PORT -m conntrack --ctstate NEW -j RETURN"
  echo "-A $CHAIN -d $RELAY/32 -i $MAIL -p tcp -m tcp --dport $RELAY_PORT -m conntrack --ctstate NEW -j RETURN"
  for net in "${PRIVATE[@]}"; do echo "-A $CHAIN -d $net -i $SHEET -j DROP"; done
  echo "-A $CHAIN -i $SHEET -p tcp -m tcp --dport 443 -m conntrack --ctstate NEW -j RETURN"
  echo "-A $CHAIN -j DROP"
}

host_rules() {   # DSF-INTAKE-HOST
  echo "-A $HOST_CHAIN -m conntrack --ctstate RELATED,ESTABLISHED -j RETURN"
  echo "-A $HOST_CHAIN -j DROP"
}

chain_rules() { iptables -w 10 -S "$1" 2>/dev/null | grep '^-A'; }

count() { chain_rules "$1" | grep -cxF -e "$2"; }   # how often rule $2 is in chain $1

check() {
  local j
  if [ "$(chain_rules "$CHAIN")" != "$(rules)" ]; then
    echo "the chain $CHAIN is missing or not as it should be"
    return 1
  fi
  if [ "$(chain_rules "$HOST_CHAIN")" != "$(host_rules)" ]; then
    echo "the chain $HOST_CHAIN is missing or not as it should be"
    return 1
  fi
  for j in "${USER_JUMPS[@]}"; do
    if [ "$(count DOCKER-USER "$j")" != 1 ]; then
      echo "DOCKER-USER does not have the rule \"$j\" exactly once"
      return 1
    fi
  done
  if [ "$(count INPUT "$INPUT_JUMP")" != 1 ]; then
    echo "INPUT does not have the rule \"$INPUT_JUMP\" exactly once"
    return 1
  fi
  if ! iptables -w 10 -S FORWARD | grep -qxF -e "-A FORWARD -j DOCKER-USER"; then
    echo "FORWARD does not go through DOCKER-USER: is Docker running, with the iptables that this host uses?"
    return 1
  fi
}

# prune CHAIN RULE KEEP: delete RULE from CHAIN, all but its first KEEP copies. From the end, so that the
# numbers stay right.
prune() {
  local n
  for n in $(chain_rules "$1" | grep -nxF -e "$2" | cut -d: -f1 | tail -n +"$(($3 + 1))" | sort -rn); do
    iptables -w 10 -D "$1" "$n" || return 1
  done
}

# ensure_jump CHAIN RULE: RULE exactly once in CHAIN; appended when it is missing.
ensure_jump() {
  if [ "$(count "$1" "$2")" = 0 ]; then
    # shellcheck disable=SC2086   # words on purpose
    iptables -w 10 -A "$1" ${2#"-A $1 "} || return 1
  fi
  prune "$1" "$2" 1
}

apply() {
  local j
  # At a boot Docker has not made DOCKER-USER yet. It keeps one that is there. When -N fails, look again:
  # another unit can have made it in between (metrics-firewall did, 2026-12-23: no rules for 28 hours, #2505).
  iptables -w 10 -S DOCKER-USER >/dev/null 2>&1 || iptables -w 10 -N DOCKER-USER ||
    iptables -w 10 -S DOCKER-USER >/dev/null || return 1
  # One transaction: it empties and fills our two chains and touches no other.
  { echo "*filter"; echo ":$CHAIN - [0:0]"; echo ":$HOST_CHAIN - [0:0]"; rules; host_rules; echo "COMMIT"; } |
    iptables-restore -w 10 --noflush || return 1
  for j in "${USER_JUMPS[@]}"; do ensure_jump DOCKER-USER "$j" || return 1; done
  ensure_jump INPUT "$INPUT_JUMP"
}

remove() {
  local j c
  for j in "${USER_JUMPS[@]}"; do prune DOCKER-USER "$j" 0 || return 1; done
  prune INPUT "$INPUT_JUMP" 0 || return 1
  for c in "$CHAIN" "$HOST_CHAIN"; do
    iptables -w 10 -S "$c" >/dev/null 2>&1 || continue
    iptables -w 10 -F "$c" && iptables -w 10 -X "$c" || return 1
  done
}

case "$#:${1:-}" in
  1:apply | 1:check | 1:remove) "$1" ;;
  *) echo "usage: dsf-intake-firewall.sh apply | check | remove" >&2; exit 2 ;;
esac
