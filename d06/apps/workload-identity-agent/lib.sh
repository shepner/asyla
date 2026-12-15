# shellcheck shell=bash
# What workload-identity-agent.sh and d05's workload-identity.sh share. They source it; it is no command.
# theOrg's files (compose.yml, host-certificate.*, spire/, smoke/) are unchanged: what asyla adds is here.
set -u -o pipefail   # no -e: each step says what its failure means
umask 022

AGENT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The repo has the .conf. host-certificate.sh, unchanged, reads the .env beside it: a copy that pull_missing makes.
SETTINGS="$AGENT_DIR/host-certificate.conf"
SETTINGS_COPY="$AGENT_DIR/host-certificate.env"
# shellcheck source=/dev/null
. "$SETTINGS" || exit 1
HOST="${WORKLOAD_IDENTITY_HOST:?is not in host-certificate.conf}"
ROOT="${WORKLOAD_IDENTITY_ROOT:?is not in host-certificate.conf}"
METRICS_ADDRESS="${WORKLOAD_IDENTITY_METRICS_ADDRESS:?is not in host-certificate.conf}"
HOSTID_IMAGE="${HOSTID_IMAGE:?is not in host-certificate.conf}"
LOCK_WAIT="${WORKLOAD_IDENTITY_LOCK_WAIT:-900}"   # seconds
SYSROOT="${WORKLOAD_IDENTITY_TEST_SYSROOT:-}"     # the offline tests only: before /etc, /usr and /dev
TPM="$SYSROOT/dev/tpmrm0"

# build_host.py sends the registry's token under the name of the app that it starts. It leaves the
# environment here: only the pull gets it (pull_missing).
PULL_TOKEN="${WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN:-${WORKLOAD_IDENTITY_AGENT_REGISTRY_PULL_TOKEN:-}}"
unset WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN WORKLOAD_IDENTITY_AGENT_REGISTRY_PULL_TOKEN

info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
fail() { echo "[ERROR] $*" >&2; exit 1; }

# --- where this runs -----------------------------------------------------------------------------

# production: d03, d05 or d06 itself. rehearsal: test01, asked for by WORKLOAD_IDENTITY_REHEARSAL=test01; on
# any other machine that name does nothing. replica: everything else, where nothing starts.
# shellcheck disable=SC2034   # the scripts read it
MODE=replica
PROMETHEUS=10.0.0.65   # d06
EK_CERTIFICATES=2      # vmh01's and vmh02's
case "$(hostname -s)" in
  d03 | d05 | d06)
    if [ "$(hostname -s)" = "$HOST" ]; then MODE=production; fi ;;
  test01)
    if [ "${WORKLOAD_IDENTITY_REHEARSAL:-}" = test01 ]; then
      [ "$HOST" = test01 ] || fail "rehearsal: host-certificate.conf is for $HOST; put test01 and its address in it first"
      MODE=rehearsal
      PROMETHEUS="${WORKLOAD_IDENTITY_REHEARSAL_PROMETHEUS:-$PROMETHEUS}"
      EK_CERTIFICATES="${WORKLOAD_IDENTITY_REHEARSAL_EK_CERTIFICATES:-$EK_CERTIFICATES}"
    fi ;;
esac

replica_says() { info "$(hostname -s) is a replica of $HOST's app: $*"; }

# The timer runs as docker and could not open root's files.
need_docker_user() { [ "$(id -un)" = docker ] || fail "run it as the user docker, not as $(id -un)"; }

# host-certificate.sh describes the lock: no timer run meets a deploy, and no deploy another one. Held
# until this process ends.
take_lock() {
  mkdir -p "$ROOT/host-certificate" && exec 9>>"$ROOT/host-certificate/lock" || fail "cannot open $ROOT/host-certificate/lock"
  flock -w "$LOCK_WAIT" 9 || fail "a deploy or a run of the timer has held $ROOT/host-certificate/lock for $LOCK_WAIT s: nothing is changed"
}

need_tpm() {
  [ "$(stat -c %F "$TPM" 2>/dev/null)" = "character special file" ] ||
    fail "there is no $TPM: this VM has no virtual TPM. Nothing is started"
}

# --- the firewall of the metrics ports -------------------------------------------------------------

FIREWALL_NAME=workload-identity-metrics-firewall
FIREWALL_BIN="$SYSROOT/usr/local/sbin/$FIREWALL_NAME"   # root does not run a file that docker can write
FIREWALL_UNIT="$SYSROOT/etc/systemd/system/$FIREWALL_NAME.service"
FIREWALL_ALLOW="$PROMETHEUS"
if [ "$METRICS_ADDRESS" = "$PROMETHEUS" ]; then FIREWALL_ALLOW=containers; fi

firewall_unit() { sed "s/@ALLOW@/$FIREWALL_ALLOW/" "$AGENT_DIR/metrics-firewall.service"; }

# Says what is missing, or returns 0: the rules are there now and come back at each start of Docker.
firewall_check() {
  if ! cmp -s "$AGENT_DIR/metrics-firewall.sh" "$FIREWALL_BIN"; then
    echo "$FIREWALL_BIN is missing or old"
  elif ! firewall_unit | cmp -s - "$FIREWALL_UNIT"; then
    echo "$FIREWALL_UNIT is missing or old"
  elif ! systemctl is-enabled --quiet "$FIREWALL_NAME.service" 2>/dev/null; then
    echo "$FIREWALL_NAME.service is not enabled"
  else
    sudo "$FIREWALL_BIN" check "$FIREWALL_ALLOW"
    return
  fi
  return 1
}

ensure_firewall() {
  local why
  ! why="$(firewall_check)" || return 0
  info "firewall of the metrics ports: $why. Installing it"
  sudo install -m 0755 "$AGENT_DIR/metrics-firewall.sh" "$FIREWALL_BIN" &&
    firewall_unit | sudo install -m 0644 /dev/stdin "$FIREWALL_UNIT" &&
    sudo systemctl daemon-reload &&
    sudo systemctl enable "$FIREWALL_NAME.service" &&
    sudo systemctl start "$FIREWALL_NAME.service" ||
    fail "the firewall of the metrics ports cannot be installed. Nothing is started"
  why="$(firewall_check)" || fail "the firewall of the metrics ports: $why. Nothing is started"
}

# --- images --------------------------------------------------------------------------------------

PULL_CONFIG=""
remove_pull_config() { if [ -n "$PULL_CONFIG" ]; then rm -rf "$PULL_CONFIG"; fi; }
trap remove_pull_config EXIT

# pull_missing COMPOSE...: every image is pinned, so missing is the only reason to pull. The hosts keep no
# registry login: the config for the pull names only the credential helper in this directory. hostid's
# image then gets its local name, without which `docker image prune` takes it. host-certificate.sh's settings
# change only when the images are here: until then the timer goes on with the old pin. Needs the lock.
pull_missing() {
  local image images
  images="$("$@" config --images | sort -u)" || fail "docker compose config failed"
  while read -r image; do
    ! docker image inspect "$image" >/dev/null 2>&1 || continue
    if [ "${image%%/*}" = gitea.asyla.org ] && [ -z "$PULL_TOKEN" ]; then
      fail "$image is not on this host, and no pull token came with this command: only build_host.py sends it (build --only apps --app NAME --apply). Nothing is started"
    fi
    info "pulling $image"
    if [ -z "$PULL_CONFIG" ]; then
      PULL_CONFIG="$(mktemp -d)" &&
        echo '{"credHelpers":{"gitea.asyla.org":"workload-identity-env"}}' >"$PULL_CONFIG/config.json" ||
        fail "cannot write the pull's configuration"
    fi
    (
      export DOCKER_CONFIG="$PULL_CONFIG" PATH="$AGENT_DIR:$PATH" WORKLOAD_IDENTITY_REGISTRY_PULL_TOKEN="$PULL_TOKEN"
      exec docker pull -q "$image" </dev/null
    ) || fail "cannot pull $image. Nothing is started"
  done <<<"$images"
  place "$SETTINGS" "$SETTINGS_COPY"
  "$AGENT_DIR/host-certificate.sh" image || fail "$HOSTID_IMAGE has no local name. Nothing is started"
}

# --- files and containers ------------------------------------------------------------------------

# place FILE TARGET [OWNER]: only a content that differs, so that the file's time is the time of the
# change. By rename, so that nobody reads half a file. With OWNER through sudo, for ca/.
place() {
  local as=() owner=()
  ! cmp -s "$1" "$2" || return 0
  [ ! -d "$2" ] || fail "$2 is a directory, and has to be a file"
  if [ -n "${3:-}" ]; then as=(sudo) owner=(-o "$3" -g "$3"); fi
  info "placing $2"
  ${as[@]+"${as[@]}"} install -m 0644 ${owner[@]+"${owner[@]}"} "$1" "$2.new" &&
    ${as[@]+"${as[@]}"} mv -f "$2.new" "$2" || fail "cannot write $2"
}

settings_problem() {   # says that host-certificate.sh has other settings than the repo, or returns 1
  ! cmp -s "$SETTINGS" "$SETTINGS_COPY" || return 1
  if [ -e "$SETTINGS_COPY" ]; then
    echo "$SETTINGS_COPY is not as host-certificate.conf, so the timer has the old settings: run up"
  else
    echo "there is no $SETTINGS_COPY, and the timer fails without it: run up"
  fi
}

# Sets id, state, started and health of a service's container: "absent" without one.
look_at() {   # look_at SERVICE COMPOSE...
  local service="$1"
  shift
  id="" state=absent started="" health=""
  id="$("$@" ps -aq "$service")" || return 1
  [ -n "$id" ] || return 0
  read -r state started health < <(docker inspect --format \
    '{{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id") &&
    [ -n "$health" ]
}

newer_than_start() {   # newer_than_start STARTED FILES: one of the files was changed after that time
  local ref file result=1
  ref="$(mktemp)" && touch -d "$1" "$ref" || fail "cannot compare with the time $1"
  for file in $2; do
    [ ! "$file" -nt "$ref" ] || result=0
  done
  rm -f "$ref"
  return "$result"
}

# start_service SERVICE FILES COMPOSE...: makes it run as compose.yml says (compose leaves a container that
# already does), restarts it if one of FILES is newer than its start, also from an `up` that was
# interrupted, and waits until it is healthy. FILES: one string, the names with a space between.
start_service() {
  local service="$1" files="$2" id state started health
  shift 2
  "$@" up -d --no-deps "$service" || fail "$service does not start"
  look_at "$service" "$@" || fail "docker does not say how $service is"
  if newer_than_start "$started" "$files"; then
    info "its files are newer than $service: restarting it"
    docker restart "$id" >/dev/null || fail "$service does not restart"
  fi
  "$@" up -d --no-deps --wait --wait-timeout 180 "$service" || fail "$service is not healthy: see docker logs $id"
}

# service_problem SERVICE FILES COMPOSE...: says what is wrong with a running service, or returns 1. A
# container that has just started gets its minute.
service_problem() {
  local service="$1" files="$2" n id state started health
  shift 2
  for ((n = 0; n < 45; n++)); do
    look_at "$service" "$@" || { echo "docker does not say how $service is"; return 0; }
    [ "$state $health" = "running starting" ] || break
    sleep 2
  done
  if [ "$state" != running ] || { [ "$health" != healthy ] && [ "$health" != none ]; }; then
    echo "$service is $state ${health/none/}"
  elif newer_than_start "$started" "$files"; then
    echo "$service is older than its files: run up"
  else
    return 1
  fi
}

metrics_problem() {   # metrics_problem PORT: from this host, which may
  ! curl -q -fsS -m 10 -o /dev/null "http://$METRICS_ADDRESS:$1/metrics" || return 1
  echo "no metrics at $METRICS_ADDRESS:$1"
}

# verify_replica COMPOSE...: nothing of this app may run here.
verify_replica() {
  [ -z "$("$@" ps -q)" ] || fail "this is a replica of $HOST's app, and a container of it runs here: run down"
  replica_says "nothing runs here, as it should"
}
