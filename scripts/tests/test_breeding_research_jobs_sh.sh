#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh jobs against a docker stub: which container and
# command each form runs, an unknown job or action refused before any exec, job_runner.py's own refusal as
# the exit code, and up: the jobs folder made owner-only before compose starts anything, with the
# jobs' database URL in compose's environment and never in the output, and job-akc_littermates's image (the
# registry's, or the override). Then, with a real `docker compose` (no daemon needed), what compose.yml gives the job.
# Run: bash scripts/tests/test_breeding_research_jobs_sh.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }
line() { grep -qxF -- "$2" <<< "$1"; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/compose.yml" "$APP_SRC/breeding-research.sh" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"

cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
case "$*" in
  # ensure_intake_networks (personal #2290): each dsf-intake network as breeding-research.sh makes it.
  "network inspect "*) case "${*: -1}" in
    dsf-intake-edge) echo "bridge true br-dsf-edge 10.213.3.0/29 10.213.3.1 10.213.3.4/30" ;;
    dsf-intake-backend) echo "bridge true br-dsf-back 10.213.3.8/29 10.213.3.9 10.213.3.12/30" ;;
    dsf-intake-db) echo "bridge true br-dsf-db 10.213.3.16/29 10.213.3.17 10.213.3.20/30" ;;
    dsf-intake-egress) echo "bridge false br-dsf-egress 10.213.3.24/29 10.213.3.25 10.213.3.28/30" ;;
    dsf-intake-vault) echo "bridge true br-dsf-vault 10.213.3.32/29 10.213.3.33 10.213.3.36/30" ;;
    dsf-intake-mail) echo "bridge false br-dsf-mail 10.213.3.40/29 10.213.3.41 10.213.3.44/30" ;;
    dsf-intake-tunnel) echo "bridge true br-dsf-tunnel 10.213.3.48/29 10.213.3.49 10.213.3.52/30" ;;
    dsf-sheet-vault) echo "bridge true br-dsf-svault 10.213.3.56/29 10.213.3.57 10.213.3.60/30" ;;
    dsf-sheet-db) echo "bridge true br-dsf-sdb 10.213.3.64/29 10.213.3.65 10.213.3.68/30" ;;
    dsf-sheet-relay) echo "bridge true br-dsf-srelay 10.213.3.72/29 10.213.3.73 10.213.3.76/30" ;;
    dsf-sheet-out) echo "bridge false br-dsf-sout 10.213.3.80/29 10.213.3.81 10.213.3.84/30" ;;
    *) exit 1 ;;
  esac ;;
  *"config --services") printf 'postgres\nbreeding-research\njob-two\njob-one\n' ;;
  *"job_runner.py"*) cat >/dev/null; exit "${STUB_JOB_RC:-0}" ;;
  *" up -d") [ "$DSF_DATABASE_URL" = "$DATABASE_URL" ] && [ -n "$DATABASE_URL" ] && echo "url given" >> "$STUB_LOG"
             [ -d "$STUB_JOBS" ] && echo "jobs folder there" >> "$STUB_LOG"
             echo "browser image ${BREEDING_RESEARCH_AKC_BROWSER_IMAGE:-none}" >> "$STUB_LOG" ;;
esac
EOF
chmod +x "$T/bin/docker"

run_br() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_JOBS="$T/dl/breeding-research/jobs" ${envs[@]+"${envs[@]}"} bash "$T/app/breeding-research.sh" "$@" </dev/null 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
PFX="docker compose -f compose.yml"

if run_br -- jobs && has "$LOG" "$PFX exec -T job-one python scripts/job_runner.py one status" \
    && has "$LOG" "$PFX exec -T job-two python scripts/job_runner.py two status"; then ok "jobs asks every job's container"
else bad "jobs asks every job's container" "$OUT $LOG"; fi

if run_br STUB_JOB_RC=1 -- jobs; then bad "a container that does not answer is an error"
elif has "$OUT" "one: no answer" && has "$OUT" "two: no answer"; then ok "a container that does not answer: named, the others still asked, exit 1"
else bad "a container that does not answer" "$OUT"; fi

for action in run resume; do
  if run_br -- jobs "$action" one && has "$LOG" "$PFX exec -T job-one python scripts/job_runner.py one $action" && ! has "$LOG" "job-two"; then
    ok "jobs $action one"
  else bad "jobs $action one" "$OUT $LOG"; fi
done
run_br STUB_JOB_RC=1 -- jobs run one; rc=$?
if [ "$rc" = 1 ]; then ok "a refusal of job_runner.py is the exit code"; else bad "a refusal of job_runner.py is the exit code" "rc=$rc"; fi

PW0="abcdefghijklmnopqrstuvwxyz0123"
if run_br BREEDING_RESEARCH_PG_PASSWORD="$PW0" -- jobs up one && has "$LOG" "$PFX pull job-one" \
    && has "$LOG" "$PFX up -d --no-deps job-one" && ! has "$LOG" "job-two" && ! has "$LOG" "up -d --no-deps job-one job" \
    && ! has "$OUT$LOG" "$PW0"; then
  ok "jobs up one: pulls and starts that job's container alone (--no-deps), the password unprinted"
else bad "jobs up one" "$OUT $LOG"; fi

refused=0
for args in "run" "run three" "run on" "resume postgres" "stop one" "restart" "up" "up three"; do
  # shellcheck disable=SC2086
  run_br -- jobs $args; rc=$?
  if [ "$rc" != 2 ] || has "$LOG" " exec "; then refused=1; echo "  not refused: jobs $args (rc=$rc)"; fi
done
if [ "$refused" = 0 ]; then ok "an unknown job or action is refused, nothing run"; else bad "an unknown job or action is refused"; fi

PW="abcdefghijklmnopqrstuvwxyz0123"
if run_br BREEDING_RESEARCH_PG_PASSWORD="$PW" -- up && has "$LOG" "url given" && has "$LOG" "jobs folder there" && ! has "$OUT$LOG" "$PW"; then
  ok "up gives compose the jobs' database URL, unprinted, after making the jobs folder"
else bad "up gives compose the jobs' database URL after making the jobs folder" "$LOG"; fi
modes="$(ls -ld "$T/dl/breeding-research" "$T/dl/breeding-research/jobs" | cut -c1-10 | tr '\n' ' ')"
if [ "$modes" = "drwxr-xr-x drwx------ " ]; then ok "the jobs folder is owner-only, the app's folder is not"; else bad "folder modes" "$modes"; fi

BROWSER="gitea.asyla.org/personal/breeding-research-akc-browser"
if run_br BREEDING_RESEARCH_PG_PASSWORD="$PW" -- up && line "$LOG" "browser image $BROWSER:latest" \
    && run_br BREEDING_RESEARCH_PG_PASSWORD="$PW" BREEDING_RESEARCH_AKC_BROWSER_IMAGE_OVERRIDE="$BROWSER:abc123" -- up \
    && line "$LOG" "browser image $BROWSER:abc123" \
    && run_br BREEDING_RESEARCH_PG_PASSWORD="$PW" BREEDING_RESEARCH_PULL_OVERRIDE=0 BREEDING_RESEARCH_IMAGE_OVERRIDE=x:local -- up \
    && line "$LOG" "browser image $BROWSER:latest"; then
  ok "up gives compose job-akc_littermates's image: the registry's latest, also for a local app build, or the override"
else bad "up gives compose job-akc_littermates's image" "$LOG"; fi

if docker compose version >/dev/null 2>&1; then
  if docker compose -f "$APP_SRC/compose.yml" config --format json 2>/dev/null | python3 -c '
import json, sys
services = json.load(sys.stdin)["services"]
app = services["breeding-research"]
jobs = {n: s for n, s in services.items() if n.startswith("job-")}
assert jobs
browser = "job-akc_littermates"
for n, s in jobs.items():
    name = n.removeprefix("job-")
    if n == browser:
        # Its own image (the app image plus Chrome), whose entry script starts Xvfb, then job_runner.py akc_littermates.
        assert s["image"] == "gitea.asyla.org/personal/breeding-research-akc-browser:latest", n
        assert s["command"] == ["scripts/akc_browser_entry.sh"], n
        assert int(s["shm_size"]) >= 2**30, n
    else:
        assert s["image"] == app["image"], n
        assert s["command"] == ["python", "scripts/job_runner.py", name], n
    assert s["container_name"] == "breeding-research-" + name, n
    assert f"/data/jobs/{name}/status.json" in s["healthcheck"]["test"][-1], n
    assert "ports" not in s and s["user"] == "1003:1000" and s["init"], n
# The AKC sign-in viewer (:6080) is reached only by the Caddy of internal-access: no port, the app network alone.
assert browser in jobs
assert list(jobs[browser]["networks"]) == ["breeding_research_net"]
assert set(jobs[browser]["environment"]) == {"TZ", "JOBS_DIR", "INBOX_EXTRA", "DSF_DATABASE_URL"}
# The dog-info page retention purge (personal #2379): as rasdata, the app network and the dsf login by name only.
for n in ("job-rasdata", "job-intake_purge"):
    assert n in jobs, n
    assert list(jobs[n]["networks"]) == ["breeding_research_net"], n
    assert set(jobs[n]["environment"]) == {"TZ", "JOBS_DIR", "DSF_DATABASE_URL"}, n
assert int(jobs["job-intake_purge"]["mem_limit"]) == 256 * 2**20
'; then ok "compose.yml: each job has its image, its own name, command and health check, no port; the AKC browser job on the app network only; intake_purge as rasdata, 256m"
  else bad "compose.yml: each job has its image, its own name, command and health check, no port; the AKC browser job on the app network only; intake_purge as rasdata, 256m"; fi
else echo "skip compose.yml checks: no docker compose here"; fi

exit "$fail"
