#!/bin/bash
# Offline test of docker/openbao/openbao.sh and its host specs: up refuses (exit 0, starting nothing)
# without the cutover flag, with a bad seal key and with missing or uncommitted certificates; the
# seal key never appears in any output; tls-init makes the key and the self-signed certificate and
# prints only the certificate; each node's config names the other two in retry_join and not itself;
# node_ids are unique; the seal key and TLS key are outside /mnt/docker; the ports bind the host's
# address only; the container runs as 62100; nodes.conf agrees with each host.toml; verify; the
# cutover window's steps (seal-restart and seal-confirm read no key); restart, down, cutover-revoke and reset-failed-migrate (refused on the
# node that holds the live vault); snapshot-keep (theOrg #947): KEEP checked before any read, an
# unmounted or read-only NAS share refused, the newest KEEP kept by the time in the name.
# Runs from a temp copy of the tree with stub hostname, sudo, docker and curl first on PATH and the
# real openssl (tls-init). No root, no Docker; nothing here reaches a host.
#
#   bash scripts/tests/test_openbao_sh.sh </dev/null
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
# migrate-in sets its source mode 000: give it back before the removal.
trap 'chmod -R u+rwx "$T" 2>/dev/null; rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }

APP="$T/scripts/docker/openbao"
mkdir -p "$T/scripts/docker" "$T/bin"
cp -R "$REPO/docker/openbao" "$T/scripts/docker/"
rm -rf "$APP/certs"
for h in d04 d05 d06 test01; do
  mkdir -p "$T/scripts/$h/apps/openbao"
  ln -s ../../../docker/openbao/openbao.sh "$T/scripts/$h/apps/openbao/openbao.sh"
done

# Stubs. hostname: $STUB_HOST. sudo: runs the command as this user, without owners (no root here).
# docker and curl: log their arguments to $STUB_LOG. docker ps names openbao when $STUB_RUNNING is
# set, and docker ps -a also when $STUB_EXISTS is (a stopped container); docker run (migrate-in's) prints the migration's lines and fills the raft folder, or fails
# with $STUB_MIGRATE_RC. curl appends what it reads on stdin (-H @-, --data-binary @-) to
# $STUB_STDIN, never to $STUB_LOG; seal-status answers the next line of the file $STUB_SEAL_SEQ
# (the last one stays), else $STUB_SEAL_STATUS, else fails as a node that is down; sys/health
# answers $STUB_HEALTH (else unsealed), or fails as a node that is down with $STUB_HEALTH_DOWN; sys/unseal
# answers an error when $STUB_UNSEAL_ERR is set; the API reads $STUB_API/<path with / as _> and needs
# a token header; a snapshot is written to -o. sleep returns at once.
printf '#!/bin/sh\necho "$STUB_HOST"\n' > "$T/bin/hostname"
cat > "$T/bin/sudo" <<'EOF'
#!/bin/bash
case "$1" in
  chown) exit 0 ;;
  install)
    shift; args=()
    while [ $# -gt 0 ]; do case "$1" in -o|-g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
    exec install "${args[@]}" ;;
  *) exec "$@" ;;
esac
EOF
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "OPENBAO_ADDR=$OPENBAO_ADDR docker $*" >> "$STUB_LOG"
case "$1" in
  ps) if [ "${2:-}" = -a ]; then [ -z "${STUB_RUNNING:-}${STUB_EXISTS:-}" ] || echo openbao
      else [ -z "${STUB_RUNNING:-}" ] || echo openbao; fi ;;
  logs) echo "2026-12-20T00:00:00.000Z [INFO]  core: seal migration complete" ;;
  run)
    data="" prev=""
    for a in "$@"; do
      if [ "$prev" = -v ]; then case "$a" in *:/openbao/data) data="${a%:/openbao/data}" ;; esac; fi
      prev="$a"
    done
    if [ "${STUB_MIGRATE_RC:-0}" = 0 ]; then
      printf 'copied key: core/one\ncopied key: logical/two\ncopied key: sys/three\nSuccess! All of the keys have been migrated.\n'
      [ -z "$data" ] || touch "$data/vault.db"
    else
      echo "Error migrating: a storage error for the test"
      exit "$STUB_MIGRATE_RC"
    fi ;;
esac
EOF
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >> "$STUB_LOG"
in=""
for a in "$@"; do
  if [ "$a" = "@-" ]; then in="$(cat)"; printf '%s\n' "$in" >> "$STUB_STDIN"; break; fi
done
url="" out="" wcode="" prev=""
for a in "$@"; do
  case "$prev" in -o) out="$a" ;; -w) wcode=1 ;; esac
  case "$a" in https://*) url="$a" ;; esac
  prev="$a"
done
case "$url" in
  *sys/health*) if [ -n "${STUB_HEALTH_DOWN:-}" ]; then echo "curl: (7) Failed to connect" >&2; exit 7
                elif [ -n "${STUB_HEALTH:-}" ]; then echo "$STUB_HEALTH"
                else echo '{"initialized":true,"sealed":false,"standby":true,"version":"2.7.4"}'; fi ;;
  *sys/seal-status*)
    if [ -n "${STUB_SEAL_SEQ:-}" ] && [ -s "$STUB_SEAL_SEQ" ]; then
      head -n 1 "$STUB_SEAL_SEQ"
      if [ "$(wc -l < "$STUB_SEAL_SEQ")" -gt 1 ]; then tail -n +2 "$STUB_SEAL_SEQ" > "$STUB_SEAL_SEQ.n"; mv "$STUB_SEAL_SEQ.n" "$STUB_SEAL_SEQ"; fi
    elif [ -n "${STUB_SEAL_STATUS:-}" ]; then echo "$STUB_SEAL_STATUS"
    else echo "curl: (7) Failed to connect" >&2; exit 7; fi ;;
  *sys/unseal*) if [ -n "${STUB_UNSEAL_ERR:-}" ]; then echo '{"errors":["unseal failed"]}'; else echo '{"sealed":false}'; fi ;;
  *sys/storage/raft/snapshot*) printf 'raft snapshot bytes for the test\n' > "$out" ;;
  *)
    case "$in" in
      "X-Vault-Token: "?*) ;;
      *) echo '{"errors":["permission denied"]}'; [ -z "$wcode" ] || printf '\n403'; exit 0 ;;
    esac
    p="${url#*/v1/}"; p="${p%%\?*}"; f="$STUB_API/${p//\//_}"
    if [ -f "$f" ]; then cat "$f"; code=200; else echo '{"errors":[]}'; code=404; fi
    [ -z "$wcode" ] || printf '\n%s' "$code" ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"
# mountpoint -q DIR: a mount point only when DIR is one of $STUB_MOUNTS (space-separated).
printf '#!/bin/bash\n[ "$1" = -q ] && shift\nfor m in ${STUB_MOUNTS:-}; do [ "$m" = "$1" ] && exit 0; done\nexit 1\n' > "$T/bin/mountpoint"
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" STUB_LOG="$T/stub.log" STUB_STDIN="$T/stub.stdin" STUB_API="$T/api"
ALL="$T/all-output"   # every output of every run, for the never-printed check
: > "$ALL"

# run HOST ETC ROOT SWITCH: the script's stdout+stderr in $T/out, its exit code in $rc.
run() {
  : > "$STUB_LOG"
  STUB_HOST="$1" OPENBAO_ETC_DIR="$2" OPENBAO_ROOT_DIR="$3" \
    bash "$T/scripts/$1/apps/openbao/openbao.sh" "$4" > "$T/out" 2>&1 </dev/null
  rc=$?
  cat "$T/out" "$STUB_LOG" >> "$ALL"
}
docker_ran() { grep -q 'docker compose' "$STUB_LOG"; }
# runx HOST ETC ROOT STDIN SWITCH [ARG...]: as run, with stdin from the file STDIN (/dev/null: none).
runx() {
  local h="$1" e="$2" r="$3" in="$4"
  shift 4
  : > "$STUB_LOG"
  STUB_HOST="$h" OPENBAO_ETC_DIR="$e" OPENBAO_ROOT_DIR="$r" \
    bash "$T/scripts/$h/apps/openbao/openbao.sh" "$@" > "$T/out" 2>&1 < "$in"
  rc=$?
  cat "$T/out" "$STUB_LOG" >> "$ALL"
}
# expect_denied NAME PATTERN: a window step exited 2 with one "refused:" line matching PATTERN and
# ran no container (no docker run, no compose).
expect_denied() {
  if [ "$rc" -eq 2 ] && [ "$(grep -c '^refused: ' "$T/out")" = 1 ] && grep -q "^refused: .*$2" "$T/out" \
     && ! grep -q 'docker \(compose\|run\)' "$STUB_LOG"; then
    ok "$1"
  else
    bad "$1" "rc=$rc $(tr '\n' ' ' < "$T/out") $(grep 'docker \(compose\|run\)' "$STUB_LOG" | tr '\n' ' ')"
  fi
}

# expect_refused NAME PATTERN: up exited 0, printed one "refused:" line matching PATTERN, started nothing.
expect_refused() {
  if [ "$rc" -eq 0 ] && [ "$(grep -c '^refused: ' "$T/out")" = 1 ] && grep -q "^refused: .*$2" "$T/out" && ! docker_ran; then
    ok "$1"
  else
    bad "$1" "rc=$rc docker=$(docker_ran && echo ran || echo no) $(tr '\n' ' ' < "$T/out")"
  fi
}

E5="$T/d05/etc"; R5="$T/d05/root"; mkdir -p "$E5" "$R5"

# --- the cutover guard and the seal key ---------------------------------------------------------
run d05 "$E5" "$R5" up
expect_refused "up without the flag refuses, exit 0" "not cut over"
run d05 "$E5" "$R5" verify
[ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "not cut over" ] && ! grep -q curl "$STUB_LOG" \
  && ok "verify without the flag: \"not cut over\", exit 0" || bad "verify without the flag" "rc=$rc $(cat "$T/out")"

# The copy step (B3) makes the folder with sudo, so it is not this user's to write (here: mode 555;
# the stub sudo cannot chown, the real one makes it this user's): cutover-allow takes it back.
chmod 555 "$R5"
run d05 "$E5" "$R5" cutover-allow
[ "$rc" -eq 0 ] && [ -e "$R5/cutover-ok" ] && [ -w "$R5" ] && ok "cutover-allow sets the flag, also in a folder sudo made (B3)" \
  || bad "cutover-allow sets the flag" "rc=$rc $(tr '\n' ' ' < "$T/out")"

run d05 "$E5" "$R5" up
expect_refused "up with no seal key refuses" "seal key"

# Keys made here at run time (a literal would look like a secret to a scanner).
GOOD_KEY="$(openssl rand -hex 32)"
for k in newline short long nonhex; do
  case $k in
    newline) printf '%s\n' "$GOOD_KEY" > "$E5/seal.key" ;;
    short)   printf '%s' "${GOOD_KEY:0:63}" > "$E5/seal.key" ;;
    long)    printf '%s' "${GOOD_KEY}a" > "$E5/seal.key" ;;
    nonhex)  printf '%s' "${GOOD_KEY:0:63}g" > "$E5/seal.key" ;;
  esac
  run d05 "$E5" "$R5" up
  expect_refused "up with a bad seal key ($k) refuses" "seal key"
done
printf '%s' "$GOOD_KEY" > "$E5/seal.key"
run d05 "$E5" "$R5" up
expect_refused "up with a good key but no TLS key refuses" "no TLS key"

# --- tls-init --------------------------------------------------------------------------------------
run d05 "$E5" "$R5" tls-init
if [ "$rc" -eq 0 ] && [ -s "$E5/tls/key.pem" ] && [ -s "$E5/tls/cert.pem" ]; then ok "tls-init makes the key and the certificate"
else bad "tls-init makes the key and the certificate" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
STDOUT="$(STUB_HOST=d05 OPENBAO_ETC_DIR="$E5" OPENBAO_ROOT_DIR="$R5" bash "$T/scripts/d05/apps/openbao/openbao.sh" tls-init 2>/dev/null </dev/null)"
echo "$STDOUT" >> "$ALL"
[ "$STDOUT" = "$(cat "$E5/tls/cert.pem")" ] && ok "tls-init prints the certificate alone on stdout, and keeps the pair" \
  || bad "tls-init prints the certificate alone on stdout"
grep -q "PRIVATE KEY" "$ALL" && bad "the TLS key is never printed" || ok "the TLS key is never printed"
[ "$(stat -f %Lp "$E5/tls/key.pem" 2>/dev/null || stat -c %a "$E5/tls/key.pem")" = 600 ] \
  && ok "the TLS key is mode 600" || bad "the TLS key is mode 600"
CERT_TEXT="$(openssl x509 -in "$E5/tls/cert.pem" -noout -subject -ext subjectAltName -enddate 2>/dev/null)"
grep -q "CN *= *openbao" <<<"$CERT_TEXT" && grep -q "DNS:openbao, DNS:d05, IP Address:10.0.0.64" <<<"$CERT_TEXT" \
  && ok "certificate: CN openbao, SANs openbao, d05, 10.0.0.64" || bad "certificate subject and SANs" "$CERT_TEXT"
openssl x509 -in "$E5/tls/cert.pem" -noout -checkend $((3649 * 86400)) >/dev/null 2>&1 \
  && ! openssl x509 -in "$E5/tls/cert.pem" -noout -checkend $((3651 * 86400)) >/dev/null 2>&1 \
  && ok "certificate valid 10 years (3650 days)" || bad "certificate valid 10 years"
rm "$E5/tls/cert.pem"
run d05 "$E5" "$R5" tls-init
[ "$rc" -ne 0 ] && [ -s "$E5/tls/key.pem" ] && ok "tls-init refuses a key without its certificate (replaces nothing)" \
  || bad "tls-init refuses a half pair" "rc=$rc"
printf '%s\n' "$STDOUT" > "$E5/tls/cert.pem"

# --- committed certificates ---------------------------------------------------------------------------
run d05 "$E5" "$R5" up
expect_refused "up with no committed certificates refuses" "not committed"
mkdir -p "$APP/certs"
for h in d04 d06; do
  mkdir -p "$T/$h/etc" "$T/$h/root"
  run "$h" "$T/$h/etc" "$T/$h/root" tls-init
  cp "$T/$h/etc/tls/cert.pem" "$APP/certs/$h.pem"
done
run d05 "$E5" "$R5" up
expect_refused "up with d05's certificate not committed refuses" "certificate of d05 is not committed"
cp "$APP/certs/d04.pem" "$APP/certs/d05.pem"
run d05 "$E5" "$R5" up
expect_refused "up with another committed certificate than the node's refuses" "not the committed"
cp "$E5/tls/cert.pem" "$APP/certs/d05.pem"

# --- up ---------------------------------------------------------------------------------------------
run d05 "$E5" "$R5" up
if [ "$rc" -eq 0 ] && grep -qx "OPENBAO_ADDR=10.0.0.64 docker compose -f /.*/scripts/docker/openbao/compose.yml up -d" "$STUB_LOG"; then
  ok "up with everything in place starts the node on 10.0.0.64"
else bad "up starts the node" "rc=$rc $(tr '\n' ' ' < "$T/out") $(tr '\n' ' ' < "$STUB_LOG")"; fi
HCL="$R5/config/openbao.hcl"
[ -s "$HCL" ] && cmp -s "$R5/config/peers/d04.pem" "$APP/certs/d04.pem" && cmp -s "$R5/config/peers/d06.pem" "$APP/certs/d06.pem" \
  && [ ! -e "$R5/config/peers/d05.pem" ] && [ -d "$R5/data" ] \
  && ok "up renders config/openbao.hcl, the two peers' certificates, and data/" || bad "up renders the config"
grep -qx '  current_key    = "file:///openbao/seal/seal.key"' "$HCL" && grep -q 'seal "static"' "$HCL" \
  && grep -qx '  current_key_id = "2026-12"' "$HCL" && ok "config: the static seal reads the key file" || bad "config: the static seal"
grep -qx 'api_addr     = "https://10.0.0.64:8200"' "$HCL" && grep -qx 'cluster_addr = "https://10.0.0.64:8201"' "$HCL" \
  && ok "config: api_addr and cluster_addr are d05's address" || bad "config: api_addr and cluster_addr"
grep -qF 'tls_key_file    = "/openbao/seal/tls/key.pem"' "$HCL" && ok "config: the TLS key from /openbao/seal" || bad "config: TLS key path"

# --- verify -------------------------------------------------------------------------------------------
export STUB_SEAL_STATUS='{"type":"static","initialized":true,"sealed":false,"version":"2.7.4","storage_type":"raft","recovery_seal":true}'
run d05 "$E5" "$R5" verify
if [ "$rc" -eq 0 ] && grep -qx 'verify: ok (static seal, raft, 2.7.4, standby)' "$T/out" \
   && grep -q -- "--resolve openbao:8200:10.0.0.64 https://openbao:8200/v1/sys/health?standbyok=true" "$STUB_LOG"; then
  ok "verify: static, raft, 2.7.4, recovery seal: ok, as the name openbao at d05's address"
else bad "verify ok" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
export STUB_SEAL_STATUS='{"type":"shamir","initialized":true,"sealed":false,"version":"2.7.4","storage_type":"raft","recovery_seal":false}'
run d05 "$E5" "$R5" verify
[ "$rc" -eq 1 ] && grep -q '^verify: FAIL: type "shamir"' "$T/out" && ok "verify fails on a Shamir seal" || bad "verify fails on a Shamir seal" "rc=$rc $(tr '\n' ' ' < "$T/out")"
# A sealed node (a wrong key, the test01 rehearsal): sys/health says standby: true; no role is shown.
export STUB_SEAL_STATUS='{"type":"static","initialized":true,"sealed":true,"version":"2.7.4","storage_type":"raft","recovery_seal":true}'
export STUB_HEALTH='{"initialized":true,"sealed":true,"standby":true,"version":"2.7.4"}'
run d05 "$E5" "$R5" verify
[ "$rc" -eq 1 ] && grep -qx 'ha_role: "-"' "$T/out" && grep -q '^verify: FAIL: sealed true' "$T/out" \
  && ok "verify on a sealed node: FAIL, ha_role \"-\" (not standby)" || bad "verify on a sealed node" "rc=$rc $(tr '\n' ' ' < "$T/out")"
unset STUB_HEALTH

# --- the cutover window: fixtures ---------------------------------------------------------------------
# Phrases, not secret-shaped: what matters is that they never reach an argv or an output.
KEY_PHRASE="old shamir key phrase for the offline test"
TOKEN_PHRASE="root token phrase for the offline test"
printf '%s\n' "$KEY_PHRASE" > "$T/key.in"
printf '%s\n' "$TOKEN_PHRASE" > "$T/token.in"
cp "$T/key.in" "$T/key.file"; chmod 600 "$T/key.file"
cp "$T/token.in" "$T/token.file"; chmod 600 "$T/token.file"
N=/dev/null
E4="$T/d04/etc"; R4="$T/d04/root"   # tls-init only: no flag
E6="$T/d06/etc"; R6="$T/d06/root"
printf '%s' "$GOOD_KEY" > "$E6/seal.key"
run d06 "$E6" "$R6" cutover-allow

# --- config shamir and config migrate ------------------------------------------------------------------
runx d05 "$E5" "$R5" $N config;         cp "$T/out" "$T/normal.hcl"
runx d05 "$E5" "$R5" $N config shamir;  cp "$T/out" "$T/shamir.hcl"
runx d05 "$E5" "$R5" $N config migrate; cp "$T/out" "$T/migrate.hcl"
removed="$(diff "$T/normal.hcl" "$T/shamir.hcl" | grep '^<' | tr '\n' '|')"
added="$(diff "$T/normal.hcl" "$T/shamir.hcl" | grep -c '^>')"
[ "$removed" = '< seal "static" {|<   current_key_id = "2026-12"|<   current_key    = "file:///openbao/seal/seal.key"|< }|' ] \
  && [ "$added" = 0 ] && grep -q '^storage "raft" {' "$T/shamir.hcl" && grep -q 'retry_join' "$T/shamir.hcl" \
  && ok "config shamir: the normal config less the seal \"static\" block, nothing else" || bad "config shamir" "removed=$removed added=$added"
want_mig='storage_source "file" {|  path = "/src"|}||storage_destination "raft" {|  path    = "/openbao/data"|  node_id = "d05"|}||cluster_addr = "https://10.0.0.64:8201"|'
[ "$(grep -v '^#' "$T/migrate.hcl" | tr '\n' '|')" = "$want_mig" ] \
  && ok "config migrate: storage_source file /src, storage_destination raft /openbao/data node_id d05, cluster_addr" \
  || bad "config migrate" "$(tr '\n' '|' < "$T/migrate.hcl")"
runx d05 "$E5" "$R5" $N config bogus
[ "$rc" -ne 0 ] && ok "config with an unknown mode: usage, non-zero" || bad "config bogus" "rc=$rc"

# --- migrate-in ----------------------------------------------------------------------------------------
SRC="$T/src"
mkdir -p "$SRC/core" "$SRC/sys"
runx d05 "$E5" "$R5" $N migrate-in
[ "$rc" -eq 1 ] && grep -q usage "$T/out" && ok "migrate-in without SRC_DIR: usage, exit 1" || bad "migrate-in without SRC_DIR" "rc=$rc"
runx test01 "$T/t1e" "$T/t1r" $N migrate-in "$SRC"
expect_denied "migrate-in on a host that is no node refuses, exit 2" "not an OpenBao node"
runx d04 "$E4" "$R4" $N migrate-in "$SRC"
expect_denied "migrate-in without the flag refuses" "not cut over"
runx d05 "$E5" "$R5" $N migrate-in src
expect_denied "migrate-in with a relative SRC_DIR refuses" "not an absolute path"
runx d05 "$E5" "$R5" $N migrate-in "$SRC/../src"
expect_denied "migrate-in with a .. in SRC_DIR refuses" "not an absolute path"
runx d05 "$E5" "$R5" $N migrate-in "$R5/data/old"
expect_denied "migrate-in with SRC_DIR inside data/ refuses" "inside data/"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in with no auth/ in SRC_DIR refuses" "has no auth/"
mkdir -p "$SRC/auth"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in with no logical/ in SRC_DIR refuses" "has no logical/"
# The runbook's copy (core, sys, logical) lost auth/'s users and roles in the test01 rehearsal.
mv "$SRC/auth" "$SRC/auth.away"; mkdir -p "$SRC/logical"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in with core, sys and logical only (no auth/: its users and roles) refuses" "has no auth/"
mv "$SRC/auth.away" "$SRC/auth"
touch "$SRC/.unseal_key"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in with a dotfile in SRC_DIR (the old key or token) refuses" "holds a dotfile"
rm -f "$SRC/.unseal_key"
STUB_RUNNING=1 runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in while an openbao container runs refuses" "container runs"
touch "$R5/data/leftover"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
expect_denied "migrate-in into a raft folder that is not empty refuses" "not empty"
rm "$R5/data/leftover"
STUB_MIGRATE_RC=3 runx d05 "$E5" "$R5" $N migrate-in "$SRC"
[ "$rc" -eq 1 ] && grep -q '^migrate-in: FAIL' "$T/out" && [ ! -e "$R5/migrate-done" ] && [ -s "$R5/migrate-started" ] \
  && ok "migrate-in: a failed operator migrate is a FAIL, exit 1, no migrate-done (migrate-started written first)" || bad "migrate-in failure" "rc=$rc $(tr '\n' ' ' < "$T/out")"
IMAGE="$(sed -n 's/^ *image: *//p' "$REPO/docker/openbao/compose.yml")"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
if [ "$rc" -eq 0 ] && grep -qx "migrate-in: ok: 3 keys copied from $SRC into raft (node_id d05); $SRC set mode 000; next: up-shamir" "$T/out" \
   && grep -qxF "OPENBAO_ADDR= docker run --rm --name openbao-migrate --network none --user 62100:62100 -v $SRC:/src -v $R5/data:/openbao/data -v $R5/config/migrate.hcl:/migrate.hcl:ro --entrypoint bao $IMAGE operator migrate -config=/migrate.hcl" "$STUB_LOG"; then
  ok "migrate-in: one operator migrate in a throwaway container of the pinned image, 62100, no network; a one-line summary"
else bad "migrate-in runs operator migrate" "rc=$rc $(tr '\n' ' ' < "$T/out") $(tr '\n' ' ' < "$STUB_LOG")"; fi
cmp -s "$R5/config/migrate.hcl" "$T/migrate.hcl" && ok "migrate-in: config/migrate.hcl is config migrate's" || bad "migrate-in: config/migrate.hcl"
[ -s "$R5/migrate-done" ] && [ "$(stat -f %Lp "$SRC" 2>/dev/null || stat -c %a "$SRC")" = 0 ] \
  && ok "migrate-in: marker migrate-done, SRC_DIR mode 000" || bad "migrate-in: marker and SRC_DIR mode"
runx d05 "$E5" "$R5" $N migrate-in "$SRC"
[ "$rc" -eq 0 ] && grep -q '^migrate-in: already done' "$T/out" && ! grep -q 'docker run' "$STUB_LOG" \
  && ok "migrate-in again: already done, exit 0, nothing run" || bad "migrate-in again" "rc=$rc $(tr '\n' ' ' < "$T/out")"

# --- up refuses the migrated Shamir data; up-shamir ---------------------------------------------------
run d05 "$E5" "$R5" up
expect_refused "up after migrate-in, before seal-migrate, refuses (exit 0)" "seal migration is not done"
runx test01 "$T/t1e" "$T/t1r" $N up-shamir
expect_denied "up-shamir on a host that is no node refuses" "not an OpenBao node"
runx d04 "$E4" "$R4" $N up-shamir
expect_denied "up-shamir without the flag refuses" "not cut over"
runx d06 "$E6" "$R6" $N up-shamir
expect_denied "up-shamir on a node migrate-in did not fill refuses" "migrate-done"
touch "$R6/migrate-done"; mkdir -p "$R6/data"
runx d06 "$E6" "$R6" $N up-shamir
expect_denied "up-shamir with an empty raft folder refuses" "data/ is empty"
rm "$R6/migrate-done"
runx d05 "$E5" "$R5" $N up-shamir
if [ "$rc" -eq 0 ] && grep -qx "OPENBAO_ADDR=10.0.0.64 docker compose -f /.*/scripts/docker/openbao/compose.yml up -d --force-recreate" "$STUB_LOG" \
   && ! grep -q 'seal "static"' "$R5/config/openbao.hcl" && grep -q 'tls_key_file' "$R5/config/openbao.hcl" \
   && cmp -s "$R5/config/openbao.hcl" "$T/shamir.hcl"; then
  ok "up-shamir: config/openbao.hcl without the seal block, the container recreated"
else bad "up-shamir" "rc=$rc $(tr '\n' ' ' < "$T/out") $(tr '\n' ' ' < "$STUB_LOG")"; fi

# --- seal-migrate --------------------------------------------------------------------------------------
SEQ="$T/seal.seq"; export STUB_SEAL_SEQ="$SEQ"
unset STUB_SEAL_STATUS
S_SHAMIR_SEALED='{"type":"shamir","initialized":true,"sealed":true,"migration":false,"recovery_seal":false}'
S_SHAMIR_OPEN='{"type":"shamir","initialized":true,"sealed":false,"migration":false,"recovery_seal":false}'
S_PENDING='{"type":"static","initialized":true,"sealed":true,"migration":true,"recovery_seal":true}'
S_DONE='{"type":"static","initialized":true,"sealed":false,"migration":false,"recovery_seal":true}'
runx d06 "$E6" "$R6" "$T/key.in" seal-migrate
expect_denied "seal-migrate on a node migrate-in did not fill refuses" "migrate-done"
runx d05 "$E5" "$R5" $N seal-migrate
expect_denied "seal-migrate with nothing on stdin refuses" "empty"
printf '%s\n%s\n' "$KEY_PHRASE" "$KEY_PHRASE" > "$T/two.in"
runx d05 "$E5" "$R5" "$T/two.in" seal-migrate
expect_denied "seal-migrate with two lines on stdin refuses" "more than one line"
printf 'a "quoted" phrase\n' > "$T/quote.in"
runx d05 "$E5" "$R5" "$T/quote.in" seal-migrate
expect_denied "seal-migrate with a quote in the key refuses (it goes into JSON)" "quote"
cp "$T/key.in" "$T/key.open"; chmod 644 "$T/key.open"
runx d05 "$E5" "$R5" $N seal-migrate "$T/key.open"
expect_denied "seal-migrate with a key file of mode 644 refuses" "not 600"
runx d05 "$E5" "$R5" $N seal-migrate "$T/no-such-key"
expect_denied "seal-migrate with a missing key file refuses" "no file"
: > "$SEQ"
runx d05 "$E5" "$R5" "$T/key.in" seal-migrate
expect_denied "seal-migrate when the node does not answer refuses" "run up-shamir"
printf '%s\n' "$S_SHAMIR_SEALED" > "$SEQ"
: > "$STUB_STDIN"
STUB_UNSEAL_ERR=1 runx d05 "$E5" "$R5" "$T/key.in" seal-migrate
expect_denied "seal-migrate with a key the Shamir node refuses: refused, nothing restarted" "refused the key"
printf '%s\n' "$S_SHAMIR_SEALED" "$S_SHAMIR_SEALED" "$S_SHAMIR_OPEN" "$S_PENDING" "$S_DONE" > "$SEQ"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/key.in" seal-migrate
if [ "$rc" -eq 0 ] && grep -q '^seal-migrate: ok: type static, unsealed, recovery_seal true' "$T/out" \
   && grep -q 'log: .*core: seal migration complete' "$T/out" && [ -e "$R5/seal-migrate-done" ]; then
  ok "seal-migrate: Shamir unseal, static seal, migrate unseal: type static, recovery_seal true, marker"
else bad "seal-migrate" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
want_bodies="{\"key\":\"$KEY_PHRASE\"}|{\"key\":\"$KEY_PHRASE\",\"migrate\":true}|"
[ "$(tr '\n' '|' < "$STUB_STDIN")" = "$want_bodies" ] \
  && ok "seal-migrate: the key went only as JSON bodies on curl's stdin, {\"key\"} then {\"key\",\"migrate\":true}" \
  || bad "seal-migrate bodies on stdin" "$(wc -l < "$STUB_STDIN") lines"
grep -q -- '-X PUT -H Content-Type: application/json --data-binary @- https://openbao:8200/v1/sys/unseal' "$STUB_LOG" \
  && grep -q -- "--resolve openbao:8200:10.0.0.64" "$STUB_LOG" \
  && ok "seal-migrate: PUT sys/unseal at d05 as the name openbao, body from stdin" || bad "seal-migrate: unseal request"
grep -q 'docker compose .* up -d --force-recreate' "$STUB_LOG" && grep -q 'seal "static"' "$R5/config/openbao.hcl" \
  && cmp -s "$R5/config/openbao.hcl" "$T/normal.hcl" && ok "seal-migrate: the normal config (seal \"static\") rendered, the container recreated" \
  || bad "seal-migrate: config and recreate"
# Resumed: a node already sealed with a pending migration gets only the migrate unseal.
printf '%s\n' "$S_PENDING" "$S_DONE" > "$SEQ"
rm "$R5/seal-migrate-done"; : > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/key.file" seal-migrate "$T/key.file"
[ "$rc" -eq 0 ] && [ "$(tr '\n' '|' < "$STUB_STDIN")" = "{\"key\":\"$KEY_PHRASE\",\"migrate\":true}|" ] && ! grep -q 'docker compose' "$STUB_LOG" \
  && ok "seal-migrate resumes a pending migration (key from a 600 file): the migrate unseal only, no restart" \
  || bad "seal-migrate resume" "rc=$rc $(tr '\n' ' ' < "$T/out")"
printf '%s\n' "$S_PENDING" "$S_PENDING" > "$SEQ"
STUB_UNSEAL_ERR=1 runx d05 "$E5" "$R5" "$T/key.in" seal-migrate
[ "$rc" -eq 1 ] && grep -q '^seal-migrate: FAIL: the node refused the migrate unseal' "$T/out" \
  && ok "seal-migrate: a refused migrate unseal is a FAIL, exit 1" || bad "seal-migrate refused migrate" "rc=$rc $(tr '\n' ' ' < "$T/out")"
printf '%s\n' "$S_DONE" > "$SEQ"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/key.in" seal-migrate
[ "$rc" -eq 0 ] && grep -q '^seal-migrate: already done' "$T/out" && ! [ -s "$STUB_STDIN" ] && [ -e "$R5/seal-migrate-done" ] \
  && ok "seal-migrate on a migrated node: already done, no key sent" || bad "seal-migrate already done" "rc=$rc $(tr '\n' ' ' < "$T/out")"
runx d05 "$E5" "$R5" $N up-shamir
expect_denied "up-shamir after seal-migrate refuses" "seal migration is done"
run d05 "$E5" "$R5" up
[ "$rc" -eq 0 ] && grep -qx "OPENBAO_ADDR=10.0.0.64 docker compose -f /.*/scripts/docker/openbao/compose.yml up -d" "$STUB_LOG" \
  && ok "up after seal-migrate starts the node again" || bad "up after seal-migrate" "rc=$rc $(tr '\n' ' ' < "$T/out")"

# --- seal-restart and seal-confirm: seal-migrate's halves without the key (d06) ----------------------
# Every run has the key on stdin: neither switch may read it (checked at the end of this block).
: > "$STUB_STDIN"
runx test01 "$T/t1e" "$T/t1r" "$T/key.in" seal-restart
expect_denied "seal-restart on a host that is no node refuses" "not an OpenBao node"
runx d04 "$E4" "$R4" "$T/key.in" seal-restart
expect_denied "seal-restart without the flag refuses" "not cut over"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
expect_denied "seal-restart on a node migrate-in did not fill refuses" "migrate-done"
touch "$R6/migrate-done"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
expect_denied "seal-restart with an empty raft folder refuses" "data/ is empty"
runx d05 "$E5" "$R5" "$T/key.in" seal-restart
expect_denied "seal-restart where seal-migrate-done exists refuses" "seal migration is done"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart extra
[ "$rc" -eq 1 ] && grep -q usage "$T/out" && ok "seal-restart with an argument: usage, exit 1" || bad "seal-restart with an argument" "rc=$rc"
touch "$R6/data/vault.db"
runx d06 "$E6" "$R6" $N config; cp "$T/out" "$T/d06-normal.hcl"
runx d06 "$E6" "$R6" $N up-shamir
printf '%s\n' "$S_SHAMIR_SEALED" "$S_SHAMIR_SEALED" "$S_PENDING" > "$SEQ"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
if [ "$rc" -eq 0 ] && grep -qx 'seal-restart: ok: type static, sealed true, migration true, recovery_seal true; next: the migrate unseal, then seal-confirm' "$T/out" \
   && grep -qx "OPENBAO_ADDR=10.0.0.65 docker compose -f /.*/scripts/docker/openbao/compose.yml up -d --force-recreate" "$STUB_LOG" \
   && grep -q '^seal "static" {$' "$R6/config/openbao.hcl" && cmp -s "$R6/config/openbao.hcl" "$T/d06-normal.hcl" \
   && ! grep -q 'sys/unseal' "$STUB_LOG" && [ ! -e "$R6/seal-migrate-done" ]; then
  ok "seal-restart: the normal config (seal \"static\") rendered, the container recreated, a pending migration reported; no unseal, no marker"
else bad "seal-restart" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
printf '%s\n' "$S_PENDING" > "$SEQ"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
[ "$rc" -eq 0 ] && grep -q '^seal-restart: already restarted: type static, sealed true, migration true' "$T/out" && ! grep -q 'docker compose' "$STUB_LOG" \
  && ok "seal-restart again (migration pending): already restarted, exit 0, nothing restarted" || bad "seal-restart again" "rc=$rc $(tr '\n' ' ' < "$T/out")"
printf '%s\n' "$S_SHAMIR_SEALED" > "$SEQ"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
[ "$rc" -eq 1 ] && grep -q '^seal-restart: FAIL: .*(type shamir, sealed true, migration false, recovery_seal false)$' "$T/out" && [ ! -e "$R6/seal-migrate-done" ] \
  && ok "seal-restart: no pending migration after the restart is a FAIL, exit 1" || bad "seal-restart FAIL" "rc=$rc $(tr '\n' ' ' < "$T/out")"
printf '%s\n' "$S_DONE" > "$SEQ"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
expect_denied "seal-restart on a node already unsealed on the static seal refuses (nothing restarted)" "run seal-confirm"

runx test01 "$T/t1e" "$T/t1r" "$T/key.in" seal-confirm
expect_denied "seal-confirm on a host that is no node refuses" "not an OpenBao node"
runx d04 "$E4" "$R4" "$T/key.in" seal-confirm
expect_denied "seal-confirm without the flag refuses" "not cut over"
mv "$R6/migrate-done" "$R6/migrate-done.away"
runx d06 "$E6" "$R6" "$T/key.in" seal-confirm
expect_denied "seal-confirm on a node migrate-in did not fill refuses" "migrate-done"
mv "$R6/migrate-done.away" "$R6/migrate-done"
for st in PENDING SHAMIR_OPEN DOWN; do
  case $st in
    PENDING)     printf '%s\n' "$S_PENDING" > "$SEQ"; want='observed type static, sealed true, migration true, recovery_seal true$' ;;
    SHAMIR_OPEN) printf '%s\n' "$S_SHAMIR_OPEN" > "$SEQ"; want='observed type shamir, sealed false, migration false, recovery_seal false$' ;;
    DOWN)        : > "$SEQ"; want='observed no sys/seal-status answer$' ;;
  esac
  runx d06 "$E6" "$R6" "$T/key.in" seal-confirm
  [ "$rc" -eq 1 ] && grep -q "^seal-confirm: FAIL: want type static, sealed false, migration false, recovery_seal true; $want" "$T/out" \
    && [ ! -e "$R6/seal-migrate-done" ] && ! grep -q 'docker' "$STUB_LOG" \
    && ok "seal-confirm on $st: FAIL with the observed state, exit 1, no marker" || bad "seal-confirm on $st" "rc=$rc $(tr '\n' ' ' < "$T/out")"
done
run d06 "$E6" "$R6" up
# It names the split path's next steps (the test01 rehearsal: after the migrate unseal it named only
# seal-migrate, which reads the key on the node).
expect_refused "up after seal-restart, before seal-confirm, refuses and names seal-confirm" "seal migration is not done (up-shamir, then seal-restart, the migrate unseal and seal-confirm; or seal-migrate)"
# The migrate unseal still finishing: a pending read first, then the good state.
printf '%s\n' "$S_PENDING" "$S_DONE" > "$SEQ"
runx d06 "$E6" "$R6" "$T/key.in" seal-confirm
[ "$rc" -eq 0 ] && grep -qx "seal-confirm: ok: type static, sealed false, migration false, recovery_seal true (the old Shamir key is now the recovery key); $R6/seal-migrate-done written: up starts this node" "$T/out" \
  && [ -e "$R6/seal-migrate-done" ] && ! grep -q 'docker' "$STUB_LOG" \
  && ok "seal-confirm on static, unsealed, no migration, recovery_seal: marker seal-migrate-done" || bad "seal-confirm ok" "rc=$rc $(tr '\n' ' ' < "$T/out")"
runx d06 "$E6" "$R6" "$T/key.in" seal-confirm
[ "$rc" -eq 0 ] && grep -q '^seal-confirm: already confirmed' "$T/out" && [ -e "$R6/seal-migrate-done" ] \
  && ok "seal-confirm again: already confirmed, exit 0" || bad "seal-confirm again" "rc=$rc $(tr '\n' ' ' < "$T/out")"
runx d06 "$E6" "$R6" "$T/key.in" seal-restart
expect_denied "seal-restart after seal-confirm refuses" "seal migration is done"
runx d06 "$E6" "$R6" $N up-shamir
expect_denied "up-shamir after seal-confirm refuses" "seal migration is done"
run d06 "$E6" "$R6" up
[ "$rc" -eq 0 ] && grep -qx "OPENBAO_ADDR=10.0.0.65 docker compose -f /.*/scripts/docker/openbao/compose.yml up -d" "$STUB_LOG" \
  && ok "up after seal-confirm starts the node" || bad "up after seal-confirm" "rc=$rc $(tr '\n' ' ' < "$T/out")"
! [ -s "$STUB_STDIN" ] && ok "seal-restart and seal-confirm sent nothing on curl's stdin (no key)" || bad "seal-restart/seal-confirm stdin" "$(wc -l < "$STUB_STDIN") lines"
bodies="$(awk '/^do_seal_(restart|confirm)\(\) \{$/,/^}$/' "$REPO/docker/openbao/openbao.sh")"
[ "$(grep -c '^do_seal_' <<<"$bodies")" = 2 ] && ! grep -Eq 'read_secret|SECRET|unseal_post|sys/unseal|(^|[^a-z_])read( |$)|<&0|/dev/stdin|\$1' <<<"$bodies" \
  && ok "seal-restart and seal-confirm read no key: no read_secret, SECRET, unseal, stdin or argument" || bad "seal-restart/seal-confirm read a key"
# Back to a joined node's state for the rollback cases below.
rm -f "$R6/seal-migrate-done" "$R6/migrate-done" "$R6/data/vault.db"
unset STUB_SEAL_SEQ

# --- fingerprint ---------------------------------------------------------------------------------------
mkdir -p "$STUB_API"
echo '{"data":{"token/":{"type":"token","accessor":"auth_token_x"},"jwt-gitlab/":{"type":"jwt"}}}' > "$STUB_API/sys_auth"
echo '{"data":{"secret/":{"type":"kv","options":{"version":"2"}},"sys/":{"type":"system"},"cubbyhole/":{"type":"cubbyhole"},"old/":{"type":"kv","options":null}}}' > "$STUB_API/sys_mounts"
echo '{"data":{"keys":["default","root","hub"]}}' > "$STUB_API/sys_policies_acl"
echo '{"data":{"keys":["alpha","beta/","gamma"]}}' > "$STUB_API/secret_metadata_"
echo '{"data":{"keys":["delta","epsilon/"]}}' > "$STUB_API/secret_metadata_beta_"
echo '{"data":{"keys":["zeta"]}}' > "$STUB_API/secret_metadata_beta_epsilon_"
# An auth method's own entries (roles here) are counted: a copy without the storage's auth/ folder
# keeps the method and loses them (the test01 rehearsal); token/ has no roles (404: 0).
echo '{"data":{"keys":["rolename_q","rolename_r"]}}' > "$STUB_API/auth_jwt-gitlab_role"
want_fp='auth_methods 2|auth jwt-gitlab/ jwt role 2|auth token/ token roles 0|secret_mounts 4|mount cubbyhole/ cubbyhole|mount old/ kv kv1|mount secret/ kv kv2|mount sys/ system|policies 3|kv old/ keys 0|kv secret/ keys 4|'
: > "$STUB_STDIN"
STUB_HOST=d05 OPENBAO_ETC_DIR="$E5" OPENBAO_ROOT_DIR="$R5" bash "$T/scripts/d05/apps/openbao/openbao.sh" fingerprint node \
  > "$T/fp.out" 2> "$T/fp.err" < "$T/token.in"; rc=$?
cat "$T/fp.out" "$T/fp.err" >> "$ALL"
[ "$rc" -eq 0 ] && [ "$(tr '\n' '|' < "$T/fp.out")" = "$want_fp" ] \
  && ok "fingerprint node: counts and mount paths only, one line each, stable order (4 kv keys, recursive)" \
  || bad "fingerprint node" "rc=$rc $(tr '\n' '|' < "$T/fp.out") $(tr '\n' ' ' < "$T/fp.err")"
grep -q -- "--cacert .* --resolve openbao:8200:10.0.0.64 -H @- -w" "$STUB_LOG" && grep -q 'https://openbao:8200/v1/secret/metadata/beta/epsilon/?list=true' "$STUB_LOG" \
  && ok "fingerprint node: the committed CA, the name openbao at d05, the token header from stdin, LIST by ?list=true" \
  || bad "fingerprint node requests"
[ "$(sort -u "$STUB_STDIN")" = "X-Vault-Token: $TOKEN_PHRASE" ] && ok "fingerprint: the token only as a header on curl's stdin" \
  || bad "fingerprint: the token on stdin" "$(sort -u "$STUB_STDIN" | wc -l) distinct lines"
grep -q -E 'alpha|delta|zeta|hub|auth_token_x|rolename' "$T/fp.out" && bad "fingerprint prints no key name, policy name or accessor" \
  || ok "fingerprint prints no key name, policy name or accessor"
runx d05 "$E5" "$R5" $N fingerprint https://vault.asyla.org "$T/token.file"
[ "$rc" -eq 0 ] && [ "$(grep -v '^\[openbao\]' "$T/out" | tr '\n' '|')" = "$want_fp" ] && ! grep -q -- '--cacert' "$STUB_LOG" \
  && grep -q ' https://vault.asyla.org/v1/sys/auth$' "$STUB_LOG" \
  && ok "fingerprint https://vault.asyla.org (token from a 600 file): system trust, same lines" \
  || bad "fingerprint vault.asyla.org" "rc=$rc $(tr '\n' '|' < "$T/out")"
runx d05 "$E5" "$R5" "$T/token.in" fingerprint http://vault.asyla.org
expect_denied "fingerprint with a target that is not node or https:// refuses" "TARGET is node"
runx test01 "$T/t1e" "$T/t1r" "$T/token.in" fingerprint node
expect_denied "fingerprint node on a host that is no node refuses" "not an OpenBao node"
mv "$STUB_API/sys_auth" "$STUB_API/sys_auth.away"
runx d05 "$E5" "$R5" "$T/token.in" fingerprint node
[ "$rc" -eq 1 ] && grep -q 'fingerprint: HTTP 404 for sys/auth' "$T/out" && ok "fingerprint: a failed read is exit 1, one line" \
  || bad "fingerprint failed read" "rc=$rc $(tr '\n' ' ' < "$T/out")"
mv "$STUB_API/sys_auth.away" "$STUB_API/sys_auth"
runx d05 "$E5" "$R5" $N fingerprint node
expect_denied "fingerprint with no token on stdin refuses" "empty"

# --- snapshot ------------------------------------------------------------------------------------------
export STUB_SEAL_STATUS="$S_PENDING"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$R5/snapshots"
expect_denied "snapshot of a sealed node refuses" "not unsealed"
export STUB_SEAL_STATUS="$S_DONE"
runx d05 "$E5" "$R5" "$T/token.in" snapshot snapshots
expect_denied "snapshot with a relative DEST_DIR refuses" "not an absolute path"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$R5/data"
expect_denied "snapshot into data/ refuses" "inside data/"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$T/no/such/dir"
expect_denied "snapshot into a folder that cannot be made refuses" "not a directory"
runx d04 "$E4" "$R4" "$T/token.in" snapshot "$R4"
expect_denied "snapshot without the flag refuses" "not cut over"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$R5/snapshots"
snap="$(ls "$R5/snapshots"/openbao-d05-*.snap 2>/dev/null | head -n 1)"
if [ "$rc" -eq 0 ] && [ -s "$snap" ] && grep -q "^snapshot: ok: $snap (.* bytes, mode 600, sha256 [0-9a-f]\{64\}); restore it only on test01" "$T/out" \
   && [ "$(stat -f %Lp "$snap" 2>/dev/null || stat -c %a "$snap")" = 600 ] \
   && [ "$(stat -f %Lp "$R5/snapshots" 2>/dev/null || stat -c %a "$R5/snapshots")" = 700 ] \
   && grep -q -- "-H @- -o $R5/snapshots/openbao-d05-.*\.snap\.part https://openbao:8200/v1/sys/storage/raft/snapshot" "$STUB_LOG" \
   && [ "$(cat "$STUB_STDIN")" = "X-Vault-Token: $TOKEN_PHRASE" ]; then
  ok "snapshot: GET sys/storage/raft/snapshot to DEST_DIR (made 700), file mode 600, token header on stdin"
else bad "snapshot" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
! grep -q 'removed\|keep' "$T/out" && ok "snapshot without KEEP removes nothing" || bad "snapshot without KEEP" "$(tr '\n' ' ' < "$T/out")"

# --- snapshot-keep: the nightly snapshot to nas01 (theOrg #947) ---------------------------------------
# A stand-in NAS: mountpoint answers 0 only for the folders in $STUB_MOUNTS.
NAS="$T/nas"; mkdir -p "$NAS/data1/docker"; export OPENBAO_NAS_DIR="$NAS"
ND="$NAS/data1/docker/openbao/snapshots"
no_fetch() { ! grep -q 'curl' "$STUB_LOG" && ! [ -s "$STUB_STDIN" ]; }
: > "$STUB_STDIN"
for k in 0 x 1000 07; do
  runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" "$k"
  if [ "$rc" -eq 2 ] && grep -q "^refused: KEEP $k is not a whole number" "$T/out" && no_fetch; then
    ok "snapshot-keep refuses KEEP $k before any read"
  else bad "snapshot-keep KEEP $k" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
done
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND"
[ "$rc" -eq 1 ] && grep -q 'usage:' "$T/out" && no_fetch && ok "snapshot-keep without KEEP: usage" || bad "snapshot-keep without KEEP" "rc=$rc"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$ND" - 7
[ "$rc" -eq 1 ] && grep -q 'usage:' "$T/out" && no_fetch && ok "snapshot takes no KEEP: usage" || bad "snapshot with three ARGs" "rc=$rc"
unset STUB_MOUNTS
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" 7
expect_denied "snapshot-keep to a NAS share that is not mounted refuses" "data1/docker is not mounted"
no_fetch && ! [ -e "$NAS/data1/docker/openbao" ] && ok "an unmounted NAS share: nothing read, no folder made" || bad "unmounted NAS share" "$(ls "$NAS/data1/docker")"
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$ND"
expect_denied "snapshot to an unmounted NAS share refuses too" "not mounted"
export STUB_MOUNTS="$NAS/data1/docker"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$NAS/data1/elsewhere" 7
expect_denied "snapshot-keep outside a share's docker folder refuses" "not inside a NAS share's docker folder"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$NAS/data1/docker" 7
expect_denied "snapshot-keep into the share's docker folder itself refuses" "not inside a NAS share's docker folder"
chmod 555 "$NAS/data1/docker"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" 7
expect_denied "snapshot-keep to a read-only share (a replica) refuses" "read-only"
no_fetch && ok "a read-only share: nothing read" || bad "read-only share fetched"
chmod 755 "$NAS/data1/docker"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" 7
m() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }
if [ "$rc" -eq 0 ] && [ "$(ls "$ND"/openbao-d05-*.snap | wc -l | tr -d ' ')" = 1 ] && [ "$(m "$NAS/data1/docker/openbao")" = 700 ] \
   && [ "$(m "$ND")" = 700 ] && grep -q "^snapshot: ok: $ND/openbao-d05-" "$T/out" && grep -q '^snapshot: keep 7: 1 kept, 0 removed' "$T/out"; then
  ok "snapshot-keep to a mounted share makes openbao/snapshots (700 each) and keeps the one file"
else bad "snapshot-keep first run" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
# Older snapshots from all three nodes (node order is not time order), and what must stay: a .part,
# another file, a name without a time.
rm -f "$ND"/openbao-d05-*.snap
for f in d06-20201201T010000Z d04-20201202T010000Z d05-20201203T010000Z d06-20201204T010000Z \
         d05-20201205T010000Z d06-20201206T010000Z d04-20201207T010000Z d06-20201208T010000Z; do
  printf 'old\n' > "$ND/openbao-$f.snap"
done
printf 'x\n' > "$ND/openbao-d04-20200101T000000Z.snap.part"
printf 'x\n' > "$ND/notes.txt"
printf 'x\n' > "$ND/openbao-old.snap"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" 3
new="$(ls "$ND"/openbao-d05-2*.snap 2>/dev/null | grep -v 2020 | head -n 1)"
left="$(cd "$ND" && ls | LC_ALL=C sort | tr '\n' ' ')"
want="notes.txt openbao-d04-20200101T000000Z.snap.part openbao-d04-20201207T010000Z.snap $(basename "$new") openbao-d06-20201208T010000Z.snap openbao-old.snap "
want="$(printf '%s\n' $want | LC_ALL=C sort | tr '\n' ' ')"
if [ "$rc" -eq 0 ] && [ -n "$new" ] && [ "$left" = "$want" ] && [ "$(grep -c '^snapshot: removed ' "$T/out")" = 6 ] \
   && grep -q '^snapshot: keep 3: 3 kept, 6 removed' "$T/out" && grep -q "^snapshot: removed $ND/openbao-d06-20201201T010000Z.snap$" "$T/out" \
   && [ "$(cat "$STUB_STDIN")" = "X-Vault-Token: $TOKEN_PHRASE" ]; then
  ok "snapshot-keep 3: keeps the newest three by time across nodes; .part, other files and undated names stay"
else bad "snapshot-keep prune" "rc=$rc left=[$left] want=[$want] $(tr '\n' ' ' < "$T/out")"; fi
# Without KEEP the same folder is left as it is.
runx d05 "$E5" "$R5" "$T/token.in" snapshot "$ND"
[ "$rc" -eq 0 ] && ! grep -q 'removed\|keep' "$T/out" && [ "$(ls "$ND"/openbao-*.snap | wc -l | tr -d ' ')" -ge 4 ] \
  && ok "snapshot (no KEEP) to the share removes nothing" || bad "snapshot no KEEP on the share" "rc=$rc $(tr '\n' ' ' < "$T/out")"
# Folder modes on the share (asyla #2446): nas01's inherited ACL overrides a umask, so each level is
# made with mkdir -m 700 and set back to 700 on every run; the share's docker folder keeps its mode.
chmod 775 "$NAS/data1/docker"
: > "$STUB_STDIN"
(umask 000 && runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$NAS/data1/docker/m1/m2/m3" 7; echo "$rc" > "$T/rc.sub")
rc="$(cat "$T/rc.sub")"
if [ "$rc" -eq 0 ] && [ "$(m "$NAS/data1/docker/m1")" = 700 ] && [ "$(m "$NAS/data1/docker/m1/m2")" = 700 ] \
   && [ "$(m "$NAS/data1/docker/m1/m2/m3")" = 700 ] && [ "$(m "$NAS/data1/docker")" = 775 ]; then
  ok "snapshot-keep under umask 000: each new level of a nested DEST_DIR is 700, the docker folder keeps 775"
else bad "snapshot-keep nested levels under umask 000" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
chmod 777 "$NAS/data1/docker/openbao" "$ND"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$ND" 7
if [ "$rc" -eq 0 ] && [ "$(m "$NAS/data1/docker/openbao")" = 700 ] && [ "$(m "$ND")" = 700 ] \
   && [ "$(m "$NAS/data1/docker")" = 775 ]; then
  ok "snapshot-keep sets existing 777 levels this user owns back to 700; the docker folder keeps 775"
else bad "snapshot-keep repair of 777 levels" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
ln -s "$NAS/data1/docker/openbao" "$NAS/data1/docker/linked"
chmod 777 "$NAS/data1/docker/openbao"
: > "$STUB_STDIN"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$NAS/data1/docker/linked/snapshots" 7
expect_denied "snapshot-keep through a symlinked level refuses" "linked is a symlink"
no_fetch && [ "$(m "$NAS/data1/docker/openbao")" = 777 ] && ok "a symlinked level: nothing read, its target's mode not changed" \
  || bad "symlinked level" "$(m "$NAS/data1/docker/openbao")"
ln -s "$NAS/data1/docker/openbao/snapshots" "$NAS/data1/docker/openbao/snaplink"
runx d05 "$E5" "$R5" "$T/token.in" snapshot-keep "$NAS/data1/docker/openbao/snaplink" 7
expect_denied "snapshot-keep to a DEST_DIR that is itself a symlink refuses" "snaplink is a symlink"
rm "$NAS/data1/docker/linked" "$NAS/data1/docker/openbao/snaplink"
chmod 755 "$NAS/data1/docker" "$NAS/data1/docker/openbao"
# A level owned by another user (left as it is, not refused) needs root to set up: not tested here.
unset STUB_MOUNTS OPENBAO_NAS_DIR
unset STUB_SEAL_STATUS

# --- restart -------------------------------------------------------------------------------------------
runx test01 "$T/t1e" "$T/t1r" $N restart
expect_denied "restart on a host that is no node refuses" "not an OpenBao node"
runx d05 "$E5" "$R5" $N restart
expect_denied "restart with no openbao container refuses" "no openbao container"
STUB_EXISTS=1 runx d05 "$E5" "$R5" $N restart
if [ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "restart: ok: d05 answers, unsealed" ] \
   && grep -qx "OPENBAO_ADDR=10.0.0.64 docker compose -f /.*/scripts/docker/openbao/compose.yml restart" "$STUB_LOG" \
   && grep -q -- "--cacert .* --resolve openbao:8200:10.0.0.64 https://openbao:8200/v1/sys/health?standbyok=true" "$STUB_LOG"; then
  ok "restart: compose restart, then sys/health?standbyok=true as openbao with the committed CA: unsealed"
else bad "restart" "rc=$rc $(tr '\n' ' ' < "$T/out") $(tr '\n' ' ' < "$STUB_LOG")"; fi
STUB_EXISTS=1 STUB_HEALTH='{"initialized":true,"sealed":true,"standby":true,"version":"2.7.4"}' runx d05 "$E5" "$R5" $N restart
[ "$rc" -eq 0 ] && [ "$(cat "$T/out")" = "restart: ok: d05 answers, sealed" ] \
  && ok "restart on a node that stays sealed: reports sealed, exit 0 (verify judges)" || bad "restart sealed" "rc=$rc $(tr '\n' ' ' < "$T/out")"
STUB_EXISTS=1 STUB_HEALTH_DOWN=1 runx d05 "$E5" "$R5" $N restart
[ "$rc" -eq 1 ] && grep -q '^restart: FAIL: d05 restarted but https://10.0.0.64:8200 gave no sys/health answer' "$T/out" \
  && ok "restart with no answer: FAIL, exit 1" || bad "restart no answer" "rc=$rc $(tr '\n' ' ' < "$T/out")"

# --- down ----------------------------------------------------------------------------------------------
runx test01 "$T/t1e" "$T/t1r" $N down
expect_denied "down on a host that is no node refuses" "not an OpenBao node"
STUB_RUNNING=1 runx d05 "$E5" "$R5" $N down
if [ "$rc" -eq 0 ] && grep -q '^down: the openbao container on d05 stopped and removed' "$T/out" \
   && grep -qx "OPENBAO_ADDR=10.0.0.64 docker compose -f /.*/scripts/docker/openbao/compose.yml down" "$STUB_LOG" \
   && [ -e "$R5/data/vault.db" ] && [ -s "$E5/seal.key" ] && [ -s "$E5/tls/key.pem" ] && [ -s "$E5/tls/cert.pem" ] \
   && [ -e "$R5/seal-migrate-done" ] && [ -e "$R5/cutover-ok" ] && [ -s "$R5/config/openbao.hcl" ]; then
  ok "down: compose down only (no -v, no --rmi); data/, config/, seal key, TLS pair, flag and markers kept"
else bad "down" "rc=$rc $(tr '\n' ' ' < "$T/out") $(tr '\n' ' ' < "$STUB_LOG")"; fi
runx d05 "$E5" "$R5" $N down
[ "$rc" -eq 0 ] && grep -q '^down: already down on d05' "$T/out" && ok "down with no container: already down, exit 0" \
  || bad "down again" "rc=$rc $(tr '\n' ' ' < "$T/out")"

# --- cutover-revoke ------------------------------------------------------------------------------------
runx test01 "$T/t1e" "$T/t1r" $N cutover-revoke
expect_denied "cutover-revoke on a host that is no node refuses" "not an OpenBao node"
STUB_RUNNING=1 runx d06 "$E6" "$R6" $N cutover-revoke
expect_denied "cutover-revoke while a container runs refuses" "run down first"
STUB_EXISTS=1 runx d06 "$E6" "$R6" $N cutover-revoke
expect_denied "cutover-revoke with a stopped container refuses" "run down first"
[ -e "$R6/cutover-ok" ] && ok "cutover-revoke refused: the flag stays" || bad "cutover-revoke refused: the flag stays"
runx d06 "$E6" "$R6" $N cutover-revoke
[ "$rc" -eq 0 ] && [ ! -e "$R6/cutover-ok" ] && grep -q "^cutover-revoke: $R6/cutover-ok removed on d06: up refuses again" "$T/out" \
  && ok "cutover-revoke removes the flag" || bad "cutover-revoke" "rc=$rc $(tr '\n' ' ' < "$T/out")"
run d06 "$E6" "$R6" up
expect_refused "up after cutover-revoke refuses (starts nothing)" "not cut over"
runx d06 "$E6" "$R6" $N cutover-revoke
[ "$rc" -eq 0 ] && grep -q '^cutover-revoke: already revoked on d06' "$T/out" && ok "cutover-revoke again: already revoked, exit 0" \
  || bad "cutover-revoke again" "rc=$rc $(tr '\n' ' ' < "$T/out")"

# --- reset-failed-migrate ------------------------------------------------------------------------------
# d05 holds the live vault (seal-migrate-done): refused first, before any other check, nothing touched.
STUB_RUNNING=1 runx d05 "$E5" "$R5" $N reset-failed-migrate
expect_denied "reset-failed-migrate where seal-migrate-done exists refuses outright (container up)" "holds the live vault"
runx d05 "$E5" "$R5" $N reset-failed-migrate
expect_denied "reset-failed-migrate where seal-migrate-done exists refuses outright (container down, flag set)" "holds the live vault"
[ -e "$R5/data/vault.db" ] && [ -e "$R5/migrate-done" ] && [ -e "$R5/seal-migrate-done" ] \
  && ok "reset-failed-migrate refused on the live vault: data/ and markers untouched" || bad "reset-failed-migrate on the live vault touched something"
runx test01 "$T/t1e" "$T/t1r" $N reset-failed-migrate
expect_denied "reset-failed-migrate on a host that is no node refuses" "not an OpenBao node"
mkdir -p "$R6/data/raft"; touch "$R6/data/vault.db" "$R6/data/raft/raft.db"
runx d06 "$E6" "$R6" $N reset-failed-migrate
expect_denied "reset-failed-migrate without the flag refuses" "not cut over"
run d06 "$E6" "$R6" cutover-allow
runx d06 "$E6" "$R6" $N reset-failed-migrate
expect_denied "reset-failed-migrate where migrate-in never ran (a joined replica) refuses" "migrate-in never ran here"
[ -e "$R6/data/vault.db" ] && ok "reset-failed-migrate refused on a joined replica: data/ untouched" || bad "reset on a replica touched data/"
echo "2026-12-20T00:00:00Z from $R6/migrate-source, node_id d06" > "$R6/migrate-started"
STUB_RUNNING=1 runx d06 "$E6" "$R6" $N reset-failed-migrate
expect_denied "reset-failed-migrate while a container runs refuses" "run down first"
STUB_EXISTS=1 runx d06 "$E6" "$R6" $N reset-failed-migrate
expect_denied "reset-failed-migrate with a stopped container refuses" "run down first"
mkdir -p "$R6/migrate-source/core" "$R6/migrate-source/logical"
touch "$R6/migrate-source/core/inner-name-q" "$R6/migrate-source/logical/inner-name-r"
chmod 000 "$R6/migrate-source"
echo "2026-12-20T00:00:00Z from $R6/migrate-source, 3 keys copied, node_id d06" > "$R6/migrate-done"
runx d06 "$E6" "$R6" $N reset-failed-migrate
if [ "$rc" -eq 0 ] && grep -qx "reset-failed-migrate: emptied $R6/data (3 entries removed; the folder stays)" "$T/out" \
   && grep -qx "reset-failed-migrate: removed $R6/migrate-source (4 entries)" "$T/out" \
   && grep -qx "reset-failed-migrate: removed $R6/migrate-done" "$T/out" && grep -qx "reset-failed-migrate: removed $R6/migrate-started" "$T/out" \
   && [ -d "$R6/data" ] && [ -z "$(ls -A "$R6/data")" ] && [ ! -e "$R6/migrate-source" ] \
   && [ ! -e "$R6/migrate-done" ] && [ ! -e "$R6/migrate-started" ] && [ -e "$R6/cutover-ok" ] && [ -s "$E6/seal.key" ]; then
  ok "reset-failed-migrate: data/ emptied (folder kept), migrate-source and both markers removed, the flag and keys kept"
else bad "reset-failed-migrate" "rc=$rc $(tr '\n' ' ' < "$T/out")"; fi
grep -q -E 'inner-name|vault\.db|raft\.db' "$T/out" && bad "reset-failed-migrate prints paths and counts only" \
  || ok "reset-failed-migrate prints paths and counts only (no name inside)"
runx d06 "$E6" "$R6" $N reset-failed-migrate
expect_denied "reset-failed-migrate again (no marker left) refuses" "migrate-in never ran here"

# --- the window's secrets never printed, never in an argv ---------------------------------------------
# $ALL holds every output and every stub argv ($STUB_LOG); only $STUB_STDIN holds what went on stdin.
grep -qF "$KEY_PHRASE" "$ALL" && bad "the old Shamir key never in an output or an argv" || ok "the old Shamir key never in an output or an argv"
grep -qF "$TOKEN_PHRASE" "$ALL" && bad "the token never in an output or an argv" || ok "the token never in an output or an argv"

# --- a host that is no node (a replica such as test01) ----------------------------------------------
run test01 "$T/t1e" "$T/t1r" up
expect_refused "up on a host not in nodes.conf refuses" "not an OpenBao node"
run test01 "$T/t1e" "$T/t1r" verify
[ "$rc" -eq 0 ] && ok "verify on a host not in nodes.conf: exit 0" || bad "verify on a non-node" "rc=$rc"

# --- the test-only overrides: another nodes.conf (OPENBAO_NODES_CONF), another node (OPENBAO_NODE) ---
printf 'test01 10.0.0.69\nt1b 10.255.0.12\nt1c 10.255.0.13\n' > "$T/rehearsal.conf"
OPENBAO_NODES_CONF="$T/rehearsal.conf" STUB_HOST=test01 bash "$T/scripts/test01/apps/openbao/openbao.sh" config > "$T/ov1.hcl" 2>&1 </dev/null
OPENBAO_NODES_CONF="$T/rehearsal.conf" OPENBAO_NODE=t1b STUB_HOST=test01 bash "$T/scripts/test01/apps/openbao/openbao.sh" config > "$T/ov2.hcl" 2>&1 </dev/null
cat "$T/ov1.hcl" "$T/ov2.hcl" >> "$ALL"
grep -qx '  node_id = "test01"' "$T/ov1.hcl" && grep -qx 'api_addr     = "https://10.0.0.69:8200"' "$T/ov1.hcl" \
  && ok "OPENBAO_NODES_CONF: test01 stands in for a node from another nodes.conf" || bad "OPENBAO_NODES_CONF" "$(tr '\n' ' ' < "$T/ov1.hcl")"
j2="$(sed -n 's/^    leader_api_addr *= "https:\/\/\(.*\):8200"$/\1/p' "$T/ov2.hcl" | sort | tr '\n' ' ')"
grep -qx '  node_id = "t1b"' "$T/ov2.hcl" && grep -qx 'cluster_addr = "https://10.255.0.12:8201"' "$T/ov2.hcl" \
  && [ "$j2" = "10.0.0.69 10.255.0.13 " ] && ok "OPENBAO_NODE: renders another node of that file (t1b, joins $j2)" \
  || bad "OPENBAO_NODE" "joins=$j2 $(tr '\n' ' ' < "$T/ov2.hcl")"

# --- each node's config: retry_join names the other two, never itself; unique node_ids ----------------
ids=""
for h in d04 d05 d06; do
  STUB_HOST=$h bash "$T/scripts/$h/apps/openbao/openbao.sh" config > "$T/$h.hcl" 2>&1 </dev/null
  cat "$T/$h.hcl" >> "$ALL"
  id="$(sed -n 's/^  node_id = "\(.*\)"$/\1/p' "$T/$h.hcl")"
  ids="$ids $id"
  own="$(awk -v h="$h" '$1 == h {print $2}' "$APP/nodes.conf")"
  joins="$(sed -n 's/^    leader_api_addr *= "https:\/\/\(.*\):8200"$/\1/p' "$T/$h.hcl" | sort | tr '\n' ' ')"
  others="$(awk -v h="$h" '$1 ~ /^d0/ && $1 != h {print $2}' "$APP/nodes.conf" | sort | tr '\n' ' ')"
  [ "$id" = "$h" ] && [ "$joins" = "$others" ] && ! grep -q "leader_api_addr.*$own" "$T/$h.hcl" \
    && [ "$(grep -c 'leader_tls_servername = "openbao"' "$T/$h.hcl")" = 2 ] \
    && ok "$h: node_id $h, retry_join $joins(not itself)" || bad "$h config" "id=$id joins=$joins want=$others"
done
[ "$(tr ' ' '\n' <<<"$ids" | grep -v '^$' | sort -u | wc -l | tr -d ' ')" = 3 ] && ok "node_ids unique:$ids" || bad "node_ids unique" "$ids"

# --- the seal key never printed ----------------------------------------------------------------------
grep -qF "$GOOD_KEY" "$ALL" && bad "the seal key never appears in any output" || ok "the seal key never appears in any output"
grep -qF "${GOOD_KEY:0:16}" "$ALL" && bad "no part of the seal key appears in any output" || ok "no part of the seal key appears in any output"

# --- static checks: compose.yml, the host specs, nodes.conf -----------------------------------------------
C="$REPO/docker/openbao/compose.yml"
grep -qx '    user: "62100:62100"' "$C" && ok "compose: user 62100:62100" || bad "compose: user 62100:62100"
ports="$(sed -n 's/^ *- "\(.*:820[01]\)"$/\1/p' "$C" | tr '\n' ' ')"
[ "$ports" = '${OPENBAO_ADDR:?}:8200:8200 ${OPENBAO_ADDR:?}:8201:8201 ' ] && ok "compose: 8200 and 8201 on the host's address only" \
  || bad "compose: ports" "$ports"
grep -v '^ *#' "$C" | grep -q 'cap_add' && bad "compose: no cap_add" || ok "compose: no cap_add"
grep -qx '      - /etc/asyla/openbao:/openbao/seal:ro' "$C" && ok "compose: the seal and TLS folder read-only from /etc/asyla/openbao" \
  || bad "compose: /etc/asyla/openbao mount"
grep -q '^TLS_DIR="$ETC_DIR/tls"' "$REPO/docker/openbao/openbao.sh" && grep -q '^ETC_DIR="${OPENBAO_ETC_DIR:-/etc/asyla/openbao}"' "$REPO/docker/openbao/openbao.sh" \
  && ok "script: the TLS key under /etc/asyla/openbao, not /mnt/docker" || bad "script: TLS key path"

if python3 - "$REPO" <<'EOF'
import re, sys, tomllib
repo = sys.argv[1]
nodes = dict(l.split() for l in open(f"{repo}/docker/openbao/nodes.conf") if l.strip() and not l.startswith("#"))
script = open(f"{repo}/docker/openbao/openbao.sh").read()
switches = set(re.findall(r"^  ([a-z-]+(?:\|[a-z-]+)*)\)", script, re.M))
switches = {s for group in switches for s in group.split("|")}
bad = []
if sorted(nodes) != ["d04", "d05", "d06"]:
    bad.append(f"nodes.conf names {sorted(nodes)}")
for h, addr in nodes.items():
    spec = tomllib.load(open(f"{repo}/{h}/host.toml", "rb"))
    if spec["vm"]["ip"].split("/")[0] != addr:
        bad.append(f"{h}: nodes.conf {addr}, host.toml {spec['vm']['ip']}")
    secs = [s for s in spec.get("secret", []) if s["var"] == "OPENBAO_STATIC_SEAL_KEY"]
    if len(secs) != 1 or secs[0]["path"] != "/etc/asyla/openbao/seal.key" or secs[0].get("owner") != "62100:62100" \
            or str(secs[0].get("mode")) != "600" or secs[0]["path"].startswith("/mnt/docker"):
        bad.append(f"{h}: the seal key [[secret]] {secs}")
    apps = [a for a in spec.get("app", []) if a["name"] == "openbao"]
    if len(apps) != 1 or apps[0].get("restore") is not False or apps[0].get("start") != ["up"] or apps[0].get("verify") != ["verify"]:
        bad.append(f"{h}: the openbao [[app]] {apps}")
    elif set(apps[0].get("switch_env", {})) - switches:
        bad.append(f"{h}: switch_env names switches openbao.sh lacks: {set(apps[0]['switch_env']) - switches}")
    else:
        env, args = apps[0]["switch_env"], apps[0].get("switch_args", {})
        # The cutover window's switches; only the three that read a secret name a VAR (one stdin line).
        want_vars = {"seal-migrate": ["OPENBAO_RECOVERY_KEY"], "fingerprint": ["OPENBAO_ROOT_TOKEN"],
                     "snapshot": ["OPENBAO_ROOT_TOKEN"], "snapshot-keep": ["OPENBAO_ROOT_TOKEN"]}
        missing = {"migrate-in", "up-shamir", "seal-migrate", "seal-restart", "seal-confirm", "fingerprint", "snapshot",
                   "snapshot-keep", "restart", "down", "cutover-revoke", "reset-failed-migrate"} - set(env)
        if missing:
            bad.append(f"{h}: switch_env lacks {sorted(missing)}")
        for sw, names in env.items():
            if names != want_vars.get(sw, []):
                bad.append(f"{h}: switch_env {sw} = {names}, want {want_vars.get(sw, [])}")
        # switch_args: one anchored pattern per ARG, admitting the window's paths and targets only;
        # snapshot-keep's are the nas01 folder and KEEP 7 (theOrg #947).
        cases = {"migrate-in": [(["/mnt/docker/openbao/migrate-source"], ["/mnt/docker/openbao/data", "/tmp/x"])],
                 "fingerprint": [(["node", "https://vault.asyla.org"], ["https://vault.asyla.org.evil", "http://vault.asyla.org", "d04"])],
                 "snapshot": [(["/mnt/docker/openbao/snapshots"], ["/mnt/docker/openbao/data", "/mnt/docker/openbao/config"])],
                 "snapshot-keep": [(["/mnt/nas/data1/docker/openbao/snapshots"],
                                    ["/mnt/docker/openbao/snapshots", "/mnt/nas/data1/docker", "/mnt/nas/data1/docker/openbao/snapshots/x"]),
                                   (["7"], ["0", "70", "-", "6"])]}
        if set(args) != set(cases):
            bad.append(f"{h}: switch_args names {sorted(args)}, want {sorted(cases)}")
        for sw, want in cases.items():
            pats = args.get(sw, [])
            if len(pats) != len(want) or not all(p.startswith("^") and p.endswith("$") for p in pats):
                bad.append(f"{h}: switch_args {sw} {pats}")
                continue
            for p, (yes, no) in zip(pats, want):
                if not all(re.fullmatch(p, a) for a in yes) or any(re.fullmatch(p, a) for a in no):
                    bad.append(f"{h}: switch_args {sw} pattern {p} admits the wrong ARGs")
specs = [tomllib.load(open(f"{repo}/{h}/host.toml", "rb")) for h in sorted(nodes)]
blocks = [[a for a in s.get("app", []) if a["name"] == "openbao"] for s in specs]
if any(b != blocks[0] for b in blocks):
    bad.append("the openbao [[app]] differs between d04, d05 and d06")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
EOF
then ok "host specs: nodes.conf addresses, the seal key [[secret]] (62100, 600, outside /mnt/docker), the openbao [[app]]"
else bad "host specs"; fi

[ "$fail" -eq 0 ] && echo "all cases passed" || echo "some case(s) failed"
exit "$fail"
