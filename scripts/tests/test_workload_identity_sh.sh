#!/bin/bash
# d05's workload-identity.sh and d05's and d06's workload-identity-agent.sh against stubs (docker, sudo, systemctl,
# iptables, flock, stat, hostname, id, ...): what they refuse and that nothing has started by then, the lock, the
# timer that they never touch, the restarts, the files on the host that are not theirs, replica and rehearsal,
# the copy of the settings for host-certificate.sh, the pull token, and holder-image: the file that it writes and
# the entry in SPIRE that it waits for. Docker, iptables and a TPM are not here: the rules were measured with Docker 29.10.1.
# Run: bash scripts/tests/test_workload_identity_sh.sh [REPO]   (REPO: another tree, to see it fail)
set -uo pipefail
REPO="$(cd "${1:-$(dirname "${BASH_SOURCE[0]}")/../..}" && pwd)" || exit 2
B="$(mktemp -d)" || exit 2
trap 'rm -rf "${B:?}"' EXIT
export B T LOG
WORD="example-$RANDOM$RANDOM"   # what stands in for the pull token
echo "$WORD" >"$B/word"
cases=0
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
verdict() { if [ "$1" = 0 ]; then ok "$2"; else bad "$2" "$(tail -n 4 "$T/out" | tr '\n' '|')"; fi; }

# --- the stubs. $T is one host, and the files there are its state ----------------------------------------
mkdir "$B/bin"
stub() { { echo '#!/bin/bash'; cat; } >"$B/bin/$1"; chmod 755 "$B/bin/$1"; }
stub hostname <<'X'
cat "$T/hostname"
X
stub id <<'X'
if [ "$1" = -un ]; then cat "$T/user"; else echo 1003; fi
X
# The lock: the file `busy` is another holder. The docker stub then says whether its caller has fd 9 open.
stub flock <<'X'
echo "flock $*" >>"$LOG"; [ ! -e "$T/busy" ]
X
stub sudo <<'X'
echo "sudo $*" | sed "s#$T##g" >>"$LOG"
if [ "$1" != install ]; then exec "$@"; fi
shift; args=()
while [ "$#" -gt 0 ]; do case "$1" in -o | -g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
n="${#args[@]}"
if [ "${args[$((n - 2))]}" = /dev/stdin ]; then cat >"${args[$((n - 1))]}"; else exec install "${args[@]}"; fi
X
# start runs what the installed unit runs, under $T.
stub systemctl <<'X'
echo "systemctl $*" >>"$LOG"
unit=""; for a in "$@"; do case "$a" in *.service | *.timer) unit="$a" ;; esac; done
case "$1" in
  is-enabled | is-active) [ -e "$T/enabled/$unit" ] ;;
  enable) touch "$T/enabled/$unit" ;;
  disable) rm -f "$T/enabled/$unit" ;;
  start) [ ! -e "$T/systemctl-fails" ] && bash -c "$T$(sed -n 's/^ExecStart=//p' "$T/etc/systemd/system/$unit")" ;;
esac
X
# A chain is a file of its rules.
stub iptables <<'X'
[ "$1" = -w ] && shift 2
c="$T/chains/$2"
case "$1" in
  -S) [ -e "$c" ] && { echo "-N $2"; cat "$c"; } ;;
  -N) [ ! -e "$c" ] && : >"$c" ;;
  -I) chain="$2"; shift 3; { echo "-A $chain $*"; cat "$c"; } >"$c.new" && mv "$c.new" "$c" ;;
  -D) sed "$3d" "$c" >"$c.new" && mv "$c.new" "$c" ;;
  -F) : >"$c" ;;
  -X) rm "$c" ;;
esac
X
stub iptables-restore <<'X'
in="$(cat)"; c="$(sed -n 's/^:\([^ ]*\) .*/\1/p' <<<"$in")"; grep '^-A' <<<"$in" >"$T/chains/$c"
X
# tpm: "GROUP MODE", as udev left it. With the rule and a trigger it becomes right.
stub stat <<'X'
case "$2:$3" in
  %F:*tpmrm0) [ -e "$T/tpm" ] && echo "character special file" ;;
  "%G %a:"*tpmrm0) cat "$T/tpm" ;;
  "%U:%G %a:"*) echo "root:$(cat "$T/tpm")" ;;
  %g:*tpmrm0) echo 985 ;;
  %u:*/ca) [ -d "$3" ] && echo 1000 ;;
  *) echo "stat stub: $*" >&2; exit 1 ;;
esac
X
stub udevadm <<'X'
if [ "$1" = trigger ] && grep -q 'GROUP="tss"' "$T"/etc/udev/rules.d/*; then echo "tss 660" >"$T/tpm"; fi
X
stub groupadd <<'X'
exit 0
X
stub getent <<'X'
case "$1" in group) exit 2 ;; ahostsv4) echo "$(cat "$T/resolves") STREAM spiffe.asyla.org" ;; esac
X
stub curl <<'X'
exit 0
X
stub timeout <<'X'
shift; exec "$@"
X
stub sleep <<'X'
echo "sleep $*" >>"$LOG"
X
# c/SERVICE holds "state started health". A pull asks the credential helper, as Docker does. The filter publish=
# finds running containers only, the filter by project all of them: both measured with Docker 29.10.1.
# With the file `sick` a container that starts never gets healthy.
stub docker <<'X'
if { : >&9; } 2>/dev/null; then lock=locked; else lock=UNLOCKED; fi
echo "$lock docker $*" | sed -E "s#$T##g; s#--env-file [^ ]* ##; s#-f [^ ]*/apps/#-f #" >>"$LOG"
[ -z "${WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN:-}${WORKLOAD_IDENTITY_AGENT_REGISTRY_PULL_TOKEN:-}" ] || echo "TOKEN-IN-ENV $1" >>"$LOG"
last="${*: -1}"
now() { date -u +%Y-%m-%dT%H:%M:%S.000000001Z; }
case "$*" in
  *"config --images")
    image="${HOSTID_IMAGE:-}"
    if [[ "$*" == *"--env-file "* ]]; then
      file="$*"; file="${file#*--env-file }"; file="${file%% *}"
      image="$(sed -n 's/^HOSTID_IMAGE=//p' "$file")" || exit 1
    fi
    echo ghcr.io/spire:1; echo "${image:?}" ;;
  "image inspect"*)
    image="$(sed -n "s#^$last is ##p" "$T/tags" | tail -n 1)"; image="${image:-$last}"
    grep -qxF "$image" "$T/images" || exit 1
    case "$*" in *--format*) echo "id of $image" ;; esac ;;
  "tag "*) echo "$3 is $2" >>"$T/tags" ;;
  pull*)
    echo "$DOCKER_CONFIG" >>"$T/configs"
    cat "$T"/h/scripts/*/apps/workload-identity-agent/host-certificate.env >"$T/copy-at-pull" 2>/dev/null
    case "$last" in gitea*) echo gitea.asyla.org | docker-credential-workload-identity-env get | grep -qF "\"$(cat "$B/word")\"" || exit 1 ;; esac
    echo "$last" >>"$T/images" ;;
  *" up -d "*)
    [ "$(cut -d' ' -f1 "$T/c/$last" 2>/dev/null)" = running ] ||
      { echo "STARTED $last group=${TPM_GROUP_ID:-}" >>"$LOG"; echo "running $(now) healthy" >"$T/c/$last"; }
    [ ! -e "$T/sick" ] || { echo "running $(now) starting" >"$T/c/$last"; [[ "$*" != *" --wait "* ]]; } ;;
  "restart "*) echo "running $(now) healthy" >"$T/c/${last#id-}" ;;
  *"publish="*) for f in "$T"/c/*; do if grep -qs '^running' "$f"; then echo "id-${f##*/}"; fi; done ;;
  *"label=com.docker.compose.project="*)
    [ ! -e "$T/docker-fails" ] || exit 1
    project="$(sed -E 's/.*compose\.project=([^ ]*).*/\1/' <<<"$*")"
    for f in "$T"/c/*; do
      case "${f##*/}" in '*') ;; spire-agent) echo "workload-identity-agent ${f##*/}" ;; *) echo "workload-identity ${f##*/}" ;; esac
    done | sed -n "s/^$project //p" ;;
  *" ps -aq "*) if [ -e "$T/c/$last" ]; then echo "id-$last"; fi ;;
  *" ps -q") ls "$T/c" ;;
  "inspect --format"*) cat "$T/c/${last#id-}" ;;
  # The file `entries`: the ids that SPIRE's server has. With the file `controller` it makes those of
  # image-digests.json once it has been asked that many times.
  "exec workload-identity-spire-server-1 /opt/spire/bin/spire-server entry show -socketPath /run/spire/server/private/api.sock -entryID "*)
    if [ -e "$T/controller" ] && [ "$(grep -c 'entry show' "$LOG")" -gt "$(cat "$T/controller")" ]; then
      python3 -I -c 'import json, sys
for holder, images in json.load(open(sys.argv[1])).items():
    for i in images:
        print("hostid.holder." + i[7:] + "." + ".".join(holder.split("/")[3:]))' "$T/root/hostid/image-digests.json" >"$T/entries"
    fi
    grep -qxF -e "$last" "$T/entries" 2>/dev/null || { echo "rpc error: code = NotFound desc = entry not found" >&2; exit 1; } ;;
  *" rm --stop --force") rm -f "${T:?}"/c/* ;;
  *" rm --stop --force "*) rm -f "${T:?}/c/$last" ;;
esac
X

ek() { openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -subj "/CN=$1" -days 2 2>/dev/null; }
ek other >"$B/other.pem"
# A certificate that ended at Jan  2 00:00:00 2020 GMT. Not made here: not every openssl can make one.
cat >"$B/ended.pem" <<'X'
-----BEGIN CERTIFICATE-----
MIIBVDCB+qADAgECAhQDDAowQ4thqpCSTpDvX2P0CiOnkDAKBggqhkjOPQQDAjAQ
MQ4wDAYDVQQDDAVlbmRlZDAeFw0yMDAxMDEwMDAwMDBaFw0yMDAxMDIwMDAwMDBa
MBAxDjAMBgNVBAMMBWVuZGVkMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEPfM6
vzHCPVhPjwJ1hYh+VOg0hk9JtmB+ENtrfwE/Aizq8XMdrfCjUZlHgIzc90xdH9BA
KV1iOdRR74KUzEiH96MyMDAwHQYDVR0OBBYEFOUbTGdYu2pAR1XwCLTtJbhrPYmI
MA8GA1UdEwEB/wQFMAMBAf8wCgYIKoZIzj0EAwIDSQAwRgIhAOGSiVPtXCE/LXrf
zOqsrUJxYBNSXUz6rFPuoZ8UZj3tAiEA23Fr9BXQ/ccllmBVlw8Ya3HTiL4agmh6
EVBRvn9Rdo4=
-----END CERTIFICATE-----
X

# host NAME: a new host NAME (a new directory) with its scripts, a TPM and Docker, and on d05 two
# hypervisors' certificates.
host() {
  cases=$((cases + 1))
  T="$B/$cases" LOG="$B/$cases/log"
  mkdir -p "$T"/{h/scripts/"$1"/apps,etc/systemd/system,etc/udev/rules.d,usr/local/sbin,c,enabled,chains,tmp,root}
  cp -Rp "$REPO/$1"/apps/workload-identity* "$T/h/scripts/$1/apps/"
  APPS="$T/h/scripts/$1/apps"
  ENV="$APPS/workload-identity-agent/host-certificate.conf" COPY="$APPS/workload-identity-agent/host-certificate.env"
  rm -f "$COPY"
  setting WORKLOAD_IDENTITY_ROOT "$T/root"
  echo "$1" >"$T/hostname"; echo docker >"$T/user"; echo "root 600" >"$T/tpm"; echo 127.0.0.1 >"$T/resolves"
  : >"$LOG"; : >"$T/images"; : >"$T/configs"; : >"$T/tags"
  echo "-A FORWARD -j DOCKER-USER" >"$T/chains/FORWARD"; : >"$T/chains/DOCKER-USER"
}
setting() { sed "s#^$1=.*#$1=$2#" "$ENV" >"$T/env" && cat "$T/env" >"$ENV"; }
run() {   # run SCRIPT "SWITCH [ARG...]" [NAME=VALUE...]
  local s="$1" w="$2"; shift 2
  # shellcheck disable=SC2086   # $w: one word per argument
  env PATH="$B/bin:$PATH" TMPDIR="$T/tmp" WORKLOAD_IDENTITY_TEST_SYSROOT="$T" "$@" "$APPS/$s/$s.sh" $w >"$T/out" 2>"$T/err"
  local rc=$?
  cp "$T/out" "$T/stdout"; cat "$T/err" >>"$T/out"
  return "$rc"
}
S=workload-identity A=workload-identity-agent
PULL_S=WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN=$WORD
PULL_A=WORKLOAD_IDENTITY_AGENT_REGISTRY_PULL_TOKEN=$WORD
has() { grep -qF -e "$1" "$LOG"; }
says() { grep -qF -e "$1" "$T/out"; }
nothing_started() { ! has STARTED && ! has "docker restart" && [ -z "$(ls "$T/c")" ]; }
untouched() { [ ! -s "$LOG" ] && [ -z "$(ls "$T/c")" ]; }   # not one command that the stubs log
copied() { cmp -s "$ENV" "$COPY"; }
no_timer() { ! has host-certificate.timer && ! has host-certificate.service; }
certificate() { mkdir -p "$T/root/devid"; cp "$B/other.pem" "$T/root/devid/devid.crt"; }
old() { echo "running 2020-01-02T03:04:05.123456789Z healthy" >"$T/c/$1"; }

# --- refusals, and nothing has started or is installed -------------------------------------------------
for app in "$S d05 $PULL_S" "$A d05 $PULL_A" "$A d06 $PULL_A" "$A d03 $PULL_A"; do
  read -r s h token <<<"$app"
  host "$h"; certificate; rm "$T/tpm"; run "$s" up "$token"
  [ $? = 1 ] && says "no virtual TPM" && untouched; verdict $? "$h $s: no TPM: refuses and has done nothing"
  host "$h"; certificate; echo root >"$T/user"; run "$s" up "$token"
  [ $? = 1 ] && says "as the user docker" && untouched; verdict $? "$h $s: not the user docker: refuses"
  host "$h"; certificate; touch "$T/systemctl-fails"; run "$s" up "$token"
  [ $? = 1 ] && says "firewall" && nothing_started; verdict $? "$h $s: the firewall cannot be installed: nothing is started"
  host "$h"; certificate; touch "$T/busy"; run "$s" up "$token" WORKLOAD_IDENTITY_LOCK_WAIT=5
  [ $? = 1 ] && says "nothing is changed" && [ "$(cat "$LOG")" = "flock -w 5 9" ] && nothing_started
  verdict $? "$h $s: the lock is busy: refuses and has changed nothing"
  host "$h"; certificate; run "$s" up
  [ $? = 1 ] && says "no pull token" && says "only build_host.py sends it" && ! says app_switch && nothing_started && [ ! -e "$COPY" ]
  verdict $? "$h $s: hostid's image is missing and no token came: nothing is started, no host-certificate.env is made, and it names the tool that sends one"
done
for n in one same key; do
  host d05; pem="$APPS/$S/ca/ek-ca.crt"
  case "$n" in
    one) cat "$B/other.pem" >"$pem" ;;
    same) cat "$B/other.pem" "$B/other.pem" >"$pem" ;;
    key) echo "here is a PRIVATE KEY" >>"$pem" ;;
  esac
  run $S up "$PULL_S"
  [ $? = 1 ] && says ek-ca.crt && untouched; verdict $? "ek-ca.crt ($n): refuses and has done nothing"
done

# --- the server's side ---------------------------------------------------------------------------------
host d05; run $S up "$PULL_S"
[ $? = 0 ] && [ "$(sed -n 's/^STARTED \([^ ]*\) .*/\1/p' "$LOG" | xargs)" = "hostid-issuer spire-server spire-oidc hostid-controller" ]
verdict $? "server: up starts the issuer first, then the others"
has "STARTED hostid-issuer group=985" && grep -q '^KERNEL=="tpmrm' "$T/etc/udev/rules.d/60-asyla-tpmrm.rules"
verdict $? "server: the udev rule is there, and the issuer has the TPM's group"
! has UNLOCKED && [ "$(head -n 1 "$LOG")" = "flock -w 900 9" ]; verdict $? "server: the lock is held from before the first change to the end"
no_timer; verdict $? "server: up does not touch the timer"
[ "$(grep -n 'systemctl start' "$LOG" | cut -d: -f1 | head -n 1)" -lt "$(grep -n STARTED "$LOG" | cut -d: -f1 | head -n 1)" ] &&
  [ "$(cat "$T/chains/WI-METRICS")" = "$(printf '%s\n' "-A WI-METRICS -s 10.0.0.65/32 -j RETURN" "-A WI-METRICS -j DROP")" ]
verdict $? "d05: the firewall is there before a container, for d06 only"
has "sudo install -m 0644 -o 1000 -g 1000" && cmp -s "$APPS/$S/ca/ek-ca.crt" "$T/root/ca/ek-ca.pem"; verdict $? "server: ca/ek-ca.crt is placed as ca/ek-ca.pem for uid 1000"
run $S verify; verdict $? "server: verify is content afterwards"
cp -p "$T/root/ca/ek-ca.pem" "$T/ek"; cat "$B/other.pem" >>"$T/root/ca/ek-ca.pem"; run $S verify
[ $? = 1 ] && says "ca/ek-ca.pem is not the repo's"; verdict $? "server: verify sees another ca/ek-ca.pem on the host"
cp -p "$T/ek" "$T/root/ca/ek-ca.pem"

: >"$LOG"; echo '{"spiffe://x": ["sha256:1"]}' >"$T/root/hostid/image-digests.json"; run $S up
[ $? = 0 ] && ! grep -qE 'STARTED|docker (restart|pull)|^sudo (install|mv|systemctl)' "$LOG"
verdict $? "server: a second up changes nothing, needs no token and restarts nothing"
grep -q 'sha256:1' "$T/root/hostid/image-digests.json"; verdict $? "server: the host's image-digests.json stays"

for s in hostid-issuer spire-server spire-oidc hostid-controller; do old $s; done
touch -t 201901010000 "$T/root"/{spire,ca,hostid}/*; : >"$LOG"
echo "# changed" >>"$APPS/$S/spire/oidc.conf"; run $S up
[ $? = 0 ] && [ "$(grep 'docker restart' "$LOG")" = "locked docker restart id-spire-oidc" ]; verdict $? "server: a changed oidc.conf restarts spire-oidc alone"
touch "$T/root/spire/server.conf"; : >"$LOG"; run $S verify
[ $? = 1 ] && says "spire-server is older than its files" && ! has restart; verdict $? "server: verify sees an interrupted up, and changes nothing"
run $S up; [ "$(grep 'docker restart' "$LOG")" = "locked docker restart id-spire-server" ]; verdict $? "server: the next up ends an interrupted one"
echo "exited 2020-01-02T03:04:05Z none" >"$T/c/spire-oidc"; : >"$LOG"; run $S verify
[ $? = 1 ] && says "spire-oidc is exited" && ! has STARTED; verdict $? "server: verify reports a container that was stopped, and leaves it stopped"
run $S up; has "STARTED spire-oidc" && ! has "docker restart"; verdict $? "server: up starts it once, with no restart after it"
run $S down; [ $? = 0 ] && [ -z "$(ls "$T/c")" ] && ! grep -qE 'docker .*( down| -v|volume|network)' "$LOG"
verdict $? "server: down removes the containers, no volume and no network"

# --- holder-image ----------------------------------------------------------------------------------------
TD=spiffe://theorg.asyla.org/d06/observability
I1="sha256:$(printf '%064d' 1)" I2="sha256:$(printf '%064d' 2)"
D=root/hostid/image-digests.json   # under $T
CW=WORKLOAD_IDENTITY_CONTROLLER_WAIT
# holders TEXT [N]: d05 with this image-digests.json, and a controller that has read it once SPIRE was asked N times.
holders() {
  host d05; mkdir -p "$T/root/hostid"; cp "$APPS/$S/hostid/spiffe-roles.json" "$T/root/hostid/"
  printf '%s' "$1" >"$T/$D"; touch -t 202001010000 "$T/$D"
  echo "${2:-0}" >"$T/controller"; kept="$T/kept"; cp -p "$T/$D" "$kept"; before="$(ls -li "$T/$D")"
}
same() { cmp -s "$kept" "$T/$D" && [ "$before" = "$(ls -li "$T/$D")" ] && [ ! -e "$T/$D.new" ]; }   # the same file, not a new one with that text
table_is() { python3 -I -c 'import json, sys; sys.exit(json.load(open(sys.argv[1])) != json.loads(sys.argv[2]))' "$T/$D" "$1"; }
asked() { [ "$(grep -c 'entry show' "$LOG")" = "$1" ]; }
other="\"$TD/alert-relay\": [\"$I2\"]"

holders "{$other}" 3; run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 0 ] && table_is "{$other, \"$TD/emporia-collector\": [\"$I1\"]}" && [[ "$(ls -l "$T/$D")" = -rw-r--r--* ]] && [ ! -e "$T/$D.new" ]
verdict $? "holder-image add: the image is there beside another holder's, mode 0644"
asked 4 && has "-entryID hostid.holder.${I1#*:}.d06.observability.emporia-collector" && says "SPIRE's server knows the image"
verdict $? "holder-image add: ends when SPIRE has the entry of this image"
[ "$(head -n 1 "$LOG")" = "flock -w 900 9" ] && has "UNLOCKED docker exec" && ! grep -q '^locked docker' "$LOG"; verdict $? "holder-image add: takes the lock, and waits for the controller without it"
! grep -v 'entry show' "$LOG" | grep -qE 'docker|sudo|systemctl'; verdict $? "holder-image add: touches no container and nothing of root's"

# The holder's entry for any image, for another image and another holder's for this one are no proof.
holders "{\"$TD/emporia-collector\": [\"$I2\"]}"; rm "$T/controller"
printf 'hostid.holder.%s.d06.observability.%s\n' any-image emporia-collector "${I2#*:}" emporia-collector "${I1#*:}" alert-relay >"$T/entries"
run $S "holder-image add $TD/emporia-collector $I1" $CW=1
[ $? = 1 ] && says "do not start it" && says "NotFound" && table_is "{\"$TD/emporia-collector\": [\"$I2\", \"$I1\"]}"; verdict $? "holder-image add: the controller never runs: 1, and the image stays in the file"
kept="$T/kept2"; cp "$T/$D" "$kept"; before="$(ls -li "$T/$D")"; run $S "holder-image add $TD/emporia-collector $I1" $CW=1
[ $? = 1 ] && says "no change needed" && says "do not start it" && same; verdict $? "holder-image add: once more, and still no entry: 1 again, the file is untouched"
echo 0 >"$T/controller"; run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 0 ] && same; verdict $? "holder-image add: and 0 when the controller has run"

holders "{\"$TD/emporia-collector\": [\"$I2\"], $other}";run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 0 ] && table_is "{\"$TD/emporia-collector\": [\"$I2\", \"$I1\"], $other}"; verdict $? "holder-image add: a second image, and the first one stays"
run $S "holder-image only $TD/emporia-collector $I1"
[ $? = 0 ] && table_is "{\"$TD/emporia-collector\": [\"$I1\"], $other}"; verdict $? "holder-image only: leaves this one, and the other holder's"
for how in add only; do
  holders "{\"$TD/emporia-collector\":[\"$I1\"]}"; run $S "holder-image $how $TD/emporia-collector $I1"
  [ $? = 0 ] && same && ! has sleep && says "no change needed"; verdict $? "holder-image $how: no change needed: 0, and the file is untouched"
done

# refused TEXT SAYS ARGUMENTS WHAT [NAME=VALUE...]: 1, and the same file is there.
refused() {
  local text="$1" why="$2" arguments="$3" what="$4"; shift 4
  holders "$text";run $S "holder-image $arguments" "$@"
  [ $? = 1 ] && says "$why" && says "is not changed" && ! says Traceback && same && asked 0; verdict $? "holder-image: $what: refuses, the file is untouched"
}
refused "{\"$TD/emporia-collector\": [\"$I2\"]}" "add it first" "only $TD/emporia-collector $I1" "only, with an image that is not listed"
refused "{$other}" "add it first" "only $TD/emporia-collector $I1" "only, with a holder that has no image yet"
for id in "$TD/emporia" "$TD/emporia-collector/" d06/observability/emporia-collector; do refused "{}" "is not a holder" "add $id $I1" "the identity $id"; done
for id in latest "${I1#sha256:}" "${I1}0" "${I1%1}" "${I1%1}A" "sha512:${I1#*:}" "gitea.asyla.org/x@$I1"; do
  refused "{}" "is not an image id" "add $TD/emporia-collector $id" "the image $id"
done
refused "" "cannot read" "add $TD/emporia-collector $I1" "an empty file"
refused "{\"$TD/emporia-collector\": [\"$I2\"" "cannot read" "add $TD/emporia-collector $I1" "half a file"
for text in null "[]" "{\"$TD/alert-relay\": []}" "{\"$TD/alert-relay\": \"$I2\"}" "{\"$TD/alert-relay\": [\"latest\"]}" "{\"$TD/alert-relay\": [1]}" "{\"$TD/alert-relay\": null}"; do
  refused "$text" "is not a table" "add $TD/emporia-collector $I1" "the file $text"
done
holders "{}";echo '{"holders": [1]}' >"$T/root/hostid/spiffe-roles.json"; run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 1 ] && says "is not a holder table" && same; verdict $? "holder-image: a broken holder table: refuses"
holders "{}";rm "$T/$D"; run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 1 ] && says "is not changed" && [ ! -e "$T/$D" ]; verdict $? "holder-image: no file yet: refuses and makes none, that is up's"
for how in add only; do
  holders "{\"$TD/emporia-collector\": [\"$I1\", \"$I2\"]}";touch "$T/busy"; run $S "holder-image $how $TD/emporia-collector $I1" WORKLOAD_IDENTITY_LOCK_WAIT=5
  [ $? = 1 ] && says "nothing is changed" && same && [ "$(cat "$LOG")" = "flock -w 5 9" ]; verdict $? "holder-image $how: the lock is busy: refuses and has changed nothing"
  holders "{\"$TD/emporia-collector\": [\"$I1\", \"$I2\"]}";echo test01 >"$T/hostname"; run $S "holder-image $how $TD/emporia-collector $I1"
  [ $? = 1 ] && says replica && same && untouched; verdict $? "holder-image $how: refuses on a replica"
done
holders "{}";echo root >"$T/user"; run $S "holder-image add $TD/emporia-collector $I1"
[ $? = 1 ] && says "as the user docker" && same && untouched; verdict $? "holder-image: not the user docker: refuses"
for arguments in "" "up now" holder-image "holder-image add" "holder-image add $TD/emporia-collector" "holder-image add $TD/emporia-collector $I1 $I2" \
  "holder-image drop $TD/emporia-collector $I1" "holder-images add $TD/emporia-collector $I1"; do
  holders "{}";run $S "$arguments"
  [ $? = 2 ] && says "usage: " && same && untouched; verdict $? "usage, 2: '$arguments'"
done
host d05; run $S up "$PULL_S"; echo 0 >"$T/controller";run $S "holder-image add $TD/emporia-collector $I1"
run $S verify && run $S status && says "the holders' deploys write it" && run $S up && table_is "{\"$TD/emporia-collector\": [\"$I1\"]}"
verdict $? "holder-image: verify and status are content with the filled file, and up leaves it"

# --- the agent -----------------------------------------------------------------------------------------
host d06; run $A up "$PULL_A"
[ $? = 0 ] && says "no certificate yet" && nothing_started && no_timer; verdict $? "agent: without a certificate up starts no agent and no timer, 0"
[ "$(cat "$T/chains/WI-METRICS")" = "$(printf -- '-A WI-METRICS %s\n' "-i br-+ -j RETURN" "-i docker0 -j RETURN" "-j DROP")" ]
verdict $? "d06: the firewall lets in its own containers only"
host d03; run $A up "$PULL_A"
[ $? = 0 ] && says "no certificate yet" && nothing_started && no_timer &&
  [ "$(cat "$T/chains/WI-METRICS")" = "$(printf '%s\n' "-A WI-METRICS -s 10.0.0.65/32 -j RETURN" "-A WI-METRICS -j DROP")" ]
verdict $? "d03: up is production there (asyla #2272), and its firewall lets in d06 only"
host d06; run $A up "$PULL_A"
run $A verify; [ $? = 0 ] && says "not enrolled"; verdict $? "agent: verify says not enrolled, and 0"
certificate; : >"$LOG"; run $A up
[ $? = 0 ] && has "STARTED spire-agent" && ! has UNLOCKED && no_timer; verdict $? "agent: with a certificate up starts it, under the lock, and no timer"
run $A verify; [ $? = 1 ] && says "host-certificate.timer does not run"; verdict $? "agent: verify fails without the timer"
touch "$T/enabled/host-certificate.timer"; printf '{\n  "exit": 0,\n}\n' >"$T/root/host-certificate/status.json"; run $A verify
verdict $? "agent: verify is content with the timer and a good run"
printf '{\n  "exit": 1,\n}\n' >"$T/root/host-certificate/status.json"; run $A verify; [ $? = 1 ] && says "last run failed"; verdict $? "agent: verify reports a failed run"
old spire-agent; touch -t 201901010000 "$T/root/spire/agent.conf"; : >"$LOG"; run $A up
[ $? = 0 ] && ! has "docker restart" && ! has STARTED; verdict $? "agent: a new certificate is the timer's to restart for, not up's"
echo "# changed" >>"$APPS/$A/spire/agent.conf"; run $A up; has "docker restart id-spire-agent"; verdict $? "agent: a changed agent.conf restarts it"
run $A down; [ $? = 0 ] && [ -z "$(ls "$T/c")" ] && no_timer; verdict $? "agent: down removes it and leaves the timer"

# --- a certificate that has ended: the agent cannot get healthy before a person has approved the host ---------
ended() { certificate; cp "$B/ended.pem" "$T/root/devid/devid.crt"; }
says_ended() { says "ended at Jan  2 00:00:00 2020 GMT" && says "re-enrol hosts"; }
no_wait() { ! has "--wait" && ! has sleep; }
for h in d05 d06; do
  host $h; ended; touch "$T/sick"; run $A up "$PULL_A"
  [ $? = 1 ] && says_ended && has "STARTED spire-agent" && [ -e "$T/c/spire-agent" ] && no_wait && no_timer
  verdict $? "$h ended: up starts the agent, does not wait, says when it ended and what to do, 1"
done
touch "$T/enabled/host-certificate.timer"; printf '{\n  "exit": 3,\n}\n' >"$T/root/host-certificate/status.json"; : >"$LOG"; run $A verify
[ $? = 1 ] && says_ended && says "1 problem(s)" && no_wait && ! has STARTED; verdict $? "ended: verify says the same at once, and it is the one problem"
for state in exited absent; do
  if [ $state = absent ]; then rm "$T/c/spire-agent"; else echo "exited 2020-01-02T03:04:05Z none" >"$T/c/spire-agent"; fi
  run $A verify; [ $? = 1 ] && says_ended && says "spire-agent is $state"; verdict $? "ended: verify also reports an agent that is $state: the timer starts none"
done
rm "$T/sick"; old spire-agent; echo "# changed" >>"$APPS/$A/spire/agent.conf"; : >"$LOG"; run $A up
[ $? = 1 ] && says_ended && ! has "docker restart" && ! has STARTED; verdict $? "ended: up does not restart a running agent, which would lose the identities it still has"
host d06; certificate; echo nonsense >"$T/root/devid/devid.crt"; run $A verify
[ $? = 1 ] && says "is not a certificate" && ! says "ended"; verdict $? "verify: a broken devid.crt is not called an ended one"

# --- firewall-remove ---------------------------------------------------------------------------------------
# A stopped or restarting container has its port again at its next start.
for c in "d06 $A spire-agent running" "d06 $A spire-agent exited" "d06 $A spire-agent restarting" "d06 $A spire-agent created" \
  "d05 $S spire-server exited" "d05 $S hostid-issuer restarting"; do
  read -r h s service state <<<"$c"
  host "$h"; run $A up "$PULL_A"; echo "$state 2020-01-02T03:04:05Z none" >"$T/c/$service"; : >"$LOG"; run $A firewall-remove
  [ $? = 1 ] && says "$service" && says "down" && ! has sudo && ! has systemctl && [ -e "$T/chains/WI-METRICS" ] && [ -e "$T/c/$service" ]
  verdict $? "firewall-remove: refuses with $service $state, and changes nothing"
done
host d06; run $A up "$PULL_A"; touch "$T/docker-fails"; run $A firewall-remove
[ $? = 1 ] && [ -e "$T/chains/WI-METRICS" ]; verdict $? "firewall-remove: refuses when docker does not answer"
echo "-A DOCKER-USER -s 192.0.2.9/32 -j DROP" >>"$T/chains/DOCKER-USER"; run $A firewall-status; verdict $? "firewall-status: in place"
rm "$T/docker-fails"; run $A firewall-remove
[ $? = 0 ] && [ ! -e "$T/chains/WI-METRICS" ] && [ "$(cat "$T/chains/DOCKER-USER")" = "-A DOCKER-USER -s 192.0.2.9/32 -j DROP" ] &&
  [ -z "$(ls "$T/usr/local/sbin")$(ls "$T/etc/systemd/system")" ]
verdict $? "firewall-remove: takes out its own rules, unit and copy, and no other rule"
run $A firewall-status; [ $? = 1 ]; verdict $? "firewall-status: says that it is gone"

host d06
cat >"$APPS/$A/host-certificate.sh" <<'X'
#!/bin/bash
if { : >&9; } 2>/dev/null; then echo "HC $1 locked" >>"$LOG"; else echo "HC $1 free" >>"$LOG"; fi
X
run $A enrol "$PULL_A"; [ $? = 0 ] && has "HC enrol free" && copied && has "systemctl start workload-identity-metrics-firewall.service" && no_timer
verdict $? "enrol: the firewall and host-certificate.env first, then host-certificate.sh without the lock"

# --- host-certificate.env: theOrg's script and the timer read it, and the repo does not have it ------------
hc() {   # hc SWITCH: theOrg's host-certificate.sh by itself, as the timer calls it
  env PATH="$B/bin:$PATH" "$APPS/$A/host-certificate.sh" "$1" >"$T/out" 2>&1
}
for app in "$S d05 $PULL_S" "$A d05 $PULL_A" "$A d06 $PULL_A"; do
  read -r s h token <<<"$app"
  host "$h"; certificate; run "$s" status
  [ $? = 0 ] && says "there is no" && [ ! -e "$COPY" ]; verdict $? "$h $s: status before the first up says that there is no copy, and makes none"
  run "$s" up "$token"; [ $? = 0 ] && copied && [ ! -s "$T/copy-at-pull" ]; verdict $? "$h $s: up makes the copy, after the pull"
  touch "$T/enabled/host-certificate.timer"; printf '{\n  "exit": 0,\n}\n' >"$T/root/host-certificate/status.json"
  run "$s" verify; verdict $? "$h $s: verify is content with it"
  touch -t 201901010000 "$COPY"; before="$(ls -li "$COPY")"; run "$s" up
  [ $? = 0 ] && [ "$before" = "$(ls -li "$COPY")" ]; verdict $? "$h $s: a second up leaves the same file with the same time"

  # A new pin has come with the updater, and no up yet.
  cp "$COPY" "$T/old"; setting HOSTID_IMAGE "gitea.asyla.org/theorg/workload-identity-hostid:next@sha256:$(printf '%064d' 2)"; : >"$LOG"; hc image
  [ $? = 0 ] && ! has "docker pull"; verdict $? "$h $s: a new pin: host-certificate.sh still has its image, and fetches nothing"
  run "$s" verify; [ $? = 1 ] && says "the timer has the old settings: run up" && says "1 problem(s)"; verdict $? "$h $s: a new pin: verify says run up, and nothing else"
  run "$s" up; [ $? = 1 ] && cmp -s "$T/old" "$COPY" && hc image; verdict $? "$h $s: a new pin, and up without a pull token: the old copy stays and works"
  run "$s" up "$token"; [ $? = 0 ] && cmp -s "$T/old" "$T/copy-at-pull" && copied
  verdict $? "$h $s: a new pin: the old copy is there while the image is fetched, the new one afterwards"
  grep -qxF "workload-identity-hostid:in-use is $(sed -n 's/^HOSTID_IMAGE=//p' "$ENV")" <(tail -n 1 "$T/tags"); verdict $? "$h $s: a new pin: the new image has the local name"
  rm "$COPY"; run "$s" verify; [ $? = 1 ] && says "the timer fails without it: run up" && says "1 problem(s)"; verdict $? "$h $s: verify reports a missing copy"
done
host d06; run $A up "$PULL_A"; rm "$COPY"; run $A verify; [ $? = 1 ] && ! says "not enrolled"; verdict $? "agent: verify reports a missing copy before the first certificate too"

# --- the token -----------------------------------------------------------------------------------------
for s in $S $A; do
  token="$PULL_S"; [ $s = $S ] || token="$PULL_A"
  host d05; run $s up "$token"
  [ $? = 0 ] && [ -s "$T/configs" ] && ! grep -rqF $WORD "$T" && [ -z "$(ls "$T/tmp")" ]
  verdict $? "token $s: in no file, no argument and no message, and the pull's configuration is gone"
  [ "$(grep TOKEN-IN-ENV "$LOG" | sort -u)" = "TOKEN-IN-ENV pull" ]; verdict $? "token $s: only the pull has it in its environment"

  # --- replica -------------------------------------------------------------------------------------------
  host d05; echo test01 >"$T/hostname"; rm "$T/tpm"; certificate; run $s images "$token"
  [ $? = 0 ] && grep -q ghcr "$T/images" && [ ! -s "$T/stdout" ]; verdict $? "replica $s: images fetches, and prints no name for the probe"
  copied && has "flock " && ! has UNLOCKED; verdict $? "replica $s: images makes host-certificate.env, under the lock"
  : >"$LOG"; run $s up
  [ $? = 0 ] && says replica && nothing_started && ! has systemctl && [ ! -e "$T/chains/WI-METRICS" ] &&
    [ -z "$(ls "$T/etc/udev/rules.d")$(ls "$T/etc/systemd/system")" ] && [ -e "$T/root/spire" ]
  verdict $? "replica $s: up places files, starts and installs nothing, 0"
  run $s verify; [ $? = 0 ] && says "nothing runs here"; verdict $? "replica $s: verify is content"
  rm "$COPY"; run $s verify; verdict $? "replica $s: verify does not ask for host-certificate.env"
  old spire-agent; run $s verify; [ $? = 1 ]; verdict $? "replica $s: verify fails when a container runs"
done
host d05; echo test01 >"$T/hostname"; run $A enrol "$PULL_A"; [ $? = 1 ] && untouched; verdict $? "replica: enrol refuses"

# --- the rehearsal: on test01 only -----------------------------------------------------------------------
R=WORKLOAD_IDENTITY_REHEARSAL=test01 R1=WORKLOAD_IDENTITY_REHEARSAL_EK_CERTIFICATES=1
for h in d07 d06 test02; do
  host d05; echo $h >"$T/hostname"; setting WORKLOAD_IDENTITY_HOST $h; [ $h != d06 ] || setting WORKLOAD_IDENTITY_HOST d05
  certificate; run $A up "$PULL_A" $R $R1
  [ $? = 0 ] && says replica && nothing_started && ! has systemctl; verdict $? "rehearsal: does nothing on $h"
done
host d05; cat "$B/other.pem" >"$APPS/$S/ca/ek-ca.crt"; run $S up "$PULL_S" $R $R1
[ $? = 1 ] && untouched; verdict $? "rehearsal: its settings do nothing on d05"
host d05; echo test01 >"$T/hostname"; run $S up "$PULL_S" $R
[ $? = 1 ] && says "put test01" && untouched; verdict $? "rehearsal: refuses with d05's settings"
setting WORKLOAD_IDENTITY_HOST test01; cat "$B/other.pem" >"$APPS/$S/ca/ek-ca.crt"
run $S up "$PULL_S" $R $R1 WORKLOAD_IDENTITY_REHEARSAL_PROMETHEUS=192.0.2.7
[ $? = 0 ] && has "STARTED spire-server" && grep -qF 192.0.2.7/32 "$T/chains/WI-METRICS"; verdict $? "rehearsal: on test01 the server's side starts"
echo 0 >"$T/controller";run $S "holder-image add $TD/emporia-collector $I1" $R $R1
[ $? = 0 ] && table_is "{\"$TD/emporia-collector\": [\"$I1\"]}"; verdict $? "rehearsal: holder-image works on test01"
echo 192.0.2.64 >"$T/resolves"; run $A enrol "$PULL_A" $R; [ $? = 1 ] && says "has to be this machine"; verdict $? "rehearsal: enrol refuses when the issuer's name is another machine"
run $S up; [ $? = 0 ] && says replica; verdict $? "test01 without the rehearsal's name is a replica, also with its own settings"
exit "$fail"
