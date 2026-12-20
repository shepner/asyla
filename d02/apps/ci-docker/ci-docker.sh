#!/bin/bash
# ci-docker on d02: the Docker daemon CI jobs use. Usage: ci-docker.sh [switch ...]
#   up | down | restart | update | refresh | backup | verify | status | prune | logs
# Switches combine (e.g. down up). Loads ~/scripts/docker/common.env. See README.md.
# Data: ${DOCKER_DL}/ci-docker (data/ the store, work/ job checkouts, tmp/ jobs' TMPDIR, run/ the
# socket); nothing on /.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
APP_ROOT="$DOCKER_DL/ci-docker"
SOCKET="$DOCKER_DL/ci-docker/run/docker.sock"
CI_DOCKER_APP_DIR="$SCRIPT_DIR"
CI_DOCKER_SOCKET_GID="$(getent group docker | cut -d: -f3)"
export DOCKER_DL CI_DOCKER_APP_DIR CI_DOCKER_SOCKET_GID

run_compose() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$APP_ROOT" "$@"
}

# The data must not land on the root filesystem (operator, 2026-12-19): refuse unless APP_ROOT's
# filesystem is a different one from /.
check_not_root_fs() {
  mkdir -p "$APP_ROOT/data" "$APP_ROOT/work" "$APP_ROOT/tmp" "$APP_ROOT/run"
  local a r
  a=$(stat -c %d "$APP_ROOT")
  r=$(stat -c %d /)
  if [ "$a" = "$r" ]; then
    echo "[ERROR] $APP_ROOT is on the root filesystem; refusing (mount ${DOCKER_DL} first)" >&2
    return 1
  fi
}

ci() { docker -H "unix://$SOCKET" "$@"; }

wait_ready() {
  local i
  for i in $(seq 1 60); do
    if ci info >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  echo "[ERROR] ci-docker did not answer on $SOCKET within 120 s" >&2
  return 1
}

do_up() {
  [ -n "$CI_DOCKER_SOCKET_GID" ] || { echo "[ERROR] no docker group on this host" >&2; return 1; }
  check_not_root_fs
  run_compose up -d
  wait_ready
}

# Each check prints ok/FAIL; returns 1 if any failed.
do_verify() {
  local fails=0 v
  ok() { echo "ok    $*"; }
  bad() { echo "FAIL  $*"; fails=$((fails + 1)); }

  check_not_root_fs && ok "$APP_ROOT is not on /" || bad "$APP_ROOT is on /"
  if ci info >/dev/null 2>&1; then ok "daemon answers on $SOCKET as $(id -un)"; else bad "daemon does not answer on $SOCKET"; fi
  v=$(docker inspect ci-docker --format '{{range .Mounts}}{{if eq .Destination "/var/lib/docker"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)
  [ "$v" = "$APP_ROOT/data" ] && ok "store is $v" || bad "store is '$v', want $APP_ROOT/data"
  v=$(docker inspect ci-docker --format '{{.HostConfig.NanoCpus}} {{.HostConfig.CpuShares}} {{.HostConfig.Memory}}' 2>/dev/null || true)
  [ "$v" = "8000000000 128 8589934592" ] && ok "limits: 8 CPUs, weight 128, 8 GiB" || bad "limits are '$v'"
  v=$(docker inspect ci-docker --format '{{json .HostConfig.PortBindings}}' 2>/dev/null || true)
  [ "$v" = "{}" ] && ok "no published ports" || bad "published ports: $v"
  if docker exec ci-docker sh -c 'netstat -ltn 2>/dev/null | grep -q ":237[56] "'; then bad "dockerd listens on TCP"; else ok "no TCP listener"; fi
  [ "$(docker inspect ci-docker-gc --format '{{.State.Running}}' 2>/dev/null)" = true ] && ok "gc running" || bad "gc not running"
  # Pulls and runs a container through the daemon, with a registry name lookup from inside.
  if ci run --rm "$(docker inspect ci-docker-gc --format '{{.Config.Image}}')" sh -c 'nslookup gitea.asyla.org >/dev/null' >/dev/null 2>&1; then
    ok "a job container runs and resolves gitea.asyla.org"
  else
    bad "a job container could not run or resolve gitea.asyla.org"
  fi
  # A job's mktemp file (TMPDIR is $APP_ROOT/tmp, ../gitea-runner/jobs.conf) bind-mounted into a
  # container: the daemon must see the same file, not an empty directory.
  local t
  if t=$(TMPDIR="$APP_ROOT/tmp" mktemp -d) && echo ci-docker-tmp-ok > "$t/probe" \
    && [ "$(ci run --rm -v "$t/probe:/probe:ro" "$(docker inspect ci-docker-gc --format '{{.Config.Image}}')" \
      sh -c '[ -f /probe ] && cat /probe' 2>/dev/null)" = ci-docker-tmp-ok ]; then
    ok "a file in $APP_ROOT/tmp bind-mounts into a job container"
  else
    bad "a file in $APP_ROOT/tmp did not bind-mount into a job container as a file"
  fi
  [ -z "${t:-}" ] || rm -rf "$t"
  [ "$fails" -eq 0 ]
}

do_status() {
  run_compose ps
  ci system df 2>/dev/null || echo "[WARN] daemon not answering"
  df -h "$APP_ROOT"
}

run_cmd() {
  case "$1" in
    up)      do_up ;;
    down)    run_compose down ;;
    restart) run_compose down && do_up ;;
    # The images are pinned by digest in compose.yml: update and refresh apply a changed pin.
    update)  run_compose pull && do_up ;;
    refresh) run_compose pull && do_up ;;
    backup)  echo "[INFO] ci-docker has no data to back up (CI images are in the registry; the rest is disposable)" ;;
    verify)  do_verify ;;
    status)  do_status ;;
    prune)   docker exec ci-docker-gc /bin/sh /gc.sh once ;;
    *)       return 1 ;;
  esac
}

if [ $# -eq 0 ]; then
  sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  exec docker compose -f "$COMPOSE_FILE" --project-directory "$APP_ROOT" logs -f
fi

for cmd in "$@"; do
  if ! run_cmd "$cmd"; then
    echo "[ERROR] '$cmd' failed or is unknown" >&2
    exit 1
  fi
done
