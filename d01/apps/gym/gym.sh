#!/bin/bash
# gym on d01 (README.md). Usage: gym.sh up|down|restart|refresh|update|verify|backup|restore|logs
# Switches can be combined (e.g. backup refresh verify). Loads ~/scripts/docker/common.env.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"

export DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
export DATA1="${DATA1:-/mnt/nas/data1}"
export LOCAL_TZ="${LOCAL_TZ:-America/Chicago}"
export DOCKER_UID="${DOCKER_UID:-1003}" DOCKER_GID="${DOCKER_GID:-1000}"

APP_NAME="gym"
APP_ROOT="${DOCKER_DL}/${APP_NAME}"
# GYM_SITE_DIR=<the site's folder>, shipped with app/server.py from the workstation (README.md).
SETTINGS="$APP_ROOT/site.env"
BACKUP_DIR="${DOCKER_D1:-${DATA1}/docker}/${APP_NAME}/mirror"
NET_NAME="d01_internal"
LAN_HOST="gym.asyla.org"

run_compose() {
  if [ ! -f "$SETTINGS" ] || [ ! -f "$APP_ROOT/app/server.py" ]; then
    echo "[ERROR] $SETTINGS or $APP_ROOT/app/server.py is missing: ship them from the workstation first (README.md)" >&2
    return 1
  fi
  docker compose -p "$APP_NAME" --env-file "$SETTINGS" -f "$SCRIPT_DIR/compose.yml" "$@"
}

do_up() {
  mkdir -p "$APP_ROOT/state"
  # A rebuilt host starts its apps before internal-access, which also makes this network.
  docker network inspect "$NET_NAME" >/dev/null 2>&1 || docker network create "$NET_NAME" >/dev/null
  run_compose up -d
}

do_verify() {
  local i code
  for i in $(seq 1 30); do
    if docker exec "$APP_NAME" python3 -I /app/server.py --health >/dev/null 2>&1; then break; fi
    if [ "$i" -eq 30 ]; then
      echo "[ERROR] /healthz is not 200 after 60 s: is the site's share mounted? ($0 logs)" >&2
      return 1
    fi
    sleep 2
  done
  echo "[INFO] /healthz OK (the site's index.html is readable)"
  docker exec "$APP_NAME" python3 -I -c \
    "import urllib.request as u; u.urlopen('http://127.0.0.1:8080/', timeout=10).read()" \
    || { echo "[ERROR] / does not answer 200" >&2; return 1; }
  docker exec "$APP_NAME" test -w /state \
    || { echo "[ERROR] /state is not writable: nothing can be saved" >&2; return 1; }
  echo "[INFO] / OK, /state writable"
  # Through this host's Caddy, with no DNS lookup: a name asked for before its CNAME exists is
  # cached as missing. A warning only: the proxy is internal-access's.
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 --resolve "$LAN_HOST:443:127.0.0.1" \
    "https://$LAN_HOST/healthz" || true)"
  if [ "$code" = 200 ]; then
    echo "[INFO] https://$LAN_HOST/healthz through caddy-internal-d01 OK"
  else
    echo "[WARN] https://$LAN_HOST/healthz through caddy-internal-d01 -> $code (its internal-access block not deployed yet?)" >&2
  fi
}

run_cmd() {
  case "$1" in
    up) do_up ;;
    down) run_compose down ;;
    # restart also takes a new server.py, which `up` alone does not notice.
    restart) run_compose down; do_up ;;
    refresh) run_compose pull; do_up ;;
    # Pull only: update_all.sh runs it and does not start the app again.
    update) run_compose pull ;;
    verify) do_verify ;;
    backup) do_rsync_mirror_backup "$APP_ROOT" "$BACKUP_DIR" ;;
    # Rebuilt host only: refuses unless APP_ROOT is empty and the mirror's last backup is OK.
    restore) do_rsync_mirror_restore "$BACKUP_DIR" "$APP_ROOT" ;;
    logs) run_compose logs -f ;;
  esac
}

USAGE="up|down|restart|refresh|update|verify|backup|restore|logs"
if [ $# -eq 0 ]; then
  echo "Usage: $0 $USAGE [...]" >&2
  exit 1
fi
for cmd in "$@"; do
  case "|$USAGE|" in
    *"|$cmd|"*) ;;
    *) echo "Unknown: $cmd (want $USAGE)" >&2; exit 1 ;;
  esac
done
# Plain calls (not inside || or if) so set -e stops at the first failure.
for cmd in "$@"; do
  run_cmd "$cmd"
done
