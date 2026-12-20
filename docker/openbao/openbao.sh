#!/bin/bash
# One OpenBao raft node on each of d04, d05 and d06 (asyla hub decisions/secrets-in-openbao.md,
# "Seal: the static seal"; nodes: "Keep d04/d05/d06", TLS: "Self-signed per node", the operator,
# 2026-12-20). The official image, the built-in static seal, raft storage, one self-signed
# certificate per node.
# Usage: openbao.sh SWITCH   Shared by the three hosts: ~/scripts/<host>/apps/openbao/openbao.sh is
# a symlink here.
#
#   tls-init       Make this node's TLS key and self-signed certificate if it has none (the host's
#                  openssl; 10 years; CN openbao; DNS:openbao, DNS:<host>, IP:<address>): the key at
#                  /etc/asyla/openbao/tls/key.pem (62100, 600), the certificate beside it. Prints the
#                  PUBLIC certificate only, on stdout, made now or already there, to commit as
#                  docker/openbao/certs/<host>.pem. The key never leaves the node.
#   cutover-allow  Create the flag /mnt/docker/openbao/cutover-ok, without which up starts nothing.
#   up             Start the node. Starts nothing, printing one "refused: ..." line and exiting 0 (a
#                  non-zero up stops a whole host build), when: this host is not in nodes.conf, the
#                  flag is missing, the seal key is missing or not 64 hex characters without a
#                  newline (never printed), this node's TLS key or certificate is missing, its
#                  certificate is not the committed one, or any node's certificate is not committed.
#                  Else renders /mnt/docker/openbao/config/ and runs docker compose up -d.
#   verify         Read-only. Without the flag: "not cut over", exit 0. Else reads sys/health and
#                  sys/seal-status at https://<address>:8200 as the name openbao, trusting only the
#                  committed certificates; prints type, initialized, sealed, version, storage_type,
#                  recovery_seal and the HA role; exit 1 unless static, initialized, unsealed, 2.7.4,
#                  raft and recovery_seal.
#   config         Print the openbao.hcl up would write (read-only; it holds no secret).
#   status | logs | down
#
# Files: the seal key /etc/asyla/openbao/seal.key is the host spec's [[secret]] (GitLab variable
# OPENBAO_STATIC_SEAL_KEY, owner 62100, mode 600), installed by build_host.py's secrets phase. It and
# the TLS key are outside /mnt/docker, so the NAS mirror never holds them. Rendered config goes to
# /mnt/docker/openbao/config/ (an untracked file under ~/scripts/<host>/ is deleted by
# update_scripts.sh). Raft's data: /mnt/docker/openbao/data (62100, 700).
#
# Test-only overrides (scripts/tests/test_openbao_sh.sh and a test01 rehearsal; never set on d04 to
# d06): OPENBAO_ETC_DIR and OPENBAO_ROOT_DIR move those two folders (compose.yml names the real
# ones); OPENBAO_NODES_CONF names another nodes.conf and OPENBAO_NODE another node name than
# `hostname -s`, so a host that is no node can stand in for one.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
NODES_CONF="${OPENBAO_NODES_CONF:-$SCRIPT_DIR/nodes.conf}"
CERTS_DIR="$SCRIPT_DIR/certs"
TEMPLATE="$SCRIPT_DIR/openbao.hcl.tmpl"
COMPOSE="$SCRIPT_DIR/compose.yml"

ETC_DIR="${OPENBAO_ETC_DIR:-/etc/asyla/openbao}"
ROOT_DIR="${OPENBAO_ROOT_DIR:-/mnt/docker/openbao}"
SEAL_KEY="$ETC_DIR/seal.key"
TLS_DIR="$ETC_DIR/tls"
TLS_KEY="$TLS_DIR/key.pem"
TLS_CERT="$TLS_DIR/cert.pem"
CONFIG_DIR="$ROOT_DIR/config"
DATA_DIR="$ROOT_DIR/data"
FLAG="$ROOT_DIR/cutover-ok"

# The seal key's id: one key for all three nodes, so one id, here. A rotation changes it and adds
# previous_key_id/previous_key (secrets-vault docs/seal-static.md).
SEAL_KEY_ID="2026-12"
RUN_UID=62100
WANT_VERSION="2.7.4"
CERT_DAYS=3650
TLS_NAME="openbao"

NODE="${OPENBAO_NODE:-$(hostname -s)}"

info() { echo "[openbao] $*" >&2; }
die() { echo "[openbao] ERROR: $*" >&2; exit 1; }
# A start that must not stop the host build: one line on stdout, exit 0.
refuse() { echo "refused: $*"; exit 0; }

# nodes.conf: NODE ADDRESS lines. A malformed file stops every switch.
NODES=()
ADDRS=()
# The address of node $1 from nodes.conf, or nothing.
addr_of() { local i; for i in "${!NODES[@]}"; do [ "${NODES[$i]}" != "$1" ] || { echo "${ADDRS[$i]}"; return; }; done; }
[ -f "$NODES_CONF" ] || die "no $NODES_CONF"
while read -r n a rest; do
  case "$n" in ''|'#'*) continue ;; esac
  if ! [[ "$n" =~ ^[a-z][a-z0-9-]*$ && "$a" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ && -z "$rest" ]] || [ -n "$(addr_of "$n")" ]; then
    die "$NODES_CONF: bad or repeated line: $n $a $rest"
  fi
  NODES+=("$n")
  ADDRS+=("$a")
done < "$NODES_CONF"
[ "${#NODES[@]}" -ge 3 ] || die "$NODES_CONF: fewer than three nodes"

ADDR="$(addr_of "$NODE")"
is_node() { [ -n "$ADDR" ]; }
peers() { local n; for n in "${NODES[@]}"; do [ "$n" = "$NODE" ] || echo "$n"; done; }

compose() { OPENBAO_ADDR="$ADDR" docker compose -f "$COMPOSE" "$@"; }

# The seal key: present, exactly 64 bytes, all hex (so no newline). Read through sudo (it is 62100's,
# mode 600); nothing of it is printed.
seal_key_ok() {
  local size
  sudo test -f "$SEAL_KEY" 2>/dev/null || return 1
  size="$(sudo wc -c "$SEAL_KEY" 2>/dev/null | awk '{print $1}')" || return 1
  [ "$size" = "64" ] || return 1
  sudo grep -Eqx '[0-9a-fA-F]{64}' "$SEAL_KEY" >/dev/null 2>&1
}

# Why the certificates do not allow a start, or nothing when they do.
certs_problem() {
  local n
  sudo test -s "$TLS_KEY" 2>/dev/null || { echo "no TLS key at $TLS_KEY (run tls-init)"; return; }
  [ -s "$TLS_CERT" ] || { echo "no certificate at $TLS_CERT (run tls-init)"; return; }
  for n in "${NODES[@]}"; do
    if ! [ -s "$CERTS_DIR/$n.pem" ] || ! openssl x509 -in "$CERTS_DIR/$n.pem" -noout >/dev/null 2>&1; then
      echo "the certificate of $n is not committed (docker/openbao/certs/$n.pem)"
      return
    fi
  done
  cmp -s "$TLS_CERT" "$CERTS_DIR/$NODE.pem" || echo "this node's certificate is not the committed docker/openbao/certs/$NODE.pem"
}

render_hcl() {
  local tmpl join="" p
  tmpl="$(cat "$TEMPLATE")"
  for p in $(peers); do
    join+="  retry_join {"$'\n'
    join+="    leader_api_addr       = \"https://$(addr_of "$p"):8200\""$'\n'
    join+="    leader_ca_cert_file   = \"/openbao/config/peers/$p.pem\""$'\n'
    join+="    leader_tls_servername = \"$TLS_NAME\""$'\n'
    join+="  }"$'\n'
  done
  tmpl="${tmpl//@NODE_ID@/$NODE}"
  tmpl="${tmpl//@ADDR@/$ADDR}"
  tmpl="${tmpl//@SEAL_KEY_ID@/$SEAL_KEY_ID}"
  tmpl="${tmpl//@RETRY_JOIN@/$join}"
  printf '%s\n' "$tmpl"
}

render_config() {
  local p
  mkdir -p "$CONFIG_DIR/peers"
  render_hcl > "$CONFIG_DIR/openbao.hcl.tmp"
  chmod 644 "$CONFIG_DIR/openbao.hcl.tmp"
  mv "$CONFIG_DIR/openbao.hcl.tmp" "$CONFIG_DIR/openbao.hcl"
  for p in $(peers); do
    install -m 644 "$CERTS_DIR/$p.pem" "$CONFIG_DIR/peers/$p.pem"
  done
}

do_tls_init() {
  local have_key=0 have_cert=0
  is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
  command -v openssl >/dev/null 2>&1 || die "no openssl on $NODE"
  sudo test -s "$TLS_KEY" 2>/dev/null && have_key=1
  [ -s "$TLS_CERT" ] && have_cert=1
  if [ "$have_key$have_cert" = "01" ] || [ "$have_key$have_cert" = "10" ]; then
    die "only one of $TLS_KEY and $TLS_CERT exists; refusing to replace it (move both away to make a new pair)"
  fi
  if [ "$have_key" = "0" ]; then
    info "making $NODE's TLS key and self-signed certificate ($CERT_DAYS days, $TLS_NAME, $NODE, $ADDR)"
    sudo install -d -o "$RUN_UID" -g "$RUN_UID" -m 755 "$ETC_DIR" "$TLS_DIR"
    # shellcheck disable=SC2016
    sudo sh -c 'umask 077 && openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -noenc \
        -days "$1" -subj "/CN=$2" -addext "subjectAltName=DNS:$2,DNS:$3,IP:$4" \
        -keyout "$5.tmp" -out "$6.tmp"' sh "$CERT_DAYS" "$TLS_NAME" "$NODE" "$ADDR" "$TLS_KEY" "$TLS_CERT" >/dev/null 2>&1 \
      || die "openssl could not make the key and certificate"
    sudo chown "$RUN_UID:$RUN_UID" "$TLS_KEY.tmp" "$TLS_CERT.tmp"
    sudo chmod 600 "$TLS_KEY.tmp"
    sudo chmod 644 "$TLS_CERT.tmp"
    sudo mv "$TLS_KEY.tmp" "$TLS_KEY"
    sudo mv "$TLS_CERT.tmp" "$TLS_CERT"
  else
    info "$NODE already has its TLS key and certificate; printing the certificate"
  fi
  info "commit what follows as docker/openbao/certs/$NODE.pem"
  cat "$TLS_CERT"
}

do_cutover_allow() {
  is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
  mkdir -p "$ROOT_DIR"
  touch "$FLAG"
  echo "cutover-ok set on $NODE: up starts the node once the seal key and the certificates check out"
}

do_up() {
  local why
  is_node || refuse "$NODE is not an OpenBao node (nodes.conf)"
  [ -e "$FLAG" ] || refuse "not cut over (no $FLAG; cutover-allow sets it)"
  seal_key_ok || refuse "the seal key $SEAL_KEY is missing or not 64 hex characters without a newline"
  why="$(certs_problem)"
  [ -z "$why" ] || refuse "$why"
  render_config
  sudo install -d -o "$RUN_UID" -g "$RUN_UID" -m 700 "$DATA_DIR"
  compose up -d
}

do_verify() {
  local bundle rc=0
  if ! is_node; then echo "not an OpenBao node: $NODE"; return 0; fi
  if ! [ -e "$FLAG" ]; then echo "not cut over"; return 0; fi
  bundle="$(mktemp)"
  verify_with "$bundle" || rc=$?
  rm -f "$bundle"
  return "$rc"
}

# verify's reads, trusting only the committed certificates (gathered into $1).
verify_with() {
  local bundle="$1" health seal n
  for n in "${NODES[@]}"; do
    [ -s "$CERTS_DIR/$n.pem" ] || { echo "verify: FAIL: docker/openbao/certs/$n.pem is not committed"; return 1; }
    cat "$CERTS_DIR/$n.pem" >> "$bundle"
  done
  health="$(curl -sS --max-time 10 --cacert "$bundle" --resolve "$TLS_NAME:8200:$ADDR" \
    "https://$TLS_NAME:8200/v1/sys/health?standbyok=true")" || { echo "verify: FAIL: no answer from https://$ADDR:8200 as $TLS_NAME"; return 1; }
  seal="$(curl -sS --max-time 10 --cacert "$bundle" --resolve "$TLS_NAME:8200:$ADDR" \
    "https://$TLS_NAME:8200/v1/sys/seal-status")" || { echo "verify: FAIL: no seal-status from https://$ADDR:8200"; return 1; }
  python3 -c '
import json, sys
want_version = sys.argv[3]
try:
    health, seal = json.loads(sys.argv[1]), json.loads(sys.argv[2])
except ValueError:
    print("verify: FAIL: an answer is not JSON"); sys.exit(1)
# A sealed node answers standby: true too (the test01 rehearsal): no role unless unsealed.
role = "-" if health.get("sealed") or not health.get("initialized") else "standby" if health.get("standby") else "active"
shown = {k: seal.get(k) for k in ("type", "initialized", "sealed", "version", "storage_type", "recovery_seal")}
shown["ha_role"] = role
for k, v in shown.items():
    print(f"{k}: {json.dumps(v)}")
want = {"type": "static", "initialized": True, "sealed": False, "version": want_version,
        "storage_type": "raft", "recovery_seal": True}
bad = [k for k, v in want.items() if shown[k] != v]
if bad:
    print("verify: FAIL: " + ", ".join(f"{k} {json.dumps(shown[k])} (want {json.dumps(want[k])})" for k in bad))
    sys.exit(1)
print("verify: ok (static seal, raft, %s, %s)" % (shown["version"], role))
' "$health" "$seal" "$WANT_VERSION"
}

[ "$#" -eq 1 ] || die "usage: openbao.sh tls-init|cutover-allow|up|verify|config|status|logs|down"
case "$1" in
  tls-init)       do_tls_init ;;
  cutover-allow)  do_cutover_allow ;;
  up)             do_up ;;
  verify)         do_verify ;;
  config)
    is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
    render_hcl ;;
  status)
    is_node || { echo "not an OpenBao node: $NODE"; exit 0; }
    compose ps ;;
  logs)
    is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
    compose logs --tail 200 ;;
  down)
    is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
    compose down ;;
  *) die "unknown switch: $1" ;;
esac
