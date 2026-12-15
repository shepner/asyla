#!/bin/bash
# This host's certificate: renews it, and restarts what reads it. One switch:
#
#   run       what the timer does every 5 minutes. Safe by hand at any time
#   status    the timer, the last run, the containers. Changes nothing
#   image     fetch the pinned hostid image and give it its local name. Every other switch that needs it does so too
#   tpm       print the value that identifies this host's TPM, for `hostid record-tpm` on d05
#   enrol     a new or rebuilt host: asks for the first certificate, waits until it is approved, starts
#             the agent. Stopped half way: run it again. The next step is install
#   install   install and start the timer, once the operator has approved its schedule for this host.
#             Nothing else installs it
#   remove    stop and remove the timer
#
# It runs as the user `docker`, needs docker, openssl, curl and Debian's own tools, and handles no secret:
# the host's key stays in its TPM. Beside it are compose.yml and host-certificate.env.
#
# What it keeps, in $WORKLOAD_IDENTITY_ROOT/host-certificate/:
#   lock                       see below
#   status.json                the last run, in the form asyla's monitor reads ([[status]])
#   restarted-spire-agent      the last restart we did: for which file, when the container had started
#   restarted-spire-server     before it ("-": enrol started it), and whether it was healthy afterwards
#   issuer-ca.pem              the CA file the issuer published at the last run
#
# THE LOCK. The app's deploy script must hold it while it deploys or restores; on d05 the server stack's
# script too:   exec 9>>"$WORKLOAD_IDENTITY_ROOT/host-certificate/lock"; flock -w 900 9
# A run that finds it held does nothing at all and ends with 0. Its status.json then gets old, and that
# is what shows a lock that is never given back.
#
# THE IMAGE. hostid has no running container here between two certificates, so to `docker image prune` its
# image is rubbish. The local name $LOCAL_IMAGE keeps it. There is one, so an update moves it and the old image can
# go. Every run looks, also when nothing is due: a lost image has most of a certificate's life to come back.
#
# Results of `run` and exit codes. The worst one is the result, "problems" in status.json has them all:
#   0  nothing due
#   0  renewed
#   0  issuer unreachable, and the certificate is not due. Nothing is wrong on this host, and the next
#      run asks again. No container is restarted: the agent could not attest now
#   3  waiting for approval. The unit counts 3 as success: the host has done its part and goes on asking,
#      only a person can end it, and the issuer's alert already tells that person. `systemctl --failed`
#      is for a host that is broken
#   1  issuer unreachable, and the certificate is due
#   1  failed           hostid, docker or a file did not do what it should, or the hostid image is gone and the
#                       registry does not give it, also while nothing is due
#   1  restart failed   a container that was restarted for a new file is not healthy. It is not restarted
#                       again for that file; runs fail until it is healthy
# A stopped container is in "problems" and is left stopped; that alone does not make a run fail.
set -u -o pipefail   # no -e: each step says what its failure means
umask 022

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/host-certificate.env" || exit 1
HOST="${WORKLOAD_IDENTITY_HOST:?is not in host-certificate.env}"
ROOT="${WORKLOAD_IDENTITY_ROOT:?is not in host-certificate.env}"
HOSTID_IMAGE="${HOSTID_IMAGE:?is not in host-certificate.env}"
TEXTFILE_DIR="${HOST_CERTIFICATE_TEXTFILE_DIR:-}"

CRT="$ROOT/devid/devid.crt"
SERVER_CA="$ROOT/ca/devid-ca.pem"   # only on d05: the issuer writes it, the SPIRE server reads it
STATE="$ROOT/host-certificate"
PUBLISHED_CA="$STATE/issuer-ca.pem"
CA_URL="https://spiffe.asyla.org/host-certificates/v1/ca"
SERVICE_FILE="/etc/systemd/system/host-certificate.service"
TIMER_FILE="/etc/systemd/system/host-certificate.timer"
LOCAL_IMAGE="workload-identity-hostid:in-use"
RUN_NAME="workload-identity-agent-host-certificate"   # the container of a run; compose's own names differ each time
COMPOSE=(docker compose --env-file "$HERE/host-certificate.env" -f "$HERE/compose.yml")

RESULT="nothing due"
CODE=0
HAVE_IMAGE=yes
PROBLEMS=()   # JSON objects. Their texts are all written in this file, so nothing needs escaping

info() { echo "[INFO] $*"; }
error() { echo "[ERROR] $*" >&2; }

problem() {   # problem KEY warn|urgent TEXT
  PROBLEMS+=("{\"key\": \"$1\", \"severity\": \"$2\", \"message\": \"$HOST: $3\"}")
  echo "[$2] $3" >&2
}

failed() {   # failed KEY TEXT [SEVERITY]: this run ends with 1
  problem "$1" "${3:-urgent}" "$2"
  RESULT="failed"
  CODE=1
}

utc() { date -u +%Y-%m-%dT%H:%M:%SZ "$@"; }
hash_of() { sha256sum "$1" 2>/dev/null | cut -c1-64; }

# Nobody sees half a file. The lock makes us the only writer.
write_file() { cat >"$1.new" && mv -f "$1.new" "$1"; }

# A copy of the app on another host is a replica: the certificate and the TPM are not this machine's.
refuse_on_replica() {
  [ "$(hostname -s)" != "$HOST" ] || return 0
  error "$1: this is $(hostname -s), and host-certificate.env is for $HOST. Not on a replica"
  exit 1
}

refuse_as_root() {
  [ "$(id -u)" = 0 ] || return 0
  error "$1: run it as the user docker, not as root: the timer runs as docker, and could not open root's files"
  exit 1
}

open_lock() {
  mkdir -p "$STATE" && exec 9>>"$STATE/lock" && return 0
  error "cannot open $STATE/lock. $STATE and all in it have to belong to the user docker"
  exit 1
}

# The pinned image is here and has its local name; fetched if it is not here.
have_image() {
  local id
  if ! id="$(docker image inspect --format '{{.Id}}' "$HOSTID_IMAGE" 2>/dev/null)"; then
    info "the image $HOSTID_IMAGE is not on this host: fetching it"
    timeout -k 10 120 docker pull -q "$HOSTID_IMAGE" &&
      id="$(docker image inspect --format '{{.Id}}' "$HOSTID_IMAGE")" || return 1
  fi
  [ "$(docker image inspect --format '{{.Id}}' "$LOCAL_IMAGE" 2>/dev/null)" = "$id" ] ||
    docker tag "$HOSTID_IMAGE" "$LOCAL_IMAGE"
}

# Exit code: hostid's own (0 certificate in place, 3 waiting for approval), or what went wrong. The caller has the lock.
#
# A container outlives a docker client that was killed, and two hostid must not write devid/ at once. We have the
# lock, so one that is there belongs to a run that is dead. If it cannot be removed, docker refuses the name.
run_hostid() {
  local rc
  docker rm -f "$RUN_NAME" >/dev/null 2>&1
  timeout -k 10 240 "${COMPOSE[@]}" run --rm -T --name "$RUN_NAME" host-certificate
  rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 3 ] || docker rm -f "$RUN_NAME" >/dev/null 2>&1
  return "$rc"
}

# --- is the certificate due? --------------------------------------------------------------------

cert_seconds() {   # cert_seconds startdate|enddate: fails if there is no certificate
  local text
  text="$(openssl x509 -in "$CRT" -noout "-$1" 2>/dev/null)" && date -d "${text#*=}" +%s
}

fetch_ca() {
  rm -f "${PUBLISHED_CA:?}"
  curl -q --fail --silent --show-error --proto =https --max-time 30 --max-filesize 65536 \
    -o "$PUBLISHED_CA.new" "$CA_URL" || return 1
  if ! openssl x509 -in "$PUBLISHED_CA.new" -noout 2>/dev/null; then
    error "$CA_URL answered, but not with a certificate"
    return 1
  fi
  mv -f "$PUBLISHED_CA.new" "$PUBLISHED_CA"
}

# Says why hostid has something to do, or returns 1. These are hostid's own rules, so that its container
# runs only when needed. Without a published CA the dates alone count.
why_due() {
  local from to
  if [ ! -e "$CRT" ]; then
    echo "there is no certificate"
  elif ! from="$(cert_seconds startdate)" || ! to="$(cert_seconds enddate)"; then
    echo "devid.crt is not a certificate"
  elif [ "$(date +%s)" -ge "$to" ]; then
    echo "the certificate has expired"
  elif [ "$(date +%s)" -gt $((from + (to - from + 1) / 2)) ]; then
    echo "half of the certificate's life is over"
  elif [ -e "$ROOT/devid/next.json" ]; then
    echo "an earlier run was interrupted"
  elif [ -e "$PUBLISHED_CA" ] &&
    ! openssl verify -no_check_time -no-CApath -no-CAstore -CAfile "$PUBLISHED_CA" "$CRT" >/dev/null 2>&1; then
    echo "the CA that signed the certificate is gone"
  else
    return 1
  fi
}

# urgent once the host's identity has ended, warn while there is time.
how_bad() {
  local to
  if to="$(cert_seconds enddate)" && [ "$(date +%s)" -lt "$to" ]; then echo warn; else echo urgent; fi
}

renew() {
  local why before rc
  if ! why="$(why_due)"; then
    info "the certificate is good until $(utc -d "@$(cert_seconds enddate)")"
    return
  fi
  if [ "$HAVE_IMAGE" = no ]; then
    failed certificate "$why, and there is no hostid image to ask for a new one" "$(how_bad)"
    return
  fi
  info "$why: running hostid"
  before="$(hash_of "$CRT")"
  run_hostid
  rc=$?
  if [ "$rc" = 3 ]; then
    RESULT="waiting for approval"
    CODE=3
    problem certificate "$(how_bad)" "$why, and the new one waits for approval: the run re-enrol hosts in asyla's maintenance pipeline"
  elif [ "$rc" != 0 ]; then
    failed certificate "$why, and hostid ended with $rc: see journalctl -u host-certificate" "$(how_bad)"
  elif why="$(why_due)"; then
    failed certificate "hostid ended with 0, but $why" "$(how_bad)"
  elif [ "$(hash_of "$CRT")" != "$before" ]; then
    RESULT="renewed"
    info "new certificate, good until $(utc -d "@$(cert_seconds enddate)")"
  fi
}

# --- the containers, which read their files only when they start ----------------------------------

# Sets id, state, started and health. The state is "absent" when there is no such container.
look_at() {   # look_at PROJECT SERVICE
  id="" state="absent" started="" health=""
  id="$(docker ps -aq --no-trunc --filter "label=com.docker.compose.project=$1" \
    --filter "label=com.docker.compose.service=$2" --filter "label=com.docker.compose.oneoff=False")" || return 1
  [ -n "$id" ] || return 0
  read -r state started health < <(docker inspect --format \
    '{{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id") &&
    [ -n "$health" ]
}

# "restarting" is a container that keeps ending and that Docker starts again: nobody stopped it.
is_up() { [ "$state" = running ] || [ "$state" = restarting ]; }

report_stopped() {   # report_stopped SERVICE: returns 1 if it is not up
  ! is_up || return 0
  problem "$1-stopped" warn "$1 is $state. The timer leaves it so"
  return 1
}

wait_healthy() {   # wait_healthy PROJECT SERVICE: up to 3 minutes
  local n
  for ((n = 0; n < 90; n++)); do
    look_at "$1" "$2" && is_up || return 1
    [ "$state $health" != "running healthy" ] || return 0
    [ "$health" != unhealthy ] && [ "$health" != none ] || return 1
    sleep 2
  done
  return 1
}

# Restarts the container once if FILE is newer than its start. Returns 0 only if it is up and no restart
# of ours left it unhealthy.
#
# The note is written BEFORE the restart: the file's hash, the container's start time, "pending". If the
# container now has another start time than the note, it has had its restart for that file, also when we
# were killed in between. If it has the same one, it has not. So one file never causes two restarts,
# whatever the clock does.
restart_if_new() {   # restart_if_new PROJECT SERVICE FILE yes|no (may it be restarted now?)
  local service="$2" file="$3" may="$4" note="$STATE/restarted-$2"
  local id state started health hash noted="" noted_start="" noted_end="" file_ns start_ns
  hash="$(hash_of "$file")"
  if [ "${#hash}" != 64 ] || ! look_at "$1" "$service"; then
    failed "$service" "cannot read $file, or docker does not say how $service is"
    return 1
  fi
  if [ -e "$note" ]; then read -r noted noted_start noted_end <"$note"; fi

  if [ "$hash" != "$noted" ] || [ "$started" = "$noted_start" ]; then   # no restart of ours for this file yet
    report_stopped "$service" || return 1
    if [ "$hash" != "$noted" ]; then
      if ! start_ns="$(date -d "$started" +%s%N)" || ! file_ns="$(date -r "$file" +%s%N)"; then
        failed "$service" "cannot read when $service started"
        return 1
      fi
      # 5 seconds: a file has its time a moment before its name, and a container reads it a moment before
      # its start is noted. A start in the future says that the clock was wrong then.
      [ "$file_ns" -gt $((start_ns - 5000000000)) ] || [ "$start_ns" -gt "$(date +%s%N)" ] || return 0
    fi
    if [ "$may" != yes ]; then
      info "$file is new, and $service is not restarted now: what it needs to start well is not there"
      return 0
    fi
    info "$file is new: restarting $service"
    noted_start="$started"
    if ! echo "$hash $noted_start pending" | write_file "$note"; then
      failed "$service" "cannot write $note, so $service is not restarted"
      return 1
    fi
    docker restart "$id" >/dev/null
    if ! look_at "$1" "$service" || [ "$started" = "$noted_start" ]; then
      failed "$service" "docker did not restart $service; the next run tries again"
      return 1
    fi
  elif [ "$noted_end" = healthy ]; then
    report_stopped "$service"
    return
  fi

  if wait_healthy "$1" "$service"; then
    info "$service is healthy after its restart"
    echo "$hash $noted_start healthy" | write_file "$note"
    return 0
  fi
  problem "$service" urgent "$service was restarted for a new $file and is not healthy ($state, ${health:-no answer}). It is not restarted again for this file: see its docker logs"
  RESULT="restart failed"
  CODE=1
  return 1
}

# --- what this run found -------------------------------------------------------------------------

last_status() { sed -n "s/^  \"$1\": \"\\(.*\\)\",\$/\\1/p" "$STATE/status.json" 2>/dev/null; }

write_status() {
  local now since not_after ends=null written=null list="" p r
  now="$(utc)"
  since="$now"
  if [ "$(last_status result)" = "$RESULT" ]; then since="$(last_status since)"; fi
  if not_after="$(cert_seconds enddate)"; then ends="\"$(utc -d "@$not_after")\""; fi
  if [ -e "$CRT" ]; then written="\"$(utc -r "$CRT")\""; fi
  for p in "${PROBLEMS[@]}"; do list="$list${list:+,}"$'\n'"    $p"; done
  if [ -n "$list" ]; then list="$list"$'\n'"  "; fi
  write_file "$STATE/status.json" <<EOF || return 1
{
  "time": "$now",
  "result": "$RESULT",
  "since": "$since",
  "exit": $CODE,
  "certificate_not_after": $ends,
  "certificate_written": $written,
  "problems": [$list]
}
EOF
  [ -n "$TEXTFILE_DIR" ] || return 0
  {
    echo "# HELP host_certificate_last_run_timestamp_seconds When host-certificate.sh last ended a run."
    echo "# TYPE host_certificate_last_run_timestamp_seconds gauge"
    echo "host_certificate_last_run_timestamp_seconds $(date +%s)"
    echo "# HELP host_certificate_not_after_timestamp_seconds When the host's certificate ends, 0 without one."
    echo "# TYPE host_certificate_not_after_timestamp_seconds gauge"
    echo "host_certificate_not_after_timestamp_seconds ${not_after:-0}"
    echo "# HELP host_certificate_problems How many problems status.json lists."
    echo "# TYPE host_certificate_problems gauge"
    echo "host_certificate_problems ${#PROBLEMS[@]}"
    echo "# HELP host_certificate_result 1 for the result of the last run, 0 for the others."
    echo "# TYPE host_certificate_result gauge"
    for r in "nothing due" renewed "waiting for approval" "issuer unreachable" failed "restart failed"; do
      echo "host_certificate_result{result=\"$r\"} $([ "$r" = "$RESULT" ] && echo 1 || echo 0)"
    done
  } | write_file "$TEXTFILE_DIR/host-certificate.prom"
}

# --- the switches --------------------------------------------------------------------------------

do_run() {
  local may=yes why
  refuse_on_replica run
  refuse_as_root run
  open_lock
  flock -n 9 || { info "the lock is held (a deploy, a restore or another run): nothing done"; exit 0; }

  # Before the issuer, and whether or not it answers: this is the time to mend it.
  if have_image; then
    HAVE_IMAGE=yes
  else
    HAVE_IMAGE=no
    failed image "the hostid image is not on this host, or has no local name, and cannot be fetched. Without it the certificate is not renewed: see DEPLOY.md, The image is gone" "$(how_bad)"
  fi

  if fetch_ca; then
    renew
  else
    [ "$HAVE_IMAGE" = no ] || RESULT="issuer unreachable"
    may=no
    if why="$(why_due)"; then
      CODE=1
      problem certificate "$(how_bad)" "$why, and the issuer does not answer at $CA_URL"
    else
      info "the issuer does not answer; the certificate is not due"
    fi
  fi

  # The server first: the agent proves itself to it. An agent restarted while the server is down would
  # lose the identities it has.
  if [ -e "$SERVER_CA" ]; then restart_if_new workload-identity spire-server "$SERVER_CA" "$may" || may=no; fi
  if [ -e "$CRT" ]; then restart_if_new workload-identity-agent spire-agent "$CRT" "$may"; fi

  info "result: $RESULT"
  write_status || { error "cannot write to $STATE or $TEXTFILE_DIR"; exit 1; }
  exit "$CODE"
}

do_enrol() {
  local rc n fresh id state started health
  refuse_on_replica enrol
  refuse_as_root enrol
  open_lock
  for ((n = 0; ; n++)); do
    flock -w 900 9 || { error "enrol: the lock was held for 15 minutes: $STATE/lock"; exit 1; }
    have_image || { error "enrol: the hostid image cannot be fetched: $HOSTID_IMAGE"; exit 1; }
    run_hostid
    rc=$?
    flock -u 9   # a deploy must not wait for a person
    [ "$rc" != 0 ] || break
    [ "$rc" = 3 ] || { error "enrol: hostid ended with $rc. Mend it and run enrol again"; exit 1; }
    [ "$n" != 0 ] || info "waiting for approval: 'reenrol.sh show' on d05 says what is missing. Asking every 30 s, for 2 hours"
    [ "$n" -lt 240 ] || { error "enrol: not approved in 2 hours. Run enrol again"; exit 3; }
    sleep 30
  done
  info "the certificate is in place"
  flock -w 900 9 || { error "enrol: the lock was held for 15 minutes: $STATE/lock"; exit 1; }
  # On d05 the server reads the issuer's CA, and knows this host by it.
  if [ -e "$SERVER_CA" ] && ! restart_if_new workload-identity spire-server "$SERVER_CA" yes; then
    error "enrol: the agent needs spire-server. Then run enrol again"
    exit 1
  fi
  look_at workload-identity-agent spire-agent || { error "enrol: docker does not say how spire-agent is"; exit 1; }
  if is_up; then fresh=no; else fresh=yes; fi
  "${COMPOSE[@]}" up -d --no-deps spire-agent || { error "enrol: the agent does not start"; exit 1; }
  # An agent that we started has read the new certificate. One that was running has read an older one.
  if [ "$fresh" = yes ]; then echo "$(hash_of "$CRT") - pending" | write_file "$STATE/restarted-spire-agent"; fi
  if ! restart_if_new workload-identity-agent spire-agent "$CRT" yes || ! wait_healthy workload-identity-agent spire-agent; then
    error "enrol: the agent is not healthy: see its docker logs. Then run enrol again"
    exit 1
  fi
  flock -u 9
  info "the agent has attested"
  if [ -e "$TIMER_FILE" ]; then
    info "host-certificate.timer is already installed"
  else
    info "nothing renews the certificate yet, and it ends at $(utc -d "@$(cert_seconds enddate)"). The next step is 'host-certificate.sh install', once the operator has approved the timer's schedule for $HOST"
  fi
}

do_install() {
  refuse_on_replica install
  refuse_as_root install
  if ! openssl x509 -in "$CRT" -noout 2>/dev/null; then
    error "install: this host has no certificate yet ($CRT). A new host starts with: host-certificate.sh enrol"
    exit 1
  fi
  if sed -e "s|@USER@|$(id -un)|" -e "s|@SCRIPT@|$HERE/host-certificate.sh|" -e "s|@ROOT@|$ROOT|" "$HERE/host-certificate.service" |
    sudo install -m 0644 /dev/stdin "$SERVICE_FILE" &&
    sudo install -m 0644 "$HERE/host-certificate.timer" "$TIMER_FILE" &&
    sudo systemctl daemon-reload &&
    sudo systemctl enable --now host-certificate.timer; then
    info "host-certificate.timer is installed and started"
  else
    error "install: the timer is not installed"
    exit 1
  fi
}

do_remove() {
  if [ -e "$TIMER_FILE" ]; then
    sudo systemctl disable --now host-certificate.timer || { error "remove: the timer still runs"; exit 1; }
  fi
  if ! sudo rm -f /etc/systemd/system/host-certificate.timer /etc/systemd/system/host-certificate.service ||
    ! sudo systemctl daemon-reload; then
    error "remove: not removed"
    exit 1
  fi
  info "host-certificate.timer is not installed. Nothing renews this host's certificate now"
}

do_status() {
  local id state started health
  info "host-certificate.timer: $(systemctl is-enabled host-certificate.timer 2>/dev/null) $(systemctl is-active host-certificate.timer 2>/dev/null)"
  systemctl show -p Result,ExecMainStatus,ExecMainExitTimestamp host-certificate.service 2>/dev/null
  if [ -e "$SERVER_CA" ]; then
    look_at workload-identity spire-server || state="unknown: docker does not say"
    info "spire-server: $state $health, started ${started:--}"
  fi
  look_at workload-identity-agent spire-agent || state="unknown: docker does not say"
  info "spire-agent: $state $health, started ${started:--}"
  cat "$STATE/status.json" 2>/dev/null || info "no run yet: there is no $STATE/status.json"
}

do_image() {
  have_image || { error "image: cannot be fetched, or given its local name: $HOSTID_IMAGE"; exit 1; }
  info "$LOCAL_IMAGE is $HOSTID_IMAGE"
}

# Without the lock and the name: it only reads, and it may be asked at any time.
do_tpm() {
  have_image || { error "tpm: the hostid image cannot be fetched: $HOSTID_IMAGE"; exit 1; }
  timeout -k 10 240 "${COMPOSE[@]}" run --rm -T host-certificate host ek
}

case "$#:${1:-}" in
  1:run) do_run ;;
  1:status) do_status ;;
  1:image) do_image ;;
  1:tpm) do_tpm ;;
  1:enrol) do_enrol ;;
  1:install) do_install ;;
  1:remove) do_remove ;;
  *) echo "usage: host-certificate.sh run | status | image | tpm | enrol | install | remove" >&2; exit 2 ;;
esac
