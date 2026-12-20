#!/bin/bash
# Offline test of jobs.conf in docker/gitea-runner/gitea-runner.sh: without the file the rendered
# config.yaml is as before; with it, jobs get DOCKER_HOST, TMPDIR, a workdir and a cache dir; a bad or
# unknown key is refused. Also renders the repo's own d02 file. Runs `gitea-runner.sh config`
# (read-only) from a temp copy of the tree, with a stub `hostname`. Nothing is installed.
#
#   scripts/tests/test_gitea_runner_jobs_conf.sh
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/scripts/docker" "$T/bin"
cp -R "$REPO/docker/gitea-runner" "$T/scripts/docker/"
fails=0

# render HOST CONF: prints the config, or REFUSED. CONF empty means no jobs.conf.
render() {
  local host="$1" conf="$2" out
  rm -rf "$T/scripts/$host"
  mkdir -p "$T/scripts/$host/apps/gitea-runner"
  ln -s ../../../docker/gitea-runner/gitea-runner.sh "$T/scripts/$host/apps/gitea-runner/gitea-runner.sh"
  [ -z "$conf" ] || printf '%s\n' "$conf" > "$T/scripts/$host/apps/gitea-runner/jobs.conf"
  printf '#!/bin/sh\necho %s\n' "$host" > "$T/bin/hostname"
  chmod +x "$T/bin/hostname"
  if out=$(PATH="$T/bin:$PATH" bash "$T/scripts/$host/apps/gitea-runner/gitea-runner.sh" config 2>/dev/null); then
    printf '%s\n' "$out"
  else
    echo REFUSED
  fi
}

check() {
  local name="$1" cond="$2"
  if eval "$cond"; then echo "ok    $name"; else echo "FAIL  $name"; fails=$((fails + 1)); fi
}

# YAML is read with Ruby's standard library (no PyYAML here); yaml_get prints JSON-ish values.
yaml_get() {  # yaml_get FILE DOTTED.KEY: prints the value, a list as JSON, or nothing
  ruby -ryaml -rjson -e 'd = YAML.safe_load(File.read(ARGV[0])); ARGV[1].split(".").each { |k| d = d.is_a?(Hash) ? d[k] : nil }; puts(d.is_a?(Array) ? d.to_json : d.to_s)' "$1" "$2"
}

render d03 "" > "$T/none.yaml"
want="$( cat "$REPO/docker/gitea-runner/config.yaml"; echo "  # Rendered by gitea-runner.sh for d03."; echo "  labels:"; printf '    - "%s:host"\n' asyla d03 docker )"
check "no jobs.conf: config as before" '[ "$(cat "$T/none.yaml")" = "$want" ]'

render d02 "$(cat "$REPO/d02/apps/gitea-runner/jobs.conf")" > "$T/d02.yaml"
check "d02: valid YAML" 'ruby -ryaml -e "YAML.safe_load(File.read(ARGV[0]))" "$T/d02.yaml"'
want_labels='["asyla:host","d02:host","docker:host"]'
check "d02: labels kept" '[ "$(yaml_get "$T/d02.yaml" runner.labels)" = "$want_labels" ]'
check "d02: capacity kept" '[ "$(yaml_get "$T/d02.yaml" runner.capacity)" = 10 ]'
check "d02: jobs use ci-docker" '[ "$(yaml_get "$T/d02.yaml" runner.envs.DOCKER_HOST)" = unix:///mnt/docker/ci-docker/run/docker.sock ]'
check "d02: workdir on /mnt/docker" '[ "$(yaml_get "$T/d02.yaml" host.workdir_parent)" = /mnt/docker/ci-docker/work ]'
check "d02: cache on /mnt/docker" '[ "$(yaml_get "$T/d02.yaml" cache.dir)" = /mnt/docker/ci-docker/actcache ]'
check "d02: jobs' TMPDIR on /mnt/docker" '[ "$(yaml_get "$T/d02.yaml" runner.envs.TMPDIR)" = /mnt/docker/ci-docker/tmp ]'

# JOBS_TMPDIR alone still renders runner.envs; without it there is no TMPDIR key and the rest of the
# config is the same as with it, but for that one line.
render d02 "JOBS_TMPDIR=/mnt/t" > "$T/tmp_only.yaml"
check "TMPDIR alone: under runner.envs" '[ "$(yaml_get "$T/tmp_only.yaml" runner.envs.TMPDIR)" = /mnt/t ]'
check "TMPDIR alone: no DOCKER_HOST" '[ -z "$(yaml_get "$T/tmp_only.yaml" runner.envs.DOCKER_HOST)" ]'
check "TMPDIR alone: labels kept" '[ "$(yaml_get "$T/tmp_only.yaml" runner.labels)" = "$want_labels" ]'
render d02 "$(grep -v '^JOBS_TMPDIR=' "$REPO/d02/apps/gitea-runner/jobs.conf")" > "$T/d02_notmp.yaml"
check "no JOBS_TMPDIR: no TMPDIR key" '! grep -q TMPDIR "$T/d02_notmp.yaml"'
check "no JOBS_TMPDIR: the rest unchanged" '[ "$(grep -v "^    TMPDIR: " "$T/d02.yaml")" = "$(cat "$T/d02_notmp.yaml")" ]'
check "no JOBS_TMPDIR: DOCKER_HOST still set" '[ "$(yaml_get "$T/d02_notmp.yaml" runner.envs.DOCKER_HOST)" = unix:///mnt/docker/ci-docker/run/docker.sock ]'

check "a tcp DOCKER_HOST is refused" '[ "$(render d02 "JOBS_DOCKER_HOST=tcp://10.0.0.1:2375")" = REFUSED ]'
check "a relative workdir is refused" '[ "$(render d02 "JOBS_WORKDIR_PARENT=work")" = REFUSED ]'
check "a value with a space is refused" '[ "$(render d02 "JOBS_CACHE_DIR=/mnt/a b")" = REFUSED ]'
check "a relative TMPDIR is refused" '[ "$(render d02 "JOBS_TMPDIR=tmp")" = REFUSED ]'
check "a TMPDIR with a bad character is refused" '[ "$(render d02 "JOBS_TMPDIR=/mnt/t\$x")" = REFUSED ]'
check "an unknown key is refused" '[ "$(render d02 "DOCKER_HOST=unix:///x")" = REFUSED ]'
check "comments and blank lines are skipped" '[ "$(render d02 $'"'"'# c\n\nJOBS_WORKDIR_PARENT=/w'"'"' | tail -2 | head -1)" = "host:" ]'

[ "$fails" -eq 0 ] && echo "all cases passed" || echo "$fails case(s) failed"
exit $((fails > 0))
