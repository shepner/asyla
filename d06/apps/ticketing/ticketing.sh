#!/bin/bash
# theOrg's ticketing on d06 (Vikunja, vikunja-mcp). Usage: ticketing.sh [switch ...]
# e.g. up|down|restart|backup|restore|verify|update|configure|sso-plan|operator-status|logs. Switches
# can be combined.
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
# operator-disable and operator-enable retire, or bring back, the operator's local Vikunja account
# `shepner` (asyla #1693; theOrg ticketing DEPLOY.md "Retiring the operator's local account", step 2);
# operator-status is their read-only check. operator-delete (step 3) deletes that account for good,
# with the empty projects it owns: undone only by a restore, which loses every ticket change since
# the backup (README.md). It passes `--confirm` to Vikunja, so nothing is typed on the host: the
# operator's approval of the exact command takes the place of the typed confirmation.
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

# theOrg's `configure accounts` alone (ticketing DEPLOY.md, Accounts): creates the accounts identity-
# platform asks for whose stored password does not sign in; no other converge step, no service
# started or restarted. The deploy role's Dex client secret comes as one line on stdin
# (scripts/app_switch.sh) and goes to the container on its stdin, never its configuration:
# ACCOUNTS_RUN puts it in its own process's environment, where vault_kv.py reads it.
ACCOUNTS_RUN='import os, runpy, sys
value = sys.stdin.readline().strip()
if not value:
    sys.exit("configure-accounts: no value on stdin")
os.environ["VAULT_DEX_CLIENT_SECRET"] = value
sys.path.insert(0, "/app/scripts")
sys.argv = ["/app/scripts/ticketing_configure.py", "accounts"]
runpy.run_path(sys.argv[0], run_name="__main__")'

do_configure_accounts() {
  local dex="" rc=0
  if is_replica; then
    echo "[ERROR] configure-accounts reads the vault and writes accounts; never on a replica" >&2
    return 1
  fi
  # An inherited value would be interpolated into the container's configuration.
  unset -v TICKETING_DEPLOY_DEX_CLIENT_SECRET TICKETING_MCP_DEX_CLIENT_SECRET TICKETING_SSO_DEX_CLIENT_SECRET
  IFS= builtin read -r dex || true
  if [ -z "$dex" ]; then
    echo "[ERROR] configure-accounts: no TICKETING_DEPLOY_DEX_CLIENT_SECRET value on stdin; nothing changed" >&2
    return 1
  fi
  builtin printf '%s\n' "$dex" \
    | run_compose --profile ops run --rm --no-deps -T --entrypoint python configure -c "$ACCOUNTS_RUN" || rc=$?
  unset -v dex
  return "$rc"
}

# Only the host that serves vikunja.asyla.org backs up to $BACKUP_DIR: a copy that is not the live
# ticketing (d06 before the cutover, a replica) would overwrite the live backup with its own data.
# The rule of d04's gitea.sh. operator-disable and operator-enable use it too, with their own words:
# require_serving_host [WHAT WHY] ("not backing up", "only the host that serves it backs up to ...").
require_serving_host() {
  local addrs mine a m
  local what="${1:-not backing up}" why="${2:-only the host that serves it backs up to $BACKUP_DIR}"
  addrs="$(getent ahostsv4 "$SERVED_NAME" 2>/dev/null | awk '{print $1}' | sort -u)" || addrs=""
  if [ -z "$addrs" ]; then
    echo "[ERROR] $SERVED_NAME does not resolve here; $what ($why)" >&2
    exit 1
  fi
  mine="$(hostname -I 2>/dev/null)" || mine=""
  for a in $addrs; do
    for m in $mine; do
      [ "$a" = "$m" ] && return 0
    done
  done
  echo "[ERROR] $SERVED_NAME resolves to ${addrs//$'\n'/ }, not to this host (${mine:-no address}); $what: $why" >&2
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

# The operator's local Vikunja account (asyla #1693): theOrg ticketing DEPLOY.md "Retiring the
# operator's local account", step 2, at theOrg main 90170c5. The operator signs in through Keycloak
# as another user; this local account (made by theOrg's alerts step before Keycloak) is unused. One
# name and one id, never an argument: read on d06 2026-12-07, user id 27, issuer `local`, status 0.
OPERATOR_LOCAL_USER="shepner"
OPERATOR_LOCAL_ID="27"
# The Vikunja binary in ticketing-configure (theOrg Dockerfile.configure: COPY --from the pinned
# vikunja/vikunja image to /app/vikunja/vikunja), the image d06's vikunja runs. Run as
# `docker compose exec` in the running container, it has that container's environment, so the same
# database (VIKUNJA_DATABASE_PATH /db/vikunja.db) and files path. The working directory is the one
# `serve` gives `vikunja web` (its os.chdir to the binary's directory): Vikunja v2.8.0 takes the
# working directory as its default service.rootpath (pkg/config/config.go getRootpathLocation).
VIKUNJA_CLI="/app/vikunja/vikunja"
VIKUNJA_CLI_DIR="/app/vikunja"

# Runs with the container's python on Vikunja's SQLite database, which it never opens for writing
# and never opens live beside a WAL (argv: the username; for the tests, a database path, default
# /db/vikunja.db, a copy directory, default /dev/shm, and a mount table, default /proc/self/mounts).
# theOrg's _read_db rule (ticketing_configure.py, main): no -wal file beside it, the database is
# opened immutable=1, which takes no lock and makes no -wal or -shm. A -wal file (Vikunja running):
# a live open, even mode=ro, would make or map the -shm beside it and take WAL read locks, so the
# database and its -wal are copied into a fresh private directory (mkdtemp, mode 0700) on a tmpfs,
# the copy is queried (SQLite rebuilds the WAL index from the -wal, so it reads the rows not yet
# checkpointed), and the directory is removed whatever happens. The live -shm is not copied, as in
# theOrg: a copy taken while Vikunja writes could be torn, and SQLite does not need it. Refused
# ("unreadable ...") unless the copy directory is a tmpfs (nothing of the database lands on a disk)
# with room for twice the copy plus 1 MiB (theOrg's margin; vikunja has Docker's 64 MB /dev/shm,
# the database and -wal were 19.1 MB on 2026-12-01, compose.vault.yml). Prints the number of users
# whose name equals the username case folded, then, for exactly one, one tab-separated line: id,
# username, issuer ("-" for none), status, and the counts of its owned projects, users_projects
# shares, team_members rows, owned bots (users.bot_owner_id) and linked identities
# (user_identities). Never the subject, email or password hash: they are not selected.
# "unreadable NAME" on a database or file error. Tables and columns of Vikunja v2.8.0
# (pkg/user/user.go; theOrg ticketing_configure.py left-alone reads the same).
# For operator-delete, more argv: a user id, then (read back only) six id bounds, one each for
# users, projects, tasks, webhooks, api_tokens and task_assignees, then the ids of the projects the
# user owned. Then, whatever the count of names, it also prints one line "rows<TAB>COUNT x6<TAB>BOUND
# x6<TAB>THERE<TAB>LEFT": the rows of each table with an id up to its bound (by default the highest id
# now), trashed ones included, how many users have that user id, and how many of those projects are
# still there, whoever owns them now. Of webhooks, API tokens and task assignments only the other
# users' are counted there; the user id's own are in one more line, "held<TAB>WEBHOOKS<TAB>TOKENS<TAB>
# ASSIGNMENTS". Whose they are is the column Vikunja's delete goes by (v2.8.0 pkg/models/user_delete.go
# relatedEntities): webhooks.created_by_id, api_tokens.owner_id, task_assignees.user_id (webhooks.go
# L71, api_tokens.go L68, task_assignees.go L35). The bounds keep a ticket filed between two reads out
# of the comparison: the ids are AUTOINCREMENT, so a new row is always above them. And one line for
# each project the user id owns, trashed ones included: "project<TAB>ID<TAB>PARENT<TAB>tasks<TAB>child
# projects<TAB>user shares<TAB>team shares<TAB>link shares<TAB>title" (a word of the title with an @ in
# it is masked).
ACCOUNT_READ='
import os, shutil, sqlite3, sys, tempfile
db = sys.argv[2] if len(sys.argv) > 2 else "/db/vikunja.db"
base = sys.argv[3] if len(sys.argv) > 3 else "/dev/shm"
mounts = sys.argv[4] if len(sys.argv) > 4 else "/proc/self/mounts"

def fs_type(directory):
    try:
        with open(mounts) as f:
            lines = f.read().splitlines()
    except OSError:
        return ""
    resolved = os.path.realpath(directory)
    best, kind = "", ""
    for line in lines:
        fields = line.split()
        if len(fields) < 3:
            continue
        point = fields[1].replace("\\040", " ")
        inside = resolved == point or resolved.startswith(point.rstrip("/") + "/")
        if inside and len(point) >= len(best):
            best, kind = point, fields[2]
    return kind

def read(c):
    try:
        rows = c.execute("SELECT id, username, issuer, status FROM users WHERE lower(username) = lower(?)",
                         (sys.argv[1],)).fetchall()
        print(len(rows))
        if len(rows) == 1:
            uid, name, issuer, status = rows[0]
            def count(q):
                return c.execute(q, (uid,)).fetchone()[0]
            held = [count("SELECT count(*) FROM projects WHERE owner_id = ?"),
                    count("SELECT count(*) FROM users_projects WHERE user_id = ?"),
                    count("SELECT count(*) FROM team_members WHERE user_id = ?"),
                    count("SELECT count(*) FROM users WHERE bot_owner_id = ?"),
                    count("SELECT count(*) FROM user_identities WHERE user_id = ?")]
            print("\t".join(str(v) for v in [uid, name, issuer or "-", status or 0] + held))
        if len(sys.argv) > 5:
            rows_and_projects(c, int(sys.argv[5]), [int(v) for v in sys.argv[6:12]], [int(v) for v in sys.argv[12:]])
    finally:
        c.close()

def rows_and_projects(c, uid, bounds, owned):
    tables = ("users", "projects", "tasks")
    of_user = (("webhooks", "created_by_id"), ("api_tokens", "owner_id"), ("task_assignees", "user_id"))
    if len(bounds) != 6:
        bounds = [c.execute("SELECT coalesce(max(id), 0) FROM " + t).fetchone()[0]
                  for t in tables + tuple(t for t, column in of_user)]
    kept = [c.execute("SELECT count(*) FROM " + t + " WHERE id <= ?", (m,)).fetchone()[0]
            for t, m in zip(tables, bounds)]
    kept += [c.execute("SELECT count(*) FROM " + t + " WHERE id <= ? AND " + column + " IS NOT ?", (m, uid)).fetchone()[0]
             for (t, column), m in zip(of_user, bounds[3:])]
    there = c.execute("SELECT count(*) FROM users WHERE id = ?", (uid,)).fetchone()[0]
    left = sum(c.execute("SELECT count(*) FROM projects WHERE id = ?", (p,)).fetchone()[0] for p in owned)
    print("\t".join(str(v) for v in ["rows"] + kept + bounds + [there, left]))
    own = [c.execute("SELECT count(*) FROM " + t + " WHERE " + column + " = ?", (uid,)).fetchone()[0] for t, column in of_user]
    print("\t".join(str(v) for v in ["held"] + own))
    for pid, parent, title in c.execute(
            "SELECT id, coalesce(parent_project_id, 0), title FROM projects WHERE owner_id = ? ORDER BY id",
            (uid,)).fetchall():
        def count(table, column):
            return c.execute("SELECT count(*) FROM " + table + " WHERE " + column + " = ?", (pid,)).fetchone()[0]
        held = [count("tasks", "project_id"), count("projects", "parent_project_id"),
                count("users_projects", "project_id"), count("team_projects", "project_id"),
                count("link_shares", "project_id")]
        words = "".join(ch if ch.isprintable() else " " for ch in title or "").split()
        shown = " ".join("[address]" if "@" in w else w for w in words)
        print("\t".join(str(v) for v in ["project", pid, parent] + held + [shown or "-"]))

def main():
    wal = db + "-wal"
    if not os.path.exists(wal):
        read(sqlite3.connect("file:" + db + "?immutable=1", uri=True))
        return
    kind = fs_type(base) if os.path.isdir(base) else ""
    if kind not in ("tmpfs", "ramfs"):
        print("unreadable " + base + " is not a tmpfs (" + (kind or "absent") + "): the database is not copied to a disk")
        return
    need = os.path.getsize(db) + os.path.getsize(wal)
    if shutil.disk_usage(base).free < need * 2 + (1 << 20):
        print("unreadable " + base + " has too little room for a copy of the database (" + str(need >> 20) + " MiB)")
        return
    work = tempfile.mkdtemp(prefix="ticketing-db-", dir=base)
    try:
        copy = os.path.join(work, os.path.basename(db))
        shutil.copyfile(db, copy)
        shutil.copyfile(wal, copy + "-wal")
        read(sqlite3.connect(copy))
    finally:
        shutil.rmtree(work, ignore_errors=True)

try:
    main()
except (sqlite3.Error, OSError) as e:
    print("unreadable " + type(e).__name__)
'

# Vikunja v2.8.0's user statuses (pkg/user/user.go: StatusActive = 0, then iota).
status_name() {
  case "$1" in
    0) echo active ;; 1) echo "email confirmation required" ;; 2) echo disabled ;; 3) echo locked ;;
    *) echo unknown ;;
  esac
}

# Runs ACCOUNT_READ in the running vikunja container for OPERATOR_LOCAL_USER, with any more argv
# given: its output in ACCT_OUT, the count of accounts with that name in ACCT_COUNT. Returns 1 with
# an ERROR when there is no count.
read_vikunja_accounts() {
  ACCT_OUT="" ACCT_COUNT=""
  if ! ACCT_OUT="$(run_compose exec -T vikunja python -c "$ACCOUNT_READ" "$OPERATOR_LOCAL_USER" "$@")"; then
    echo "[ERROR] could not read Vikunja's users in the vikunja container (is vikunja running? \`ticketing.sh verify\`)" >&2
    return 1
  fi
  ACCT_COUNT="${ACCT_OUT%%$'\n'*}"
  case "$ACCT_COUNT" in
    unreadable*) echo "[ERROR] reading Vikunja's users failed (${ACCT_COUNT#unreadable }); the read changed nothing" >&2; return 1 ;;
    ''|*[!0-9]*) echo "[ERROR] the users read gave no count; the read changed nothing" >&2; return 1 ;;
  esac
}

# Sets ACCT_ID, ACCT_NAME, ACCT_ISSUER, ACCT_STATUS and ACCT_HOLDS (owned projects, users_projects,
# team_members, owned bots, linked identities) from ACCOUNT_READ in the running vikunja container,
# and prints them as two [ACCOUNT] lines. Returns 1 with an ERROR unless exactly one account is named
# OPERATOR_LOCAL_USER (case folded), with that exact name and issuer `local`.
read_operator_account() {
  read_vikunja_accounts || return 1
  parse_operator_account
}

# read_operator_account's second half, on what read_vikunja_accounts last read.
parse_operator_account() {
  local row extra v owned shares teams bots idents
  ACCT_ID="" ACCT_NAME="" ACCT_ISSUER="" ACCT_STATUS="" ACCT_HOLDS="" ACCT_BOTS="" ACCT_IDENTITIES=""
  ACCT_OWNED="" ACCT_TEAMS=""
  case "$ACCT_COUNT" in
    1) ;;
    0) echo "[ERROR] no Vikunja account named $OPERATOR_LOCAL_USER" >&2; return 1 ;;
    *) echo "[ERROR] $ACCT_COUNT Vikunja accounts are named $OPERATOR_LOCAL_USER (case folded), not one; nothing changed" >&2; return 1 ;;
  esac
  row="$(sed -n 2p <<< "$ACCT_OUT")"
  IFS=$'\t' read -r ACCT_ID ACCT_NAME ACCT_ISSUER ACCT_STATUS owned shares teams bots idents extra <<< "$row"
  for v in "$ACCT_ID" "$ACCT_STATUS" "$owned" "$shares" "$teams" "$bots" "$idents"; do
    case "$v" in ''|*[!0-9]*) echo "[ERROR] the users read gave an unexpected line; nothing changed" >&2; return 1 ;; esac
  done
  [ -z "${extra:-}" ] || { echo "[ERROR] the users read gave an unexpected line; nothing changed" >&2; return 1; }
  ACCT_BOTS="$bots" ACCT_IDENTITIES="$idents" ACCT_OWNED="$owned" ACCT_TEAMS="$teams"
  ACCT_HOLDS="owned projects $owned, users_projects $shares, team_members $teams, owned bots $bots, linked identities $idents"
  echo "[ACCOUNT] user id $ACCT_ID, username $ACCT_NAME, issuer $ACCT_ISSUER, status $ACCT_STATUS ($(status_name "$ACCT_STATUS"))"
  echo "[ACCOUNT] holds: $ACCT_HOLDS"
  if [ "$ACCT_NAME" != "$OPERATOR_LOCAL_USER" ] || [ "$ACCT_ISSUER" != local ]; then
    echo "[ERROR] the account is not the local user $OPERATOR_LOCAL_USER (username $ACCT_NAME, issuer $ACCT_ISSUER); nothing changed" >&2
    return 1
  fi
}

# operator-status: read-only (no CLI, no API call, no vault): the account's line and what it holds.
do_operator_status() {
  if is_replica; then
    echo "[INFO] replica of $SERVING_HOST ($(hostname -s)): this is the replica's copy of the database"
  fi
  read_operator_account
}

# operator-disable / operator-enable: DEPLOY.md step 2 with its checks. Production only (never a
# replica; only on the host vikunja.asyla.org resolves to). Reads the account first and refuses
# unless it is the one local user OPERATOR_LOCAL_USER with id OPERATOR_LOCAL_ID; already in the
# target state is a no-op. disable also refuses unless owned bots and linked identities are 0: the
# two step-1 counts (a disabled owner stops its bots, and a linked Keycloak sign-in would land on the
# disabled account); the rest of DEPLOY.md step 1 is checked before approval, not by this switch.
# enable only re-enables a disabled account (status 2), never a locked one or one awaiting email
# confirmation. Then `vikunja user change-status ID --disable|--enable` (v2.8.0
# pkg/cmd/user.go L382-L419), and the account read again: fails unless it is still user id
# OPERATOR_LOCAL_ID, the status is the target and what it holds is unchanged (DEPLOY.md: "its shares
# stay ... check both after the step"). That its sign-in is refused is not checked here: try it, as
# DEPLOY.md says.
do_operator_change() {
  local action="$1" want before
  if is_replica; then
    echo "[ERROR] operator-$action changes production's Vikunja account; never on a replica" >&2
    return 1
  fi
  require_serving_host "not changing the account" "only the host that serves it holds the live Vikunja"
  read_operator_account || return 1
  if [ "$ACCT_ID" != "$OPERATOR_LOCAL_ID" ]; then
    echo "[ERROR] $OPERATOR_LOCAL_USER is user id $ACCT_ID, not $OPERATOR_LOCAL_ID (read 2026-12-07); nothing changed" >&2
    return 1
  fi
  case "$action" in
    disable)
      want=2
      if [ "$ACCT_STATUS" = 2 ]; then
        echo "[INFO] $OPERATOR_LOCAL_USER (user id $ACCT_ID) is already disabled; nothing to do"
        return 0
      fi
      if [ "$ACCT_BOTS" != 0 ] || [ "$ACCT_IDENTITIES" != 0 ]; then
        echo "[ERROR] owned bots $ACCT_BOTS, linked identities $ACCT_IDENTITIES: both must be 0 before a disable (the two step-1 counts of DEPLOY.md, Retiring the operator's local account; the rest of step 1 is checked before approval, not by this switch); nothing changed" >&2
        return 1
      fi
      ;;
    enable)
      want=0
      if [ "$ACCT_STATUS" = 0 ]; then
        echo "[INFO] $OPERATOR_LOCAL_USER (user id $ACCT_ID) is already active; nothing to do"
        return 0
      fi
      if [ "$ACCT_STATUS" != 2 ]; then
        echo "[ERROR] status $ACCT_STATUS ($(status_name "$ACCT_STATUS")): operator-enable re-enables a disabled account only; nothing changed" >&2
        return 1
      fi
      ;;
    *) return 1 ;;
  esac
  before="$ACCT_HOLDS"
  echo "[INFO] $VIKUNJA_CLI user change-status $ACCT_ID --$action"
  if ! run_compose exec -T -w "$VIKUNJA_CLI_DIR" vikunja "$VIKUNJA_CLI" user change-status "$ACCT_ID" "--$action"; then
    echo "[ERROR] vikunja user change-status $ACCT_ID --$action failed; check with operator-status" >&2
    return 1
  fi
  read_operator_account || return 1
  if [ "$ACCT_ID" != "$OPERATOR_LOCAL_ID" ]; then
    echo "[ERROR] after change-status, $OPERATOR_LOCAL_USER reads as user id $ACCT_ID, not $OPERATOR_LOCAL_ID; check with operator-status" >&2
    return 1
  fi
  if [ "$ACCT_STATUS" != "$want" ]; then
    echo "[ERROR] $OPERATOR_LOCAL_USER's status is $ACCT_STATUS ($(status_name "$ACCT_STATUS")) after change-status, not $want ($(status_name "$want"))" >&2
    return 1
  fi
  if [ "$ACCT_HOLDS" != "$before" ]; then
    echo "[ERROR] what $OPERATOR_LOCAL_USER holds changed: before: $before; after: $ACCT_HOLDS" >&2
    return 1
  fi
  echo "[INFO] $OPERATOR_LOCAL_USER (user id $ACCT_ID) is now $(status_name "$want") (status $want); what it holds is unchanged"
}

# Returns 1 unless `backup` left a good copy newer than 24 hours and that copy passes now. Nothing
# new is recorded: theOrg's backup image writes backup/STATUS ("OK <UTC ISO time>") last, do_backup
# then runs its `verify` and mirrors only a copy that passes, and the mirror's .backup-status says
# whether that copy finished. Here: STATUS is OK and under 24 hours old, the mirror (what `restore`
# reads) finished and holds the same STATUS, and theOrg's `verify` (STATUS, every sha256, SQLite
# integrity, a scratch restore) passes again, with STATUS the same line after it (a backup that
# started meanwhile swaps the copy). Prints where the copy is and when it was taken.
BACKUP_MAX_AGE_S=86400
require_fresh_backup() {
  local file="$APP_ROOT/backup/STATUS" line taken at now age
  line="$(head -1 "$file" 2>/dev/null)" || line=""
  case "$line" in
    "OK "*) taken="${line#OK }" ;;
    *) echo "[ERROR] $file is not OK (no completed backup); nothing changed" >&2; return 1 ;;
  esac
  at="$(date -u -d "$taken" +%s 2>/dev/null)" || at=""
  now="$(date +%s)" || now=""
  case "$at" in ''|*[!0-9]*) echo "[ERROR] $file has no time that can be read; nothing changed" >&2; return 1 ;; esac
  case "$now" in ''|*[!0-9]*) echo "[ERROR] could not read this host's clock; nothing changed" >&2; return 1 ;; esac
  age=$((now - at))
  if [ "$age" -lt 0 ] || [ "$age" -ge "$BACKUP_MAX_AGE_S" ]; then
    echo "[ERROR] the backup in $APP_ROOT/backup was taken $taken, not within the last 24 hours; run \`ticketing.sh backup\` first; nothing changed" >&2
    return 1
  fi
  case "$(head -1 "$BACKUP_DIR/.backup-status" 2>/dev/null)" in
    OK*) ;;
    *) echo "[ERROR] the mirror $BACKUP_DIR (what \`restore\` reads) is not complete; nothing changed" >&2; return 1 ;;
  esac
  if [ "$(head -1 "$BACKUP_DIR/STATUS" 2>/dev/null)" != "$line" ]; then
    echo "[ERROR] the mirror $BACKUP_DIR (what \`restore\` reads) does not hold the copy taken $taken; nothing changed" >&2
    return 1
  fi
  if ! run_compose --profile ops run --rm backup verify; then
    echo "[ERROR] the backup in $APP_ROOT/backup does not pass theOrg's verify; nothing changed" >&2
    return 1
  fi
  if [ "$(head -1 "$file" 2>/dev/null)" != "$line" ]; then
    echo "[ERROR] $file changed during the check (a backup is running?); nothing changed" >&2
    return 1
  fi
  echo "[BACKUP] $APP_ROOT/backup, mirrored to $BACKUP_DIR: taken $taken ($((age / 60)) min ago), verified now"
}

# Sets, from the "rows" and "held" lines of the last read_vikunja_accounts given a user id:
# ROWS_USERS, ROWS_PROJECTS, ROWS_TASKS, and the other users' ROWS_WEBHOOKS, ROWS_TOKENS and
# ROWS_ASSIGNS; ROWS_BOUNDS (six ids), ROWS_THERE and ROWS_LEFT; the user id's own HELD_WEBHOOKS,
# HELD_TOKENS and HELD_ASSIGNS; and ROWS_TEXT, the six counts with their bounds in words.
parse_rows() {
  local row tag extra extra2 v b1 b2 b3 b4 b5 b6
  ROWS_USERS="" ROWS_PROJECTS="" ROWS_TASKS="" ROWS_WEBHOOKS="" ROWS_TOKENS="" ROWS_ASSIGNS=""
  ROWS_BOUNDS=() ROWS_THERE="" ROWS_LEFT="" ROWS_TEXT="" HELD_WEBHOOKS="" HELD_TOKENS="" HELD_ASSIGNS=""
  row="$(grep $'^rows\t' <<< "$ACCT_OUT")" || row=""
  IFS=$'\t' read -r tag ROWS_USERS ROWS_PROJECTS ROWS_TASKS ROWS_WEBHOOKS ROWS_TOKENS ROWS_ASSIGNS \
    b1 b2 b3 b4 b5 b6 ROWS_THERE ROWS_LEFT extra <<< "$row"
  row="$(grep $'^held\t' <<< "$ACCT_OUT")" || row=""
  IFS=$'\t' read -r tag HELD_WEBHOOKS HELD_TOKENS HELD_ASSIGNS extra2 <<< "$row"
  for v in "$ROWS_USERS" "$ROWS_PROJECTS" "$ROWS_TASKS" "$ROWS_WEBHOOKS" "$ROWS_TOKENS" "$ROWS_ASSIGNS" \
    "$b1" "$b2" "$b3" "$b4" "$b5" "$b6" "$ROWS_THERE" "$ROWS_LEFT" "$HELD_WEBHOOKS" "$HELD_TOKENS" "$HELD_ASSIGNS"; do
    case "$v" in ''|*[!0-9]*) echo "[ERROR] the users read gave no counts of users, projects, tasks, webhooks, API tokens and task assignments" >&2; return 1 ;; esac
  done
  [ -z "${extra:-}${extra2:-}" ] || { echo "[ERROR] the users read gave unexpected counts" >&2; return 1; }
  ROWS_BOUNDS=("$b1" "$b2" "$b3" "$b4" "$b5" "$b6")
  ROWS_TEXT="users $ROWS_USERS (ids up to $b1), projects $ROWS_PROJECTS (up to $b2), tasks $ROWS_TASKS (up to $b3)"
  ROWS_TEXT="$ROWS_TEXT; other users' webhooks $ROWS_WEBHOOKS (up to $b4), API tokens $ROWS_TOKENS (up to $b5), task assignments $ROWS_ASSIGNS (up to $b6)"
}

# Prints each project OPERATOR_LOCAL_ID owns, puts their ids in OWNED_IDS, and returns 1 unless all
# are empty: no task, no child project, no share. Vikunja v2.8.0 deletes an owned project with everything in it only when it has no
# user or team share (pkg/models/user_delete.go L94-L138) and no parent (L183-L191: "deleted with
# their parent"); one with a share or a parent would stay, owned by a user who is gone.
check_owned_projects() {
  local tag id parent tasks children users teams links title v seen=0 good=true
  OWNED_IDS=()
  while IFS=$'\t' read -r tag id parent tasks children users teams links title; do
    [ "$tag" = project ] || continue
    for v in "$id" "$parent" "$tasks" "$children" "$users" "$teams" "$links"; do
      case "$v" in ''|*[!0-9]*) echo "[ERROR] the projects read gave an unexpected line; nothing changed" >&2; return 1 ;; esac
    done
    seen=$((seen + 1))
    OWNED_IDS+=("$id")
    echo "[PROJECT] id $id, title \"$title\", tasks $tasks (child projects $children, user shares $users, team shares $teams, link shares $links, parent $parent)"
    if [ "$tasks" != 0 ] || [ "$children" != 0 ] || [ "$users" != 0 ] || [ "$teams" != 0 ] || [ "$links" != 0 ] || [ "$parent" != 0 ]; then
      echo "[ERROR] project $id is not an empty, unshared, top-level project: move what it holds elsewhere and end its shares first; nothing changed" >&2
      good=false
    fi
  done <<< "$ACCT_OUT"
  if [ "$seen" != "$ACCT_OWNED" ]; then
    echo "[ERROR] $OPERATOR_LOCAL_USER owns $ACCT_OWNED project(s) but $seen were read; nothing changed" >&2
    return 1
  fi
  [ "$good" = true ]
}

# operator-delete: DEPLOY.md "Retiring the operator's local account", step 3. Not reversible but by
# a restore (README.md). Production only, on the serving host, and only for the one local user
# OPERATOR_LOCAL_USER with id OPERATOR_LOCAL_ID that operator-disable left disabled, with no owned
# bot, linked identity, team, webhook, API token or task assignment (the delete would remove the last
# three with it), owning only empty projects, and with a fresh verified backup. Already gone is a no-op. The account is read again after the backup check, right before the delete, and must
# be as first read. The delete is by id: `vikunja user delete ID --now --confirm` (v2.8.0
# pkg/cmd/user.go L422-L489): without --now it deletes nothing and only asks the user by mail,
# without --confirm it waits for a typed answer. Its output is passed on with anything like an email
# address masked. Then the read back, counting only rows that existed before: fails unless the id and
# the name are gone, users fell by one, projects by the number owned with none of those owned left,
# and tasks and the other users' webhooks, API tokens and task assignments by none. No row with an id
# up to the bounds can be new, so that is every other one of them still there. What it compares with
# is printed before the delete, for a delete or read back that fails: a rerun then finds the account
# gone and compares nothing.
do_operator_delete() {
  local read_args=(/db/vikunja.db /dev/shm /proc/self/mounts "$OPERATOR_LOCAL_ID")
  local first owned users projects tasks webhooks tokens assigns bounds good=true
  local rerun="a rerun proves only that the account is gone, not that nothing else was lost: compare with the [INFO] before: lines printed above"
  if is_replica; then
    echo "[ERROR] operator-delete deletes production's Vikunja account; never on a replica" >&2
    return 1
  fi
  require_serving_host "not deleting the account" "only the host that serves it holds the live Vikunja"
  read_vikunja_accounts "${read_args[@]}" || return 1
  parse_rows || return 1
  if [ "$ACCT_COUNT" = 0 ]; then
    if [ "$ROWS_THERE" != 0 ]; then
      echo "[ERROR] no Vikunja account is named $OPERATOR_LOCAL_USER, but user id $OPERATOR_LOCAL_ID exists under another name; nothing changed" >&2
      return 1
    fi
    echo "[INFO] $OPERATOR_LOCAL_USER (user id $OPERATOR_LOCAL_ID) is already gone; nothing to do"
    return 0
  fi
  parse_operator_account || return 1
  if [ "$ACCT_ID" != "$OPERATOR_LOCAL_ID" ]; then
    echo "[ERROR] $OPERATOR_LOCAL_USER is user id $ACCT_ID, not $OPERATOR_LOCAL_ID (read 2026-12-07); nothing changed" >&2
    return 1
  fi
  echo "[ACCOUNT] also holds: webhooks $HELD_WEBHOOKS, API tokens $HELD_TOKENS, task assignments $HELD_ASSIGNS"
  if [ "$ACCT_STATUS" != 2 ]; then
    echo "[ERROR] status $ACCT_STATUS ($(status_name "$ACCT_STATUS")): operator-delete deletes a disabled account only (operator-disable first); nothing changed" >&2
    return 1
  fi
  if [ "$ACCT_BOTS" != 0 ] || [ "$ACCT_IDENTITIES" != 0 ] || [ "$ACCT_TEAMS" != 0 ]; then
    echo "[ERROR] owned bots $ACCT_BOTS, linked identities $ACCT_IDENTITIES, team_members $ACCT_TEAMS: all must be 0 before a delete; nothing changed" >&2
    return 1
  fi
  if [ "$HELD_WEBHOOKS" != 0 ] || [ "$HELD_TOKENS" != 0 ] || [ "$HELD_ASSIGNS" != 0 ]; then
    echo "[ERROR] webhooks $HELD_WEBHOOKS, API tokens $HELD_TOKENS, task assignments $HELD_ASSIGNS: all must be 0 before a delete, which would remove them; nothing changed" >&2
    return 1
  fi
  check_owned_projects || return 1
  require_fresh_backup || return 1

  first="$(grep -v $'^rows\t' <<< "$ACCT_OUT")"
  read_vikunja_accounts "${read_args[@]}" || return 1
  parse_rows || return 1
  if [ "$(grep -v $'^rows\t' <<< "$ACCT_OUT")" != "$first" ]; then
    echo "[ERROR] $OPERATOR_LOCAL_USER or a project it owns changed during the checks; nothing changed here, run it again" >&2
    return 1
  fi
  owned="$ACCT_OWNED" users="$ROWS_USERS" projects="$ROWS_PROJECTS" tasks="$ROWS_TASKS" bounds=("${ROWS_BOUNDS[@]}")
  webhooks="$ROWS_WEBHOOKS" tokens="$ROWS_TOKENS" assigns="$ROWS_ASSIGNS"
  echo "[INFO] before: $ROWS_TEXT"
  echo "[INFO] before: ids of the $owned project(s) $OPERATOR_LOCAL_USER owns, to be gone after: ${OWNED_IDS[*]-}"
  echo "[INFO] $VIKUNJA_CLI user delete $OPERATOR_LOCAL_ID --now --confirm"
  if ! run_compose exec -T -w "$VIKUNJA_CLI_DIR" vikunja "$VIKUNJA_CLI" user delete "$OPERATOR_LOCAL_ID" --now --confirm 2>&1 \
    | sed -E 's/[^[:space:]]+@[^[:space:]]+/[address]/g'; then
    echo "[ERROR] vikunja user delete $OPERATOR_LOCAL_ID failed; run operator-delete again to see whether the account is still there" >&2
    echo "[ERROR] if it is gone, $rerun" >&2
    return 1
  fi

  if ! read_vikunja_accounts "${read_args[@]}" "${bounds[@]}" ${OWNED_IDS[@]+"${OWNED_IDS[@]}"} || ! parse_rows; then
    echo "[ERROR] the delete ran but could not be read back; run operator-delete again (it says when the account is gone) and \`ticketing.sh verify\`" >&2
    echo "[ERROR] $rerun" >&2
    return 1
  fi
  echo "[INFO] after: $ROWS_TEXT"
  [ "$ROWS_THERE" = 0 ] || { echo "[ERROR] user id $OPERATOR_LOCAL_ID is still there after the delete" >&2; good=false; }
  [ "$ACCT_COUNT" = 0 ] || { echo "[ERROR] $ACCT_COUNT account(s) named $OPERATOR_LOCAL_USER after the delete, not 0" >&2; good=false; }
  [ "$ROWS_USERS" = $((users - 1)) ] || { echo "[ERROR] users went from $users to $ROWS_USERS, not down by 1" >&2; good=false; }
  [ "$ROWS_PROJECTS" = $((projects - owned)) ] || { echo "[ERROR] projects went from $projects to $ROWS_PROJECTS, not down by the $owned it owned" >&2; good=false; }
  [ "$ROWS_LEFT" = 0 ] || { echo "[ERROR] $ROWS_LEFT of the $owned project(s) it owned are still there (${OWNED_IDS[*]-})" >&2; good=false; }
  [ "$ROWS_TASKS" = "$tasks" ] || { echo "[ERROR] tasks went from $tasks to $ROWS_TASKS, not unchanged" >&2; good=false; }
  [ "$ROWS_WEBHOOKS" = "$webhooks" ] || { echo "[ERROR] other users' webhooks went from $webhooks to $ROWS_WEBHOOKS, not unchanged" >&2; good=false; }
  [ "$ROWS_TOKENS" = "$tokens" ] || { echo "[ERROR] other users' API tokens went from $tokens to $ROWS_TOKENS, not unchanged" >&2; good=false; }
  [ "$ROWS_ASSIGNS" = "$assigns" ] || { echo "[ERROR] other users' task assignments went from $assigns to $ROWS_ASSIGNS, not unchanged" >&2; good=false; }
  if [ "$good" != true ]; then
    echo "[ERROR] the read back after the delete is not as expected; $rerun" >&2
    echo "[ERROR] find out what went before restoring: a restore loses every change made since the backup. If one is needed, do it before the next backup replaces the copy (README.md, the operator-delete restore)" >&2
    return 1
  fi
  echo "[INFO] $OPERATOR_LOCAL_USER (user id $OPERATOR_LOCAL_ID) is deleted, with the $owned project(s) it owned. Compared before and after: the counts of users, projects, tasks, and other users' webhooks, API tokens and task assignments; none of them went but the account and its project(s)"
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
    configure-accounts)
      do_configure_accounts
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
    operator-status)
      do_operator_status
      ;;
    operator-disable)
      do_operator_change disable
      ;;
    operator-enable)
      do_operator_change enable
      ;;
    operator-delete)
      do_operator_delete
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
  echo "  configure-accounts - Run theOrg's \`configure accounts\` alone (d06 only): makes the accounts identity-platform" >&2
  echo "              asks for that do not sign in yet; one line on stdin, TICKETING_DEPLOY_DEX_CLIENT_SECRET (app_switch.sh)" >&2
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
  echo "  operator-status  - Read-only (Vikunja's database, read-only, in the running vikunja): the local account" >&2
  echo "              $OPERATOR_LOCAL_USER's user id, username, issuer and status, and the counts of what it holds;" >&2
  echo "              fails unless it is exactly one local user" >&2
  echo "  operator-disable - Disable $OPERATOR_LOCAL_USER (vikunja user change-status ID --disable; DEPLOY.md, Retiring" >&2
  echo "              the operator's local account, step 2). Never on a replica; refused unless $SERVED_NAME resolves" >&2
  echo "              to this host, the account is the one local user, user id $OPERATOR_LOCAL_ID, with no owned bot" >&2
  echo "              and no linked identity. Already disabled: nothing to do. Reads it back: fails unless still" >&2
  echo "              user id $OPERATOR_LOCAL_ID, disabled, and what it holds is unchanged" >&2
  echo "  operator-enable  - The reverse (--enable): the same host, account and id checks; re-enables a disabled" >&2
  echo "              account only (already active: nothing to do); reads it back: fails unless still user id" >&2
  echo "              $OPERATOR_LOCAL_ID, active, and what it holds is unchanged" >&2
  echo "  operator-delete  - CANNOT BE UNDONE but by a restore that loses every ticket change since the backup" >&2
  echo "              (README.md): delete $OPERATOR_LOCAL_USER, its shares and the empty projects it owns (vikunja user" >&2
  echo "              delete ID --now --confirm; DEPLOY.md, step 3). --confirm skips Vikunja's typed question: the" >&2
  echo "              operator's approval of this exact command replaces it." >&2
  echo "              Same host, account and id checks; refused unless it is disabled, has no owned bot, linked" >&2
  echo "              identity, team, webhook, API token or task assignment, owns only empty, unshared projects (each" >&2
  echo "              is printed), and \`backup\` left a copy under 24 h old that passes verify now. Already gone:" >&2
  echo "              nothing to do. Reads back: fails unless the account and its projects are gone and every other" >&2
  echo "              user, project, task, webhook, API token and task assignment is there" >&2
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
