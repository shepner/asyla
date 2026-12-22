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
#   config [shamir|migrate]  Print the openbao.hcl up would write; with shamir, up-shamir's (no seal
#                  block); with migrate, migrate-in's migrate.hcl (read-only; none holds a secret).
#   status | logs
#   down           Stop and remove this node's container (docker compose down of the project openbao:
#                  no -v, no image removal; data/, config/, the seal key, the TLS key and the markers
#                  stay). With no container: "already down", exit 0.
#   restart        docker compose restart of this node's container, then polls sys/health?standbyok=true
#                  (committed certificates, name openbao) until it answers and, while sealed, a little
#                  longer for the static seal's auto-unseal; prints "restart: ok: <node> answers,
#                  unsealed" or "..., sealed" (exit 0 both: verify judges). Refuses (exit 2) with no
#                  container (up starts one); no answer at all is a FAIL, exit 1.
#
# The cutover window (secrets-vault docs/production-cutover.md B3-B8; the order the test01 drill
# proved, secrets-vault scripts/static-drill/host.sh): on the one node that takes the old data,
#   cutover-allow, migrate-in SRC_DIR, up-shamir, seal-migrate (or seal-restart, the migrate unseal
#   from where the key is, seal-confirm), then up as usual (and fingerprint,
#   snapshot at any time). The other nodes: cutover-allow, up (empty data, retry_join).
# Each refuses on a wrong state with one "refused: ..." line on stdout and exit 2 (these are the
# operator's steps, never a build's start: a non-zero exit stops the window). A secret (the old
# Shamir key, a token) comes from a file of mode 600 (or 400) named as the last argument, or as one
# line on stdin when that argument is - or absent (app_switch.sh VAR, or a pipe); never an argument
# itself. It must be one line without " or \ (it goes into a JSON body); it is never printed.
#   migrate-in SRC_DIR  SRC_DIR (absolute, outside data/) holds a copy of the old 2.6.2 file
#                  storage: every folder of it, its dotfiles (.unseal_key, .root_token) not (owner
#                  62100). That is auth, core, logical and sys: auth/ holds the auth methods' own
#                  entries (userpass users, approle and jwt roles); a copy of core, sys and logical
#                  only kept the methods and lost those (the test01 rehearsal, 2026-12-20). Refuses
#                  unless this is a node, the flag is set, SRC_DIR has those four folders and no
#                  dotfile, no openbao container runs and data/ is empty. Renders config/migrate.hcl
#                  (storage_source file /src, storage_destination raft /openbao/data with this
#                  node_id, cluster_addr) and runs `bao operator migrate` once, in a throwaway
#                  container of compose.yml's pinned image, as 62100, with no network (the marker
#                  migrate-started written first); passes only on its "Success!" line. Then sets SRC_DIR mode 000 (nothing reads the old copy again;
#                  the migration's lock, core/migration, is removed by it when done: the rehearsal
#                  found no file left) and writes the marker migrate-done. Prints one summary line
#                  (the number of keys copied). Run again after success: "already done", exit 0.
#   up-shamir      Start the migrated node with the Shamir seal it brought: the config WITHOUT the
#                  seal "static" block (config shamir), the container recreated. Refuses unless
#                  migrate-done is there, seal-migrate-done is not, and data/ is not empty, and as
#                  up does (flag, seal key, certificates). Starts sealed; seal-migrate unseals it.
#   seal-migrate [KEY_FILE|-]  The old Shamir key (file or stdin). Refuses unless migrate-done is
#                  there and as up does. Against the node (committed certificates, name openbao):
#                  a sealed Shamir node is unsealed with {"key":...}; then the normal config (seal
#                  "static") is rendered and the container recreated; once it reports sealed with
#                  migration pending, {"key":...,"migrate":true} goes as a JSON body on curl's stdin to
#                  sys/unseal; then it waits until unsealed and passes only on type static with
#                  recovery_seal true (the Shamir key is now the recovery key), writing
#                  seal-migrate-done. Resumes a pending migration; "already done" when the node is
#                  static, unsealed and recovery_seal. up refuses while migrate-done is there without
#                  seal-migrate-done (data/ then holds Shamir-sealed data; a marker, since reading the
#                  seal type from raft needs the server).
#   seal-restart   seal-migrate's first half without the key, for when the migrate unseal comes from
#                  elsewhere (a workflow that holds the old key). Refuses where seal-migrate-done
#                  exists, and unless migrate-done is there, data/ is not empty, and as up does.
#                  Renders the normal config (seal "static"), recreates the container and waits until
#                  sys/seal-status (committed certificates, name openbao) reports sealed with a
#                  migration pending; prints type, sealed, migration (expect static, true, true).
#                  Already pending: says so, exit 0, nothing restarted. Already unsealed on the
#                  static seal: refused (run seal-confirm). Next: {"key":...,"migrate":true} to
#                  sys/unseal, from where the key is, then seal-confirm.
#   seal-confirm   Reads sys/seal-status (up to 15 times, 2 s apart); passes only on type static,
#                  sealed false, migration false, recovery_seal true, then writes seal-migrate-done
#                  (up then starts the node, as after seal-migrate). Otherwise prints the observed
#                  state, exit 1, no marker. Refuses unless this is a node, the flag and migrate-done
#                  are there. Again after success: "already confirmed", exit 0. Neither reads a key.
#   fingerprint TARGET [TOKEN_FILE|-]  TARGET is node (this node, committed certificates, name
#                  openbao) or an https:// URL with system trust (https://vault.asyla.org, the old
#                  vault before the cutover). Counts through fingerprint.py, never values: auth
#                  methods and secret mounts (path, type), the number of ACL policies, and per kv
#                  mount the leaf keys listed recursively. One line per item, stable order: diff a
#                  before against an after.
#   snapshot DEST_DIR [TOKEN_FILE|-]  A raft snapshot of the cluster through this node
#                  (GET sys/storage/raft/snapshot, what `bao operator raft snapshot save` calls) into
#                  DEST_DIR/openbao-<node>-<UTC time>.snap, mode 600 (DEST_DIR made, mode 700, when its
#                  parent is writable); prints its path, size and sha256.
#                  Refuses unless the node answers unsealed. A snapshot is restored only on test01
#                  (the drill's dr-snapshot-restore step), never onto a running node.
#                  A DEST_DIR under /mnt/nas/ must lie inside a share's docker folder
#                  (/mnt/nas/data1/docker/...), and that folder must be a mount point (else a missing
#                  NFS mount would fill the local disk) that this user can write (a replica mounts
#                  it read-only): refused otherwise. There each folder below the share's docker folder
#                  down to DEST_DIR is made mode 700 (mkdir -m 700: the share's ACL overrides a
#                  umask), one this user owns is set back to 700 on every run, and a symlinked one
#                  is refused.
#                  Written as this user (docker, uid 1003 on every host), never through sudo.
#   snapshot-keep DEST_DIR KEEP [TOKEN_FILE|-]  snapshot, then keeps the newest KEEP (1-999) files
#                  openbao-<node>-<UTC time>.snap in DEST_DIR, ordered by the time in the name
#                  whichever node wrote them, and removes the older ones, one line each. Nothing else
#                  there is touched (a .part, another name). A bad KEEP is refused before any read.
#                  The nightly job (theOrg #947): snapshot-keep /mnt/nas/data1/docker/openbao/snapshots
#                  7 - on a standby, the token on stdin. KEEP comes before the token file, which is
#                  last as for every switch; a switch of its own, as app_switch.sh's switch_args fix
#                  one argument count per switch.
# The rollback (secrets-vault docs/production-cutover.md), per node: down, then
#   cutover-revoke  Remove the flag cutover-ok, so up refuses again (it starts nothing). Refuses while
#                  an openbao container exists, running or stopped ("run down first"). No flag:
#                  "already revoked", exit 0. The markers and data/ stay (reset-failed-migrate empties
#                  a failed migration's).
#   reset-failed-migrate  For a failed or abandoned migration only, so migrate-in can run again (from
#                  a fresh copy in migrate-source/). Refuses outright where seal-migrate-done exists
#                  (that node holds the live vault), and unless the flag exists, no openbao container
#                  exists (down first) and migrate-in started here (the marker migrate-started, written
#                  before its migrate runs, or migrate-done; a node that joined by retry_join has
#                  neither, and its data/ is a live replica). Then empties data/ (the folder stays),
#                  removes /mnt/docker/openbao/migrate-source (the copy of the old storage) and the
#                  markers migrate-done and migrate-started, printing each path and how many entries
#                  went (never a name inside).
#
# Files: the seal key /etc/asyla/openbao/seal.key is the host spec's [[secret]] (GitLab variable
# OPENBAO_STATIC_SEAL_KEY, owner 62100, mode 600), installed by build_host.py's secrets phase. It and
# the TLS key are outside /mnt/docker, so the NAS mirror never holds them. Rendered config goes to
# /mnt/docker/openbao/config/ (an untracked file under ~/scripts/<host>/ is deleted by
# update_scripts.sh). Raft's data: /mnt/docker/openbao/data (62100, 700).
#
# Test-only overrides (scripts/tests/test_openbao_sh.sh and a test01 rehearsal; never set on d04 to
# d06): OPENBAO_ETC_DIR and OPENBAO_ROOT_DIR move those two folders (compose.yml names the real
# ones), OPENBAO_NAS_DIR the NFS mounts' folder (/mnt/nas); OPENBAO_NODES_CONF names another nodes.conf and OPENBAO_NODE another node name than
# `hostname -s`, so a host that is no node can stand in for one.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
NODES_CONF="${OPENBAO_NODES_CONF:-$SCRIPT_DIR/nodes.conf}"
CERTS_DIR="$SCRIPT_DIR/certs"
TEMPLATE="$SCRIPT_DIR/openbao.hcl.tmpl"
COMPOSE="$SCRIPT_DIR/compose.yml"

ETC_DIR="${OPENBAO_ETC_DIR:-/etc/asyla/openbao}"
ROOT_DIR="${OPENBAO_ROOT_DIR:-/mnt/docker/openbao}"
# The NAS shares (build/setup/nfs.sh): nas01's data1 and data2 docker folders at NAS_DIR/<share>/docker.
NAS_DIR="${OPENBAO_NAS_DIR:-/mnt/nas}"
SEAL_KEY="$ETC_DIR/seal.key"
TLS_DIR="$ETC_DIR/tls"
TLS_KEY="$TLS_DIR/key.pem"
TLS_CERT="$TLS_DIR/cert.pem"
CONFIG_DIR="$ROOT_DIR/config"
DATA_DIR="$ROOT_DIR/data"
FLAG="$ROOT_DIR/cutover-ok"
MIGRATED="$ROOT_DIR/migrate-done"
MIGRATE_STARTED="$ROOT_DIR/migrate-started"
MIGRATE_SRC="$ROOT_DIR/migrate-source"
SEAL_MIGRATED="$ROOT_DIR/seal-migrate-done"
FINGERPRINT="$SCRIPT_DIR/fingerprint.py"
# Waits: TRIES polls, 2 seconds apart.
TRIES=90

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
# A window step on a wrong state: one line on stdout, exit 2 (the operator's chain stops).
deny() { echo "refused: $*"; exit 2; }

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
  if [ "${1:-}" = shamir ]; then
    # up-shamir: the same config without the seal "static" block (a node on its Shamir seal).
    printf '%s\n' "$tmpl" | awk '/^seal "static" \{$/ {skip = 1; next} skip && /^\}$/ {skip = 0; next} !skip'
  else
    printf '%s\n' "$tmpl"
  fi
}

# migrate-in's one-shot config: the old file storage (mounted at /src) into this node's raft.
render_migrate_hcl() {
  cat <<EOF
# Rendered by docker/openbao/openbao.sh migrate-in: one \`bao operator migrate\`, file -> raft. No secret.
storage_source "file" {
  path = "/src"
}

storage_destination "raft" {
  path    = "/openbao/data"
  node_id = "$NODE"
}

cluster_addr = "https://$ADDR:8201"
EOF
}

# render_config [shamir]: openbao.hcl (with the seal block, or without for shamir) and the peers.
render_config() {
  local p
  mkdir -p "$CONFIG_DIR/peers"
  render_hcl "${1:-}" > "$CONFIG_DIR/openbao.hcl.tmp"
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
  # This user's folder (the flag, config/, the markers are written as this user), also when the
  # cutover's copy step made it first with sudo (B3's `sudo install -d .../migrate-source`: root's,
  # so a plain touch failed in the test01 rehearsal). data/ and migrate-source/ stay 62100's.
  sudo install -d -o "$(id -u)" -g "$(id -g)" -m 755 "$ROOT_DIR"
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
  if [ -e "$MIGRATED" ] && ! [ -e "$SEAL_MIGRATED" ]; then
    refuse "data/ holds the migrated Shamir-sealed data and its seal migration is not done (up-shamir, then seal-restart, the migrate unseal and seal-confirm; or seal-migrate)"
  fi
  render_config
  sudo install -d -o "$RUN_UID" -g "$RUN_UID" -m 700 "$DATA_DIR"
  compose up -d
}

# ---- the cutover window ----------------------------------------------------------------------

# Whether data/ (62100, 700: read through sudo) holds anything.
data_empty() { [ -z "$(sudo find "$DATA_DIR" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)" ]; }
container_running() { docker ps --format '{{.Names}}' 2>/dev/null | grep -qx openbao; }
# The image compose.yml pins: one pin for the node and the migration.
pinned_image() { sed -n 's/^ *image: *\(openbao\/openbao:[0-9.]*@sha256:[0-9a-f]\{64\}\) *$/\1/p' "$COMPOSE" | head -n 1; }
file_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1" 2>/dev/null || sudo stat -c %a "$1" 2>/dev/null; }
# An absolute path with no . or .. part and no odd character.
plain_abs_path() { [[ "$1" =~ ^(/[A-Za-z0-9_][A-Za-z0-9._-]*)+$ ]] && ! [[ "$1" =~ /\.\.?(/|$) ]]; }

# read_secret WHAT [FILE|-]: one line into SECRET (never exported, never printed), from FILE (mode
# 600 or 400) or from stdin. Refuses a missing or open file, a second line, an empty value, and a
# value with " or \ or a control character (it goes into a JSON body or a header).
SECRET=""
read_secret() {
  local what="$1" src="${2:--}" n rest=""
  if [ "$src" = "-" ]; then
    [ ! -t 0 ] || deny "$what: give it as one line on stdin or as a file of mode 600; not from a terminal"
    IFS= read -r SECRET || true
    IFS= read -r rest || true
    [ -z "$rest" ] || deny "$what: more than one line on stdin"
  else
    plain_abs_path "$src" || deny "$what: $src is not an absolute path"
    sudo test -f "$src" 2>/dev/null || deny "$what: no file $src"
    n="$(file_mode "$src")"
    [ "$n" = 600 ] || [ "$n" = 400 ] || deny "$what: $src is mode ${n:-unknown}, not 600"
    n="$(sudo wc -l "$src" | awk '{print $1}')"
    [ "$n" -le 1 ] || deny "$what: $src has more than one line"
    if [ -r "$src" ]; then IFS= read -r SECRET < "$src" || true
    else SECRET="$(sudo cat "$src")"; fi
  fi
  SECRET="${SECRET%$'\r'}"
  [ -n "$SECRET" ] || deny "$what: empty"
  [ "${#SECRET}" -le 1024 ] || deny "$what: longer than 1024 characters"
  if ! [[ "$SECRET" =~ ^[[:print:]]+$ ]] || [[ "$SECRET" == *'"'* || "$SECRET" == *'\'* ]]; then
    SECRET=""
    deny "$what: holds a quote, a backslash or a control character"
  fi
}

# The committed certificates in one bundle file, $BUNDLE (removed on exit), or a refusal.
BUNDLE=""
make_bundle() {
  local n
  BUNDLE="$(mktemp)"
  trap 'rm -f "$BUNDLE"' EXIT
  for n in "${NODES[@]}"; do
    [ -s "$CERTS_DIR/$n.pem" ] || deny "docker/openbao/certs/$n.pem is not committed"
    cat "$CERTS_DIR/$n.pem" >> "$BUNDLE"
  done
}
node_url() { echo "https://$TLS_NAME:8200/v1/$1"; }
node_curl() { curl -sS --max-time 10 --cacert "$BUNDLE" --resolve "$TLS_NAME:8200:$ADDR" "$@"; }

# This node's seal: "TYPE SEALED MIGRATION RECOVERY_SEAL" (e.g. "shamir true false false"), or "down".
seal_state() {
  local out
  out="$(node_curl "$(node_url sys/seal-status)" 2>/dev/null)" || { echo down; return 0; }
  python3 -c '
import json, sys
d = json.loads(sys.argv[1])
f = lambda k: json.dumps(d.get(k, False)) if isinstance(d.get(k, False), bool) else str(d.get(k))
print(f("type"), f("sealed"), f("migration"), f("recovery_seal"))
' "$out" 2>/dev/null || echo down
}

# wait_state REGEX: polls seal_state until it matches (TRIES times); prints the last state.
wait_state() {
  local i st=down
  for ((i = 0; i < TRIES; i++)); do
    st="$(seal_state)"
    if [[ "$st" =~ $1 ]]; then echo "$st"; return 0; fi
    sleep 2
  done
  echo "$st"
  return 1
}

# unseal_post [migrate]: SECRET in a JSON body on curl's stdin (printf is a builtin: in no argv).
unseal_post() {
  local resp
  if [ "${1:-}" = migrate ]; then
    resp="$(printf '{"key":"%s","migrate":true}' "$SECRET" \
      | node_curl -X PUT -H 'Content-Type: application/json' --data-binary @- "$(node_url sys/unseal)" 2>/dev/null)" || return 1
  else
    resp="$(printf '{"key":"%s"}' "$SECRET" \
      | node_curl -X PUT -H 'Content-Type: application/json' --data-binary @- "$(node_url sys/unseal)" 2>/dev/null)" || return 1
  fi
  case "$resp" in *'"errors"'*) return 1 ;; esac
}

# The guards up applies, as refusals of a window step.
window_guards() {
  local why
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  [ -e "$FLAG" ] || deny "not cut over (no $FLAG; cutover-allow sets it)"
  seal_key_ok || deny "the seal key $SEAL_KEY is missing or not 64 hex characters without a newline"
  why="$(certs_problem)"
  [ -z "$why" ] || deny "$why"
}

do_migrate_in() {
  local src="$1" image out rc=0 copied d
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  [ -e "$FLAG" ] || deny "not cut over (no $FLAG; cutover-allow sets it)"
  plain_abs_path "$src" || deny "SRC_DIR $src is not an absolute path"
  case "$src/" in "$DATA_DIR"/*|"$CONFIG_DIR"/*|"$ETC_DIR"/*) deny "SRC_DIR $src is inside data/, config/ or $ETC_DIR" ;; esac
  case "$DATA_DIR/" in "$src"/*) deny "SRC_DIR $src holds data/" ;; esac
  if [ -e "$MIGRATED" ]; then
    data_empty && deny "$MIGRATED is there but data/ is empty; look before anything else"
    echo "migrate-in: already done ($(head -n 1 "$MIGRATED"))"
    return 0
  fi
  for d in auth core logical sys; do
    sudo test -d "$src/$d" 2>/dev/null \
      || deny "SRC_DIR $src has no $d/ (copy every folder of the old file storage, its dotfiles not: auth, core, logical, sys)"
  done
  [ -z "$(sudo find "$src" -mindepth 1 -maxdepth 1 -name '.*' 2>/dev/null | head -n 1)" ] \
    || deny "SRC_DIR $src holds a dotfile (the old .unseal_key or .root_token?): copy the storage folders only"
  container_running && deny "an openbao container runs on $NODE (down first)"
  data_empty || deny "data/ ($DATA_DIR) is not empty; migrate-in writes only into an empty raft"
  image="$(pinned_image)"
  [ -n "$image" ] || deny "no pinned openbao/openbao image in $COMPOSE"
  mkdir -p "$CONFIG_DIR"
  render_migrate_hcl > "$CONFIG_DIR/migrate.hcl.tmp"
  chmod 644 "$CONFIG_DIR/migrate.hcl.tmp"
  mv "$CONFIG_DIR/migrate.hcl.tmp" "$CONFIG_DIR/migrate.hcl"
  sudo install -d -o "$RUN_UID" -g "$RUN_UID" -m 700 "$DATA_DIR"
  info "bao operator migrate: $src (file) -> $DATA_DIR (raft, node_id $NODE), $image"
  # Before data/ is written: reset-failed-migrate empties data/ only where this is.
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) from $src, node_id $NODE" > "$MIGRATE_STARTED"
  out="$(docker run --rm --name openbao-migrate --network none --user "$RUN_UID:$RUN_UID" \
    -v "$src:/src" -v "$DATA_DIR:/openbao/data" -v "$CONFIG_DIR/migrate.hcl:/migrate.hcl:ro" \
    --entrypoint bao "$image" operator migrate -config=/migrate.hcl 2>&1)" || rc=$?
  copied="$(grep -c 'copied key' <<<"$out" || true)"
  if [ "$rc" -ne 0 ] || ! grep -q 'Success! All of the keys have been migrated' <<<"$out"; then
    # Its errors name storage paths, never values; at most five lines.
    grep -i -m 5 'error' <<<"$out" | cut -c1-200 >&2 || true
    echo "migrate-in: FAIL: bao operator migrate exited $rc without its success line; data/ may be partly written (empty it before a retry)"
    exit 1
  fi
  data_empty && { echo "migrate-in: FAIL: migrate reported success but data/ is empty"; exit 1; }
  sudo chmod 000 "$src"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) from $src, $copied keys copied, node_id $NODE" > "$MIGRATED"
  echo "migrate-in: ok: $copied keys copied from $src into raft (node_id $NODE); $src set mode 000; next: up-shamir"
}

do_up_shamir() {
  window_guards
  [ -e "$MIGRATED" ] || deny "no $MIGRATED: up-shamir is only for the node migrate-in filled"
  ! [ -e "$SEAL_MIGRATED" ] || deny "the seal migration is done ($SEAL_MIGRATED): start with up"
  data_empty && deny "data/ is empty: a Shamir start of an empty raft would need an init; never"
  render_config shamir
  compose up -d --force-recreate
  echo "up-shamir: $NODE started on its Shamir seal (no seal block); next: seal-migrate"
}

do_seal_migrate() {
  local st line
  window_guards
  [ -e "$MIGRATED" ] || deny "no $MIGRATED: seal-migrate is only for the node migrate-in filled"
  read_secret "the old Shamir key" "${1:--}"
  make_bundle
  st="$(seal_state)"
  if [[ "$st" =~ ^static\ false\ [a-z]+\ true$ ]]; then
    touch "$SEAL_MIGRATED"
    SECRET=""
    echo "seal-migrate: already done (type static, unsealed, recovery_seal true)"
    return 0
  fi
  # Sealed with a migration pending (whatever type it reports meanwhile): resume at the migrate unseal.
  if ! [[ "$st" =~ ^[a-z]+\ true\ true\  ]]; then
    # Not yet resumed: the node must be up on its Shamir seal (up-shamir).
    st="$(wait_state '^shamir ')" || deny "the node does not answer with the Shamir seal (state: $st); run up-shamir"
    if [[ "$st" =~ ^shamir\ true ]]; then
      unseal_post || deny "the Shamir node refused the key (nothing changed; is it the old vault's key?)"
      st="$(wait_state '^shamir false ')" || deny "the Shamir node is still sealed after the key (state: $st)"
    fi
    info "the Shamir node unsealed with the old key; restarting it with the seal \"static\" block"
    render_config
    compose up -d --force-recreate
    st="$(wait_state '^[a-z]+ true true ')" \
      || { SECRET=""; echo "seal-migrate: FAIL: with the static seal the node is not sealed with a pending migration (state: $st)"; exit 1; }
  fi
  unseal_post migrate || { SECRET=""; echo "seal-migrate: FAIL: the node refused the migrate unseal (state: $(seal_state))"; exit 1; }
  SECRET=""
  st="$(wait_state '^static false [a-z]+ true$')" \
    || { echo "seal-migrate: FAIL: not unsealed on the static seal with a recovery seal (state: $st)"; exit 1; }
  touch "$SEAL_MIGRATED"
  line="$(docker logs openbao 2>&1 | grep -E -m 1 'seal migration complete' | cut -c1-200 || true)"
  echo "seal-migrate: ok: type static, unsealed, recovery_seal true (the old Shamir key is now the recovery key)${line:+; log: $line}"
}

# seal_words STATE: a seal_state line in words, for a report.
seal_words() {
  local t s m r
  read -r t s m r <<<"$1"
  if [ "$t" = down ]; then echo "no sys/seal-status answer"
  else echo "type $t, sealed $s, migration $m, recovery_seal $r"; fi
}

# seal-migrate in two keyless halves, for when the migrate unseal comes from elsewhere (a workflow that
# holds the old key): seal-restart, then {"key":...,"migrate":true} to sys/unseal, then seal-confirm.
# Neither reads a key: no stdin, no file, no argument.
do_seal_restart() {
  local st
  window_guards
  ! [ -e "$SEAL_MIGRATED" ] || deny "the seal migration is done ($SEAL_MIGRATED): start with up"
  [ -e "$MIGRATED" ] || deny "no $MIGRATED: seal-restart is only for the node migrate-in filled"
  data_empty && deny "data/ is empty: a seal migration needs the migrated data"
  make_bundle
  st="$(seal_state)"
  # Sealed with a migration pending (whatever type it reports meanwhile, as seal-migrate resumes).
  if [[ "$st" =~ ^[a-z]+\ true\ true\  ]]; then
    echo "seal-restart: already restarted: $(seal_words "$st"); next: the migrate unseal, then seal-confirm"
    return 0
  fi
  if [[ "$st" =~ ^static\ false\  ]]; then
    deny "the node is already unsealed on the static seal ($(seal_words "$st")): run seal-confirm"
  fi
  render_config
  compose up -d --force-recreate
  st="$(wait_state '^[a-z]+ true true ')" \
    || { echo "seal-restart: FAIL: with the static seal the node is not sealed with a pending migration ($(seal_words "$st"))"; exit 1; }
  echo "seal-restart: ok: $(seal_words "$st"); next: the migrate unseal, then seal-confirm"
}

do_seal_confirm() {
  local i st
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  [ -e "$FLAG" ] || deny "not cut over (no $FLAG; cutover-allow sets it)"
  [ -e "$MIGRATED" ] || deny "no $MIGRATED: seal-confirm is only for the node migrate-in filled"
  make_bundle
  # The migrate unseal may still be finishing: up to 15 reads, 2 seconds apart.
  for ((i = 0; i < 15; i++)); do
    st="$(seal_state)"
    [ "$st" != "static false false true" ] || break
    sleep 2
  done
  if [ "$st" != "static false false true" ]; then
    echo "seal-confirm: FAIL: want type static, sealed false, migration false, recovery_seal true; observed $(seal_words "$st")"
    exit 1
  fi
  if [ -e "$SEAL_MIGRATED" ]; then
    echo "seal-confirm: already confirmed ($SEAL_MIGRATED); $(seal_words "$st")"
    return 0
  fi
  touch "$SEAL_MIGRATED"
  echo "seal-confirm: ok: $(seal_words "$st") (the old Shamir key is now the recovery key); $SEAL_MIGRATED written: up starts this node"
}

do_fingerprint() {
  local target="$1"
  read_secret "the token" "${2:--}"
  if [ "$target" = node ]; then
    is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
    make_bundle
    info "fingerprint of $NODE (https://$ADDR:8200 as $TLS_NAME)"
    printf '%s\n' "$SECRET" | python3 "$FINGERPRINT" "https://$TLS_NAME:8200" "$BUNDLE" "$TLS_NAME:8200:$ADDR"
  elif [[ "$target" =~ ^https://[a-z0-9]([a-z0-9.-]*[a-z0-9])?(:[0-9]{1,5})?$ ]]; then
    info "fingerprint of $target (system trust)"
    printf '%s\n' "$SECRET" | python3 "$FINGERPRINT" "$target"
  else
    deny "TARGET is node or an https:// URL with no path, not $target"
  fi
  SECRET=""
}

# snapshot_dest DEST_DIR: refuses a folder snapshot must not write to; makes it where it may (the
# header: under NAS_DIR only inside a mounted, writable share's docker folder).
# Under NAS_DIR each level below the share's docker folder is made one at a time with mkdir -m 700:
# nas01's share has an inherited ACL that overrides a umask (asyla #2446: umask 077 + mkdir -p left
# openbao/ and openbao/snapshots/ at 777). On every run each level this user owns that is not 700
# is set to 700; a level owned by another user is left as it is; the docker folder itself and
# anything above it are never changed; a level that is a symlink is refused.
snapshot_dest() {
  local dest="$1" rest root p d
  plain_abs_path "$dest" || deny "DEST_DIR $dest is not an absolute path"
  case "$dest/" in "$DATA_DIR"/*|"$CONFIG_DIR"/*|"$ETC_DIR"/*) deny "DEST_DIR $dest is inside data/, config/ or $ETC_DIR" ;; esac
  case "$dest/" in
    "$NAS_DIR"/*)
      rest="${dest#"$NAS_DIR"/}"
      root="$NAS_DIR/${rest%%/*}/docker"
      case "$dest" in "$root"/?*) ;; *) deny "DEST_DIR $dest is not inside a NAS share's docker folder ($NAS_DIR/data1/docker/...)" ;; esac
      mountpoint -q "$root" 2>/dev/null || deny "$root is not mounted (nas01's NFS share): no snapshot onto the local disk"
      # The deepest folder that exists: on a read-only mount (a replica) none is writable.
      p="$dest"
      while ! [ -e "$p" ]; do p="$(dirname "$p")"; done
      [ -d "$p" ] && [ -w "$p" ] || deny "$p is read-only or not writable by $(id -un) (a replica mounts the NAS read-only)"
      d="$root"; rest="${dest#"$root"/}"
      while [ -n "$rest" ]; do
        d="$d/${rest%%/*}"
        case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
        [ -L "$d" ] && deny "$d is a symlink: DEST_DIR $dest must not pass through a link"
        [ -e "$d" ] || mkdir -m 700 "$d" || deny "could not make DEST_DIR $dest"
        [ -d "$d" ] || deny "$d is not a directory (DEST_DIR $dest)"
        if [ -O "$d" ] && [ "$(stat -c %a "$d" 2>/dev/null || stat -f %Lp "$d")" != 700 ]; then
          chmod 700 "$d" || deny "could not set mode 700 on $d"
        fi
      done ;;
    *)
      if ! [ -e "$dest" ] && [ -d "$(dirname "$dest")" ] && [ -w "$(dirname "$dest")" ]; then mkdir -m 700 "$dest"; fi ;;
  esac
  [ -d "$dest" ] && [ -w "$dest" ] || deny "DEST_DIR $dest is not a directory this user can write"
}

# prune_snapshots DEST_DIR KEEP JUST_WRITTEN: keeps the newest KEEP openbao-<node>-<UTC time>.snap
# files by the time in the name (any node's), removes the rest; never JUST_WRITTEN, a .part, a link
# or a name of another form.
prune_snapshots() {
  local dest="$1" keep="$2" just="$3" f b total=0 removed=0
  local -a found=()
  for f in "$dest"/openbao-*.snap; do
    [ -f "$f" ] && ! [ -L "$f" ] || continue
    b="${f##*/}"
    [[ "$b" =~ ^openbao-[a-z][a-z0-9-]*-([0-9]{8}T[0-9]{6}Z)\.snap$ ]] || continue
    found+=("${BASH_REMATCH[1]} $b")
    total=$((total + 1))
  done
  while read -r _ b; do
    [ -n "$b" ] && [ "$dest/$b" != "$just" ] || continue
    rm -f -- "$dest/$b" || { echo "snapshot: FAIL: could not remove $dest/$b"; exit 1; }
    echo "snapshot: removed $dest/$b"
    removed=$((removed + 1))
  done < <(printf '%s\n' ${found[@]+"${found[@]}"} | LC_ALL=C sort -r | awk -v k="$keep" 'NR > k')
  echo "snapshot: keep $keep: $((total - removed)) kept, $removed removed in $dest"
}

do_snapshot() {
  local dest="$1" keep="" file st bytes sum
  if [ "$#" -ge 3 ]; then
    [[ "$3" =~ ^[1-9][0-9]{0,2}$ ]] || deny "KEEP $3 is not a whole number from 1 to 999"
    keep="$3"
  fi
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  [ -e "$FLAG" ] || deny "not cut over (no $FLAG)"
  snapshot_dest "$dest"
  read_secret "the token" "${2:--}"
  make_bundle
  st="$(seal_state)"
  [[ "$st" =~ ^[a-z]+\ false\  ]] || { SECRET=""; deny "the node is not unsealed (state: $st)"; }
  file="$dest/openbao-$NODE-$(date -u +%Y%m%dT%H%M%SZ).snap"
  if ! (umask 077 && printf 'X-Vault-Token: %s\n' "$SECRET" \
        | curl -fsS --max-time 300 --cacert "$BUNDLE" --resolve "$TLS_NAME:8200:$ADDR" -H @- \
            -o "$file.part" "$(node_url sys/storage/raft/snapshot)"); then
    SECRET=""
    rm -f "$file.part"
    echo "snapshot: FAIL: the node gave no snapshot"
    exit 1
  fi
  SECRET=""
  [ -s "$file.part" ] || { rm -f "$file.part"; echo "snapshot: FAIL: empty snapshot"; exit 1; }
  chmod 600 "$file.part"
  mv "$file.part" "$file"
  bytes="$(wc -c < "$file" | tr -d ' ')"
  sum="$( (sha256sum "$file" 2>/dev/null || shasum -a 256 "$file") | awk '{print $1}')"
  echo "snapshot: ok: $file ($bytes bytes, mode 600, sha256 $sum); restore it only on test01"
  [ -z "$keep" ] || prune_snapshots "$dest" "$keep" "$file"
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

# ---- restart, down and the rollback ----------------------------------------------------------------

# The project's container, running or stopped.
container_exists() { docker ps -a --format '{{.Names}}' 2>/dev/null | grep -qx openbao; }
# How many entries lie under $1 (0 when it is not there); read through sudo (62100's folders).
entries() { { sudo find "$1" -mindepth 1 2>/dev/null || true; } | wc -l | tr -d ' '; }

# This node's sys/health?standbyok=true: "unsealed", "sealed" or "down" (no JSON answer).
health_state() {
  local out
  out="$(node_curl "$(node_url 'sys/health?standbyok=true')" 2>/dev/null)" || { echo down; return 0; }
  python3 -c '
import json, sys
d = json.loads(sys.argv[1])
print("sealed" if d.get("sealed", True) else "unsealed")
' "$out" 2>/dev/null || echo down
}

do_restart() {
  local i st=down
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  container_exists || deny "no openbao container on $NODE (up starts one)"
  make_bundle
  compose restart
  for ((i = 0; i < TRIES; i++)); do
    st="$(health_state)"
    [ "$st" = down ] || break
    sleep 2
  done
  [ "$st" != down ] || { echo "restart: FAIL: $NODE restarted but https://$ADDR:8200 gave no sys/health answer as $TLS_NAME"; exit 1; }
  # The static seal unseals by itself a moment after the start.
  i=0
  while [ "$st" = sealed ] && [ "$i" -lt 15 ]; do
    sleep 2
    st="$(health_state)"
    [ "$st" != down ] || st=sealed
    i=$((i + 1))
  done
  echo "restart: ok: $NODE answers, $st"
}

do_down() {
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  if ! container_exists; then
    compose down
    echo "down: already down on $NODE (no openbao container)"
    return 0
  fi
  # Never -v or --rmi: the volumes are bind mounts (data/, config/, /etc/asyla/openbao) and stay.
  compose down
  echo "down: the openbao container on $NODE stopped and removed; data/, config/, keys, certificates and markers kept"
}

do_cutover_revoke() {
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  container_exists && deny "an openbao container exists on $NODE (run down first)"
  if ! [ -e "$FLAG" ]; then
    echo "cutover-revoke: already revoked on $NODE (no $FLAG)"
    return 0
  fi
  rm -f "$FLAG"
  echo "cutover-revoke: $FLAG removed on $NODE: up refuses again; data/ and the markers stay"
}

do_reset_failed_migrate() {
  local n
  is_node || deny "$NODE is not an OpenBao node (nodes.conf)"
  ! [ -e "$SEAL_MIGRATED" ] || deny "$SEAL_MIGRATED is there: this node holds the live vault; never reset it"
  [ -e "$FLAG" ] || deny "not cut over (no $FLAG): nothing of a migration to reset"
  [ -e "$MIGRATE_STARTED" ] || [ -e "$MIGRATED" ] \
    || deny "no $MIGRATE_STARTED or $MIGRATED: migrate-in never ran here (a joined node's data/ is a live replica)"
  container_exists && deny "an openbao container exists on $NODE (run down first)"
  n="$(entries "$DATA_DIR")"
  if [ "$n" -gt 0 ]; then sudo find "$DATA_DIR" -mindepth 1 -delete; fi
  echo "reset-failed-migrate: emptied $DATA_DIR ($n entries removed; the folder stays)"
  if sudo test -e "$MIGRATE_SRC"; then
    # migrate-in left it mode 000.
    sudo chmod u+rwx "$MIGRATE_SRC"
    n="$(entries "$MIGRATE_SRC")"
    sudo rm -rf "$MIGRATE_SRC"
    echo "reset-failed-migrate: removed $MIGRATE_SRC ($n entries)"
  else
    echo "reset-failed-migrate: no $MIGRATE_SRC"
  fi
  if [ -e "$MIGRATED" ]; then rm -f "$MIGRATED"; echo "reset-failed-migrate: removed $MIGRATED"; fi
  rm -f "$MIGRATE_STARTED"
  echo "reset-failed-migrate: removed $MIGRATE_STARTED"
  echo "reset-failed-migrate: ok on $NODE; the flag stays; next: a fresh copy into $MIGRATE_SRC, then migrate-in"
}

USAGE="usage: openbao.sh tls-init|cutover-allow|up|verify|config [shamir|migrate]|status|logs|down|restart
       openbao.sh migrate-in SRC_DIR | up-shamir | seal-migrate [KEY_FILE|-] | seal-restart | seal-confirm
       openbao.sh fingerprint node|https://HOST [TOKEN_FILE|-] | snapshot DEST_DIR [TOKEN_FILE|-]
       openbao.sh snapshot-keep DEST_DIR KEEP [TOKEN_FILE|-]
       openbao.sh cutover-revoke | reset-failed-migrate"
[ "$#" -ge 1 ] || die "$USAGE"
sw="$1"
shift
# Each switch's argument count; every other switch takes none.
case "$sw:$#" in
  migrate-in:1|seal-migrate:[01]|fingerprint:[12]|snapshot:[12]|snapshot-keep:[23]|config:[01]) ;;
  migrate-in:*|seal-migrate:*|fingerprint:*|snapshot:*|snapshot-keep:*|config:*) die "$USAGE" ;;
  *:0) ;;
  *) die "$USAGE" ;;
esac
case "$sw" in
  tls-init)       do_tls_init ;;
  cutover-allow)  do_cutover_allow ;;
  up)             do_up ;;
  verify)         do_verify ;;
  migrate-in)     do_migrate_in "$1" ;;
  up-shamir)      do_up_shamir ;;
  seal-migrate)   do_seal_migrate "${1:--}" ;;
  seal-restart)   do_seal_restart ;;
  seal-confirm)   do_seal_confirm ;;
  fingerprint)   do_fingerprint "$1" "${2:--}" ;;
  snapshot)       do_snapshot "$1" "${2:--}" ;;
  snapshot-keep)  do_snapshot "$1" "${3:--}" "$2" ;;
  config)
    is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
    case "${1:-}" in
      '')      render_hcl ;;
      shamir)  render_hcl shamir ;;
      migrate) render_migrate_hcl ;;
      *)       die "$USAGE" ;;
    esac ;;
  status)
    is_node || { echo "not an OpenBao node: $NODE"; exit 0; }
    compose ps ;;
  logs)
    is_node || die "$NODE is not an OpenBao node ($NODES_CONF)"
    compose logs --tail 200 ;;
  down)                  do_down ;;
  restart)               do_restart ;;
  cutover-revoke)        do_cutover_revoke ;;
  reset-failed-migrate)  do_reset_failed_migrate ;;
  *) die "unknown switch: $sw" ;;
esac
