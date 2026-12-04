#!/bin/bash
# theOrg's workload-identity, the server's side, on d05 only (asyla #1745): SPIRE's server, its OIDC
# provider, and the issuer and controller of the hosts' certificates. No secret here: the CA's key is
# in d05's TPM. The settings, the firewall and the rest that both sides need are the agent's app's, in
# ../workload-identity-agent. As the user docker:
#
#   up        make the TPM readable for the group tss (a udev rule), place what changed, put in the firewall of the
#             metrics ports, fetch missing images, start the four containers. Restarts only those whose
#             files changed. Refuses before all that without a TPM or with an incomplete ca/ek-ca.crt
#   verify    read-only: the four containers, their files, the metrics ports and the firewall
#   status    the same things to read, and no judgement
#   down      remove the containers. The volumes stay (hostid-state is the record of hosts), and the networks:
#             Caddy is in workload-identity-edge
#   images    for build_host.py on a replica: fetch what is missing, under the lock
#   holder-image add SPIFFE_ID IMAGE_ID    for the script that updates a holder, before it starts the new image: the
#             holder may have this image too. Waits until SPIRE knows it
#   holder-image only SPIFFE_ID IMAGE_ID   and afterwards: no other image than this one
#
# Replica and rehearsal: as workload-identity-agent.sh says. The lock of a deploy is one for both apps.
# /etc/udev/rules.d/60-asyla-tpmrm.rules is this script's: no other switch takes it out.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../workload-identity-agent/lib.sh
. "$HERE/../workload-identity-agent/lib.sh" || exit 1

SERVER=(docker compose -f "$HERE/compose.yml")
export HOSTID_IMAGE WORKLOAD_IDENTITY_ROOT WORKLOAD_IDENTITY_METRICS_ADDRESS
export TPM_GROUP_ID=unset   # compose wants a value for every call; do_up sets the real one
EK_CA="$HERE/ca/ek-ca.crt"   # on the host it is ca/ek-ca.pem, the name that theOrg's files read
SERVICES="hostid-issuer spire-server spire-oidc hostid-controller"   # in the order of their start

# What a container reads only when it starts. The controller reads hostid/ each minute.
files_of() {
  case "$1" in
    hostid-issuer) echo "$ROOT/ca/ek-ca.pem" ;;
    spire-server) echo "$ROOT/spire/server.conf $ROOT/ca/ek-ca.pem" ;;
    spire-oidc) echo "$ROOT/spire/oidc.conf" ;;
  esac
}

# Debian's package tpm-udev has this rule for the resource manager's device, and a user tss. The group is
# enough: the agent may open the device anyway, and the issuer is in the group.
UDEV_RULE='KERNEL=="tpmrm[0-9]*", TAG+="systemd", MODE="0660", GROUP="tss"'
UDEV_FILE="$SYSROOT/etc/udev/rules.d/60-asyla-tpmrm.rules"

tpm_is_ready() { [ "$(stat -c '%G %a' "$TPM" 2>/dev/null)" = "tss 660" ]; }

ensure_tpm_group() {
  if [ ! -e "$SYSROOT/usr/lib/udev/rules.d/60-tpm-udev.rules" ] && [ "$(cat "$UDEV_FILE" 2>/dev/null)" != "$UDEV_RULE" ]; then
    info "a udev rule gives $TPM to the group tss"
    if ! getent group tss >/dev/null; then sudo groupadd --system tss || fail "no group tss. Nothing is started"; fi
    echo "$UDEV_RULE" | sudo install -m 0644 /dev/stdin "$UDEV_FILE" || fail "cannot write $UDEV_FILE. Nothing is started"
  fi
  if ! tpm_is_ready; then
    sudo udevadm control --reload-rules &&
      sudo udevadm trigger --action=add --subsystem-match=tpmrm --settle || fail "udev does not answer. Nothing is started"
  fi
  tpm_is_ready || fail "$TPM is '$(stat -c '%U:%G %a' "$TPM")' and has to be of the group tss with 660. Nothing is started"
  TPM_GROUP_ID="$(stat -c %g "$TPM")" || fail "cannot read the group of $TPM"
}

# Each hypervisor's TPM authority, once, and no key. With one missing, a VM on that hypervisor is refused.
check_ek_ca() {
  local n
  n="$(awk '/BEGIN CERTIFICATE/ {c = ""} {c = c $0} /END CERTIFICATE/ {if (!(c in seen)) {seen[c] = 1; n++}} END {print n + 0}' "$EK_CA")"
  if grep -q 'PRIVATE KEY' "$EK_CA" || ! openssl crl2pkcs7 -nocrl -certfile "$EK_CA" -outform DER >/dev/null 2>&1; then
    fail "$EK_CA has to hold certificates and nothing else. Nothing is started"
  fi
  [ "$n" = "$EK_CERTIFICATES" ] ||
    fail "$EK_CA has $n different certificate(s) and needs $EK_CERTIFICATES, vmh01's and vmh02's issuercert.pem (a hypervisor makes its own with its first virtual TPM). Nothing is started"
}

do_up() {
  local service
  if [ "$MODE" != replica ]; then
    need_tpm
    check_ek_ca
  fi
  take_lock
  if [ "$MODE" != replica ]; then
    ensure_firewall
    ensure_tpm_group
  fi
  pull_missing "${SERVER[@]}"
  mkdir -p "$ROOT/spire" "$ROOT/hostid" || fail "cannot make $ROOT/spire and $ROOT/hostid"
  # ca/ belongs to uid 1000: the issuer writes devid-ca.pem there. That file is never ours to touch.
  if [ "$(stat -c %u "$ROOT/ca" 2>/dev/null)" != 1000 ]; then
    sudo install -d -m 0755 -o 1000 -g 1000 "$ROOT/ca" || fail "cannot make $ROOT/ca"
  fi
  place "$HERE/spire/server.conf" "$ROOT/spire/server.conf"
  place "$HERE/spire/oidc.conf" "$ROOT/spire/oidc.conf"
  place "$EK_CA" "$ROOT/ca/ek-ca.pem" 1000
  place "$HERE/hostid/spiffe-roles.json" "$ROOT/hostid/spiffe-roles.json"
  # The holders' deploys change this one on the host. The repo's empty table would take their check away.
  if [ ! -e "$ROOT/hostid/image-digests.json" ]; then place "$HERE/hostid/image-digests.json" "$ROOT/hostid/image-digests.json"; fi

  if [ "$MODE" = replica ]; then
    replica_says "the files and images are here; no server, no firewall and no udev rule"
    return
  fi
  for service in $SERVICES; do
    start_service "$service" "$(files_of "$service")" "${SERVER[@]}"
  done
  info "the server's side runs"
}

do_verify() {
  local problems=() p f service
  if [ "$MODE" = replica ]; then verify_replica "${SERVER[@]}"; return; fi
  tpm_is_ready || problems+=("$TPM is not of the group tss with 660: run up")
  if ! p="$(firewall_check)"; then problems+=("firewall: $p"); fi
  if p="$(settings_problem)"; then problems+=("$p"); fi
  for f in spire/server.conf spire/oidc.conf hostid/spiffe-roles.json; do
    cmp -s "$HERE/$f" "$ROOT/$f" || problems+=("$ROOT/$f is not the repo's: run up")
  done
  cmp -s "$EK_CA" "$ROOT/ca/ek-ca.pem" || problems+=("$ROOT/ca/ek-ca.pem is not the repo's ca/ek-ca.crt: run up")
  for service in $SERVICES; do
    if p="$(service_problem "$service" "$(files_of "$service")" "${SERVER[@]}")"; then problems+=("$p"); fi
  done
  for p in 9987 9988; do
    if p="$(metrics_problem "$p")"; then problems+=("$p"); fi
  done
  for p in ${problems[@]+"${problems[@]}"}; do echo "[ERROR] $p" >&2; done
  [ "${#problems[@]}" = 0 ] || fail "verify: ${#problems[@]} problem(s) on $(hostname -s)"
  info "the issuer, the server, the OIDC provider and the controller run, the metrics ports are behind the firewall"
}

do_status() {
  local p
  info "$(hostname -s): $MODE, from the settings for $HOST"
  if p="$(settings_problem)"; then info "settings: $p"; fi
  info "$TPM: $(stat -c '%U:%G %a' "$TPM" 2>/dev/null || echo "not there")"
  if p="$(firewall_check)"; then info "firewall: in place"; else info "firewall: $p"; fi
  cmp -s "$HERE/hostid/image-digests.json" "$ROOT/hostid/image-digests.json" ||
    info "$ROOT/hostid/image-digests.json differs from the repo's: the holders' deploys write it"
  "${SERVER[@]}" ps -a
}

do_down() {
  take_lock
  "${SERVER[@]}" rm --stop --force || fail "the containers are not removed"
  info "the server's side is down until up. Agents keep the identities they have until these end"
}

# --- the images of the holders ---------------------------------------------------------------------

DIGESTS="$ROOT/hostid/image-digests.json"
CONTROLLER_WAIT="${WORKLOAD_IDENTITY_CONTROLLER_WAIT:-180}"   # seconds: a run starts each minute, and one or two may fail

# new_digests add|only SPIFFE_ID IMAGE_ID: the new text of image-digests.json, or nothing when there is nothing to
# change. Refuses a file that the controller refuses: with one bad entry it leaves every holder as it is.
new_digests() {
  python3 -I -c '
import json, re, sys
how, holder, image, table, file = sys.argv[1:]
def read(name):
    try:
        with open(name, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as e:
        sys.exit("cannot read %s: %s" % (name, e))
def is_image(x):
    return isinstance(x, str) and re.fullmatch("sha256:[0-9a-f]{64}", x) is not None
if not is_image(image):
    sys.exit("%r is not an image id, sha256: and 64 hex digits" % image)
try:
    holders = {h["spiffe_id"] for h in read(table)["holders"]}
except (KeyError, TypeError):
    sys.exit("%s is not a holder table: run up" % table)
if holder not in holders:
    sys.exit("%r is not a holder in %s" % (holder, table))
digests = read(file)
if not isinstance(digests, dict) or not all(isinstance(x, list) and x and all(map(is_image, x)) for x in digests.values()):
    sys.exit("%s is not a table of holders with a list of image ids each" % file)
have = digests.get(holder, [])
if how == "only" and image not in have:
    sys.exit("%s may not have %s yet, so nothing else is taken out: add it first" % (holder, image))
want = [image] if how == "only" else have if image in have else have + [image]
if want != have:
    digests[holder] = want
    print(json.dumps(digests, indent=2))
' "$@" "$ROOT/hostid/spiffe-roles.json" "$DIGESTS"
}

# wait_for_entry SPIFFE_ID IMAGE_ID: until SPIRE's server has the entry of this image. The controller makes it, and
# chooses its id: hostid.holder.<the 64 digits>.<host>.<stack>.<service> (wantedHolders in hostid/controller.go). Its
# metric of the last good run would be no such proof: that is the END of a run, which may have read the file before.
wait_for_entry() {
  local entry="${1#spiffe://*/}" said until=$((SECONDS + CONTROLLER_WAIT))
  entry="hostid.holder.${2#sha256:}.${entry//\//.}"
  until said="$(timeout 10 docker exec workload-identity-spire-server-1 /opt/spire/bin/spire-server entry show \
    -socketPath /run/spire/server/private/api.sock -entryID "$entry" 2>&1)"; do
    if [ "$SECONDS" -ge "$until" ]; then echo "[ERROR] $entry: $said" >&2; return 1; fi
    sleep 3
  done
}

do_holder_image() {   # do_holder_image add|only SPIFFE_ID IMAGE_ID
  local new
  [ "$MODE" != replica ] || fail "$(hostname -s) is a replica of $HOST's app: the images of the holders are $HOST's"
  take_lock
  new="$(new_digests "$@")" || fail "$DIGESTS is not changed"
  if [ -z "$new" ]; then
    info "$2: no change needed for '$1 $3'"
  else
    echo "$new" >"$DIGESTS.new" && chmod 0644 "$DIGESTS.new" && mv -f "$DIGESTS.new" "$DIGESTS" || fail "cannot write $DIGESTS"
    info "$2: '$1 $3' is in $DIGESTS. The controller reads it each minute"
  fi
  [ "$1" = add ] || return 0
  # Also when nothing was to change: an add before this one may have waited in vain. Without the lock: the file is
  # whole and in place, and this only asks. The timer and other deploys leave it alone, but for one of the same holder.
  exec 9>&-
  wait_for_entry "$2" "$3" ||
    fail "SPIRE does not know the image after $CONTROLLER_WAIT s, so do not start it yet. It stays in $DIGESTS: run the same add again. See docker logs workload-identity-hostid-controller-1"
  info "SPIRE's server knows the image. The holder's host has it some 10 s later"
}

usage() {
  echo "usage: workload-identity.sh up | verify | status | down | images | holder-image add|only SPIFFE_ID IMAGE_ID" >&2
  exit 2
}

case "$#:${1:-}" in
  1:up | 1:verify | 1:status | 1:down | 1:images) ;;
  4:holder-image) [ "$2" = add ] || [ "$2" = only ] || usage ;;
  *) usage ;;
esac
need_docker_user
case "$1" in
  up) do_up ;;
  verify) do_verify ;;
  status) do_status ;;
  down) do_down ;;
  images) { take_lock; pull_missing "${SERVER[@]}"; } >&2 ;;   # nothing on stdout, as workload-identity-agent.sh says
  holder-image) do_holder_image "$2" "$3" "$4" ;;
esac
