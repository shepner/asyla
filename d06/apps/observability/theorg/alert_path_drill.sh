#!/usr/bin/env bash
# alert_path_drill.sh: the drill that shows the operator is told, by a path that needs no OpenBao, when d06's
# workload identity is gone (theOrg #1125; theOrg .cursor/plans/workload-identity-spiffe.plan.md, "Rule for
# every task that moves a holder"). The operator chose a simulated drill, the same day, over a real expiry of
# d06's certificate (2026-12-05). alert-relay does not move to SPIFFE before this drill has passed.
#
# It runs ON d06, as a member of the docker group, from asyla's deploy path. It changes production: run
# `start` only with the operator's approval of this drill.
#
#   init     Writes a clean status file and nothing else: no docker call, never refuses, safe to repeat.
#            While a drill runs it says so and changes nothing.
#   check    Reads only: what each piece is now, and whether the settings are sound. Exit 0 when a drill
#            could start. While a drill runs it says whether its undo job is still alive.
#   start    0. Starts the background undo job first (see 4), so that whatever stops `start` part way
#               is still undone; an interrupted `start` (INT, TERM, HUP) also undoes at once.
#            1. Writes the drill's status file with one urgent problem, "the certificate has expired",
#               marked DRILL. asyla's d03 monitor reads it as its [[status]] entry `alert-path-drill-d06`
#               (mail = true) and mails [URGENT] with its own SMTP login: no OpenBao, no Alertmanager, no
#               alert-relay.
#            2. Stops d06's spire-agent, so no workload on d06 gets an SVID, as when the host's certificate
#               has expired and the agent has to attest again.
#            3. Restarts emporia-collector, a holder that already signs in by SPIFFE, and shows that it gets
#               no login: its gauge emporia_collector_openbao_login_current stays 0.
#            4. The background job undoes 2 after AGENT_MINUTES and 1 after STATUS_MINUTES. Each drill has
#               its own id, in the state file and in the job's arguments; a job acts only while the state
#               file holds its id, so a job left from an earlier drill never ends a later one.
#            A second `start` while a drill runs changes nothing.
#   stop     The way back, at once: starts spire-agent, waits for emporia-collector's login (restarts it once
#            if it has none after LOGIN_WAIT seconds), writes a clean status file. Safe to repeat. It starts
#            spire-agent only while a drill runs; `stop --force` starts it in any case.
#
# asyla's [[status]] entry on d03 (asyla-hosts, host-maintenance) for this file must be:
#   host = "d06", name = "alert-path-drill-d06", path = "/mnt/docker/AlertPathDrill/status.json",
#   mail = true, max_age_minutes = 5256000
# max_age_minutes is ten years because only this drill writes the file: with the default of 20 the monitor
# mails "stale" [URGENT] 20 minutes after every drill. Order: run `init` on d06 first, then merge the
# entry; an entry merged before the file exists mails "unreadable" [URGENT] at the monitor's next run.
#
# After a reboot of d06 during a drill: run `stop`. The undo job dies with the reboot, and spire-agent
# (restart: unless-stopped) stays stopped, so nothing undoes the drill by itself. `check` says so: "the
# undo job is gone: run stop".
#
# Settings (environment): ALERT_DRILL_AGENT_MINUTES and ALERT_DRILL_STATUS_MINUTES are whole minutes, the
# status no shorter than the agent; ALERT_DRILL_LOGIN_WAIT, ALERT_DRILL_NO_LOGIN_WAIT and ALERT_DRILL_STEP
# are whole seconds above 0. `check`, `start` and `stop` refuse anything else before they change anything.
#
# Exit codes: 0 done, 1 refused or a check failed (it says which), 2 usage.
# No secret is read or written: the status file holds the drill's own text only.
set -euo pipefail
export PATH="$PATH:/usr/bin:/usr/local/bin"

DIR="${ALERT_DRILL_DIR:-/mnt/docker/AlertPathDrill}"   # the [[status]] entry on d03 reads $DIR/status.json
STATUS="$DIR/status.json"
STATE="$DIR/drill.state"
LOG="$DIR/drill.log"
AGENT_MINUTES="${ALERT_DRILL_AGENT_MINUTES:-30}"       # the operator's "about 30 minutes"
STATUS_MINUTES="${ALERT_DRILL_STATUS_MINUTES:-75}"     # d03's monitor runs hourly and takes up to 14 minutes
LOGIN_WAIT="${ALERT_DRILL_LOGIN_WAIT:-600}"            # for emporia's login after the agent is back
NO_LOGIN_WAIT="${ALERT_DRILL_NO_LOGIN_WAIT:-120}"      # how long emporia must stay without a login
STEP="${ALERT_DRILL_STEP:-15}"
HOLDER="${ALERT_DRILL_HOLDER:-emporia-collector-1}"
GAUGE="emporia_collector_openbao_login_current"
METRICS="http://127.0.0.1:9108/metrics"
HOST="$(hostname -s)"
SELF="$(readlink -f "$0")"

say() { echo "[$(date -u +%H:%M:%SZ)] $*"; }
now_iso() { date -u +%Y-%m-%dT%H:%M:%S+00:00; }

agent() {   # the spire-agent container, by compose's labels; empty without one
  docker ps -a --filter label=com.docker.compose.project=workload-identity-agent \
    --filter label=com.docker.compose.service=spire-agent --format '{{.Names}}' | head -n 1
}
state_of() { [ -n "$1" ] && docker inspect -f '{{.State.Status}}' "$1" 2>/dev/null || echo absent; }

login() {   # 1 with a login, 0 without, "?" when the gauge cannot be read
  local v
  v="$(docker exec "$HOLDER" python -c "import urllib.request as u; print(u.urlopen('$METRICS', timeout=5).read().decode())" 2>/dev/null |
    sed -n "s/^$GAUGE{[^}]*} \([0-9.]*\)\$/\1/p" | head -n 1)" || true
  case "$v" in 1|1.0) echo 1 ;; 0|0.0) echo 0 ;; *) echo "?" ;; esac
}

write_status() {   # write_status clean|drill: written whole, then moved into place
  local problems="" tmp
  if [ "$1" = drill ]; then
    problems="
    {\"key\": \"certificate\", \"severity\": \"urgent\", \"message\": \"$HOST: DRILL, not real (theOrg #1125): the certificate has expired. Nothing to do: the drill ends by itself by $(date -u -d "+$STATUS_MINUTES min" +%H:%MZ)\"}
  "
  fi
  tmp="$(mktemp "$DIR/.status.XXXXXX")"
  printf '{\n  "time": "%s",\n  "result": "%s",\n  "problems": [%s]\n}\n' "$(now_iso)" "$1" "$problems" >"$tmp"
  chmod 644 "$tmp"
  mv -f "$tmp" "$STATUS"
}

is_count() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ "${#1}" -le 9 ]; }   # a whole number, 0 and up

settings_ok() {   # settings_ok [--order]: refuses bad settings before anything changes; normalises them
  local ok=0 name v     # (no leading zeros). --order also wants the status file to outlast the agent (start)
  for name in AGENT_MINUTES STATUS_MINUTES; do
    v="${!name}"
    if is_count "$v"; then printf -v "$name" '%d' "$((10#$v))"
    else say "refuse: ALERT_DRILL_$name must be a whole number of minutes, not '$v'"; ok=1; fi
  done
  for name in LOGIN_WAIT NO_LOGIN_WAIT STEP; do
    v="${!name}"
    if is_count "$v" && [ "$((10#$v))" -gt 0 ]; then printf -v "$name" '%d' "$((10#$v))"
    else say "refuse: ALERT_DRILL_$name must be a whole number of seconds above 0, not '$v'"; ok=1; fi
  done
  if [ "$ok" = 0 ] && [ "${1:-}" = --order ] && [ "$STATUS_MINUTES" -lt "$AGENT_MINUTES" ]; then
    say "refuse: ALERT_DRILL_STATUS_MINUTES ($STATUS_MINUTES) is shorter than ALERT_DRILL_AGENT_MINUTES ($AGENT_MINUTES)"
    ok=1
  fi
  return "$ok"
}

drill_id() { [ -e "$STATE" ] && sed -n 's/^id=\([^ ]*\) .*/\1/p' "$STATE" | head -n 1; }

undo_job_note() {   # says whether the running drill's undo job is alive
  local id
  id="$(drill_id || true)"
  if [ -z "$id" ]; then say "the state file names no drill id: the undo job cannot be found: run $SELF stop"
  elif ! command -v pgrep >/dev/null; then say "no pgrep here: cannot tell whether the undo job is alive"
  elif pgrep -f "$(basename "$SELF") _expire $id " >/dev/null; then say "the undo job for drill $id is alive"
  else say "the undo job is gone (d06 rebooted?): run $SELF stop"; fi
}

do_check() {
  local a ok=0
  settings_ok --order || ok=1
  a="$(agent)"
  say "spire-agent: ${a:-none}, $(state_of "$a")"
  say "$HOLDER: $(state_of "$HOLDER"), login $(login)"
  say "alert-relay-1: $(state_of alert-relay-1)"
  if [ -e "$STATUS" ]; then say "status file: $(tr -d '\n' <"$STATUS" | cut -c1-240)"; else say "no status file at $STATUS"; fi
  if [ -e "$STATE" ]; then say "a drill is running: $(cat "$STATE")"; undo_job_note; ok=1; fi
  [ "$(state_of "$a")" = running ] || { say "refuse: spire-agent is not running"; ok=1; }
  [ "$(login)" = 1 ] || { say "refuse: $HOLDER has no SPIFFE login now"; ok=1; }
  return "$ok"
}

undo_now() {   # start did not finish: the way back at once
  # Nothing here may stop the undo: after a hang-up stdout is gone (EIO), so set -e is off and output is
  # best-effort, and a closed pipe does not end the shell either.
  set +e
  trap - INT TERM HUP EXIT
  trap '' PIPE
  say "start did not finish: undoing" 2>/dev/null
  do_stop
}

do_start() {
  local a t id
  if [ -e "$STATE" ]; then
    say "a drill is already running ($(cat "$STATE")): nothing changed"; undo_job_note; return 0
  fi
  do_check || { say "not started"; return 1; }
  a="$(agent)"
  id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  # The way back first, before anything changes: it runs even when this shell ends (its own session, its
  # own log), and acts only while the state file holds this drill's id. It waits on the lock this holds.
  setsid nohup "$SELF" _expire "$id" "$AGENT_MINUTES" "$STATUS_MINUTES" >>"$LOG" 2>&1 </dev/null &
  trap 'undo_now; exit 1' INT TERM HUP
  trap undo_now EXIT
  printf 'id=%s started=%s agent=%s\n' "$id" "$(now_iso)" "$a" >"$STATE"
  write_status drill
  say "1. the status file says the certificate has expired (DRILL $id): d03 mails [URGENT] at its next run"
  docker stop "$a" >/dev/null
  say "2. $a stopped: no SVID on $HOST until it starts again, in $AGENT_MINUTES minutes at most"
  sleep "$STEP"
  docker restart "$HOLDER" >/dev/null
  say "3. $HOLDER restarted; it has to stay without a login for ${NO_LOGIN_WAIT}s"
  t=0
  while [ "$t" -lt "$NO_LOGIN_WAIT" ]; do
    sleep "$STEP"; t=$((t + STEP))
    if [ "$(login)" = 1 ]; then
      say "FAIL: $HOLDER got a login without the agent, so this does not simulate an expiry. Undoing"
      trap - INT TERM HUP EXIT
      do_stop || true
      return 1
    fi
  done
  if [ "$(login)" != 0 ]; then
    say "FAIL: $HOLDER's gauge cannot be read, so its missing login is not shown. Undoing"
    trap - INT TERM HUP EXIT
    do_stop || true
    return 1
  fi
  trap - INT TERM HUP EXIT
  say "PASS: $HOLDER has no login without the agent"
  say "Expect: d03 [URGENT] 'asyla: $HOST: DRILL ...' at its next run (within about 75 minutes);"
  say "SpireAgentDown by email and a task, through alert-relay, which is still on its token;"
  say "$HOLDER unhealthy from 15 minutes. All of it undoes itself; at once with: $SELF stop"
}

do_stop() {   # do_stop [--force] [--agent-only]
  local force=no agent_only=no a t x
  for x in "$@"; do case "$x" in --force) force=yes ;; --agent-only) agent_only=yes ;; esac; done
  a="$(agent)"
  if [ -e "$STATE" ] || [ "$force" = yes ]; then
    if [ -n "$a" ] && [ "$(state_of "$a")" != running ]; then docker start "$a" >/dev/null; say "$a started"; fi
    t=0
    while [ "$(login)" != 1 ] && [ "$t" -lt "$LOGIN_WAIT" ]; do sleep "$STEP"; t=$((t + STEP)); done
    if [ "$(login)" != 1 ]; then
      say "$HOLDER has no login after ${LOGIN_WAIT}s: restarting it once"
      docker restart "$HOLDER" >/dev/null
      t=0
      while [ "$(login)" != 1 ] && [ "$t" -lt "$LOGIN_WAIT" ]; do sleep "$STEP"; t=$((t + STEP)); done
    fi
    if [ "$(login)" = 1 ]; then say "$HOLDER has its login again"; else say "FAIL: $HOLDER still has no login: see its docker logs"; fi
  else
    say "no drill is running: spire-agent left as it is ($(state_of "$a"))"
  fi
  [ "$agent_only" = yes ] && return 0
  write_status clean
  rm -f "$STATE"
  say "status file clean: d03 mails [RESOLVED] at its next run"
  [ "$(login)" = 1 ]
}

do_init() {   # a clean status file for d03's monitor; no docker call, never refuses
  if [ -e "$STATE" ]; then say "a drill is running ($(cat "$STATE")): nothing changed"; return 0; fi
  write_status clean
  say "status file clean at $STATUS"
}

mine() { [ "$(drill_id || true)" = "$1" ]; }

do_expire() {   # the background way back for drill $1: the agent after $2 minutes, the status file after $3
  local id="$1"
  sleep "$(($2 * 60))"
  flock 9
  mine "$id" || { say "drill $id: over or replaced, nothing to do"; exit 0; }
  say "drill $id: the time for the agent is over"
  do_stop --agent-only || true
  flock -u 9
  sleep "$((($3 - $2) * 60))"
  flock 9
  mine "$id" || { say "drill $id: over or replaced, nothing to do"; exit 0; }
  say "drill $id: the time for the status file is over"
  do_stop || true
}

mkdir -p "$DIR"
exec 9>>"$DIR/lock"
case "${1:-}" in
  init) flock 9; do_init ;;
  check|status) flock 9; do_check ;;
  start) flock 9; do_start ;;
  stop) shift; settings_ok || { say "not stopped: fix the settings above, or unset them"; exit 1; }
    flock 9; do_stop "$@" ;;
  _expire) [ "$#" -eq 4 ] || exit 2; settings_ok --order || exit 1; do_expire "$2" "$3" "$4" ;;
  *) echo "usage: alert_path_drill.sh init | check | start | stop [--force]" >&2; exit 2 ;;
esac
