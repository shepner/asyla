#!/bin/bash
# The rules for workload-identity's metrics ports, 9987 to 9989 on d05 and d06: they have no password,
# and a port that Docker publishes goes past INPUT. Root runs a copy of this file, in /usr/local/sbin
# (lib.sh installs it with its unit, at `up`):
#
#   apply ALLOW   put the rules in. Safe at any time, also before Docker runs
#   check ALLOW   say what is missing (exit 1). Changes nothing
#   remove        take them out
#
# ALLOW is the one address that may come in from outside (d05: Prometheus, on d06), or "containers":
# only this host's own containers may (d06, where Prometheus runs). The host itself always reaches its
# ports: that traffic does not pass DOCKER-USER.
#
# RETURN, not ACCEPT: what we do not drop goes on to Docker's own rules, which let it in (measured with
# Docker 29.10.1, also from a container on another bridge). The match is on the port that was asked
# for, before Docker's DNAT, and only on packets of the one who asks.
set -u -o pipefail
CHAIN=WI-METRICS
JUMP="-p tcp -m conntrack --ctorigdstport 9987:9989 --ctdir ORIGINAL -j $CHAIN"

rules() {   # the chain as `iptables -S` prints it
  if [ "$1" = containers ]; then
    echo "-A $CHAIN -i br-+ -j RETURN"
    echo "-A $CHAIN -i docker0 -j RETURN"
  else
    echo "-A $CHAIN -s $1/32 -j RETURN"
  fi
  echo "-A $CHAIN -j DROP"
}

user_rules() { iptables -w 10 -S DOCKER-USER 2>/dev/null | grep '^-A'; }

check() {
  if [ "$(iptables -w 10 -S "$CHAIN" 2>/dev/null | grep '^-A')" != "$(rules "$1")" ]; then
    echo "the chain $CHAIN is missing or not as it should be"
  elif [ "$(user_rules | head -n 1)" != "-A DOCKER-USER $JUMP" ]; then
    echo "the jump to $CHAIN is not the first rule of DOCKER-USER"
  elif ! iptables -w 10 -S FORWARD | grep -qxF -e "-A FORWARD -j DOCKER-USER"; then
    echo "FORWARD does not go through DOCKER-USER: is Docker running, with the iptables that this host uses?"
  else
    return 0
  fi
  return 1
}

delete_jumps() {   # delete_jumps KEEP: all of ours in DOCKER-USER, but not the first KEEP rules
  local n
  # From the end, so that the numbers stay right.
  for n in $(user_rules | grep -nxF -e "-A DOCKER-USER $JUMP" | cut -d: -f1 | sort -rn); do
    [ "$n" -le "$1" ] || iptables -w 10 -D DOCKER-USER "$n" || return 1
  done
}

apply() {
  # At a boot Docker has not made DOCKER-USER yet. It keeps one that is there.
  iptables -w 10 -S DOCKER-USER >/dev/null 2>&1 || iptables -w 10 -N DOCKER-USER || return 1
  # One transaction: it empties and fills our chain and touches no other.
  { echo "*filter"; echo ":$CHAIN - [0:0]"; rules "$1"; echo "COMMIT"; } | iptables-restore -w 10 --noflush || return 1
  if [ "$(user_rules | head -n 1)" != "-A DOCKER-USER $JUMP" ]; then
    # shellcheck disable=SC2086   # words on purpose
    iptables -w 10 -I DOCKER-USER 1 $JUMP || return 1
  fi
  delete_jumps 1
}

remove() {
  delete_jumps 0 || return 1
  iptables -w 10 -S "$CHAIN" >/dev/null 2>&1 || return 0
  iptables -w 10 -F "$CHAIN" && iptables -w 10 -X "$CHAIN"
}

case "$#:${1:-}" in
  2:apply | 2:check)
    if [ "$2" != containers ] && ! [[ "$2" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
      echo "metrics-firewall: '$2' is neither an address nor \"containers\"" >&2
      exit 2
    fi
    "$1" "$2" ;;
  1:remove) remove ;;
  *) echo "usage: metrics-firewall.sh apply ALLOW | check ALLOW | remove" >&2; exit 2 ;;
esac
