#!/bin/bash
# theOrg's ticketing on d06 (Vikunja, vikunja-mcp). Usage: ticketing.sh [switch ...]
# e.g. up|down|restart|backup|restore|verify|update|configure|sso-plan|logs. Switches can be combined.
# Loads ~/scripts/docker/common.env. No secret is in any file here: on d06 the workstation resolves
# the three Dex client values from OpenBao at deploy and hands them to this process's environment
# (TICKETING_DEPLOY_DEX_CLIENT_SECRET, TICKETING_MCP_DEX_CLIENT_SECRET,
# TICKETING_SSO_DEX_CLIENT_SECRET; asyla hub, the d06 item). compose hands each to its container as
# an environment variable (docker inspect shows it; Docker stores it in the container config on
# d06's disk): an exception for the operator to accept, not compliance (compose.vault.yml).
# On d06 Vikunja signs people in through Keycloak (asyla #1693; compose.vault.yml, theOrg `serve`):
# verify fails unless /api/v1/info lists the provider keycloak, and warns when its version differs
# from compose.yml's vikunja/vikunja pin (on d06 the binary is ticketing-configure's; the pin governs
# only a replica); sso-plan shows, read-only, both versions and what an up would change.
# Data under /mnt/docker/Ticketing; backup = theOrg's one-shot backup image into
# /mnt/docker/Ticketing/backup, then a mirror of that to /mnt/nas/data1/docker/Ticketing/mirror.
# Start order and commands: theOrg ticketing DEPLOY.md (main 041215a, the #19 merge), "Start order".

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
VAULT_FILE="$SCRIPT_DIR/compose.vault.yml"
SCREEN_APP="ticketing"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
DOCKER_D1="${DOCKER_D1:-/mnt/nas/data1/docker}"
APP_NAME="Ticketing"
APP_ROOT="$DOCKER_DL/Ticketing"
BACKUP_DIR="$DOCKER_D1/Ticketing/mirror"

# The tag of every ticketing image here: `latest`, which theOrg ticketing's publish-images pushes
# from main and rebuilds weekly. The workstation's weekly agent (asyla hub tools/redeploy_apps.py)
# redeploys it (d06/host.toml start: pull up); up alone pulls only missing images, so it never moves
# to a new image by itself. Pin by hand with TICKETING_TAG_OVERRIDE=<a theOrg main sha whose images
# are published>, then `backup update up verify` with it.
TICKETING_TAG="${TICKETING_TAG_OVERRIDE:-latest}"
TICKETING_ROOT="$APP_ROOT"
REGISTRY="gitea.asyla.org"

# The host this folder belongs to. On any other host (test01 as a replica of d06) the stack runs
# in replica mode: compose.yml alone (never compose.vault.yml), vikunja only, nothing that reaches
# or writes the vault; Vikunja there starts with no JWT setting (sessions on a replica are disposable).
SERVING_HOST="d06"
SERVED_NAME="vikunja.asyla.org"

export DOCKER_DL DOCKER_D1 LOCAL_TZ TICKETING_TAG TICKETING_ROOT

is_replica() {
  [ "$(hostname -s)" != "$SERVING_HOST" ]
}

run_compose() {
  if is_replica; then
    docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" "$@"
  else
    docker compose -f "$COMPOSE_FILE" -f "$VAULT_FILE" --project-directory "$SCRIPT_DIR" "$@"
  fi
}

# On d06, up, restart and configure start vault clients: refuse before anything is stopped unless
# all three Dex values are in this process's environment. Checks presence only; never prints them.
# Without the SSO one, vikunja's `serve` (TICKETING_KEYCLOAK_SSO on) exits 1 and restarts in a
# loop: a Vikunja outage, not a fallback to local sign-in.
require_dex() {
  is_replica && return 0
  if [ -z "${TICKETING_DEPLOY_DEX_CLIENT_SECRET:-}" ] || [ -z "${TICKETING_MCP_DEX_CLIENT_SECRET:-}" ] \
      || [ -z "${TICKETING_SSO_DEX_CLIENT_SECRET:-}" ]; then
    echo "[ERROR] the Dex client secrets come from OpenBao at deploy, in this process's environment (asyla hub d06 item): TICKETING_DEPLOY_DEX_CLIENT_SECRET, TICKETING_MCP_DEX_CLIENT_SECRET and TICKETING_SSO_DEX_CLIENT_SECRET, each non-empty; not starting" >&2
    exit 1
  fi
}

ensure_dirs() {
  mkdir -p "$APP_ROOT/db" "$APP_ROOT/mcp-data" "$APP_ROOT/backup" "$APP_ROOT/vector"
}

# Pulls never log in and never write a credential: they run under a throwaway DOCKER_CONFIG whose
# config.json names only the credential helper beside this script (docker-credential-ticketing-env),
# which hands Docker TICKETING_REGISTRY_PULL_TOKEN from this process's environment (the workstation
# sends it at use; build_host.py pull_token_env). `docker compose` is a CLI plugin and Docker also
# looks for plugins in the system directories, not only in $DOCKER_CONFIG/cli-plugins: on the
# hosts (Docker's docker-compose-plugin package, /usr/libexec/docker/cli-plugins) it is still found
# (checked on Debian bookworm, 2026-10-18).
PULL_CONFIG=""
remove_pull_config() { if [ -n "$PULL_CONFIG" ]; then rm -rf "$PULL_CONFIG"; fi; }
trap remove_pull_config EXIT

pull_compose() {
  if [ -z "${TICKETING_REGISTRY_PULL_TOKEN:-}" ]; then
    echo "[ERROR] TICKETING_REGISTRY_PULL_TOKEN is not in this process's environment; the pull token comes from the workstation (build_host.py pulls before restore and apps)" >&2
    return 1
  fi
  if [ -z "$PULL_CONFIG" ]; then
    PULL_CONFIG="$(mktemp -d)" || return
    printf '{"credHelpers":{"%s":"ticketing-env"}}\n' "$REGISTRY" > "$PULL_CONFIG/config.json" || return
  fi
  ( export DOCKER_CONFIG="$PULL_CONFIG" PATH="$SCRIPT_DIR:$PATH"; run_compose "$@" )
}

do_pull() {
  pull_compose --profile ops pull || return
  if vector_wanted; then pull_compose --profile vector pull vector || return; fi
}

vector_wanted() {
  [ -n "${LOKI_ADDRESS:-}" ] && [ -n "${CHRONICLE_VECTOR_ADDRESS:-}" ]
}

# Pulls only images that are missing, so `up` on a running host does not move to a new image by
# itself (that is `update`).
pull_missing() {
  local img imgs missing=false
  # Not a process substitution: its failure would read as "nothing missing" and skip the pull.
  imgs="$(run_compose --profile ops config --images)" \
    || { echo "[ERROR] docker compose config failed; not pulling" >&2; return 1; }
  while read -r img; do
    [ -n "$img" ] || continue
    docker image inspect "$img" >/dev/null 2>&1 || missing=true
  done <<< "$imgs"
  $missing || return 0
  if [ -z "${TICKETING_REGISTRY_PULL_TOKEN:-}" ]; then
    echo "[ERROR] images missing; the pull token comes from the workstation (build_host.py pulls before restore and apps)" >&2
    return 1
  fi
  do_pull
}

do_up() {
  ensure_dirs
  pull_missing || return
  if is_replica; then
    echo "[INFO] Replica of $SERVING_HOST ($(hostname -s)): vikunja only, no JWT setting, no vault"
    run_compose up -d --no-deps vikunja
    return
  fi
  # DEPLOY.md, Start order 1-5. Each configure run is safe to repeat.
  run_compose --profile ops run --rm configure jwt-secret || return
  run_compose up -d vikunja || return
  run_compose --profile ops run --rm configure || return
  run_compose up -d vikunja-mcp || return
  if vector_wanted; then
    run_compose --profile vector up -d vector || return
  else
    echo "[WARN] vector not started (LOKI_ADDRESS and CHRONICLE_VECTOR_ADDRESS unset): chronicle episodes from ticketing are lost" >&2
  fi
}

do_configure() {
  if is_replica; then
    echo "[ERROR] configure writes to the vault; never on a replica" >&2
    return 1
  fi
  run_compose --profile ops run --rm configure
}

# Only the host that serves vikunja.asyla.org backs up to $BACKUP_DIR: a copy that is not the live
# ticketing (d06 before the cutover, a replica) would overwrite the live backup with its own data.
# The rule of d04's gitea.sh.
require_serving_host() {
  local addrs mine a m
  addrs="$(getent ahostsv4 "$SERVED_NAME" 2>/dev/null | awk '{print $1}' | sort -u)" || addrs=""
  if [ -z "$addrs" ]; then
    echo "[ERROR] $SERVED_NAME does not resolve here; not backing up (only the host that serves it backs up to $BACKUP_DIR)" >&2
    exit 1
  fi
  mine="$(hostname -I 2>/dev/null)" || mine=""
  for a in $addrs; do
    for m in $mine; do
      [ "$a" = "$m" ] && return 0
    done
  done
  echo "[ERROR] $SERVED_NAME resolves to ${addrs//$'\n'/ }, not to this host (${mine:-no address}); not backing up: $BACKUP_DIR belongs to the host that serves it" >&2
  exit 1
}

# theOrg's image makes one consistent copy while Vikunja runs (SQLite online backup) and writes
# STATUS last; verify re-checks it, scratch restore included. Only then is it mirrored.
do_backup() {
  ensure_dirs
  pull_missing || return
  run_compose --profile ops run --rm backup backup || return
  run_compose --profile ops run --rm backup verify || return
  case "$(head -1 "$APP_ROOT/backup/STATUS" 2>/dev/null)" in
    OK*) ;;
    *) echo "[ERROR] $APP_ROOT/backup/STATUS is not OK after a passing verify; not mirroring" >&2; return 1 ;;
  esac
  # files/.tmp is Vikunja's (2.8.0+) scratch for in-flight writes, root-only (700), which rsync as
  # docker cannot read, so it is excluded. A copy whose manifest names a file there is not mirrored:
  # theOrg's restore verifies every manifest file, and the mirror would lack it.
  if grep -q '  files/\.tmp/' "$APP_ROOT/backup/manifest.sha256" 2>/dev/null; then
    echo "[ERROR] $APP_ROOT/backup/manifest.sha256 lists a file in files/.tmp (a write in flight); not mirroring" >&2
    return 1
  fi
  do_rsync_mirror_backup "$APP_ROOT/backup" "$BACKUP_DIR" -- --exclude=/.work/ --exclude=/files/.tmp/
}

# Rebuilt host only. Refuses when db/ holds data (build_host.py reads that as "data present").
# The staging copy in backup/ is only ever a copy, so it is overwritten; theOrg's restore runs
# verify first and refuses a copy that fails it.
# A seeded copy (backup/SEED, written last by the asyla hub's seed_ticketing.py: the Mini's data
# put straight into backup/) is restored as it stands, only when its STATUS is OK, and the NAS
# mirror is not read; SEED is removed after a passing restore, and the next backup writes the mirror.
do_restore() {
  if [ -d "$APP_ROOT/db" ] && [ -n "$(ls -A "$APP_ROOT/db" 2>/dev/null)" ]; then
    echo "[ERROR] $APP_ROOT/db is not empty; refusing to restore over it" >&2
    return 1
  fi
  if [ -n "$(run_compose ps -q vikunja 2>/dev/null)" ]; then
    echo "[ERROR] vikunja is running; stop it before a restore" >&2
    return 1
  fi
  ensure_dirs
  if [ -f "$APP_ROOT/backup/SEED" ]; then
    case "$(head -1 "$APP_ROOT/backup/STATUS" 2>/dev/null)" in
      OK*) ;;
      *) echo "[ERROR] seeded copy's STATUS is not OK; not restoring" >&2; return 1 ;;
    esac
    pull_missing || return
    run_compose --profile ops run --rm backup restore || return
    rm -f "$APP_ROOT/backup/SEED"
    echo "[INFO] restored from the seeded copy (SEED); the next backup writes the NAS mirror"
    return 0
  fi
  RESTORE_FORCE=1 do_rsync_mirror_restore "$BACKUP_DIR" "$APP_ROOT/backup" || return
  pull_missing || return
  run_compose --profile ops run --rm backup restore
}

# build_host.py's replica guard: pull what is missing (with the workstation's pull token), then print the
# images of the default services, one per line, on stdout only; each is probed for egress.
do_images() {
  pull_missing >&2 || return
  run_compose config --images
}

do_update() {
  echo "[INFO] Pulling images for tag $TICKETING_TAG (not starting; use up or restart)"
  do_pull
}

TICKETING_VERIFY_WAIT_S="${TICKETING_VERIFY_WAIT_S:-120}"
TICKETING_MCP_WAIT_S="${TICKETING_MCP_WAIT_S:-60}"
LOCAL_VIKUNJA="${TICKETING_LOCAL_VIKUNJA:-http://127.0.0.1:3456}"
PUBLIC_URL="${TICKETING_PUBLIC_URL:-https://vikunja.asyla.org}"

# Prints "METRICS MCP": the status of GET /metrics and of POST /mcp with no bearer (000: no answer).
MCP_PROBE='
import urllib.request, urllib.error
def status(req):
    try:
        return urllib.request.urlopen(req, timeout=10).status
    except urllib.error.HTTPError as e:
        return e.code
    except Exception:
        return "000"
base = "http://127.0.0.1:8766"
ping = urllib.request.Request(base + "/mcp", data=b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}",
                              headers={"Content-Type": "application/json"}, method="POST")
print(status(base + "/metrics"), status(ping))
'

# Reads /api/v1/info's JSON on stdin; prints "ENABLED KEYS": openid_connect's enabled (true|false)
# and its providers' keys, comma-separated ("none" for none), or "unreadable" for anything that is
# not that JSON. The endpoint is public and holds no secret (Vikunja lists name, key, auth_url,
# client_id and scope per provider).
INFO_OIDC='
import json, sys
try:
    oc = (json.load(sys.stdin).get("auth") or {}).get("openid_connect") or {}
    keys = [str(p.get("key")) for p in (oc.get("providers") or []) if isinstance(p, dict)]
except Exception:
    print("unreadable")
    sys.exit(0)
print("true" if oc.get("enabled") is True else "false", ",".join(keys) or "none")
'

# Reads /api/v1/info's JSON on stdin; prints its version without a leading "v" (Vikunja reports
# "v2.8.0"), or "unknown" when there is none or it holds anything but [0-9A-Za-z.+-].
INFO_VERSION='
import json, re, sys
try:
    v = json.load(sys.stdin).get("version")
except Exception:
    v = None
v = v[1:] if isinstance(v, str) and v.startswith("v") else v
print(v if isinstance(v, str) and re.fullmatch(r"[0-9A-Za-z.+-]+", v) else "unknown")
'

# The version compose.yml pins for vikunja/vikunja (its `image: vikunja/vikunja:X.Y.Z@sha256:...`
# line): what a replica runs. On d06 the Vikunja binary is ticketing-configure:$TICKETING_TAG's,
# theOrg's Dockerfile.configure pin, which this pin does not govern. Prints nothing when absent.
pinned_vikunja_version() {
  sed -n -E 's#^[[:space:]]*image:[[:space:]]*vikunja/vikunja:([0-9][0-9A-Za-z.+-]*)@.*#\1#p' "$COMPOSE_FILE" | head -1
}

wait_ready() {
  local deadline
  deadline=$(( $(date +%s) + TICKETING_VERIFY_WAIT_S ))
  until curl -sf -o /dev/null --max-time 5 "$LOCAL_VIKUNJA/api/v1/info"; do
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 2
  done
}

# Sets MCP_CODES to MCP_PROBE's "METRICS MCP" from inside vikunja-mcp ("000 000" when the exec
# fails: the container is not running yet), and MCP_WAITED to the seconds it waited for them.
# A 000 is no answer: right after `up` recreates vikunja-mcp, Uvicorn listens only once its
# startup is complete. 2026-11-08: redeploy_apps.py --app ticketing's verify got 000 for both at
# 14:35:38Z; Uvicorn logged "Application startup complete" at 14:35:39.95Z, then GET /metrics 200.
# So while either answer is 000 it asks again, for up to TICKETING_MCP_WAIT_S (60 s); any other
# answer is returned at once, to be judged as before. MCP_TIMED_OUT=true: still 000 at the deadline.
# MCP_TRIES counts the probes.
probe_mcp() {
  local start now
  start=$(date +%s)
  MCP_TIMED_OUT=false
  MCP_TRIES=0
  while :; do
    MCP_TRIES=$(( MCP_TRIES + 1 ))
    MCP_CODES="$(run_compose exec -T vikunja-mcp python -c "$MCP_PROBE" 2>/dev/null)" || MCP_CODES="000 000"
    now=$(date +%s)
    MCP_WAITED=$(( now - start ))
    case " $MCP_CODES " in *" 000 "*) ;; *) return 0 ;; esac
    if [ "$MCP_WAITED" -ge "$TICKETING_MCP_WAIT_S" ]; then MCP_TIMED_OUT=true; return 0; fi
    sleep 2
  done
}

# DEPLOY.md, Health checks. Local checks are fatal. The public name reaches the Mini until the
# cutover, so it is reported, as d04's gitea.sh does, and fails only when it does not answer.
do_verify() {
  local rc=0 metrics mcp waited="" info="" oidc_on oidc_keys live_v pin_v
  wait_ready || true
  if info="$(curl -sf --max-time 15 "$LOCAL_VIKUNJA/api/v1/info")"; then
    echo "[INFO] vikunja $LOCAL_VIKUNJA/api/v1/info OK"
  else
    echo "[ERROR] vikunja $LOCAL_VIKUNJA/api/v1/info failed" >&2
    info=""
    rc=1
  fi
  if is_replica; then
    echo "[INFO] Replica: vikunja-mcp, Keycloak sign-in and $PUBLIC_URL not checked (not run here / production's name)"
    return "$rc"
  fi
  # On d06 the Vikunja binary is ticketing-configure:$TICKETING_TAG's (theOrg's Dockerfile.configure
  # pin), not compose.yml's vikunja/vikunja pin, which governs only a replica. A difference is worth
  # knowing (the replica and backup tests run another version), not a failure.
  if [ -n "$info" ]; then
    live_v="$(printf '%s' "$info" | python3 -c "$INFO_VERSION" 2>/dev/null)" || live_v=unknown
    pin_v="$(pinned_vikunja_version)"
    if [ "$live_v" = "${pin_v:-}" ]; then
      echo "[INFO] vikunja runs $live_v, the version compose.yml's vikunja/vikunja pin names"
    else
      echo "[WARN] vikunja on d06 runs ${live_v:-unknown} (/api/v1/info; from ticketing-configure:$TICKETING_TAG, theOrg's Dockerfile.configure pin), but compose.yml's vikunja/vikunja pin (a replica's) names ${pin_v:-no version}: they differ" >&2
    fi
  fi
  # People's sign-in (asyla #1693): Keycloak sign-in is off, and /api/v1/info lists no provider
  # keycloak, for either of two causes: `serve` starts Vikunja local-only when its vault read fails
  # (one ERROR line in its log, "Keycloak sign-in is OFF for this start"), or Vikunja dropped the
  # provider because Keycloak discovery failed at its start (Vikunja v2.8.0 providers.go
  # GetAllProviders skips a provider whose getProviderFromMap errors, and the list stays until
  # vikunja restarts). So a missing provider keycloak fails verify.
  if [ -n "$info" ]; then
    read -r oidc_on oidc_keys <<< "$(printf '%s' "$info" | python3 -c "$INFO_OIDC" 2>/dev/null || echo unreadable)"
    case ",${oidc_keys:-}," in
      *,keycloak,*)
        if [ "$oidc_on" = true ]; then
          echo "[INFO] vikunja lists the OpenID provider keycloak (Keycloak sign-in on)"
        else
          echo "[ERROR] vikunja lists the provider keycloak but openid_connect is not enabled" >&2
          rc=1
        fi
        ;;
      *)
        echo "[ERROR] vikunja's /api/v1/info lists no OpenID provider keycloak (openid_connect enabled: ${oidc_on:-?}, providers: ${oidc_keys:-none}): Keycloak sign-in is off. Two causes: (a) serve's vault read failed, so serve started Vikunja local-only and logged 'Keycloak sign-in is OFF for this start' (\`ticketing.sh logs vikunja\`); (b) Keycloak discovery failed when Vikunja started, so Vikunja dropped the provider (v2.8.0 providers.go GetAllProviders skips a provider whose getProviderFromMap errors) and keeps that list until it restarts. Fix: once vault.asyla.org and id.asyla.org answer, restart vikunja with \`ticketing.sh restart\` (down then up, with the Dex values from the workstation); a restart of vikunja is what clears it (asyla #1693)" >&2
        rc=1
        ;;
    esac
  else
    echo "[ERROR] Keycloak sign-in not checked: no /api/v1/info answer" >&2
  fi
  # vikunja-mcp is not published: checked from inside its container, with its own python, on its
  # loopback (127.0.0.1:8766; no name lookup).
  probe_mcp
  read -r metrics mcp <<< "$MCP_CODES"
  if $MCP_TIMED_OUT; then
    waited=" (waited ${MCP_WAITED}s)"
  elif [ "$MCP_TRIES" -gt 1 ]; then
    echo "[INFO] vikunja-mcp answered after ${MCP_WAITED}s, try $MCP_TRIES (starting up)"
  fi
  if [ "${metrics:-}" = "200" ]; then
    echo "[INFO] vikunja-mcp /metrics OK"
  else
    echo "[ERROR] vikunja-mcp /metrics answered ${metrics:-nothing}, not 200$waited" >&2
    rc=1
  fi
  if [ "${mcp:-}" = "401" ]; then
    echo "[INFO] vikunja-mcp refuses a call with no bearer (401)"
  else
    echo "[ERROR] vikunja-mcp /mcp with no bearer answered ${mcp:-nothing}, not 401$waited" >&2
    rc=1
  fi
  if curl -sf -o /dev/null --max-time 20 "$PUBLIC_URL/api/v1/info"; then
    echo "[INFO] $PUBLIC_URL OK"
  else
    echo "[ERROR] $PUBLIC_URL/api/v1/info failed" >&2
    rc=1
  fi
  return "$rc"
}

# Reads `docker compose config --format json` on stdin; prints the vikunja service's target as
# four lines: image, command (compact JSON), TICKETING_KEYCLOAK_SSO, and its environment's NAMES,
# sorted and space-separated. Never a value but the flag's: the config holds
# the Dex values when they are in this environment.
PLAN_TARGET='
import json, sys
svc = json.load(sys.stdin)["services"]["vikunja"]
env = svc.get("environment") or {}
if isinstance(env, list):
    env = dict(e.split("=", 1) if "=" in e else (e, "") for e in env)
flag = str(env.get("TICKETING_KEYCLOAK_SSO", "(unset)"))
if flag not in ("on", "off", "(unset)"):
    flag = "(not on or off)"
print(svc.get("image", ""))
print(json.dumps(svc.get("command"), separators=(",", ":")))
print(flag)
print(" ".join(sorted(env)))
'

# sso-plan: read-only. No secret, no write, nothing started or stopped: the running vikunja's image
# and command (docker inspect of those fields only, never its environment), the target from the
# compose files (the image, command, Keycloak flag and environment NAMES), whether the target image
# is here and its revision, and Keycloak sign-in as /api/v1/info shows it now. Ends with one line:
# what an up would change.
do_sso_plan() {
  local cid run_image="" run_id="" run_entry="" run_command="" run_rev="" target t_image t_cmd t_flag t_names
  local t_id="" t_rev="" info oidc_on="?" oidc_keys="?" change live_v="" pin_v
  if is_replica; then
    echo "[PLAN] replica of $SERVING_HOST ($(hostname -s)): compose.yml alone, no Keycloak sign-in"
  fi
  cid="$(run_compose ps -q vikunja 2>/dev/null | head -1)" || cid=""
  if [ -n "$cid" ]; then
    IFS='|' read -r run_image run_id run_entry run_command <<< \
      "$(docker inspect -f '{{.Config.Image}}|{{.Image}}|{{json .Config.Entrypoint}}|{{json .Config.Cmd}}' "$cid")"
    run_rev="$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$run_id" 2>/dev/null)" || run_rev=""
    echo "[PLAN] running vikunja: image $run_image (revision ${run_rev:-none}); entrypoint $run_entry; command $run_command"
  else
    echo "[PLAN] running vikunja: none (no vikunja container)"
  fi
  target="$(run_compose config --format json | python3 -c "$PLAN_TARGET")" \
    || { echo "[ERROR] docker compose config failed; no plan" >&2; return 1; }
  { IFS= read -r t_image; IFS= read -r t_cmd; IFS= read -r t_flag; IFS= read -r t_names; } <<< "$target"
  echo "[PLAN] target vikunja: image $t_image; command $t_cmd; TICKETING_KEYCLOAK_SSO $t_flag"
  echo "[PLAN] target vikunja environment names: $t_names"
  if t_id="$(docker image inspect -f '{{.Id}}' "$t_image" 2>/dev/null)"; then
    t_rev="$(docker image inspect -f '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$t_image" 2>/dev/null)" || t_rev=""
    echo "[PLAN] target image present here (revision ${t_rev:-none})"
  else
    t_id=""
    echo "[PLAN] target image not here: up pulls it first (with the workstation's pull token)"
  fi
  pin_v="$(pinned_vikunja_version)"
  if info="$(curl -sf --max-time 10 "$LOCAL_VIKUNJA/api/v1/info")"; then
    read -r oidc_on oidc_keys <<< "$(printf '%s' "$info" | python3 -c "$INFO_OIDC" 2>/dev/null || echo unreadable)"
    live_v="$(printf '%s' "$info" | python3 -c "$INFO_VERSION" 2>/dev/null)" || live_v=unknown
    echo "[PLAN] live /api/v1/info: openid_connect enabled ${oidc_on:-?}; providers ${oidc_keys:-none}"
  else
    echo "[PLAN] live /api/v1/info: no answer from $LOCAL_VIKUNJA"
  fi
  echo "[PLAN] vikunja version: live ${live_v:-unknown} (/api/v1/info); compose.yml's vikunja/vikunja pin ${pin_v:-none} (a replica's; on $SERVING_HOST the binary is ticketing-configure's)"
  if [ -z "$cid" ]; then
    change="start vikunja on $t_image with command $t_cmd (Keycloak flag $t_flag)"
  elif [ "$run_image" != "$t_image" ] || [ "$run_command" != "$t_cmd" ]; then
    change="recreate vikunja: $run_image $run_command -> $t_image $t_cmd (Keycloak flag $t_flag)"
  elif [ -z "$t_id" ]; then
    change="pull $t_image, then recreate vikunja on it (same name and command; Keycloak flag $t_flag)"
  elif [ "$t_id" != "$run_id" ]; then
    change="recreate vikunja on the local $t_image, another image than the running one (same name and command; Keycloak flag $t_flag)"
  else
    change="leave vikunja's image and command as they are (an environment change, not compared here, would still recreate it; Keycloak flag $t_flag)"
  fi
  echo "[PLAN] an up would: $change"
}

run_cmd() {
  local cmd="$1"
  case "$cmd" in
    backup)
      require_serving_host
      run_detached_if_interactive backup do_backup
      ;;
    _backup)
      require_serving_host
      do_backup
      ;;
    restore)
      do_restore
      ;;
    update)
      run_detached_if_interactive update do_update
      ;;
    _update)
      do_update
      ;;
    pull)
      do_pull
      ;;
    images)
      do_images
      ;;
    up)
      require_dex
      do_up
      ;;
    configure)
      require_dex
      do_configure
      ;;
    down)
      run_compose --profile vector down
      ;;
    restart)
      require_dex
      run_compose --profile vector down
      do_up
      ;;
    verify)
      do_verify
      ;;
    sso-plan)
      do_sso_plan
      ;;
    *)
      return 1
      ;;
  esac
}

usage() {
  echo "Usage: $0 [switch ...]" >&2
  echo "  Switches can be combined, e.g. update up verify" >&2
  echo "" >&2
  echo "  backup    - theOrg's backup image into $APP_ROOT/backup, verify, then mirror it to $BACKUP_DIR" >&2
  echo "              (screen if interactive); refused unless $SERVED_NAME resolves to this host" >&2
  echo "  restore   - $BACKUP_DIR into an empty $APP_ROOT/db through theOrg's restore (rebuilt host)" >&2
  echo "  update    - Pull the images for TICKETING_TAG (screen if interactive); use up/restart to start" >&2
  echo "  pull      - Pull the images now (inline)" >&2
  echo "  images    - Pull missing images, then list the default services' images (build_host.py's replica guard)" >&2
  echo "  up        - Start in DEPLOY.md's order (pulls missing images first; replica: vikunja only)" >&2
  echo "              on d06 refused unless TICKETING_DEPLOY_DEX_CLIENT_SECRET, TICKETING_MCP_DEX_CLIENT_SECRET and" >&2
  echo "              TICKETING_SSO_DEX_CLIENT_SECRET are in the environment (from OpenBao at deploy; never in a file)" >&2
  echo "  configure - Run theOrg's configure converge alone (d06 only; same environment as up)" >&2
  echo "  down      - Stop and remove the containers" >&2
  echo "  restart   - Down then up (checks the environment first, as up)" >&2
  echo "  verify    - Vikunja on 127.0.0.1:3456 (fatal; waits up to TICKETING_VERIFY_WAIT_S, 120 s, for it)" >&2
  echo "              on d06 also vikunja-mcp from inside its container (/metrics 200, /mcp with no bearer" >&2
  echo "              401; fatal; asks again while there is no answer, up to TICKETING_MCP_WAIT_S, 60 s)" >&2
  echo "              and $PUBLIC_URL; on d06 fails unless /api/v1/info lists the OpenID provider keycloak," >&2
  echo "              and warns when its version differs from compose.yml's vikunja/vikunja pin" >&2
  echo "  sso-plan  - Read-only, no secret: the running vikunja's image and command, the target's (image, command," >&2
  echo "              Keycloak flag, environment names only), the target image's revision, the live" >&2
  echo "              /api/v1/info sign-in state, the live and pinned Vikunja versions, and what an up would change" >&2
  echo "  logs      - Follow logs (optionally for one service)" >&2
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

for cmd in "$@"; do
  if ! run_cmd "$cmd"; then
    usage
    exit 1
  fi
done
