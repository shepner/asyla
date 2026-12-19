#!/bin/sh
# Removes what CI jobs leave in d02's ci-docker daemon. Runs in the ci-docker-gc container
# (compose.yml) with DOCKER_HOST set to that daemon; never the host's daemon.
#   gc.sh once   one pass (ci-docker.sh prune runs this)
#   gc.sh loop   a pass every 6 hours
# Everything in this daemon is disposable: images are pushed to the registry, tests use throwaway
# containers. The age filters keep what a running job has just made.
set -u

pass() {
  echo "[INFO] $(date -u +%Y-%m-%dT%H:%M:%SZ) ci-docker gc pass"
  docker container prune -f --filter until=6h
  docker image prune -af --filter until=24h
  docker volume prune -af
  docker network prune -f --filter until=6h
  # A week of build cache keeps builds quick; never more than 40 GB of it.
  docker builder prune -af --filter until=168h
  docker builder prune -f --max-used-space 40gb
  docker system df
}

case "${1:-}" in
  once) pass ;;
  loop)
    until docker info >/dev/null 2>&1; do sleep 5; done
    while :; do
      pass || echo "[WARN] gc pass failed; next in 6 h" >&2
      sleep 21600
    done
    ;;
  *) echo "usage: gc.sh once|loop" >&2; exit 2 ;;
esac
