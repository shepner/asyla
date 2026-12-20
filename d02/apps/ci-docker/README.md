# ci-docker (d02 app)

A Docker daemon of its own, in a container (`docker:dind`), for the CI jobs of d02's Gitea runner.
CI builds moved here from d03, whose 32G root disk they kept filling (asyla #1241, #2372). The operator
set two conditions (2026-12-19): "d02 would be acceptable so long as this would not disrupt Plex. And
dont use the root partition".

## How it keeps to them

- **Not the root partition.** The daemon's whole store (images, build cache, containers, volumes) is
  `/mnt/docker/ci-docker/data`; the runner's job checkouts are `/mnt/docker/ci-docker/work` and its
  action cache `/mnt/docker/ci-docker/actcache`, and their `TMPDIR` is `/mnt/docker/ci-docker/tmp`
  (`../gitea-runner/jobs.conf`). `up` and `verify` refuse if `/mnt/docker/ci-docker` is on `/`. On
  `/` there are only the two pinned images of this app
  in the host's daemon. The socket is `/mnt/docker/ci-docker/run/docker.sock` (not `/run`, so it
  comes back after a reboot with the daemon).
- **Plex first.** The host's daemon is not changed or restarted: Plex keeps running as it was. This
  daemon has a CPU weight of 128 against Plex's default 1024, so when both want the CPU Plex gets
  eight times its share; it never takes more than 8 of the 12 vCPUs, and at most 8 GiB of the 16 GiB
  (its page cache included), so Plex's file cache keeps the rest. Disk I/O is not weighted: d02's
  disk scheduler is `mq-deadline`, which ignores weights.
- **No build-up.** `ci-docker-gc` runs `gc.sh` every 6 hours: stopped containers over 6 h, unused images
  over 24 h old, unused volumes and networks, build cache unused for a week, and never more than 40 GB
  of build cache. `ci-docker.sh prune` runs one pass now.

Every job on d02's runner gets `DOCKER_HOST=unix:///mnt/docker/ci-docker/run/docker.sock`. If this daemon is
down, jobs fail; they never fall back to the host's daemon. A workflow that must reach the host's
daemon on d02 does not belong on d02's runner.

Paths a job hands to `docker run -v` must exist inside this daemon's container, so the two folders a
job writes to are mounted at the same path inside and out: `work/` (checkouts) and `tmp/` (every job
gets `TMPDIR=/mnt/docker/ci-docker/tmp`). Before `tmp/`, a job's `mktemp` landed in d02's `/tmp`,
which this daemon cannot see: `docker run -v /tmp/tmp.X/file:/p` gave the container an empty
directory at `/p` (asyla #2372). A path anywhere else on d02 still does not work. Nothing sweeps
`tmp/` yet: a job killed before its own cleanup leaves its files there (on `/mnt/docker`, not `/`).

The socket has the host's `docker` group, and the daemon is privileged: a job here is root on d02 in
effect, as it already was with the host's daemon (`docker/gitea-runner/README.md`, Safety). No TCP
listener and no published port.

## Usage

```bash
~/scripts/d02/apps/ci-docker/ci-docker.sh up       # start (creates /mnt/docker/ci-docker)
~/scripts/d02/apps/ci-docker/ci-docker.sh verify   # store, limits, no TCP, gc, a job container runs, a tmp/ file mounts
~/scripts/d02/apps/ci-docker/ci-docker.sh status   # containers, the daemon's disk use, free space
~/scripts/d02/apps/ci-docker/ci-docker.sh prune    # one gc pass now
~/scripts/d02/apps/ci-docker/ci-docker.sh down
~/scripts/d02/apps/ci-docker/ci-docker.sh logs
```

By hand against this daemon: `docker -H unix:///mnt/docker/ci-docker/run/docker.sock ...`.

`backup` does nothing: CI images are pushed to the registry; everything else here is disposable. To
start over, `down`, delete `/mnt/docker/ci-docker/data`, `up`. On a rebuild, `build_host.py` starts it
in the apps phase (`d02/host.toml`, `restore = false`), before the runner.

The images are pinned by digest in `compose.yml`; `update` and `refresh` apply a changed pin, which
restarts the daemon and ends any job running on it.
