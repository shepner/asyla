#!/bin/bash
# Cloudflare Tunnel (cloudflared) for d01.
# Usage: cloudflared.sh [switch ...] e.g. backup|up|down|restart|logs|refresh|update|verify
# Switches can be combined (e.g. down backup up). Run from anywhere.
#
# No secret on disk (asyla #2407): up, restart and refresh take the tunnel token from
# D01_TUNNEL_TOKEN in this process's environment, which the workstation's build_host.py sends over
# SSH stdin ([[app]] start_env in d01/host.toml; OpenBao, through the credentials capability):
#   cd ~/local/asyla && python3 core/tools/credentials.py exec D01_TUNNEL_TOKEN -- \
#     python3 projects/asyla-hosts/scripts/build_host.py d01 build --only apps --app cloudflared --apply
# They refuse without it before anything is stopped, so an unattended start (host-maintenance)
# never recreates the tunnel tokenless; a running container keeps its token across reboots
# (unless-stopped). DATA_DIR/.env is no longer read (until 2026-12-20 it held the token).
# Legacy config-file mode (credentials.json + config.yml in DATA_DIR) needs no token.
# Backups: daily-friendly rsync snapshots with hardlinks, under ${DOCKER_D1}/cloudflared-d01/<stamp>/.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

[ -f "$HOME/scripts/docker/common.env" ] && . "$HOME/scripts/docker/common.env"
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
DOCKER_D1="${DOCKER_D1:-/mnt/nas/data1/docker}"
export DOCKER_DL

DATA_DIR="${DOCKER_DL}/cloudflared"
export DATA_DIR

# Suffix dest with -d01 to avoid collision with the d02 cloudflared backup root.
BACKUP_DIR="${DOCKER_D1}/cloudflared-d01/mirror"

COMPOSE_FILE="docker-compose.yml"

# The token under the name compose and cloudflared read; the start_env name is dropped at once.
if [ -n "${D01_TUNNEL_TOKEN:-}" ]; then
  TUNNEL_TOKEN="$D01_TUNNEL_TOKEN"
  export TUNNEL_TOKEN
fi
unset D01_TUNNEL_TOKEN

# ---------------------------------------------------------------------------
# Migrate any secrets that are still in the script dir to DATA_DIR
# ---------------------------------------------------------------------------
migrate_secrets() {
  mkdir -p "$DATA_DIR"
  local migrated=0
  for f in .env credentials.json config.yml; do
    if [ -f "$SCRIPT_DIR/$f" ] && [ ! -f "$DATA_DIR/$f" ]; then
      echo "[INFO] Migrating $f -> $DATA_DIR/"
      mv "$SCRIPT_DIR/$f" "$DATA_DIR/$f"
      migrated=1
    elif [ -f "$SCRIPT_DIR/$f" ] && [ -f "$DATA_DIR/$f" ]; then
      echo "[WARN] $f exists in both script dir and DATA_DIR; keeping DATA_DIR copy, removing script dir copy"
      rm "$SCRIPT_DIR/$f"
    fi
  done
  [ "$migrated" -eq 0 ] || echo "[INFO] Migration complete."
}

# ---------------------------------------------------------------------------
# Auto-generate config.yml from apps.yml if in config-file mode but config is missing
# ---------------------------------------------------------------------------
ensure_config() {
  if [ -f "$DATA_DIR/credentials.json" ] && [ ! -f "$DATA_DIR/config.yml" ]; then
    echo "[INFO] credentials.json found but config.yml missing; generating from apps.yml..."
    "$SCRIPT_DIR/generate-config.sh"
  fi
}

config_mode() {
  [ -f "$DATA_DIR/config.yml" ] && [ -f "$DATA_DIR/credentials.json" ]
}

# Before any start command, ahead of `down`: token mode needs TUNNEL_TOKEN from the environment.
require_tunnel_token() {
  config_mode && return 0
  case "${TUNNEL_TOKEN:-}" in
    "")
      echo "[ERROR] TUNNEL_TOKEN is not in the environment: start d01's cloudflared from the workstation" \
        "(build_host.py d01 build --only apps --app cloudflared --apply, under the credentials capability" \
        "with D01_TUNNEL_TOKEN); nothing was stopped" >&2
      exit 1 ;;
    *[[:space:]]*)
      echo "[ERROR] TUNNEL_TOKEN holds whitespace; nothing was stopped" >&2
      exit 1 ;;
  esac
}

# A secret line left in DATA_DIR/.env is not read, but it should not be there (asyla #2407).
warn_secret_lines() {
  [ -f "$DATA_DIR/.env" ] || return 0
  if grep -qE '^[[:space:]]*(export[[:space:]]+)?(TUNNEL_TOKEN|CLOUDFLARE_API_TOKEN)=' "$DATA_DIR/.env"; then
    echo "[WARN] $DATA_DIR/.env still holds a TUNNEL_TOKEN or CLOUDFLARE_API_TOKEN line; it is not read: remove it" >&2
  fi
}

compose_mode() {
  if config_mode; then
    echo "-f docker-compose.config.yml"
  fi
}

ensure_networks() {
  docker network create d01_internal 2>/dev/null || true
  docker network create media_net 2>/dev/null || true
  docker network create calibre_net 2>/dev/null || true
  docker network create homebridge_net 2>/dev/null || true
  docker network create duplicati_net 2>/dev/null || true
}

run_compose() {
  local extra
  extra="$(compose_mode)"
  # No --env-file: the token is in the environment only (header).
  # shellcheck disable=SC2086
  docker compose -f "$COMPOSE_FILE" $extra "$@"
}

do_backup() {
  # cloudflared state is tiny (token mode: none; legacy config mode: credentials.json,
  # config.yml): back up the whole DATA_DIR. Nothing churny to exclude.
  do_rsync_mirror_backup "$DATA_DIR" "$BACKUP_DIR"
}

# verify: the container is running and healthy. Its healthcheck is `cloudflared tunnel ready`, and
# /ready is 200 only while the tunnel holds a connection to Cloudflare, so healthy means connected.
# Waits up to VERIFY_WAIT s (start_period 60 s, then 3 checks 30 s apart) for a fresh start. Reads
# only `docker ps`'s Status column: never inspect or the command line, which can carry the token.
VERIFY_WAIT="${CLOUDFLARED_VERIFY_WAIT:-180}"
do_verify() {
  local deadline=$((SECONDS + VERIFY_WAIT)) status
  while :; do
    status="$(docker ps --filter 'name=^cloudflared-d01$' --format '{{.Status}}')"
    case "$status" in
      *"(healthy)"*)
        echo "[OK] cloudflared-d01: $status"
        return 0 ;;
    esac
    if [ "$SECONDS" -ge "$deadline" ]; then
      echo "[FAIL] cloudflared-d01: ${status:-not running} after ${VERIFY_WAIT}s (not healthy: no tunnel connection)" >&2
      return 1
    fi
    sleep 10
  done
}

do_update() {
  echo "[INFO] Pulling latest images (not starting app; use up or restart to start)"
  run_compose pull
}

prepare() {
  migrate_secrets
  warn_secret_lines
  ensure_config
  ensure_networks
  local mode
  if config_mode; then
    mode="config-file ($DATA_DIR/config.yml)"
  else
    mode="token (TUNNEL_TOKEN from the environment: build_host.py start_env D01_TUNNEL_TOKEN)"
  fi
  echo "[INFO] Mode: $mode"
}

run_cmd() {
  local cmd="$1"
  case "$cmd" in
    backup)  do_backup ;;
    # Rebuilt host only: refuses unless DATA_DIR is empty and the mirror's last backup is OK.
    restore) do_rsync_mirror_restore "$BACKUP_DIR" "$DATA_DIR" ;;
    update)  do_update ;;
    up)
      require_tunnel_token
      prepare
      run_compose up -d
      ;;
    down)
      run_compose down
      ;;
    restart)
      require_tunnel_token
      run_compose down
      prepare
      run_compose up -d
      ;;
    refresh)
      require_tunnel_token
      prepare
      run_compose pull
      run_compose up -d
      ;;
    logs)
      run_compose logs -f
      ;;
    verify)
      do_verify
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
  echo "  backup   - rsync mirror of $DATA_DIR to $BACKUP_DIR (history: nas01 ZFS snapshots)" >&2
  echo "  restore  - rebuilt host: $BACKUP_DIR back to an empty $DATA_DIR" >&2
  echo "  update   - Pull latest images (no restart); use up/restart to start" >&2
  echo "  refresh  - Pull latest images + start (inline)" >&2
  echo "  up       - Start containers only" >&2
  echo "  down     - Stop and remove containers" >&2
  echo "  restart  - Down then up" >&2
  echo "  logs     - Follow logs (optionally for one service)" >&2
  echo "  verify   - cloudflared-d01 running and healthy (a tunnel connection), waiting up to ${VERIFY_WAIT}s" >&2
  echo "" >&2
  echo "  up, restart, refresh need D01_TUNNEL_TOKEN in the environment (build_host.py start_env)" >&2
  echo "  DATA_DIR: $DATA_DIR  (token mode: no file; legacy config mode: credentials.json, config.yml)" >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

for cmd in "$@"; do
  case "$cmd" in
    backup|restore|update|up|down|restart|refresh|logs|verify) ;;
    *)
      echo "Usage: $0 backup|restore|up|down|restart|logs|refresh|update|verify [ ... ]" >&2
      exit 1
      ;;
  esac
done

for cmd in "$@"; do
  run_cmd "$cmd"
done
