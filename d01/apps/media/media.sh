#!/bin/bash
# Media stack on d01: Sonarr, Radarr, Seerr, Jackett, Transmission, where-to-stream,
# radarr-reconcile.
# Usage: media.sh [switch ...] e.g. backup|up|down|logs|refresh|update|restart
#        media.sh reconcile [--apply]   one radarr-reconcile pass now (dry run unless --apply)
#        media.sh migrate-seerr [--apply]   one-time move from Overseerr (dry run unless --apply)
# Switches can be combined (e.g. down backup up). Run from anywhere; loads ~/scripts/docker/common.env.
# Backups: per-service rsync snapshots with hardlinks, under ${DOCKER_D1}/media-<service>/<stamp>/.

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
DATA1="${DATA1:-/mnt/nas/data1}"

APP_NAME="media"
APP_ROOT="$DOCKER_DL"

export DOCKER_DL
export DOCKER_D1
# compose.yml mounts radarr_reconcile.py from this directory into radarr-reconcile.
export MEDIA_SCRIPT_DIR="$SCRIPT_DIR"
export DATA1
export LOCAL_TZ

# Services in the media stack and the per-service config subdir under DOCKER_DL.
# where-to-stream is not here: it has no config to back up (its source is shipped by
# push-where-to-stream.sh, its /data is a rebuildable cache), and restore would refuse its empty dir.
MEDIA_SERVICES=(sonarr radarr seerr jackett transmission)

# Directories that need to exist for `up`/`refresh`/`restart`. seerr/config/db is where-to-stream's
# read-only mount of Seerr's database dir; made here so docker does not create it as root.
MEDIA_UP_DIRS=(
  sonarr/config radarr/config seerr/config jackett/config jackett/downloads
  transmission/config transmission/watch
  seerr/config/db where-to-stream/src where-to-stream/data
)

# Transmission's downloads live on the NAS (DOCKER_D1), not the local SSD: a large batch of torrents
# filled /mnt/docker (63G, shared by every app on d01) on 2026-12-05. Sonarr and Radarr mount the same
# complete/ dir. Transient data: do_backup copies config dirs only.
MEDIA_NAS_DIRS=(
  transmission/downloads transmission/downloads/complete transmission/downloads/incomplete
)

# Overseerr's config dir (kept as it was at the move, for rollback) and Seerr's, which starts as a copy.
OVERSEERR_CONFIG="${DOCKER_DL}/overseerr/config"
SEERR_CONFIG="${DOCKER_DL}/seerr/config"

run_compose() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$APP_ROOT" "$@"
}

ensure_dirs() {
  local dir
  for dir in "${MEDIA_UP_DIRS[@]}"; do
    mkdir -p "${DOCKER_DL}/${dir}"
  done
  if ! mountpoint -q "$DOCKER_D1"; then
    echo "[ERROR] $DOCKER_D1 is not mounted; Transmission's downloads would land on the root disk" >&2
    return 1
  fi
  for dir in "${MEDIA_NAS_DIRS[@]}"; do
    mkdir -p "${DOCKER_D1}/${dir}"
  done
  # where-to-stream runs as the docker user with no root entrypoint to fix ownership (unlike the
  # linuxserver images), so its writable /data must belong to that user when root made the dir.
  if [ "$(id -u)" -eq 0 ]; then
    chown "${DOCKER_UID:-1003}:${DOCKER_GID:-1000}" "${DOCKER_DL}/where-to-stream/data"
  fi
}

# Seerr started on an empty config dir sets itself up as a new, empty instance. While Overseerr's
# database is here and Seerr has none, the move has not been made: refuse to start the stack.
require_seerr_migrated() {
  if [ -f "$OVERSEERR_CONFIG/db/db.sqlite3" ] && [ ! -f "$SEERR_CONFIG/db/db.sqlite3" ]; then
    echo "[ERROR] media: Seerr has no database yet but Overseerr's is in $OVERSEERR_CONFIG;" \
      "run '$0 migrate-seerr' (dry run, then --apply) before starting the stack" >&2
    return 1
  fi
}

# Integrity and row counts of an Overseerr/Seerr database, read from a copy of db.sqlite3 and its
# -wal in a temp dir, so the dir itself is never written (opening a WAL database writes its -shm).
# Prints counts only: the user table also holds passwords and Plex tokens.
db_summary() {
  local db_dir="$1" tmp rc=0
  tmp=$(mktemp -d)
  cp -p "$db_dir/db.sqlite3" "$tmp/"
  if [ -f "$db_dir/db.sqlite3-wal" ]; then cp -p "$db_dir/db.sqlite3-wal" "$tmp/"; fi
  python3 - "$tmp/db.sqlite3" <<'PY' || rc=$?
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
check = db.execute("pragma integrity_check").fetchone()[0]
counts = ", ".join(f"{t} {db.execute(f'select count(*) from {t}').fetchone()[0]}"
                   for t in ("user", "media", "media_request"))
print(f"integrity {check}; {counts}")
sys.exit(0 if check == "ok" else 1)
PY
  rm -rf "$tmp"
  return $rc
}

# One-time move from Overseerr to Seerr (https://docs.seerr.dev/migration-guide/: Seerr migrates a
# config dir on its first start, so back it up first). Seerr gets a copy: Overseerr's own dir is
# left exactly as it was, for rollback. Steps: stop Overseerr; mirror its config to the backup
# (media-overseerr/mirror) and check it; copy it to seerr/config (without Overseerr's logs and the
# linuxserver image's .cache/.yarn); remove the stopped overseerr container (host-maintenance counts
# a stopped container in the project as unhealthy; its image stays); start Seerr and where-to-stream.
# Dry unless --apply. A re-run once Seerr has a database does nothing.
do_migrate_seerr() {
  local apply="${1:-}" state summary
  case "$apply" in
    ""|--apply) ;;
    *) echo "[ERROR] migrate-seerr takes only --apply, not '$apply'" >&2; return 1 ;;
  esac
  if [ -f "$SEERR_CONFIG/db/db.sqlite3" ]; then
    echo "[INFO] Seerr already has a database ($SEERR_CONFIG/db/db.sqlite3); nothing to do"
    return 0
  fi
  if [ ! -f "$OVERSEERR_CONFIG/db/db.sqlite3" ]; then
    echo "[ERROR] migrate-seerr: no Overseerr database at $OVERSEERR_CONFIG/db/db.sqlite3" >&2
    return 1
  fi
  if [ -d "$SEERR_CONFIG" ] && [ -n "$(find "$SEERR_CONFIG" -type f -print -quit)" ]; then
    echo "[ERROR] migrate-seerr: $SEERR_CONFIG holds files but no database; look at it by hand" >&2
    return 1
  fi
  state=$(docker inspect -f '{{.State.Status}}' overseerr 2>/dev/null || echo "absent")
  echo "[INFO] overseerr container: $state"
  summary=$(db_summary "$OVERSEERR_CONFIG/db") || {
    echo "[ERROR] migrate-seerr: Overseerr's database failed its check: $summary" >&2
    return 1
  }
  echo "[INFO] Overseerr database now: $summary"
  if [ "$apply" != "--apply" ]; then
    echo "[DRY] would stop overseerr, mirror $OVERSEERR_CONFIG to ${DOCKER_D1}/media-overseerr/mirror and check it,"
    echo "[DRY] copy it to $SEERR_CONFIG, remove the overseerr container (image and config kept), start seerr"
    echo "[DRY] run again with --apply to do it"
    return 0
  fi
  if [ "$state" = "running" ] || [ "$state" = "restarting" ]; then
    docker stop -t 60 overseerr
  fi
  # From here a failure leaves Overseerr stopped and Seerr not started; nothing else has changed.
  local undo="Overseerr is stopped and unchanged: 'docker start overseerr' brings it back"
  echo "[INFO] === overseerr backup ==="
  do_rsync_mirror_backup "$OVERSEERR_CONFIG" "${DOCKER_D1}/media-overseerr/mirror" -- \
    --exclude="logs/" --exclude="cache/" --exclude="*.bak" \
    || { echo "[ERROR] migrate-seerr: backup failed. $undo" >&2; return 1; }
  summary=$(db_summary "${DOCKER_D1}/media-overseerr/mirror/db") \
    || { echo "[ERROR] migrate-seerr: backup check failed ($summary). $undo" >&2; return 1; }
  echo "[INFO] backup: $summary"
  mkdir -p "$SEERR_CONFIG"
  rsync -a --exclude=/logs/ --exclude=/.cache/ --exclude=/.yarn/ "$OVERSEERR_CONFIG/" "$SEERR_CONFIG/" \
    || { echo "[ERROR] migrate-seerr: copy failed; remove $SEERR_CONFIG by hand. $undo" >&2; return 1; }
  summary=$(db_summary "$SEERR_CONFIG/db") \
    || { echo "[ERROR] migrate-seerr: copy check failed ($summary); remove $SEERR_CONFIG by hand. $undo" >&2; return 1; }
  echo "[INFO] copy: $summary"
  if [ "$state" != "absent" ]; then
    docker rm overseerr
  fi
  ensure_dirs
  run_compose up -d seerr where-to-stream
  echo "[OK] Seerr started on the copy; watch its log for the migration: $0 logs seerr"
}

do_backup() {
  # One mirror per service at DOCKER_D1/media-<service>/mirror.
  # We back up the service's `config` dir only — the actual media library lives
  # on NFS already, downloads are transient and don't need backup.
  local rc=0
  local service src dest
  for service in "${MEDIA_SERVICES[@]}"; do
    src="${DOCKER_DL}/${service}/config"
    dest="${DOCKER_D1}/media-${service}/mirror"
    if [ ! -d "$src" ]; then
      echo "[INFO] Skipping $service (no config dir: $src)"
      continue
    fi
    echo "[INFO] === $service ==="
    do_rsync_mirror_backup \
      "$src" \
      "$dest" \
      -- \
      --exclude="logs/" \
      --exclude="Logs/" \
      --exclude="MediaCover/" \
      --exclude="cache/" \
      --exclude="Cache/" \
      --exclude="*.bak" \
      || rc=$?
  done
  return $rc
}

# Rebuilt host only: each service's mirror back to its empty config dir (do_rsync_mirror_restore
# refuses a dir that holds data, or a backup that is not OK). All or nothing: when every config dir
# holds data it is a re-run, and the refusal is the library's own (the build skips it); when only some
# do, an earlier restore stopped part way, and that is an error for a person to look at, never a skip.
do_restore() {
  local service dest with_data="" empty=""
  for service in "${MEDIA_SERVICES[@]}"; do
    dest="${DOCKER_DL}/${service}/config"
    if [ -d "$dest" ] && [ -n "$(ls -A "$dest" 2>/dev/null)" ]; then
      with_data="$with_data $service"
    else
      empty="$empty $service"
    fi
  done
  if [ -n "$with_data" ] && [ -n "$empty" ]; then
    echo "[ERROR] media: config dirs hold data for${with_data} but not for${empty} (a restore stopped part way?); restore those by hand" >&2
    return 1
  fi
  for service in "${MEDIA_SERVICES[@]}"; do
    echo "[INFO] === $service ==="
    do_rsync_mirror_restore "${DOCKER_D1}/media-${service}/mirror" "${DOCKER_DL}/${service}/config" || return $?
  done
}

# Forgotten login (Servarr FAQ "Help I have locked myself out"): stop the service, delete the
# AuthenticationMethod line from its config.xml, start it; the UI then asks for a new login. Dry unless
# --apply. The copy kept beside it is named *.bak so the backup mirror leaves it out (it holds the API key).
do_reset_auth() {
  local service="$1" apply="$2" cfg count stamp
  case "$service" in
    sonarr|radarr) ;;
    *) echo "[ERROR] reset-auth takes sonarr or radarr, not '$service'" >&2; return 1 ;;
  esac
  cfg="${DOCKER_DL}/${service}/config/config.xml"
  if [ ! -f "$cfg" ]; then
    echo "[ERROR] reset-auth: no $cfg" >&2
    return 1
  fi
  count=$(grep -c '<AuthenticationMethod>' "$cfg" || true)
  echo "[INFO] $service: $count AuthenticationMethod line(s) in $cfg"
  if [ "$count" -eq 0 ]; then
    echo "[INFO] $service: nothing to delete; open its page to set a login"
    return 0
  fi
  if [ "$apply" != "--apply" ]; then
    echo "[DRY] would stop $service, copy config.xml to config.xml.<stamp>.bak, delete the line(s), start $service"
    echo "[DRY] run again with --apply to do it"
    return 0
  fi
  stamp=$(date +%Y%m%d-%H%M%S)
  run_compose stop "$service"
  cp -p "$cfg" "$cfg.$stamp.bak"
  if ! sed -i '/<AuthenticationMethod>/d' "$cfg"; then
    cp -p "$cfg.$stamp.bak" "$cfg"
    run_compose start "$service"
    echo "[ERROR] reset-auth: could not edit $cfg; put the copy back and started $service" >&2
    return 1
  fi
  run_compose start "$service"
  count=$(grep -c '<AuthenticationMethod>' "$cfg" || true)
  if [ "$count" -ne 0 ]; then
    echo "[ERROR] reset-auth: $count AuthenticationMethod line(s) still in $cfg" >&2
    return 1
  fi
  echo "[OK] $service: login removed (copy at $cfg.$stamp.bak); open its page and set a new login"
}

# One radarr-reconcile pass in a throwaway container, whatever RECONCILE_APPLY the service has:
# a dry run unless --apply. The output is the pass's log (no credential is ever printed).
do_reconcile() {
  local apply="${1:-}"
  case "$apply" in
    ""|--apply) ;;
    *) echo "[ERROR] reconcile takes only --apply, not '$apply'" >&2; return 1 ;;
  esac
  if [ "$apply" = "--apply" ]; then
    run_compose run --rm --no-deps -e RECONCILE_APPLY=1 radarr-reconcile \
      python3 /app/radarr_reconcile.py --once --apply
  else
    run_compose run --rm --no-deps -e RECONCILE_APPLY=0 radarr-reconcile \
      python3 /app/radarr_reconcile.py --once
  fi
}

do_update() {
  echo "[INFO] Pulling latest images (not starting app; use up or restart to start)"
  run_compose pull
}

run_cmd() {
  local cmd="$1"
  case "$cmd" in
    backup)  do_backup ;;
    restore) do_restore ;;
    update)  do_update ;;
    up)
      require_seerr_migrated
      echo "[INFO] Creating app dirs if needed"
      ensure_dirs
      echo "[INFO] Starting media stack"
      run_compose up -d
      ;;
    down)
      run_compose down
      ;;
    logs)
      run_compose logs -f
      ;;
    refresh)
      echo "[INFO] Pulling latest images and starting"
      require_seerr_migrated
      ensure_dirs
      run_compose pull
      run_compose up -d
      ;;
    restart)
      require_seerr_migrated
      run_compose down
      ensure_dirs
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
  echo "  backup   - Per-service rsync mirrors of config dirs at \$DOCKER_D1/media-<service>/mirror" >&2
  echo "             (history: nas01 ZFS snapshots)" >&2
  echo "  restore  - rebuilt host: each media-<service>/mirror back to an empty <service>/config" >&2
  echo "  update   - Pull latest images (no restart); use up/restart to start" >&2
  echo "  refresh  - Pull latest images + start (inline)" >&2
  echo "  up       - Start containers only" >&2
  echo "  down     - Stop and remove containers" >&2
  echo "  restart  - Down then up" >&2
  echo "  logs     - Follow logs (optionally for one service)" >&2
  echo "  reset-auth sonarr|radarr [--apply] - forgotten login: delete it so the UI asks for a new one" >&2
  echo "  reconcile [--apply] - one radarr-reconcile pass now (dry run unless --apply)" >&2
  echo "  migrate-seerr [--apply] - one-time move from Overseerr to Seerr (dry run unless --apply)" >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

if [ "$1" = "reset-auth" ]; then
  do_reset_auth "${2:-}" "${3:-}"
  exit 0
fi

if [ "$1" = "migrate-seerr" ]; then
  do_migrate_seerr "${2:-}"
  exit $?
fi

if [ "$1" = "reconcile" ]; then
  do_reconcile "${2:-}"
  exit $?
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
