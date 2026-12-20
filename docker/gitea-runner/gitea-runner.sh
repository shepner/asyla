#!/bin/bash
# Gitea Actions runner on d01-d03 (and any host whose spec gives it labels, such as the test01 build test host): native gitea-runner, systemd, jobs run on the host as `docker`.
# Usage: gitea-runner.sh [switch ...]   Switches combine (e.g. install register up).
# Shared by every host: ~/scripts/<host>/apps/gitea-runner/gitea-runner.sh is a symlink here.
#
#   install   Install or update (idempotent): nodejs if missing, the pinned binary (sha256 checked),
#             /var/lib/gitea-runner/config.yaml with this host's labels, the systemd unit.
#   register  Register instance-wide. Reads the token from stdin (one line); never prints or
#             stores it. Does nothing if already registered.
#   up | down | restart | refresh | update | backup | status | logs
#   config    Print the config.yaml install would write (read-only).
#   Where jobs go (docker daemon, checkouts, cache, TMPDIR): an optional jobs.conf, see JOBS_CONF.
#
# Labels: RUNNER_LABELS below (hub ADR-010, ADR-011), all host mode. Changing them needs only
# install + restart: the daemon takes labels from config.yaml, not from .runner.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"

GITEA_INSTANCE_URL="https://gitea.asyla.org"
RUNNER_VERSION="4.1.0"
# checksums.txt of https://gitea.com/gitea/runner/releases/tag/v4.1.0
RUNNER_SHA256="b781d26b0f82269e73f6fae813a84c8ba5a215ea65cd7949c2fb3db5e0ccc8cf"
RUNNER_URL="https://gitea.com/gitea/runner/releases/download/v$RUNNER_VERSION/gitea-runner-$RUNNER_VERSION-linux-amd64"
BIN="/usr/local/bin/gitea-runner"
DATA_DIR="/var/lib/gitea-runner"
UNIT="gitea-runner.service"
RUN_AS="docker"
RUNNER_NAME="$(hostname -s)"

case "$RUNNER_NAME" in
  d01|d02|d03) RUNNER_LABELS=(asyla "$RUNNER_NAME" docker) ;;
  # Any other host takes the labels its own spec gives it: [runner] labels in
  # ~/scripts/<host>/host.toml. The build test host test01 holds one label no workflow uses
  # (build-test), so it never takes a real job (asyla decisions/host-layout.md). A host with no
  # labels in its spec gets no runner.
  *)
    RUNNER_SPEC="$SCRIPT_DIR/../../$RUNNER_NAME/host.toml"
    RUNNER_LABELS=()
    while IFS= read -r label; do RUNNER_LABELS+=("$label"); done < <(python3 -c '
import re, sys, tomllib
labels = tomllib.load(open(sys.argv[1], "rb")).get("runner", {}).get("labels", [])
if not labels or not isinstance(labels, list) or not all(isinstance(l, str) and re.fullmatch("[a-z0-9][a-z0-9-]*", l) for l in labels):
    sys.exit(1)
print("\n".join(labels))' "$RUNNER_SPEC" 2>/dev/null)
    if [ "${#RUNNER_LABELS[@]}" -eq 0 ]; then
      echo "[ERROR] no usable [runner] labels for $RUNNER_NAME in $RUNNER_SPEC" >&2
      exit 1
    fi
    ;;
esac

labels_csv() {
  local IFS=,
  echo "${RUNNER_LABELS[*]/%/:host}"
}

is_registered() {
  [ -s "$DATA_DIR/.runner" ]
}

# Where this host's jobs go: <host>/apps/gitea-runner/jobs.conf, if there is one (d02: its ci-docker
# daemon, all on /mnt/docker). Found from this script's real folder, so the same in the host's
# ~/scripts tree and in build_host.py's bundle (which sends it). KEY=value lines, read, never sourced:
#   JOBS_DOCKER_HOST     unix:///PATH  DOCKER_HOST for every job, instead of the host's daemon
#   JOBS_WORKDIR_PARENT  /PATH         job checkouts, instead of ~docker/.cache/act
#   JOBS_CACHE_DIR       /PATH         the action cache, instead of ~docker/.cache/actcache
#   JOBS_TMPDIR          /PATH         TMPDIR for every job, instead of /tmp (d02: a folder its CI
#                                      daemon also mounts, so a job's mktemp file can be bind-mounted)
# A key that is set must be valid, or install refuses. Without the file, the runner's defaults.
JOBS_CONF="$SCRIPT_DIR/../../$RUNNER_NAME/apps/gitea-runner/jobs.conf"
JOBS_DOCKER_HOST=""
JOBS_WORKDIR_PARENT=""
JOBS_CACHE_DIR=""
JOBS_TMPDIR=""
if [ -f "$JOBS_CONF" ]; then
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"
    val="${line#*=}"
    case "$key" in
      JOBS_DOCKER_HOST)
        [[ "$val" =~ ^unix:///[A-Za-z0-9/._-]+$ ]] || { echo "[ERROR] $JOBS_CONF: $key must be unix:///PATH" >&2; exit 1; }
        JOBS_DOCKER_HOST="$val" ;;
      JOBS_WORKDIR_PARENT|JOBS_CACHE_DIR|JOBS_TMPDIR)
        [[ "$val" =~ ^/[A-Za-z0-9/._-]+$ ]] || { echo "[ERROR] $JOBS_CONF: $key must be an absolute path" >&2; exit 1; }
        printf -v "$key" '%s' "$val" ;;
      *) echo "[ERROR] $JOBS_CONF: unknown key '$key'" >&2; exit 1 ;;
    esac
  done < "$JOBS_CONF"
fi

render_config() {
  cat "$SCRIPT_DIR/config.yaml"
  echo "  # Rendered by gitea-runner.sh for $RUNNER_NAME."
  echo "  labels:"
  local l
  for l in "${RUNNER_LABELS[@]}"; do echo "    - \"$l:host\""; done
  if [ -n "$JOBS_DOCKER_HOST" ] || [ -n "$JOBS_TMPDIR" ]; then
    echo "  envs:"
    [ -z "$JOBS_DOCKER_HOST" ] || echo "    DOCKER_HOST: \"$JOBS_DOCKER_HOST\""
    [ -z "$JOBS_TMPDIR" ] || echo "    TMPDIR: \"$JOBS_TMPDIR\""
  fi
  if [ -n "$JOBS_CACHE_DIR" ]; then
    echo "cache:"
    echo "  dir: \"$JOBS_CACHE_DIR\""
  fi
  if [ -n "$JOBS_WORKDIR_PARENT" ]; then
    echo "host:"
    echo "  workdir_parent: \"$JOBS_WORKDIR_PARENT\""
  fi
}

install_binary() {
  if [ -x "$BIN" ] && "$BIN" --version 2>/dev/null | grep -q "v$RUNNER_VERSION\$"; then
    return 0
  fi
  local tmp
  tmp=$(mktemp)
  echo "[INFO] Downloading gitea-runner $RUNNER_VERSION"
  curl -fsSL -o "$tmp" "$RUNNER_URL"
  if ! echo "$RUNNER_SHA256  $tmp" | sha256sum -c --quiet -; then
    rm -f "$tmp"
    echo "[ERROR] gitea-runner $RUNNER_VERSION checksum mismatch; not installed" >&2
    return 1
  fi
  sudo install -m 0755 "$tmp" "$BIN"
  rm -f "$tmp"
  echo "[INFO] Installed $("$BIN" --version)"
}

do_install() {
  if ! command -v node >/dev/null 2>&1; then
    # JavaScript actions (actions/checkout) run with the host's node in host mode.
    echo "[INFO] Installing nodejs (Debian package)"
    sudo apt-get update -qq
    sudo apt-get install -y --no-install-recommends nodejs
  fi
  install_binary
  sudo install -d -o "$RUN_AS" -m 0700 "$DATA_DIR"
  local cfg
  cfg=$(mktemp)
  render_config > "$cfg"
  local changed=0
  if ! cmp -s "$cfg" "$DATA_DIR/config.yaml"; then
    install -m 0644 "$cfg" "$DATA_DIR/config.yaml"
    echo "[INFO] Installed $DATA_DIR/config.yaml (labels $(labels_csv))"
    changed=1
  fi
  rm -f "$cfg"
  if ! cmp -s "$SCRIPT_DIR/$UNIT" "/etc/systemd/system/$UNIT"; then
    sudo install -m 0644 "$SCRIPT_DIR/$UNIT" "/etc/systemd/system/$UNIT"
    sudo systemctl daemon-reload
    echo "[INFO] Installed /etc/systemd/system/$UNIT"
    changed=1
  fi
  # A running daemon keeps the config it started with: apply a change now (a running job gets
  # shutdown_timeout to finish). Unchanged files restart nothing.
  if [ "$changed" = 1 ] && systemctl is-active --quiet "$UNIT"; then
    sudo systemctl try-restart "$UNIT"
    echo "[INFO] Restarted $UNIT to apply the change"
  fi
}

do_register() {
  if is_registered; then
    echo "[INFO] $RUNNER_NAME is already registered ($DATA_DIR/.runner); nothing to do"
    return 0
  fi
  [ -x "$BIN" ] && [ -f "$DATA_DIR/config.yaml" ] || { echo "[ERROR] run install first" >&2; return 1; }
  local token=""
  if [ -t 0 ]; then
    read -rsp "Gitea runner registration token: " token; echo
  else
    IFS= read -r token || true
  fi
  if [ -z "$token" ]; then
    echo "[ERROR] No registration token on stdin" >&2
    return 1
  fi
  echo "[INFO] Registering $RUNNER_NAME at $GITEA_INSTANCE_URL with labels $(labels_csv)"
  # The token reaches gitea-runner as an environment variable of this one process: not in argv,
  # not on disk.
  (cd "$DATA_DIR" && GITEA_RUNNER_REGISTRATION_TOKEN="$token" "$BIN" --config "$DATA_DIR/config.yaml" \
    register --no-interactive --instance "$GITEA_INSTANCE_URL" --name "$RUNNER_NAME" --labels "$(labels_csv)")
  token=""
  if ! is_registered; then
    echo "[ERROR] Registration did not write $DATA_DIR/.runner" >&2
    return 1
  fi
  chmod 600 "$DATA_DIR/.runner"
  echo "[INFO] Registered $RUNNER_NAME"
}

do_up() {
  if ! is_registered; then
    echo "[ERROR] $RUNNER_NAME is not registered; run: $0 register (token on stdin)" >&2
    return 1
  fi
  sudo systemctl enable --now "$UNIT"
}

do_status() {
  echo "host:       $RUNNER_NAME"
  echo "binary:     $("$BIN" --version 2>/dev/null || echo absent)"
  echo "node:       $(node --version 2>/dev/null || echo absent)"
  echo "registered: $(is_registered && echo yes || echo no)"
  echo "labels:     $(labels_csv)"
  echo "jobs:       docker ${JOBS_DOCKER_HOST:-host daemon}; workdir ${JOBS_WORKDIR_PARENT:-default}; cache ${JOBS_CACHE_DIR:-default}; tmp ${JOBS_TMPDIR:-default}"
  echo "service:    $(systemctl is-active "$UNIT" 2>/dev/null || true) ($(systemctl is-enabled "$UNIT" 2>/dev/null || echo not-installed))"
}

run_cmd() {
  case "$1" in
    install)  do_install ;;
    register) do_register ;;
    up)       do_up ;;
    down)     sudo systemctl disable --now "$UNIT" ;;
    restart)  sudo systemctl restart "$UNIT" ;;
    update)   do_install ;;
    refresh)  do_install && sudo systemctl try-restart "$UNIT" ;;
    backup)
      # Nothing worth keeping: everything but .runner comes from the repo, and a lost .runner is
      # replaced by registering again (then delete the stale runner in Gitea).
      echo "[INFO] gitea-runner has no data to back up"
      ;;
    status)   do_status ;;
    config)   render_config ;;
    *)        return 1 ;;
  esac
}

if [ $# -eq 0 ]; then
  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  exec journalctl -u "$UNIT" -f
fi

for cmd in "$@"; do
  if ! run_cmd "$cmd"; then
    echo "[ERROR] '$cmd' failed or is unknown" >&2
    exit 1
  fi
done
