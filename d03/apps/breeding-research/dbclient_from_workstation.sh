#!/bin/bash
# Runs on the workstation, not on d03: read-only access to d03's breeding-research-postgres for a
# desktop client (TablePlus, DBeaver), as a committed script instead of improvised SSH (README.md,
# Desktop client).
# Usage: dbclient_from_workstation.sh [tunnel [LOCAL_PORT] | copy-password | setup]
#   tunnel         (default) forwards 127.0.0.1:LOCAL_PORT (15432) here to the database, until Ctrl-C.
#                  The container has no host port, so its address on breeding_research_net is read
#                  from d03 at each start. Changes nothing on d03.
#   copy-password  puts the read-only login's password on the macOS clipboard; prints no value.
#   setup          sends that password on ssh's stdin to d03's `breeding-research.sh dbreadonly`,
#                  which creates or updates the login. Changes the database's roles and rights.
#                  Its rights in dsf are breeding-research's: scripts/dsf_db.py --apply, after this.
# copy-password and setup take the password from BREEDING_RESEARCH_RO_PASSWORD in their environment,
# put there by the credentials capability for this one process:
#   cd ~/local/asyla && python3 core/tools/credentials.py exec BREEDING_RESEARCH_RO_PASSWORD -- \
#     projects/asyla-hosts/d03/apps/breeding-research/dbclient_from_workstation.sh copy-password
# It is never on argv, in a file or printed. tunnel needs no password.
set -euo pipefail

D03_SSH="${D03_SSH:-docker@d03}"
# Expanded by d03's shell, not here.
# shellcheck disable=SC2088
D03_SCRIPT="${D03_SCRIPT:-~/scripts/d03/apps/breeding-research/breeding-research.sh}"
SSH=(ssh -o BatchMode=yes)
PG_CONTAINER="breeding-research-postgres"
PG_NETWORK="breeding_research_net"
PG_DB="breeding_research"
PG_DSF_DB="dsf"
PG_RO_USER="breeding_research_ro"

usage() {
  echo "Usage: $0 [tunnel [LOCAL_PORT] | copy-password | setup]" >&2
}

need_password() {
  if [ -z "${BREEDING_RESEARCH_RO_PASSWORD:-}" ]; then
    echo "[ERROR] BREEDING_RESEARCH_RO_PASSWORD is not in this process's environment. Run this through the credentials capability:" >&2
    echo "        cd ~/local/asyla && python3 core/tools/credentials.py exec BREEDING_RESEARCH_RO_PASSWORD -- $0 $1" >&2
    return 1
  fi
}

do_setup() {
  need_password setup || return
  echo "[INFO] $D03_SSH: breeding-research.sh dbreadonly"
  printf '%s\n' "$BREEDING_RESEARCH_RO_PASSWORD" | "${SSH[@]}" "$D03_SSH" "$D03_SCRIPT dbreadonly"
}

do_copy_password() {
  need_password copy-password || return
  printf '%s' "$BREEDING_RESEARCH_RO_PASSWORD" | pbcopy
  echo "[INFO] $PG_RO_USER's password is on the clipboard. Paste it into the client, then clear it: pbcopy </dev/null"
}

# The address comes from a template that prints nothing else (no environment, no arguments). Empty:
# the container is stopped or not on the network.
do_tunnel() {
  local port="${1:-15432}" ip
  if ! [[ "$port" =~ ^[1-9][0-9]{3,4}$ ]] || [ "$port" -lt 1024 ] || [ "$port" -gt 65535 ]; then
    echo "[ERROR] LOCAL_PORT must be a number from 1024 to 65535" >&2
    return 1
  fi
  if (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then
    echo "[ERROR] 127.0.0.1:$port is already in use here: perhaps this tunnel in another window (then just use it), else give another port: $0 tunnel $((port == 65535 ? 15432 : port + 1)). What holds it: lsof -nP -iTCP:$port -sTCP:LISTEN" >&2
    return 1
  fi
  if ! ip="$("${SSH[@]}" "$D03_SSH" "docker inspect -f '{{with index .NetworkSettings.Networks \"$PG_NETWORK\"}}{{.IPAddress}}{{end}}' $PG_CONTAINER" </dev/null)"; then
    echo "[ERROR] could not read $PG_CONTAINER's address from $D03_SSH (ssh failed, or there is no such container)" >&2
    return 1
  fi
  if ! [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; then
    echo "[ERROR] $PG_CONTAINER has no address on $PG_NETWORK: it is not running on $D03_SSH" >&2
    return 1
  fi
  echo "[INFO] Opening 127.0.0.1:$port -> $PG_CONTAINER ($ip:5432) through $D03_SSH"
  echo "[INFO] In the client: host 127.0.0.1, port $port, user $PG_RO_USER, database $PG_DB or $PG_DSF_DB (Danish-Swedish Farmdog)"
  echo "[INFO] Leave this window open; Ctrl-C closes the tunnel. If the client stops connecting, or \"open failed\" shows here, the container has a new address: Ctrl-C and run this again."
  # A connection of its own (no ControlMaster), so that Ctrl-C ends the forward.
  exec "${SSH[@]}" -o ControlMaster=no -o ControlPath=none -o ExitOnForwardFailure=yes \
    -o ServerAliveInterval=30 -o ServerAliveCountMax=3 -N -L "127.0.0.1:$port:$ip:5432" "$D03_SSH"
}

if ! [[ "$D03_SSH" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]*$ ]]; then
  echo "[ERROR] D03_SSH must be [user@]host of A-Z a-z 0-9 . _ @ -" >&2
  exit 1
fi
case "${1:-tunnel}:$#" in
  tunnel:0 | tunnel:1) do_tunnel ;;
  tunnel:2) do_tunnel "$2" ;;
  copy-password:1) do_copy_password ;;
  setup:1) do_setup ;;
  *) usage; exit 2 ;;
esac
