#!/bin/bash
# Homebridge on d01. Usage: homebridge.sh [switch ...] e.g. backup|up|down|logs|refresh|update|restart
# Switches can be combined (e.g. down backup up). Run from anywhere; loads ~/scripts/docker/common.env.
# Homebridge uses host network (mDNS/HomeKit); homebridge-proxy exposes UI to tunnel.
# Backups: one rsync mirror at ${DOCKER_D1}/homebridge/mirror (history: nas01 ZFS snapshots).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
DOCKER_D1="${DOCKER_D1:-/mnt/nas/data1/docker}"

export DOCKER_DL
export DOCKER_D1
export LOCAL_TZ

APP_NAME="homebridge"
APP_ROOT="${DOCKER_DL}/${APP_NAME}"
BACKUP_DIR="${DOCKER_D1}/${APP_NAME}/mirror"

run_compose() {
  docker compose -p "$APP_NAME" -f "$COMPOSE_FILE" --project-directory "$APP_ROOT" "$@"
}

remove_stale_container() {
  docker rm -f homebridge 2>/dev/null || true
  docker rm -f homebridge-proxy 2>/dev/null || true
  docker rm -f cameraui-proxy 2>/dev/null || true
}

# Homebridge runs as root and, since 2.5.1 (hap-nodejs 2.3.1, HAPFileStorage.js), writes the HomeKit
# pairing files in persist/ with mode 0600, so this user's rsync could not read them and every backup
# from 2026-12-01 failed with exit 23 (asyla #2236). Each write replaces the file, so this runs before
# every backup. Only the owner changes: the files stay 0600 and root in the container still reads them.
# Skips the directories the mirror leaves out. -execdir, not a list of full paths: the container
# writes this tree as root, and a directory it swapped for a symlink would lead chown out of it.
# A file Homebridge rewrites between this and rsync's read still fails that night's backup.
own_unreadable_files() {
  find "$APP_ROOT" \
    -type d \( -name logs -o -name .npm -o -name .cache -o -name node_modules \) -prune \
    -o ! -type l ! -readable -prune -execdir sudo -n chown -hR "$(id -u):$(id -g)" -- {} +
}

do_backup() {
  # A failure here is only a warning: the mirror still copies the rest, and rsync's own exit code
  # reports any file it could not read.
  own_unreadable_files || echo "[WARN] could not take over the files this user cannot read" >&2
  # Keep: config.json, persist/ (HomeKit pairings — critical), accessories/.
  # Skip: logs (churn), .npm cache, node_modules within plugins (regenerable).
  do_rsync_mirror_backup \
    "$APP_ROOT" \
    "$BACKUP_DIR" \
    -- \
    --exclude="**/logs/" \
    --exclude="**/.npm/" \
    --exclude="**/.cache/" \
    --exclude="**/node_modules/" \
    --exclude="*.log" \
    --exclude="homebridge.log*"
}

do_update() {
  echo "[INFO] Pulling latest images (not starting app; use up or restart to start)"
  # Pull only. Never remove the container here: update_all.sh runs update and
  # does not start the app again, so removing it here took the app down.
  run_compose pull
}

run_cmd() {
  local cmd="$1"
  case "$cmd" in
    backup)  do_backup ;;
    # Rebuilt host only: refuses unless APP_ROOT is empty and the mirror's last backup is OK.
    restore) do_rsync_mirror_restore "$BACKUP_DIR" "$APP_ROOT" ;;
    update)  do_update ;;
    up)
      echo "[INFO] Creating app dir if needed"
      mkdir -p "${APP_ROOT}"
      docker network create homebridge_net 2>/dev/null || true
      remove_stale_container
      echo "[INFO] Starting Homebridge and proxy"
      run_compose up -d
      ;;
    down)
      run_compose down
      remove_stale_container
      ;;
    logs)
      run_compose logs -f
      ;;
    refresh)
      echo "[INFO] Pulling latest images and starting"
      run_compose pull
      remove_stale_container
      run_compose up -d
      ;;
    restart)
      run_compose down
      remove_stale_container
      mkdir -p "${APP_ROOT}"
      docker network create homebridge_net 2>/dev/null || true
      run_compose up -d
      ;;
    *)
      return 1
      ;;
  esac
}

if [ $# -eq 0 ]; then
  echo "Usage: $0 [switch ...]" >&2
  echo "  Switches can be combined, e.g. down backup up" >&2
  echo "" >&2
  echo "  backup   - rsync mirror of $APP_ROOT to $BACKUP_DIR (history: nas01 ZFS snapshots)" >&2
  echo "  restore  - rebuilt host: $BACKUP_DIR back to an empty $APP_ROOT" >&2
  echo "  update   - Pull latest images (no restart); use up/restart to start" >&2
  echo "  refresh  - Pull latest images + start (inline)" >&2
  echo "  up       - Start containers only" >&2
  echo "  down     - Stop and remove containers" >&2
  echo "  restart  - Down then up" >&2
  echo "  logs     - Follow logs" >&2
  echo "" >&2
  echo "Access: UI via cloudflared or internal proxy at :8581" >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

for cmd in "$@"; do
  case "$cmd" in
    backup|restore|update|up|down|logs|refresh|restart) ;;
    *)
      echo "Usage: $0 backup|restore|up|down|logs|refresh|update|restart [ ... ]" >&2
      exit 1
      ;;
  esac
done

for cmd in "$@"; do
  run_cmd "$cmd"
done
