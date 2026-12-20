#!/usr/bin/env bash
# Deploy d01: pull latest scripts, deploy internal-access, and restart all services.
# Run from your workstation (not on d01). Requires ssh access to docker@d01.
#
# Usage: ./deploy.sh [host]
#   host  - SSH target (default: d01)
#
# What it does:
#   1. Runs update_scripts.sh on d01 to pull latest repo changes. d01 stores no GitLab credential:
#      run this through the credentials capability so the deploy token reaches the updater on stdin
#      (from ~/local/asyla: python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER
#      ASYLA_HOSTS_DEPLOY_TOKEN D01_TUNNEL_TOKEN -- projects/asyla-hosts/d01/deploy.sh). Without the
#      first two this step is skipped with a warning and the installed scripts are used.
#   2. Deploys the internal Caddy from the internal-access repo (scripts/deploy-host.sh d01)
#   3. Restarts cloudflared, internal-access, and media stack. cloudflared keeps no secret on d01
#      (asyla #2407): its restart takes D01_TUNNEL_TOKEN on the ssh stdin, as build_host.py's
#      start_env sends it (never in a command line or a log). Without D01_TUNNEL_TOKEN the
#      cloudflared restart is skipped with a [WARN] (the running tunnel is left as it is) and the
#      other restarts go on.
#
# Secrets this script never touches (no workstation copies):
#   /mnt/docker/internal-proxy/.env    CF_API_TOKEN, BREEDING_PROGRAM_LAN_SECRET
# To rotate it, edit the file on d01, then restart that app:
#   ~/scripts/d01/apps/internal-access/internal-access.sh restart
# cloudflared's tunnel token and d01's Cloudflare API key are in OpenBao (D01_TUNNEL_TOKEN,
# D01_CF_API_TOKEN), read at use. To rotate, store the new value there, then redeploy cloudflared:
#   cd ~/local/asyla && python3 core/tools/credentials.py exec D01_TUNNEL_TOKEN -- \
#     python3 projects/asyla-hosts/scripts/build_host.py d01 build --only apps --app cloudflared --apply
#
# The internal Caddy (caddy-internal-d01) lives in asyla/projects/internal-access, not in this repo
# (cut over 2026-09-28). Override its checkout with INTERNAL_ACCESS_REPO.

set -euo pipefail

HOST="${1:-d01}"
INTERNAL_ACCESS_REPO="${INTERNAL_ACCESS_REPO:-$HOME/local/asyla/projects/internal-access}"

log() { echo "[deploy] $*"; }

# The tunnel token goes on to cloudflared's restart only: kept in an unexported shell variable, so
# update_scripts.sh's ssh and internal-access's deploy never inherit it. Checked before any step.
tunnel_token="${D01_TUNNEL_TOKEN:-}"
unset D01_TUNNEL_TOKEN
case "$tunnel_token" in
  *$'\n'*|*$'\r'*)
    echo "[ERROR] D01_TUNNEL_TOKEN holds a line break; not sent, nothing deployed" >&2
    exit 1 ;;
esac
# cloudflared.sh's start commands read it from stdin, as build_host.py's env_command does.
CLOUDFLARED_RESTART="bash -c 'IFS= read -r D01_TUNNEL_TOKEN && export D01_TUNNEL_TOKEN && ~/scripts/d01/apps/cloudflared/cloudflared.sh restart'"
CLOUDFLARED_REDEPLOY="cd ~/local/asyla && python3 core/tools/credentials.py exec D01_TUNNEL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d01 build --only apps --app cloudflared --apply"

log "=== Deploying to $HOST ==="

# ---------------------------------------------------------------------------
# Pull latest scripts from repo
# ---------------------------------------------------------------------------
if [ -n "${ASYLA_HOSTS_DEPLOY_USER:-}" ] && [ -n "${ASYLA_HOSTS_DEPLOY_TOKEN:-}" ]; then
  log "Running update_scripts.sh on $HOST (the deploy token on its stdin)..."
  # printf is a bash builtin: the token is in no process's argv, only on the ssh stdin.
  printf 'username=%s\npassword=%s\n' "$ASYLA_HOSTS_DEPLOY_USER" "$ASYLA_HOSTS_DEPLOY_TOKEN" | ssh "$HOST" "~/update_scripts.sh"
else
  log "WARN: no ASYLA_HOSTS_DEPLOY_USER/ASYLA_HOSTS_DEPLOY_TOKEN: scripts on $HOST not updated (run through credentials exec)"
fi

log "Deploying internal-access from $INTERNAL_ACCESS_REPO..."
"$INTERNAL_ACCESS_REPO/scripts/deploy-host.sh" d01

# ---------------------------------------------------------------------------
# Restart services
# ---------------------------------------------------------------------------
if [ -n "$tunnel_token" ]; then
  log "Restarting cloudflared (the tunnel token on its stdin)..."
  # printf is a bash builtin: the token is in no process's argv, only on the ssh stdin.
  printf '%s\n' "$tunnel_token" | ssh "$HOST" "$CLOUDFLARED_RESTART"
else
  echo "[WARN] D01_TUNNEL_TOKEN is not set, so cloudflared was not restarted (left running as it is); redeploy it with:" >&2
  echo "[WARN]   $CLOUDFLARED_REDEPLOY" >&2
fi

log "Restarting internal-access..."
ssh "$HOST" "~/scripts/d01/apps/internal-access/internal-access.sh restart verify"

log "Restarting media stack..."
ssh "$HOST" "~/scripts/d01/apps/media/media.sh restart"

log "=== Deploy complete ==="
