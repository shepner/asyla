#!/bin/bash
# Offline test of docker/openbao/openbao.sh and its host specs: up refuses (exit 0, starting nothing)
# without the cutover flag, with a bad seal key and with missing or uncommitted certificates; the
# seal key never appears in any output; tls-init makes the key and the self-signed certificate and
# prints only the certificate; each node's config names the other two in retry_join and not itself;
# node_ids are unique; the seal key and TLS key are outside /mnt/docker; the ports bind the host's
# address only; the container runs as 62100; nodes.conf agrees with each host.toml; verify.
# Runs from a temp copy of the tree with stub hostname, sudo, docker and curl first on PATH and the
# real openssl (tls-init). No root, no Docker; nothing here reaches a host.
#
#   bash scripts/tests/test_openbao_sh.sh </dev/null
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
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
# docker and curl: log their arguments; curl answers from $STUB_SEAL_STATUS.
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
printf '#!/bin/sh\necho "OPENBAO_ADDR=$OPENBAO_ADDR docker $*" >> "$STUB_LOG"\n' > "$T/bin/docker"
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
echo "curl $*" >> "$STUB_LOG"
case "$*" in
  *sys/health*) if [ -n "$STUB_HEALTH" ]; then echo "$STUB_HEALTH"
                else echo '{"initialized":true,"sealed":false,"standby":true,"version":"2.7.4"}'; fi ;;
  *sys/seal-status*) echo "$STUB_SEAL_STATUS" ;;
esac
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" STUB_LOG="$T/stub.log"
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

run d05 "$E5" "$R5" cutover-allow
[ "$rc" -eq 0 ] && [ -e "$R5/cutover-ok" ] && ok "cutover-allow sets the flag" || bad "cutover-allow sets the flag" "rc=$rc"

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
    elif any(apps[0]["switch_env"].values()):
        bad.append(f"{h}: an openbao switch takes a value")
for b in bad:
    print(b)
sys.exit(1 if bad else 0)
EOF
then ok "host specs: nodes.conf addresses, the seal key [[secret]] (62100, 600, outside /mnt/docker), the openbao [[app]]"
else bad "host specs"; fi

[ "$fail" -eq 0 ] && echo "all cases passed" || echo "some case(s) failed"
exit "$fail"
