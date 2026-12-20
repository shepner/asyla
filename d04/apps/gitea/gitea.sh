#!/bin/bash
# Gitea on d04 (copied from d03/apps/gitea at the move; verify differs). Usage: gitea.sh [switch ...] e.g. backup|restore|update|refresh|up|down|restart|verify|cron-config|keep-pins-plan|keep-pins|prune-images-plan|prune-images|oidc-plan|oidc-apply|local-password-plan|local-password-retire|local-password-set|logs
# Switches can be combined (e.g. down backup up). Run from anywhere; loads ~/scripts/docker/common.env.
# Data under /mnt/docker/Gitea; backup mirrors it to /mnt/nas/data1/docker/Gitea/mirror (Gitea briefly stopped).

set -euo pipefail

# ${BASH_SOURCE[0]:-$0}: also runs when piped (`ssh ... 'bash -s -- cron-config' < gitea.sh`), where
# BASH_SOURCE is empty. SCRIPT_DIR is then the cwd, so compose switches need the installed copy.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
SCREEN_APP="gitea"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"
DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
DOCKER_D1="${DOCKER_D1:-/mnt/nas/data1/docker}"

APP_NAME="Gitea"
APP_ROOT="$DOCKER_DL/Gitea"
BACKUP_DIR="$DOCKER_D1/Gitea/mirror"
# Gitea's config on the host (/data/gitea/conf/app.ini in the container). A variable so
# scripts/tests/test_gitea_cron_config.sh and test_gitea_verify.sh can point at a fixture.
GITEA_APP_INI="${GITEA_APP_INI:-$APP_ROOT/data/gitea/conf/app.ini}"

export DOCKER_DL
export DOCKER_D1
export LOCAL_TZ

run_compose() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" "$@"
}

# Not backed up:
# - data/ssh/: host keys for Gitea's built-in sshd, root:root 0600 (unreadable here). Nothing
#   reaches that sshd (only :3000 is published; clients use HTTPS), and the container
#   regenerates missing keys at start.
# - gitea.db-journal: exists only mid-transaction. Next to a good gitea.db, SQLite would treat
#   it as a hot journal and roll it into the DB on open.
BACKUP_EXCLUDES=(--exclude=/data/ssh/ --exclude=/data/gitea/gitea.db-journal)
# Longest wait for running Gitea Actions jobs before stopping Gitea. theOrg's nightly
# deploy-all (01:00 CDT) polls Gitea for up to ~80 min; it must not lose Gitea mid-run.
BACKUP_QUIET_WAIT_MIN="${BACKUP_QUIET_WAIT_MIN:-60}"

gitea_sql() {
  docker exec -u git gitea sqlite3 /data/gitea/gitea.db "$1"
}

# Returns 0 once no Gitea Actions task is running (action_task.status 6), 1 on timeout.
wait_actions_idle() {
  local deadline n
  deadline=$(( $(date +%s) + BACKUP_QUIET_WAIT_MIN * 60 ))
  while :; do
    n=$(gitea_sql "select count(*) from action_task where status = 6;") || return 1
    [ "$n" = "0" ] && return 0
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "[WARN] $n Gitea Actions job(s) still running after ${BACKUP_QUIET_WAIT_MIN} min" >&2
      return 1
    fi
    echo "[INFO] Waiting for $n running Gitea Actions job(s) before stopping Gitea"
    sleep 30
  done
}

check_mirror_db() {
  python3 - "$BACKUP_DIR/data/gitea/gitea.db" <<'PY'
import sqlite3, sys
db = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro&immutable=1", uri=True)
res = db.execute("PRAGMA integrity_check").fetchone()[0]
repos = db.execute("select count(*) from repository").fetchone()[0]
print(f"[INFO] Backed-up gitea.db integrity_check: {res}; {repos} repositories")
sys.exit(0 if res == "ok" else 1)
PY
}

start_gitea() {
  run_compose start
  local i
  for i in $(seq 1 24); do
    curl -sf -o /dev/null --max-time 5 http://127.0.0.1:3000/ && { echo "[INFO] Gitea is back up"; return 0; }
    sleep 5
  done
  echo "[ERROR] Gitea not answering on :3000 two minutes after start" >&2
  return 1
}

# Gitea's docs say to stop it for a consistent backup. Pass 1 mirrors while it runs; pass 2
# copies only what changed since, with Gitea stopped, so it is down for seconds, not the
# whole copy. Every step checks its exit code: the dispatcher calls this under `if !`, where
# set -e does not apply.
do_backup() {
  local rc=0 t0
  rm -f "$APP_ROOT/data/gitea/gitea.db.snapshot"
  echo "[INFO] Pass 1 of 2: mirror while Gitea runs"
  do_rsync_mirror_backup "$APP_ROOT" "$BACKUP_DIR" -- "${BACKUP_EXCLUDES[@]}" || return
  if [ "$(docker inspect -f '{{.State.Running}}' gitea 2>/dev/null)" != "true" ]; then
    echo "[INFO] Gitea is not running, so pass 1 is already consistent"
  elif wait_actions_idle; then
    trap 'start_gitea' EXIT          # never leave Gitea stopped
    trap 'exit 143' TERM INT HUP     # turn signals into exit so the EXIT trap runs
    echo "[INFO] Pass 2 of 2: stopping Gitea"
    t0=$SECONDS
    run_compose stop || rc=$?
    [ "$rc" -eq 0 ] && { do_rsync_mirror_backup "$APP_ROOT" "$BACKUP_DIR" -- "${BACKUP_EXCLUDES[@]}" || rc=$?; }
    trap - EXIT TERM INT HUP
    start_gitea || { [ "$rc" -eq 0 ] && rc=1; }
    echo "[INFO] Gitea was stopped for $((SECONDS - t0))s"
    [ "$rc" -eq 0 ] || return "$rc"
  else
    # Busy: leave Gitea up. The DB comes from an online snapshot so it is still consistent,
    # but the repos were copied live, so report a failure for the digest to show.
    echo "[WARN] Not stopping Gitea; backing up an online DB snapshot instead" >&2
    gitea_sql ".backup /data/gitea/gitea.db.snapshot" || return
    rsync -a "$APP_ROOT/data/gitea/gitea.db.snapshot" "$BACKUP_DIR/data/gitea/gitea.db" || return
    rm -f "$APP_ROOT/data/gitea/gitea.db.snapshot"
    check_mirror_db || return
    return 3
  fi
  check_mirror_db
}

# Backup refuses on a host that does not serve gitea.asyla.org. Every host's gitea.sh backs up to
# the same $BACKUP_DIR, so a copy that is not the live Gitea (d04 before the cutover, d03 after it,
# a replica) would overwrite the live Gitea's backup with its own data. The serving host is the one
# the name resolves to (d03: 10.0.0.62, its own address, 2026-10-15). Exits: the dispatcher would
# take a return 1 for an unknown switch and print the usage.
# require_serving_host [what is refused and why] [exit code when another host serves it, default 1]:
# the default text is backup's. A name that does not resolve is always exit 1.
GITEA_SERVED_NAME="gitea.asyla.org"
require_serving_host() {
  local addrs mine a m
  addrs="$(getent ahostsv4 "$GITEA_SERVED_NAME" 2>/dev/null | awk '{print $1}' | sort -u)" || addrs=""
  if [ -z "$addrs" ]; then
    echo "[ERROR] $GITEA_SERVED_NAME does not resolve here; ${1:-not backing up (only the host that serves it backs up to $BACKUP_DIR)}" >&2
    exit 1
  fi
  mine="$(hostname -I 2>/dev/null)" || mine=""
  for a in $addrs; do
    for m in $mine; do
      [ "$a" = "$m" ] && return 0
    done
  done
  echo "[ERROR] $GITEA_SERVED_NAME resolves to ${addrs//$'\n'/ }, not to this host (${mine:-no address}); ${1:-not backing up: $BACKUP_DIR belongs to the host that serves it}" >&2
  exit "${2:-1}"
}

# For keep-pins: exits 3 where no Gitea runs (a new host before its first start, a stopped Gitea, no
# docker daemon), 1 when docker cannot say. d04's update_scripts.sh reports every exit but 0 and 3.
require_gitea_running() {
  local out
  if ! command -v docker >/dev/null; then
    echo "[ERROR] No docker here; not changing image tags" >&2
    exit 3
  fi
  if out="$(docker container inspect -f '{{.State.Running}}' gitea 2>&1)"; then
    [ "$out" = true ] && return 0
    echo "[ERROR] The gitea container is not running; not changing image tags" >&2
    exit 3
  fi
  out="${out##*$'\n'}"
  echo "[ERROR] No running gitea container: ${out:-docker gave no reason}; not changing image tags" >&2
  case "$out" in
    *"ermission denied"*) exit 1 ;;
    *"No such container"*|*"Cannot connect to the Docker daemon"*|*"failed to connect to the docker API"*) exit 3 ;;
  esac
  exit 1
}

do_update() {
  echo "[INFO] Pulling latest images (not starting app; use up or restart to start)"
  run_compose pull
}

# verify waits this long for Gitea to answer before it reports. Right after up or restart the
# container is running but Gitea is not serving yet: on 2026-10-10 `restart verify` exited 1 on a
# healthy restart. A Gitea that already answers costs one request; one that never answers fails
# as before, this much later. The URLs are variables so scripts/tests/test_gitea_verify.sh can
# point verify at a stand-in.
GITEA_VERIFY_WAIT_S="${GITEA_VERIFY_WAIT_S:-120}"
GITEA_LOCAL_URL="${GITEA_LOCAL_URL:-http://127.0.0.1:3000}"
GITEA_PUBLIC_URL="${GITEA_PUBLIC_URL:-https://gitea.asyla.org}"

# Returns 0 once /api/healthz answers 200 (Gitea's own readiness check), 1 on timeout.
wait_ready() {
  local deadline waited=false
  deadline=$(( $(date +%s) + GITEA_VERIFY_WAIT_S ))
  until curl -sf -o /dev/null --max-time 5 "$GITEA_LOCAL_URL/api/healthz"; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "[WARN] $GITEA_LOCAL_URL/api/healthz not passing after ${GITEA_VERIFY_WAIT_S}s" >&2
      return 1
    fi
    $waited || echo "[INFO] Waiting up to ${GITEA_VERIFY_WAIT_S}s for Gitea to answer"
    waited=true
    sleep 2
  done
}

# Unlike d03's copy, a local failure is fatal: until the cutover the public URL reaches d03's
# Gitea, so it alone would pass with d04's Gitea down (operator, 2026-10-15: "Fatal local check").
do_verify() {
  local rc=0
  echo "[INFO] Health check local :3000 (fatal) and $GITEA_PUBLIC_URL/ (via proxy)"
  wait_ready || true                 # the checks below decide; this only gives Gitea time
  if curl -sf -o /dev/null --max-time 15 "$GITEA_LOCAL_URL/api/healthz"; then
    echo "[INFO] Local :3000 OK"
  else
    echo "[ERROR] Local :3000 check failed ($GITEA_LOCAL_URL/api/healthz)" >&2
    rc=1
  fi
  if curl -sfk -o /dev/null -w "%{http_code}" --max-time 20 "$GITEA_PUBLIC_URL/" | grep -qE '^(200|302)$'; then
    echo "[INFO] $GITEA_PUBLIC_URL OK"
  else
    echo "[ERROR] $GITEA_PUBLIC_URL check failed" >&2
    rc=1
  fi
  check_cleanup_rules
  check_pins
  check_cron_config
  return "$rc"
}

# Registry retention (README): one container cleanup rule per owner, set in the web UI only (Gitea
# 1.27.3 has no API for rules). verify prints them from the DB, opened read-only, and warns when one
# is missing or differs. A warning, not a failure: verify is Gitea's health check (`restart verify`,
# build_host.py verify, the empty Gitea of test_gitea_verify_test01.sh), and a failed verify after an
# applied update rolls the image back (host-maintenance), which would not fix a rule.
GITEA_CLEANUP_OWNERS="theOrg asyla personal"
# theOrg's "Keep versions matching" (README, "Keep pattern"). The other owners' is empty. The outer
# parentheses are needed: Gitea matches \A<pattern>\z. No single quote in it: it goes into a SQL string.
# The text is final (asyla #2224): never add or remove a commit here. The rule can be changed only by
# hand in the web UI, so every change here would need a paste there. The 22 commits are the pins and
# back-outs of 2026-12-13, frozen so that none of them had a gap. Since then a pin is kept by its
# deploy- tag, which keep-pins adds (README, "How a pinned image is kept").
GITEA_THEORG_KEEP_PATTERN='(aa1af97aba037256eb10b0de16bd5b91bcab870e|beff7c55c9880facd23a1c289f667de5c1692795-20261126|d706369c435a092948f4e86fad36f1a8a74cac51|10b25f3905dd3240cf9651773a17b8d41eb29adb|19012224e30a1cfa1b53fc42c1d21d95f23e07cf|40afd21b0975e66b9ed69ca3b35c682a77c776db|696e15527e0dedc6d58f405b920f9382d351e170|3572ad8b14ca020ecf8eace649e9b1b4027a7585|6ff1842a27931ec34c30abda10803643d984a18c|2c9beed9b87b48d5fd24df784bcac3c18b112afa|e2f1711931876a0d6c9176319a07adfbdfa4ddfc|4e83164e8d6a8b875cf524c13c90078ccb5bdbd2|14476a2cb0edd22a1dc553fabf4f49d466589b41|044cc56dd2d39e20f81c085549ca0303ac7998b9|97cc077e4243effa4ea2dfa12d04e8ca86fba31e|cb177851f7f7fab9957650f732655fa883970b40|393fefc065fbe69f12eadc5a4654ce082b99caa5|5e3aaea6e456c839a7750bc406398cb27b654591|ac1e4afbfdea17b8065314755011a0c8dc3387b7|f4a365403e4aea0b8563d9097af9d191b795bde8|bb6554cd1d3b9c87300410dc776be7554983a12b|da1d0ca01dd8751f996cdaac9b76de941215da21|deploy-.+|hostid-[0-9]{8}(\.[0-9]+)?)'

gitea_sql_ro() {
  docker exec -u git gitea sqlite3 -readonly -cmd ".timeout 5000" /data/gitea/gitea.db "$1"
}

check_cleanup_rules() {
  local rules good owner missing=""
  if ! rules="$(gitea_sql_ro "select r.id, u.name, r.enabled, r.type, r.keep_count, r.remove_days, quote(r.keep_pattern), quote(r.remove_pattern), r.match_full_name from package_cleanup_rule r join user u on u.id = r.owner_id order by r.id;" 2>&1)"; then
    echo "[WARN] Could not read the package cleanup rules: ${rules##*$'\n'}" >&2
    return 0
  fi
  echo "[INFO] Package cleanup rules (id|owner|enabled|type|keep_count|remove_days|keep_pattern|remove_pattern|match_full_name):"
  if [ -n "$rules" ]; then
    printf '%s\n' "$rules" | sed 's/^/         /'
  else
    echo "         (none)"
  fi
  # The owners whose rule is as the README's table has it.
  good="$(gitea_sql_ro "select u.name from package_cleanup_rule r join user u on u.id = r.owner_id where r.enabled = 1 and r.type = 'container' and r.keep_count = 0 and r.remove_days = 7 and r.keep_pattern = case u.name when 'theOrg' then '$GITEA_THEORG_KEEP_PATTERN' else '' end and r.remove_pattern = '' and r.match_full_name = 0;" 2>/dev/null)" || good=""
  for owner in $GITEA_CLEANUP_OWNERS; do
    grep -qxF "$owner" <<<"$good" || missing="$missing $owner"
  done
  if [ -n "$missing" ]; then
    echo "[WARN] No enabled container cleanup rule with keep_count 0, remove_days 7, the README's keep pattern, no remove pattern and \"Match full name\" off for:$missing (README, Registry retention)" >&2
    case "$missing " in
      *" theOrg "*) echo "[WARN] theOrg's keep pattern in the README: $GITEA_THEORG_KEEP_PATTERN" >&2 ;;
    esac
  else
    echo "[INFO] Cleanup rules for ${GITEA_CLEANUP_OWNERS// /, } as in the README"
  fi
}

# The theOrg images that the hosts pin (README, "How a pinned image is kept"): d04's update_scripts.sh
# writes the list, keep_pins.py gives each pin a deploy- tag. A variable so that tests can point at a
# fixture.
GITEA_PINS_FILE="${GITEA_PINS_FILE:-$SCRIPT_DIR/theorg-pins.txt}"

# Image pruning (README, "Image pruning"): prune_images.py keeps latest and every build under 7 days old of
# every owner's images and deletes the rest. asyla #2393: on since the operator's "go live tonight" of
# 2026-12-20; 0 turns the prune-images switch into a no-op. prune-images-plan always runs: it only reads.
# asyla #2395: it keeps every build a host pins, from GITEA_PINS_FILE and from GITEA_REPO_PINS_FILE, every
# owner's literal pins in the whole repo, which d04's update_scripts.sh writes with prune_images.py scan
# from its clone; a variable so tests can use a fixture.
GITEA_PRUNE_IMAGES=1
GITEA_REPO_PINS_FILE="${GITEA_REPO_PINS_FILE:-$SCRIPT_DIR/repo-pins.txt}"

# keep_pins <plan|apply|verify>. A pin is safe only if the rule that Gitea runs keeps it, so the
# keeper gets that rule's pattern from the DB, not the one above: until that one is pasted into
# Gitea, apply adds the tags and still fails. No rule gives an empty pattern, which keeps no pin.
# Nor does a rule with "Match full name" on: Gitea then matches the pattern against NAME/TAG, so no
# deploy- tag matches (README, "Keep pattern"); apply still adds the tags, which are kept once it is
# off again. verify above warns when the rule is off.
keep_pins() {
  local live level=ERROR full rc=0
  [ "$1" = verify ] && level=WARN
  if ! live="$(gitea_sql_ro "select r.match_full_name, r.keep_pattern from package_cleanup_rule r join user u on u.id = r.owner_id where u.name = 'theOrg' and r.type = 'container';")"; then
    echo "[$level] Could not read theOrg's keep pattern from Gitea's DB" >&2
    return 1
  fi
  full="${live%%|*}"                 # sqlite3 separates the columns with |, which the pattern holds too
  live="${live#*|}"
  if [ "${full:-0}" != 0 ]; then
    live=""
    [ "$1" = verify ] || rc=1
  fi
  python3 "$SCRIPT_DIR/keep_pins.py" "$1" --pins "$GITEA_PINS_FILE" --keep-pattern="$live" || rc=1
  if [ "${full:-0}" != 0 ]; then
    echo "[$level] \"Match full name\" is ON in theOrg's cleanup rule: Gitea keeps NO deploy- tag and deletes the pinned images once they are 7 days old. Turn it off now (org theOrg, Settings, Packages, Cleanup rules; README, Registry retention)" >&2
  fi
  return "$rc"
}

# For verify: a warning, never a failure, for the reason above GITEA_CLEANUP_OWNERS.
check_pins() {
  if ! command -v python3 >/dev/null || [ ! -f "$SCRIPT_DIR/keep_pins.py" ]; then
    echo "[WARN] Pinned theOrg images not checked: python3 or $SCRIPT_DIR/keep_pins.py is missing" >&2
  elif [ ! -f "$GITEA_PINS_FILE" ]; then
    echo "[WARN] Pinned theOrg images not checked: no pin list $GITEA_PINS_FILE (d04's update_scripts.sh writes it)" >&2
  else
    keep_pins verify || echo "[WARN] Pinned theOrg images not checked: see above" >&2
  fi
}

# Registry retention, when (README): Gitea's cleanup_packages job runs once a night at 03:10 local
# time (the container's /etc/localtime, America/Chicago) and never at start (operator, 2026-11-06;
# the time moved from 01:30 on 2026-11-20 so it clears theOrg's deploy-all in CST and CDT, README).
# Gitea's defaults are @midnight and at every start, and each run held the sqlite database for 6-15
# min, 2-4 times a night (asyla hub backlog 2026-11-06-hosts-gitea-nightly-package-cleanup-locks-
# the-forge). Gitea 1.27.3 reads [cron.cleanup_packages] RUN_AT_START and SCHEDULE; a 5-field
# SCHEDULE is a standard crontab, minute first. Gitea reads app.ini only at start, so the change
# applies at its next start (the nightly backup's stop and start); cron-config never restarts it.
# ENABLED is not managed: its default is true, and verify warns if the section turns it off.
GITEA_CRON_SECTION="cron.cleanup_packages"
GITEA_CRON_SETTINGS=("RUN_AT_START=false" "SCHEDULE=10 3 * * *")

# cron_ini check|apply [container StartedAt]: check prints the managed keys' values and warns on
# drift (always exit 0); apply sets them, changing no other line: a timestamped backup beside
# app.ini first (same owner, mode and times), then a temp file in the same directory renamed over
# it, with app.ini's owner, group and mode. Prints only the managed keys' values, never any other
# app.ini content (it holds Gitea's secrets).
cron_ini() {
  python3 - "$1" "$GITEA_APP_INI" "$GITEA_CRON_SECTION" "${2:-}" "${GITEA_CRON_SETTINGS[@]}" <<'PY'
import datetime, os, re, sys, tempfile, time

mode, path, section, started = sys.argv[1:5]
want = dict(a.split("=", 1) for a in sys.argv[5:])
# Gitea's defaults for this job (services/cron/tasks_basic.go, registerCleanupPackages).
DEFAULTS = {"ENABLED": "true", "RUN_AT_START": "true", "SCHEDULE": "@midnight"}
TRUE = {"1", "t", "true", "y", "yes", "on"}   # go-ini's Bool() true words, lower-cased
HEADER = re.compile(r"^\s*\[\s*([^\]]*?)\s*\]\s*$")
KEYLINE = re.compile(r"^\s*([^=:\s;#\[][^=:]*?)\s*[=:]\s*(.*?)\s*$")
where = f"app.ini [{section}]"

def show(k, v):
    return repr(v) if v is not None else f"unset (Gitea's default {DEFAULTS.get(k, '?')})"

def fail(msg):
    level = "WARN" if mode == "check" else "ERROR"
    print(f"[{level}] {msg}", file=sys.stderr)
    sys.exit(0 if mode == "check" else 1)

try:
    with open(path, "rb") as f:
        st = os.fstat(f.fileno())
        raw = f.read()
except OSError as e:
    fail(f"Could not read {path}: {e.strerror}; nothing changed" if mode == "apply"
         else f"Could not read {path}: {e.strerror}")

# Lines end at \n only, as go-ini reads them (str.splitlines would also split at \f, \x1c, U+2028).
lines = re.findall(r"[^\n]*\n|[^\n]+\Z", raw.decode("utf-8", "surrogateescape"))
nl = "\r\n" if lines and lines[0].endswith("\r\n") else "\n"

# The section's key lines, wherever it appears; go-ini merges repeats and the last value wins.
found, keylines, first, last_in_first = {}, [], None, None
cur, in_first = None, False
for i, line in enumerate(lines):
    s = line.rstrip("\r\n")
    m = HEADER.match(s)
    if m:
        cur = m.group(1)
        in_first = cur == section and first is None
        if in_first:
            first = last_in_first = i
        continue
    if cur != section:
        continue
    m = KEYLINE.match(s)
    if not m:
        continue
    found[m.group(1)] = m.group(2)
    keylines.append((i, m.group(1), m.group(2)))
    if in_first:
        last_in_first = i

drift = [k for k, v in want.items() if found.get(k) != v]
enabled = found.get("ENABLED")
enabled_off = enabled is not None and enabled.lower() not in TRUE

if mode == "check":
    if drift:
        print(f"[WARN] {where} differs from the README (Registry retention): "
              + "; ".join(f"{k} is {show(k, found.get(k))}, want {want[k]!r}" for k in drift)
              + "; gitea.sh cron-config sets it", file=sys.stderr)
    else:
        print(f"[INFO] {where}: " + ", ".join(f"{k} = {v}" for k, v in want.items())
              + " as in the README")
        if started:
            try:
                t = datetime.datetime.strptime(started[:19], "%Y-%m-%dT%H:%M:%S")
                t = t.replace(tzinfo=datetime.timezone.utc).timestamp()
            except ValueError:
                t = None
            if t is not None and st.st_mtime > t:
                print(f"[INFO] app.ini changed after Gitea started ({started[:19]}Z): "
                      "the running Gitea has the old schedule until its next start")
    if enabled_off:
        print(f"[WARN] {where} ENABLED is {enabled!r}: the cleanup job does not run, so the "
              "registry is not pruned", file=sys.stderr)
    sys.exit(0)

# apply
new = list(lines)
for i, k, v in keylines:
    if k in want and v != want[k]:
        eol = lines[i][len(lines[i].rstrip("\r\n")):]
        new[i] = f"{k} = {want[k]}{eol or nl}"
missing = [k for k in want if k not in found]
if first is None:
    if new and not new[-1].endswith("\n"):
        new[-1] += nl
    if new and new[-1].strip():
        new.append(nl)
    new.append(f"[{section}]{nl}")
    new += [f"{k} = {want[k]}{nl}" for k in want]
elif missing:
    if not new[last_in_first].endswith("\n"):
        new[last_in_first] += nl
    new[last_in_first + 1:last_in_first + 1] = [f"{k} = {want[k]}{nl}" for k in missing]

if new == lines:
    print(f"[INFO] {where} already set: " + ", ".join(f"{k} = {v}" for k, v in want.items())
          + "; nothing changed, Gitea not restarted")
else:
    data = "".join(new).encode("utf-8", "surrogateescape")
    d = os.path.dirname(os.path.abspath(path))
    perm = st.st_mode & 0o7777
    tmp = bak = None
    try:
        # The temp file first: if this user cannot give it app.ini's owner, stop before any write.
        fd, tmp = tempfile.mkstemp(prefix=".app.ini.", suffix=".tmp", dir=d)
        with os.fdopen(fd, "wb") as f:
            os.fchown(f.fileno(), st.st_uid, st.st_gid)
            os.fchmod(f.fileno(), perm)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        bak = f"{path}.bak-{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}"
        fd = os.open(bak, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            os.fchown(f.fileno(), st.st_uid, st.st_gid)
            os.fchmod(f.fileno(), perm)
            f.write(raw)
            f.flush()
            os.fsync(f.fileno())
        os.utime(bak, ns=(st.st_atime_ns, st.st_mtime_ns))
        now = os.stat(path)
        if (now.st_ino, now.st_size, now.st_mtime_ns) != (st.st_ino, st.st_size, st.st_mtime_ns):
            raise RuntimeError("app.ini changed while this ran")
        os.replace(tmp, path)
        tmp = None
    except (OSError, RuntimeError) as e:
        for p in (tmp, bak):
            if p:
                try:
                    os.unlink(p)
                except OSError:
                    pass
        why = f"{e.strerror} ({e.filename})" if isinstance(e, OSError) and e.strerror else str(e)
        fail(f"Could not write {path}: {why}; app.ini not changed")
    try:   # make the rename durable; app.ini is already replaced either way
        dfd = os.open(d, os.O_RDONLY)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    except OSError:
        pass
    for k in want:
        if found.get(k) != want[k]:
            print(f"[INFO] {where} {k}: {show(k, found.get(k))} -> {want[k]!r}")
    print(f"[INFO] Backup of the previous app.ini: {bak}")
    print("[INFO] Gitea reads app.ini at start: this applies at Gitea's next start (gitea.sh "
          "backup stops and starts it nightly). Gitea was not restarted.")
if enabled_off:
    print(f"[WARN] {where} ENABLED is {enabled!r}: the cleanup job does not run; not changed "
          "(set it to true by hand if that was not intended)", file=sys.stderr)
PY
}

check_cron_config() {
  local started
  started="$(docker inspect -f '{{.State.StartedAt}}' gitea 2>/dev/null)" || started=""
  cron_ini check "$started" || echo "[WARN] Could not check $GITEA_APP_INI [$GITEA_CRON_SECTION]" >&2
}

# Keycloak login source (asyla #645; theOrg people's access piece 10): an OAuth2 source "keycloak",
# provider OpenID Connect, beside the local login, which stays. README, "Sign-in through Keycloak".
# oidc-plan prints what oidc-apply would change and changes nothing; oidc-apply makes it so, and a
# second run changes nothing. Both read the client secret as the first line of stdin
# (scripts/app_switch.sh d04 gitea oidc-plan|oidc-apply GITEA_OIDC_CLIENT_SECRET).
#
# The secret is on no ssh or docker command line, but it is in the in-container gitea CLI's argv,
# which d04's process list and /proc show while that CLI runs (an accepted exception to "no secret
# in argv", asyla #645). Gitea's `admin auth add-oauth`/`update-oauth` take it only
# as --secret (cmd/admin_auth_oauth.go, v1.27.3 and v28.4.0; no env or file source), so it goes as
# Gitea's Helm chart passes it: by environment-variable name. `GITEA_OIDC_SECRET=... docker exec -e
# GITEA_OIDC_SECRET` puts the value only in the docker CLI's environment, and `sh -c` inside the
# container expands it into the short-lived gitea CLI's argv there (accepted). add-oauth sets it at
# creation; update-oauth gets --secret only when the stored one differs. The stored one is compared
# read-only, by SQL on sqlite3's stdin, so a second apply changes nothing. Gitea issue #8764 asks for
# env input; asyla #1687 is the upgrade to v28.x. The running Gitea registers a source it does not know on the first
# sign-in with it (routers/web/auth/oauth.go SignInOAuth: "no provider for" -> ResetOAuth2, from the
# DB), so a new source needs no restart. A change to a source it already registered (at start or
# first use) applies at Gitea's next start (the nightly backup stops and starts it); never restarted here.
OIDC_NAME="keycloak"
OIDC_KEY="gitea"
OIDC_ISSUER="https://id.asyla.org/realms/theorg"
OIDC_DISCOVERY_URL="$OIDC_ISSUER/.well-known/openid-configuration"
OIDC_SCOPES="openid profile email"
OIDC_GROUP_CLAIM="groups"
OIDC_ADMIN_GROUP="forge-admin"
GITEA_DB="/data/gitea/gitea.db"
# Keycloak's client secrets are URL-safe tokens; nothing else (no quote, space or backslash) can
# reach the SQL below.
OIDC_CLIENT_VALUE_PATTERN='^[A-Za-z0-9._~+/=-]{16,200}$'   # {m,n} under 255: BSD regex's RE_DUP_MAX

gitea_cli() {
  docker exec -u git gitea gitea "$@" </dev/null
}

# gitea_cli_secret VALUE SUBCOMMAND ARGS...: `gitea admin auth SUBCOMMAND ARGS... --secret=VALUE` in
# the container. VALUE reaches docker by environment-variable name only (-e NAME, no =value), so it
# is not on the docker command line; sh -c expands it inside the container into the gitea CLI's
# argv, which d04's process list shows while it runs (accepted, asyla #645). One token, so a VALUE
# that starts with - is never read as a flag.
gitea_cli_secret() {
  local value="$1"
  shift
  GITEA_OIDC_SECRET="$value" docker exec -u git -e GITEA_OIDC_SECRET gitea \
    sh -c 'exec gitea admin auth "$@" --secret="$GITEA_OIDC_SECRET"' sh "$@" </dev/null
}

# sqlite3 read-only, with the SQL on stdin (never in an argv): compares the stored client secret.
gitea_sql_stdin() {
  docker exec -i -u git gitea sqlite3 -readonly -cmd ".timeout 5000" "$GITEA_DB"
}

# The flags for add-oauth/update-oauth, one token per line: every value but the secret, including
# every value oidc_review compares, so update-oauth (which changes only the flags it is given:
# c.IsSet in cmd/admin_auth_oauth.go) also clears one that drifted. An empty value is still set.
# group-team-map-removal is a BoolFlag, so its false is one token, --flag=false.
oidc_flags() {
  local s
  printf '%s\n' --name "$OIDC_NAME" --provider openidConnect --key "$OIDC_KEY" \
    --auto-discover-url "$OIDC_DISCOVERY_URL" --group-claim-name "$OIDC_GROUP_CLAIM" \
    --admin-group "$OIDC_ADMIN_GROUP" --icon-url "" --required-claim-name "" \
    --required-claim-value "" --restricted-group "" --group-team-map "" \
    --group-team-map-removal=false
  for s in $OIDC_SCOPES; do printf '%s\n' --scopes "$s"; done
}

# oidc_state: the source named $OIDC_NAME as one JSON line, its cfg without ClientSecret; empty when
# there is none. The SQL holds no secret, so it can be an argv.
oidc_state() {
  gitea_sql_ro "select json_object('id', id, 'type', type, 'active', is_active, 'tfp', two_factor_policy, 'cfg', json(json_remove(cfg, '\$.ClientSecret'))) from login_source where name = '$OIDC_NAME';"
}

# oidc_secret_matches ID SECRET: prints 1 when the stored ClientSecret equals SECRET, else 0.
# sqlite3's stderr is dropped: an error message could quote the SQL, which holds the secret.
oidc_secret_matches() {
  printf "select coalesce(json_extract(cfg, '\$.ClientSecret') = '%s', 0) from login_source where id = %d;\n" "$2" "$1" \
    | gitea_sql_stdin 2>/dev/null \
    || { echo "[ERROR] sqlite3 failed reading the stored client secret (its message is not shown: it could quote the secret)" >&2; return 1; }
}

# oidc_review STATE_JSON: compares the source with the wanted values and checks the settings an SSO
# sign-in depends on. Prints the review; its last line is ACTION=add|update|none, or ACTION=refuse.
# Reads only the named keys of app.ini (it holds Gitea's secrets) and the discovery document.
oidc_review() {
  local disc
  disc="$(docker exec gitea curl -sf --max-time 15 "$OIDC_DISCOVERY_URL" </dev/null 2>/dev/null)" || disc=""
  python3 - "$1" "$GITEA_APP_INI" "$disc" "$OIDC_ISSUER" "$(oidc_flags)" <<'PY'
import json, re, sys

state, ini_path, disc, issuer, flags = sys.argv[1:6]
refuse = []

# Settings an SSO sign-in depends on (docs.gitea.com/1.27 config cheat sheet; modules/setting/oauth2.go).
HEADER = re.compile(r"^\s*\[\s*([^\]]*?)\s*\]\s*$")
KEYLINE = re.compile(r"^\s*([^=:\s;#\[][^=:]*?)\s*[=:]\s*(.*?)\s*$")
WANT_KEYS = {("service", "DISABLE_REGISTRATION"), ("oauth2_client", "ENABLE_AUTO_REGISTRATION"),
             ("oauth2_client", "ACCOUNT_LINKING"), ("oauth2_client", "USERNAME")}
ini, cur = {}, None
try:
    with open(ini_path, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = HEADER.match(line.rstrip("\r\n"))
            if m:
                cur = m.group(1)
                continue
            m = KEYLINE.match(line.rstrip("\r\n"))
            if m and (cur, m.group(1)) in WANT_KEYS:
                ini[(cur, m.group(1))] = m.group(2)
except OSError as e:
    refuse.append(f"cannot read {ini_path}: {e.strerror}")

def ini_value(raw):
    """The value as go-ini reads it: surrounding quotes, then an inline comment, then whitespace."""
    v = raw.strip()
    if v[:1] in ('"', "`") and v.find(v[0], 1) > 0:   # go-ini: up to the last matching quote
        return v[1:v.rfind(v[0])]
    for c in (" ;", " #", "\t;", "\t#"):
        i = v.find(c)
        if i >= 0:
            v = v[:i]
    v = v.strip()
    if len(v) > 1 and v[0] == v[-1] and v[0] in "\"'":
        v = v[1:-1]
    return v

# Fail closed: anything but a literal go-ini reads the safe way is refused.
TRUE = {"1", "t", "true", "y", "yes", "on"}
FALSE = {"0", "f", "false", "n", "no", "off"}
vals = {k: ini_value(v) for k, v in ini.items()}
def shown_ini(k):
    return repr(vals[k]) if k in vals else "unset"
reg_k, auto_k, link_k = (("service", "DISABLE_REGISTRATION"), ("oauth2_client", "ENABLE_AUTO_REGISTRATION"),
                         ("oauth2_client", "ACCOUNT_LINKING"))
print(f"[INFO] app.ini [service] DISABLE_REGISTRATION = {shown_ini(reg_k)}")
print(f"[INFO] app.ini [oauth2_client] ENABLE_AUTO_REGISTRATION = {shown_ini(auto_k)}; "
      f"ACCOUNT_LINKING = {shown_ini(link_k)}")
if vals.get(reg_k, "").lower() not in TRUE:
    refuse.append(f"[service] DISABLE_REGISTRATION is {shown_ini(reg_k)}, not a true literal (1 t true y yes on): "
                  "an SSO sign-in could register a new account")
if auto_k in vals and vals[auto_k].lower() not in FALSE:
    refuse.append(f"[oauth2_client] ENABLE_AUTO_REGISTRATION is {shown_ini(auto_k)}, not unset or a false literal "
                  "(0 f false n no off): an SSO sign-in could create an account")
if link_k in vals and vals[link_k] not in ("login", "disabled"):
    refuse.append(f"[oauth2_client] ACCOUNT_LINKING is {shown_ini(link_k)}, not unset, login or disabled: "
                  "auto would let a matching name or email take over an account")
if not refuse and vals.get(link_k, "login") == "login":
    print("[INFO] So an SSO sign-in creates no account: an unlinked one gets Gitea's link page, where the "
          "local password links it once (ACCOUNT_LINKING login)")
elif not refuse:
    print("[INFO] So an SSO sign-in creates no account (registration and auto-registration off)")

# Discovery, fetched from inside the gitea container: the CLI and the server both need it.
try:
    got = json.loads(disc).get("issuer") if disc else None
except ValueError:
    got = None
if got == issuer:
    print(f"[INFO] Discovery from the gitea container: issuer {got}")
else:
    refuse.append(f"the gitea container could not read the discovery document with issuer {issuer} (got {got!r})")

# The wanted source, from the same flags the CLI gets: "--flag value" pairs, or one "--flag=value"
# token; a value may be empty.
f = flags.split("\n")
pairs, i = [], 0
while i < len(f):
    if "=" in f[i] and f[i].startswith("--"):
        pairs.append(tuple(f[i].split("=", 1)))
        i += 1
    else:
        pairs.append((f[i], f[i + 1]))
        i += 2
val = {k: v for k, v in pairs if k != "--scopes"}
want = {
    "Provider": val["--provider"], "ClientID": val["--key"],
    "OpenIDConnectAutoDiscoveryURL": val["--auto-discover-url"],
    "Scopes": [v for k, v in pairs if k == "--scopes"],
    "GroupClaimName": val["--group-claim-name"], "AdminGroup": val["--admin-group"],
    "RestrictedGroup": val["--restricted-group"], "RequiredClaimName": val["--required-claim-name"],
    "RequiredClaimValue": val["--required-claim-value"], "GroupTeamMap": val["--group-team-map"],
    "GroupTeamMapRemoval": val["--group-team-map-removal"].lower() in ("1", "t", "true"),
    "IconURL": val["--icon-url"],
}
shown = " ".join(a if a.startswith("--") else repr(a) if a == "" or " " in a else a for a in f)

if not state.strip():
    action = "add"
    print(f"[PLAN] No login source named {val['--name']!r}: add it (OpenID Connect, active)")
    print(f"[PLAN]   gitea admin auth add-oauth {shown}")
else:
    s = json.loads(state)
    print(f"[INFO] Login source {val['--name']!r} exists: id {s['id']}, type {s['type']}, active {s['active']}")
    if s["type"] != 6:
        refuse.append(f"source {val['--name']!r} (id {s['id']}) is type {s['type']}, not OAuth2 (6); not touched")
        action = "update"
    else:
        cfg = s["cfg"] if isinstance(s["cfg"], dict) else json.loads(s["cfg"] or "{}")
        # An absent key is Go's zero value ("", [], false), as Gitea reads it.
        diff = [(k, cfg.get(k), v) for k, v in want.items()
                if (cfg.get(k) if cfg.get(k) is not None else type(v)()) != v]
        if s["active"] != 1:
            diff.append(("is_active", s["active"], 1))
        if s["tfp"] != "":
            diff.append(("two_factor_policy", s["tfp"], ""))
        if diff:
            action = "update"
            for k, old, new in diff:
                print(f"[PLAN]   {k}: {old!r} -> {new!r}")
            print(f"[PLAN]   gitea admin auth update-oauth --id {s['id']} {shown}")
            if s["active"] != 1:
                refuse.append("the source is inactive; the CLI cannot activate it (Site Administration does)")
        else:
            action = "none"
            print("[INFO] Every value but the secret is as wanted")

for r in refuse:
    print(f"[ERROR] {r}", file=sys.stderr)
print("ACTION=refuse" if refuse else f"ACTION={action}")
PY
}

# do_oidc plan|apply: the client secret is the first line of stdin.
oidc_id() {
  python3 -c 'import json,sys; print(json.loads(sys.argv[1])["id"])' "$1"
}

do_oidc() {
  local mode="$1" secret="" state review action after id="" same=0 f flags=()
  IFS= read -r secret || true
  if ! [[ "$secret" =~ $OIDC_CLIENT_VALUE_PATTERN ]]; then
    secret=""
    echo "[ERROR] oidc-$mode needs Keycloak's client secret for '$OIDC_KEY' as the first line of stdin (16-200 URL-safe characters): scripts/app_switch.sh d04 gitea oidc-$mode GITEA_OIDC_CLIENT_SECRET" >&2
    exit 2
  fi
  while IFS= read -r f; do flags+=("$f"); done < <(oidc_flags)
  echo "[INFO] Login sources now (gitea admin auth list):"
  gitea_cli admin auth list | sed 's/^/         /'
  state="$(oidc_state)" || { echo "[ERROR] Could not read login_source" >&2; exit 1; }
  review="$(oidc_review "$state")" || { echo "[ERROR] Review failed" >&2; exit 1; }
  printf '%s\n' "$review" | grep -v '^ACTION=' || true
  action="$(printf '%s\n' "$review" | sed -n 's/^ACTION=//p' | tail -1)"
  case "$action" in
    add|update|none) ;;
    *) echo "[ERROR] oidc-$mode stops here (see above); nothing changed" >&2; exit 1 ;;
  esac

  if [ -n "$state" ]; then
    id="$(oidc_id "$state")" || { echo "[ERROR] Could not read the id of source $OIDC_NAME" >&2; exit 1; }
    same="$(oidc_secret_matches "$id" "$secret")" || { echo "[ERROR] Could not compare the client secret" >&2; exit 1; }
  fi
  if [ "$same" = "1" ]; then
    echo "[INFO] ClientSecret: the stored one is the given one"
  elif [ -z "$state" ]; then
    echo "[PLAN] ClientSecret: passed as --secret to the gitea CLI inside the container (not on the ssh or docker command line; visible in d04's process list while that CLI runs: an accepted exception, asyla #645)"
  else
    echo "[PLAN] ClientSecret: differs from the given one; update-oauth --secret, passed to the gitea CLI inside the container (not on the ssh or docker command line; visible in d04's process list while that CLI runs: an accepted exception, asyla #645)"
  fi
  if [ "$action" = "none" ] && [ "$same" = "1" ]; then
    echo "[INFO] Nothing to change"
    return 0
  fi
  if [ "$mode" = "plan" ]; then
    echo "[INFO] Plan only: nothing changed. oidc-apply makes the changes above."
    return 0
  fi

  # add-oauth always takes --secret; update-oauth only when the stored one differs, and with no
  # other flag when only the secret differs (update-oauth changes only the flags it is given).
  case "$action" in
    add)
      gitea_cli_secret "$secret" add-oauth "${flags[@]}" \
        || { echo "[ERROR] add-oauth failed (Gitea deletes a source it cannot register)" >&2; exit 1; } ;;
    update)
      if [ "$same" = "1" ]; then
        gitea_cli admin auth update-oauth --id "$id" "${flags[@]}"
      else
        gitea_cli_secret "$secret" update-oauth --id "$id" "${flags[@]}"
      fi || { echo "[ERROR] update-oauth failed" >&2; exit 1; } ;;
    none)
      gitea_cli_secret "$secret" update-oauth --id "$id" || { echo "[ERROR] update-oauth --secret failed" >&2; exit 1; } ;;
  esac
  state="$(oidc_state)" || { echo "[ERROR] Could not read login_source after $action" >&2; exit 1; }
  [ -n "$state" ] || { echo "[ERROR] No source named $OIDC_NAME after $action" >&2; exit 1; }
  id="$(oidc_id "$state")" || { echo "[ERROR] Could not read the id of source $OIDC_NAME after $action" >&2; exit 1; }
  [ "$same" = "1" ] || echo "[INFO] ClientSecret passed to Gitea as --secret for source $id (in the in-container gitea CLI's argv, visible in d04's process list while it ran: an accepted exception, asyla #645)"

  # Converged? Re-read the source and review it again: every value as wanted and the stored secret
  # the given one, or exit 1.
  state="$(oidc_state)" || { echo "[ERROR] Could not re-read login_source after $action" >&2; exit 1; }
  review="$(oidc_review "$state" 2>&1)" || { echo "[ERROR] Review after $action failed" >&2; exit 1; }
  after="$(printf '%s\n' "$review" | sed -n 's/^ACTION=//p' | tail -1)"
  same="$(oidc_secret_matches "$id" "$secret")" || same="failed"
  secret=""
  if [ "$after" != "none" ] || [ "$same" != "1" ]; then
    printf '%s\n' "$review" | grep -E '^\[(PLAN|ERROR)\]' >&2 || true
    echo "[ERROR] oidc-apply did not converge: the re-read source still needs '$after', and the stored secret matches the given one: '$same' (want 'none' and '1'); oidc-plan shows what remains" >&2
    exit 1
  fi
  echo "[INFO] Re-read source $id: every value is as wanted and the stored secret is the given one"
  if [ "$action" = "add" ]; then
    echo "[INFO] New source: the running Gitea loads it from the database at its first sign-in; not restarted"
  else
    echo "[INFO] Changed an existing source: the running Gitea keeps what it registered until its next start (the nightly backup stops and starts it); not restarted here"
  fi
  echo "[INFO] Login sources now (gitea admin auth list):"
  gitea_cli admin auth list | sed 's/^/         /'
}

# Retire a user's local password (asyla #1988; README "Retire the local password"): sign-in through
# the Keycloak source only. Gitea 1.27.3 cannot clear a password: the CLI's change-password requires
# one (cmd/admin_user_change_password.go), the admin API skips an empty one (optional.FromNonDefault,
# routers/api/v1/admin/user.go:198), and an OAuth2 source still checks the stored one
# (services/auth/source/oauth2/source_authenticate.go). prohibit_login would block SSO too. So
# local-password-retire sets an unrecoverable random value, made here and never stored or shown.
#
# No value is in any argv, output, file or log, on d04 or elsewhere (d04's /proc has no hidepid):
# - the admin credential is a short-lived write:admin token for $LPW_ADMIN, minted by the gitea CLI
#   in the container and read from its stdout into a shell variable (`--raw`); the API calls go to
#   Gitea's own listener from inside the container, with curl's whole config (token header, JSON
#   body) on its stdin (`curl -K -`), written by bash's printf builtin;
# - the API is PATCH /api/v1/admin/users/{name} (EditUserOption: source_id, login_name, password,
#   must_change_password; modules/structs/admin_user.go:41-55). must_change_password is sent as
#   false: when omitted it is left as it was (optional.FromPtr, admin/user.go:199;
#   services/user/update.go:232-234). source_id 0 changes nothing (FromNonDefault, :196);
# - the token then deletes itself: DELETE /api/v1/token (routers/api/v1/api.go:1040-1042,
#   token/token.go:55-77; reqToken only, no scope, no basic auth). It is checked gone in
#   access_token. The CLI has no revoke, and no DB write is used (operator, asyla #645).
# - the SQL is an argv (sqlite3 -readonly) and holds only names checked against LPW_NAME_RE.
# After a retire, the user's access tokens still authenticate (services/auth/basic.go:89-107, OAuth2
# token header likewise), SSH keys are untouched, and only remember-me sessions end
# (services/user/update.go:243-244). local-password-set is the undo: the new password is stdin's
# first line (scripts/app_switch.sh d04 gitea local-password-set GITEA_LOCAL_PASSWORD).
# The user is fixed here, reviewed in git: no switch takes a user ARG.
LPW_USER="shepner"     # the account whose local password is retired or set
LPW_ADMIN="shepner"    # the site admin whose short-lived token makes the API calls
LPW_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$'
LPW_API="http://127.0.0.1:3000/api/v1"   # Gitea's listener, from inside the container
LPW_RANDOM_BYTES=48                       # 64 base64 characters
LPW_TOK=""        # the temporary token: in this shell only, never exported, printed or in an argv
LPW_TNAME=""
LPW_ADMIN_ID=""

# lpw_row NAME: "id|is_active|prohibit_login|login_type|login_source|must_change_password|is_admin|login_name"
# of the individual user NAME, empty when none. NAME matched LPW_NAME_RE: the SQL holds no quote.
lpw_row() {
  gitea_sql_ro "select id || '|' || coalesce(is_active, 0) || '|' || coalesce(prohibit_login, 0) || '|' || coalesce(login_type, 0) || '|' || coalesce(login_source, 0) || '|' || coalesce(must_change_password, 0) || '|' || coalesce(is_admin, 0) || '|' || coalesce(login_name, '') from \"user\" where lower_name = lower('$1') and coalesce(type, 0) = 0;"
}

# lpw_link UID: the user's links to the active OAuth2 (type 6) source named $OIDC_NAME.
lpw_link() {
  gitea_sql_ro "select count(*) from external_login_user e join login_source s on s.id = e.login_source_id where e.user_id = $1 and s.name = '$OIDC_NAME' and s.type = 6 and s.is_active = 1;"
}

# lpw_salt UID: the password salt, compared before and after a set; never printed.
lpw_salt() {
  gitea_sql_ro "select coalesce(salt, '') from \"user\" where id = $1;"
}

# lpw_esc VALUE: VALUE with \ and " backslash-escaped (JSON strings and curl's config quoting both
# take that form). Bash builtins only: VALUE is in no argv. A loop, not ${s//"\\"/...}: bash 3.2
# keeps the quotes of a quoted replacement in the result.
lpw_esc() {
  local s="$1" out="" c i
  for ((i = 0; i < ${#s}; i++)); do
    c="${s:i:1}"
    case "$c" in '\' | '"') out+='\' ;; esac
    out+="$c"
  done
  printf '%s' "$out"
}

# lpw_api METHOD PATH [JSON]: one call to Gitea's API from inside the container, as $LPW_TOK. curl's
# config, the token header and the body included, is on its stdin (curl -K -); printf is a bash
# builtin, so no value is in an argv. Prints the response body, then a line with the HTTP status.
lpw_api() {
  {
    printf 'url = "%s%s"\nrequest = "%s"\nheader = "Authorization: token %s"\n' "$LPW_API" "$2" "$1" "$LPW_TOK"
    if [ -n "${3:-}" ]; then
      printf 'header = "Content-Type: application/json"\ndata = "%s"\n' "$(lpw_esc "$3")"
    fi
    printf 'silent\nshow-error\nmax-time = 30\nwrite-out = "\\n%%{http_code}"\n'
  } | docker exec -i -u git gitea curl -K -
}

# lpw_drop_token: deletes the temporary token with itself (DELETE /api/v1/token) and checks that
# access_token has no row of that name. On failure, says how to delete it on the web; never a DB write.
# With no token in hand but a name set (a signal landed after Gitea made the token and before the
# command substitution returned it), it counts rows of that name and, if any, says the same.
lpw_drop_token() {
  local resp code left
  if [ -z "$LPW_TOK" ]; then
    [ -n "$LPW_TNAME" ] && [ -n "$LPW_ADMIN_ID" ] || return 0
    left="$(gitea_sql_ro "select count(*) from access_token where uid = $LPW_ADMIN_ID and name = '$LPW_TNAME';")" || left="unknown"
    [ "$left" = "0" ] && return 0
    echo "[ERROR] Temporary token '$LPW_TNAME' may remain (stopped before its value was read, so it could not delete itself; rows of that name: $left). Delete it on the web: sign in as $LPW_ADMIN, Settings > Applications, token '$LPW_TNAME'" >&2
    return 1
  fi
  resp="$(lpw_api DELETE /token 2>&1)" || true
  LPW_TOK=""
  code="${resp##*$'\n'}"
  left="$(gitea_sql_ro "select count(*) from access_token where uid = $LPW_ADMIN_ID and name = '$LPW_TNAME';")" || left="unknown"
  if [ "$code" = "204" ] && [ "$left" = "0" ]; then
    echo "[INFO] Temporary token '$LPW_TNAME' deleted (DELETE /api/v1/token: 204; no access_token row of that name)"
    return 0
  fi
  echo "[ERROR] Temporary token '$LPW_TNAME' may remain (DELETE /api/v1/token: '$code'; rows of that name: $left). Delete it on the web: sign in as $LPW_ADMIN, Settings > Applications, token '$LPW_TNAME'" >&2
  return 1
}

# lpw_review MODE: the read-only checks for plan|retire|set. Prints what it finds; returns 1 when the
# user or the admin cannot be used. Sets LPW_ID, LPW_SRC, LPW_LNAME, LPW_ISADMIN, LPW_ADMIN_ID.
lpw_review() {
  local mode="$1" row a b c d e f g n link src toks admin_row
  for n in "$LPW_USER" "$LPW_ADMIN"; do
    [[ "$n" =~ $LPW_NAME_RE ]] || { echo "[ERROR] '$n' is not a plain user name ($LPW_NAME_RE)" >&2; return 1; }
  done
  row="$(lpw_row "$LPW_USER")" || { echo "[ERROR] Could not read user '$LPW_USER'" >&2; return 1; }
  [ -n "$row" ] || { echo "[ERROR] No user '$LPW_USER'" >&2; return 1; }
  IFS='|' read -r LPW_ID a b c LPW_SRC d LPW_ISADMIN LPW_LNAME <<< "$row"
  echo "[INFO] User '$LPW_USER': id $LPW_ID, active $a, prohibit_login $b, login_type $c, login_source $LPW_SRC, must_change_password $d, site admin $LPW_ISADMIN"
  [ "$a" = "1" ] || { echo "[ERROR] User '$LPW_USER' is not active" >&2; return 1; }
  [ "$b" = "0" ] || { echo "[ERROR] User '$LPW_USER' is prohibited from signing in" >&2; return 1; }
  # A local user (login_type 0 or 1, login_source 0): Gitea sets a password only for a local or OAuth2
  # user (services/user/update.go:212), and this keeps the account's own source as it is.
  if [ "$LPW_SRC" != "0" ] || { [ "$c" != "0" ] && [ "$c" != "1" ]; }; then
    echo "[ERROR] User '$LPW_USER' is not a local account (login_source $LPW_SRC, login_type $c); not changed" >&2
    return 1
  fi
  case "$LPW_LNAME" in *[[:cntrl:]]*) echo "[ERROR] User '$LPW_USER' login_name holds a control character" >&2; return 1 ;; esac
  src="$(gitea_sql_ro "select count(*) from login_source where name = '$OIDC_NAME' and type = 6 and is_active = 1;")" || src=""
  link="$(lpw_link "$LPW_ID")" || link=""
  echo "[INFO] Active OAuth2 source '$OIDC_NAME': ${src:-unreadable}; links from '$LPW_USER' to it: ${link:-unreadable}"
  if [ "$mode" != "set" ] && { [ "$src" != "1" ] || [ -z "$link" ] || [ "$link" = "0" ]; }; then
    echo "[ERROR] '$LPW_USER' has no link to the active Keycloak source '$OIDC_NAME' (external_login_user): retiring the local password would lock it out. Sign in through Keycloak and link the account first" >&2
    return 1
  fi
  toks="$(gitea_sql_ro "select name from access_token where uid = $LPW_ID order by id;")" || { echo "[ERROR] Could not read access_token" >&2; return 1; }
  echo "[INFO] Access tokens of '$LPW_USER' (names only; they keep working): ${toks:-none}" | tr '\n' ' '
  echo
  e="$(gitea_sql_ro "select count(*) from two_factor where uid = $LPW_ID;")" || e="unreadable"
  f="$(gitea_sql_ro "select count(*) from webauthn_credential where user_id = $LPW_ID;")" || f="unreadable"
  echo "[INFO] 2FA (TOTP) enrolled: $e; WebAuthn keys: $f"

  # The admin whose token calls the API: active, allowed, site admin, and not must-change-password
  # (every API call by such a user gets 403: routers/api/v1/api.go:886-891).
  if [ "$LPW_ADMIN" = "$LPW_USER" ]; then
    admin_row="$row"
  else
    admin_row="$(lpw_row "$LPW_ADMIN")" || admin_row=""
  fi
  IFS='|' read -r LPW_ADMIN_ID a b c e f g n <<< "$admin_row"
  if [ -z "$admin_row" ] || [ "$a" != "1" ] || [ "$b" != "0" ] || [ "$f" != "0" ] || [ "$g" != "1" ]; then
    echo "[ERROR] '$LPW_ADMIN' cannot make the API calls: it must exist, be active, not prohibited, a site admin, and not must-change-password (row: ${admin_row%|*})" >&2
    return 1
  fi
  echo "[INFO] API calls as site admin '$LPW_ADMIN' (id $LPW_ADMIN_ID), with a temporary token"
}

# do_local_password plan|retire|set. set reads the new password from stdin's first line.
do_local_password() {
  local mode="$1" pw="" salt0 salt1 mcp0 body resp code row a b c d e f g n link i=0
  if [ "$mode" = "set" ]; then
    IFS= read -r pw || true
    if [ -z "$pw" ] || [ "${#pw}" -gt 255 ] || [[ "$pw" =~ [[:cntrl:]] ]]; then
      pw=""
      echo "[ERROR] local-password-set needs the new password as the first line of stdin (1-255 characters, no control characters): scripts/app_switch.sh d04 gitea local-password-set GITEA_LOCAL_PASSWORD" >&2
      exit 2
    fi
  fi
  lpw_review "$mode" || { echo "[ERROR] local-password-$mode stops here (see above); nothing changed" >&2; exit 1; }
  local what="an unrecoverable random value ($LPW_RANDOM_BYTES bytes from d04's /dev/urandom, base64, in a shell variable only)"
  [ "$mode" = "set" ] && what="the value given on stdin"
  echo "[PLAN] local-password-$mode: (1) mint a temporary write:admin token for '$LPW_ADMIN' (gitea admin user generate-access-token --raw, read into a shell variable);" \
    "(2) PATCH $LPW_API/admin/users/$LPW_USER with source_id $LPW_SRC, login_name '$LPW_LNAME', must_change_password false and password = $what, token and body on curl's stdin in the container, want 200;" \
    "(3) re-read: login_source $LPW_SRC, login_name '$LPW_LNAME', must_change_password 0, site admin $LPW_ISADMIN, a new salt$([ "$mode" = "set" ] || printf ", the '%s' link" "$OIDC_NAME");" \
    "(4) delete the token with itself (DELETE $LPW_API/token, want 204) and check it is gone."
  echo "[PLAN] Unchanged: access tokens and SSH keys keep working, 2FA and WebAuthn stay; remember-me sessions end (Gitea deletes them on a password change)."
  if [ "$mode" = "plan" ]; then
    echo "[INFO] Plan only: nothing changed. local-password-retire makes the change above."
    return 0
  fi

  if [ "$mode" = "retire" ]; then
    while [ "$i" -lt 20 ]; do
      i=$((i + 1))
      pw="$(head -c "$LPW_RANDOM_BYTES" /dev/urandom | base64)" || pw=""
      # Gitea's PASSWORD_COMPLEXITY may ask for every class; base64 has + or / for "spec".
      if [ "${#pw}" -ge 64 ] && [[ "$pw" =~ [a-z] ]] && [[ "$pw" =~ [A-Z] ]] && [[ "$pw" =~ [0-9] ]] && [[ "$pw" =~ [+/] ]]; then
        break
      fi
      pw=""
    done
    [ -n "$pw" ] || { echo "[ERROR] Could not make a random value from /dev/urandom; nothing changed" >&2; exit 1; }
  fi
  # The salt and must_change_password before the PATCH, to tell after a non-200 whether Gitea changed
  # the password anyway (EditUser commits UpdateAuth before UpdateUser, which can still fail).
  salt0="$(lpw_salt "$LPW_ID")" || { pw=""; echo "[ERROR] Could not read the user row; nothing changed" >&2; exit 1; }
  row="$(lpw_row "$LPW_USER")" || { pw=""; echo "[ERROR] Could not read the user row; nothing changed" >&2; exit 1; }
  IFS='|' read -r n a b c d mcp0 f g <<< "$row"

  LPW_TNAME="lpw-$mode-$(date -u +%Y%m%dT%H%M%SZ)-$$"
  trap 'lpw_drop_token || true' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  LPW_TOK="$(docker exec -u git gitea gitea admin user generate-access-token -u "$LPW_ADMIN" -t "$LPW_TNAME" --scopes write:admin --raw </dev/null)" || LPW_TOK=""
  if ! [[ "$LPW_TOK" =~ ^[0-9a-f]{40}$ ]]; then
    LPW_TOK="" pw=""
    trap - EXIT TERM INT HUP
    n="$(gitea_sql_ro "select count(*) from access_token where uid = $LPW_ADMIN_ID and name = '$LPW_TNAME';")" || n="unknown"
    echo "[ERROR] Could not mint the temporary token (rows named '$LPW_TNAME': $n; if 1, delete it on the web: $LPW_ADMIN, Settings > Applications); nothing changed" >&2
    exit 1
  fi
  echo "[INFO] Temporary token '$LPW_TNAME' minted (write:admin; value not shown)"

  body="{\"source_id\":$LPW_SRC,\"login_name\":\"$(lpw_esc "$LPW_LNAME")\",\"password\":\"$(lpw_esc "$pw")\",\"must_change_password\":false}"
  resp="$(lpw_api PATCH "/admin/users/$LPW_USER" "$body" 2>&1)" || true
  body=""
  code="${resp##*$'\n'}"
  if [ "$code" != "200" ]; then
    resp="${resp%$'\n'*}"
    resp="${resp//"$pw"/[value]}"
    resp="${resp//"$LPW_TOK"/[token]}"
    pw=""
    echo "[ERROR] PATCH $LPW_API/admin/users/$LPW_USER: HTTP '$code' (want 200): ${resp:0:300}" >&2
    lpw_drop_token || true
    trap - EXIT TERM INT HUP
    # Gitea may have committed the password before failing (or before a timeout, code 000): re-read.
    row="$(lpw_row "$LPW_USER")" || row=""
    IFS='|' read -r n a b c d e f g <<< "$row"
    if ! salt1="$(lpw_salt "$LPW_ID")" || [ -z "$row" ]; then
      salt0="" salt1=""
      echo "[ERROR] local-password-$mode failed, and the user row could not be re-read: whether the password changed is unknown. Check that '$LPW_USER' can sign in as before" >&2
      exit 1
    fi
    if [ "$salt1" != "$salt0" ]; then
      salt0="" salt1=""
      echo "[ERROR] local-password-$mode failed after Gitea stored it: the password WAS changed (salt differs); must_change_password is $e (was $mcp0)" >&2
      if [ "$mode" = "retire" ]; then
        echo "[ERROR] '$LPW_USER': the local password is now the random value, which was not stored or shown. Sign-in is through '$OIDC_NAME'; undo: local-password-set" >&2
      else
        echo "[ERROR] '$LPW_USER': the password given on stdin is now set" >&2
      fi
      exit 1
    fi
    salt0="" salt1=""
    echo "[ERROR] local-password-$mode failed; the password is unchanged (salt as before; must_change_password $e, was $mcp0)" >&2
    exit 1
  fi
  pw="" resp=""
  echo "[INFO] PATCH $LPW_API/admin/users/$LPW_USER: 200"

  # Re-read what Gitea stored.
  local fail=0
  row="$(lpw_row "$LPW_USER")" || row=""
  IFS='|' read -r n a b c d e f g <<< "$row"
  salt1="$(lpw_salt "$LPW_ID")" || salt1="$salt0"
  link="$(lpw_link "$LPW_ID")" || link=""
  [ "$n" = "$LPW_ID" ] && [ "$a" = "1" ] && [ "$b" = "0" ] || { echo "[ERROR] Re-read: user '$LPW_USER' row is '${row%|*}'" >&2; fail=1; }
  [ "$d" = "$LPW_SRC" ] || { echo "[ERROR] Re-read: login_source is '$d', was $LPW_SRC" >&2; fail=1; }
  [ "$g" = "$LPW_LNAME" ] || { echo "[ERROR] Re-read: login_name is '$g', was '$LPW_LNAME'" >&2; fail=1; }
  [ "$e" = "0" ] || { echo "[ERROR] Re-read: must_change_password is '$e' (want 0)" >&2; fail=1; }
  [ "$f" = "$LPW_ISADMIN" ] || { echo "[ERROR] Re-read: site admin is '$f', was $LPW_ISADMIN" >&2; fail=1; }
  [ "$salt1" != "$salt0" ] || { echo "[ERROR] Re-read: the password salt did not change; the password may not be set" >&2; fail=1; }
  if [ "$mode" = "retire" ] && { [ -z "$link" ] || [ "$link" = "0" ]; }; then
    echo "[ERROR] Re-read: no link to '$OIDC_NAME' any more" >&2; fail=1
  fi
  salt0="" salt1=""
  echo "[INFO] Re-read '$LPW_USER': login_source $d, must_change_password $e, site admin $f, links to '$OIDC_NAME': ${link:-unreadable}"
  lpw_drop_token || fail=1
  trap - EXIT TERM INT HUP
  [ "$fail" = "0" ] || { echo "[ERROR] local-password-$mode: the re-read or the token cleanup failed (see above)" >&2; exit 1; }
  if [ "$mode" = "retire" ]; then
    echo "[INFO] '$LPW_USER': password set to an unrecoverable random value; not stored or shown. Sign-in is through '$OIDC_NAME' only; undo: local-password-set"
  else
    echo "[INFO] '$LPW_USER': password set to the value given on stdin; must_change_password false"
  fi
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
    # Rebuilt host only: refuses unless APP_ROOT is empty and the mirror's last backup is OK.
    restore)
      do_rsync_mirror_restore "$BACKUP_DIR" "$APP_ROOT"
      ;;
    update)
      run_detached_if_interactive update do_update
      ;;
    _update)
      do_update
      ;;
    refresh)
      echo "[INFO] Pulling latest images and starting"
      run_compose pull
      run_compose up -d
      ;;
    up)
      run_compose up -d
      ;;
    down)
      run_compose down
      ;;
    restart)
      run_compose down
      run_compose up -d
      ;;
    verify)
      do_verify
      ;;
    # Exits on failure: the dispatcher would print the usage for a return 1.
    cron-config)
      cron_ini apply || exit 1
      ;;
    # plan only reads, so it runs anywhere. Both exit on failure, as cron-config. keep-pins exits 3
    # where it does not apply: no running Gitea, or another host serves the name.
    keep-pins-plan)
      keep_pins plan || exit 1
      ;;
    keep-pins)
      require_gitea_running
      require_serving_host "not changing image tags: only the host that serves it keeps the pinned images" 3
      keep_pins apply || exit 1
      ;;
    # The same exits as keep-pins. While GITEA_PRUNE_IMAGES is 0, prune-images only says so (exit 0).
    prune-images-plan)
      python3 "$SCRIPT_DIR/prune_images.py" plan --pins "$GITEA_PINS_FILE" --repo-pins "$GITEA_REPO_PINS_FILE" || exit 1
      ;;
    prune-images)
      if [ "$GITEA_PRUNE_IMAGES" != 1 ]; then
        echo "[INFO] Image pruning is off (GITEA_PRUNE_IMAGES=0 in gitea.sh, asyla #2393): nothing deleted; see gitea.sh prune-images-plan"
      else
        require_gitea_running
        require_serving_host "not deleting images: only the host that serves it prunes the registry" 3
        python3 "$SCRIPT_DIR/prune_images.py" apply --pins "$GITEA_PINS_FILE" --repo-pins "$GITEA_REPO_PINS_FILE" || exit 1
      fi
      ;;
    # Exit on failure inside do_oidc. The secret is stdin's first line (scripts/app_switch.sh).
    oidc-plan)
      do_oidc plan
      ;;
    oidc-apply)
      do_oidc apply
      ;;
    # Exit on failure inside do_local_password. set's password is stdin's first line.
    local-password-plan)
      do_local_password plan
      ;;
    local-password-retire)
      do_local_password retire
      ;;
    local-password-set)
      do_local_password set
      ;;
    logs)
      run_compose logs -f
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
  echo "  backup   - rsync mirror of $APP_ROOT to $BACKUP_DIR; history: nas01 ZFS snapshots (screen if interactive);" >&2
  echo "             refused unless $GITEA_SERVED_NAME resolves to this host" >&2
  echo "  restore  - rsync $BACKUP_DIR back to an empty $APP_ROOT (rebuilt host; Gitea stopped)" >&2
  echo "  update   - Pull latest images (screen if interactive); use up/restart to start" >&2
  echo "  refresh  - Pull latest images + start (inline)" >&2
  echo "  up       - Start containers only" >&2
  echo "  down     - Stop and remove containers" >&2
  echo "  restart  - Down then up" >&2
  echo "  verify   - curl local :3000 /api/healthz (fatal) and https://gitea.asyla.org;" >&2
  echo "             print the package cleanup rules and app.ini's [cron.cleanup_packages] (read-only; warns on drift" >&2
  echo "             and on a pinned theOrg image that the rule does not keep)" >&2
  echo "  cron-config - set app.ini [cron.cleanup_packages] RUN_AT_START = false, SCHEDULE = 10 3 * * * (03:10 local);" >&2
  echo "             backup beside it first; applies at Gitea's next start, never restarts Gitea" >&2
  echo "  keep-pins-plan - what keep-pins would change (read-only)" >&2
  echo "  keep-pins - give each theOrg image in $GITEA_PINS_FILE a deploy- tag, which theOrg's" >&2
  echo "             cleanup rule keeps, and delete old unpinned deploy- tags; exit 1 when a pin is not kept;" >&2
  echo "             refused with exit 3 unless Gitea runs here and $GITEA_SERVED_NAME resolves to this host" >&2
  echo "  prune-images-plan - what prune-images would delete (read-only)" >&2
  echo "  prune-images - for every owner's images keep latest, every build under 7 days old and every build pinned in" >&2
  echo "             $GITEA_PINS_FILE or $GITEA_REPO_PINS_FILE, delete the other tags and" >&2
  echo "             the untagged pieces nothing uses; at most 40 s of deletions a run; does nothing while" >&2
  echo "             GITEA_PRUNE_IMAGES=0 in gitea.sh; else refused with exit 3 as keep-pins" >&2
  echo "  oidc-plan - what oidc-apply would change on the Keycloak login source '$OIDC_NAME' (read-only; client secret on stdin)" >&2
  echo "  oidc-apply - add or update login source '$OIDC_NAME' (OpenID Connect, $OIDC_ISSUER, client $OIDC_KEY);" >&2
  echo "             secret from stdin's first line, on no ssh or docker command line (the in-container gitea CLI's argv" >&2
  echo "             holds it while it runs, visible in d04's process list: asyla #645); refuses if registration or auto-registration is on" >&2
  echo "  local-password-plan - checks '$LPW_USER' (active, local, linked to '$OIDC_NAME') and prints what retire would do (read-only)" >&2
  echo "  local-password-retire - set the password of '$LPW_USER' to an unrecoverable random value through the admin API," >&2
  echo "             with a temporary token that is deleted after; no value in any argv, output or file (asyla #1988)" >&2
  echo "  local-password-set - the undo: set the password of '$LPW_USER' to stdin's first line, must_change_password false" >&2
  echo "  logs    - Follow logs (optionally for one service)" >&2
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

for cmd in "$@"; do
  if ! run_cmd "$cmd"; then
    echo "Usage: $0 backup|restore|update|refresh|up|down|restart|verify|cron-config|keep-pins-plan|keep-pins|prune-images-plan|prune-images|oidc-plan|oidc-apply|local-password-plan|local-password-retire|local-password-set|logs [ ... ]" >&2
    exit 1
  fi
done
