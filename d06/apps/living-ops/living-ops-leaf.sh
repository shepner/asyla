#!/usr/bin/env bash
# Living Ops' TLS leaf on d06 (living-ops.asyla.org; CN and the one SAN living-ops.asyla.org), from
# step-ca's JWK provisioner `living-ops` (certificate-management; its x509 name template signs that
# name only), into the docker volume living-ops-tls-certs that Living Ops' nginx mounts read-only at
# /etc/nginx/tls (theOrg #1634). A host script, copied to d06 by asyla as openldap-leaf.sh is to
# d05 (DEPLOY.md, "Production on d06: Living Ops' TLS leaf (#1634)", is the contract;
# tests/test_living_ops_leaf.py holds it).
#
#     printf '%s\n' "$pw" | living-ops-leaf.sh issue   # first leaf, or one that is no longer valid
#     living-ops-leaf.sh renew                          # every 3h: renew at half life
#
# issue: the deployer reads secret/v2/certificate-management/step-ca/provisioners/living-ops (field
#   `password`) from OpenBao in its own process and writes it, one line, to this script's stdin
#   (`$pw` above is the deployer's own unexported variable, written by a builtin printf). The
#   password is never in any process's environment, this script's included: issue refuses to run
#   when LIVING_OPS_PROVISIONER_PASSWORD is set in its environment at all, when stdin is a
#   terminal, and when the line read is empty (exit 3, before the lock or any docker call). The
#   script turns xtrace off (`set +x`, which also clears an inherited SHELLOPTS=xtrace) and
#   allexport off before it reads the line with `IFS= read -r` into a shell variable it never
#   exports, then points its own stdin at /dev/null so that no later process holds the deployer's
#   pipe. bash's builtin printf writes the value into a pipe to `docker run -i`; inside, the one
#   step command reads it as `--provisioner-password-file /dev/stdin` (the pipe moved to fd 3 just
#   before step, closed just after), and every other tool there runs without it. The variable is
#   unset after that run. Never an argv, an environment variable of any process or of the
#   container (`docker inspect`'s Config.Env, which dockerd keeps on disk while the container
#   exists), a file or a log. Refused while the volume holds a leaf that is still valid (renew it).
#   Creates the volume when it is absent (Living Ops' scripts/deploy.sh refuses to start without
#   the leaf in it, so issue comes first).
#   The order of the final renames is key.pem, root_ca.crt, then cert.pem. Living Ops' nginx
#   (living-ops nginx/docker-entrypoint.sh, origin/main 7dd8d5c) checksums cert.pem and key.pem
#   every 60 s and reloads only after `nginx -t` passes; a round that lands between the renames
#   sees the new key with the old cert, its `nginx -t` fails on the mismatch, and nginx keeps
#   serving the pair it has loaded until the next round finds the pair whole. cert.pem goes last
#   so that it, the file anything reads to learn which leaf is current, changes only once its key
#   and root are in place. Each rename is atomic, the three together are not: the marker
#   .living-ops-leaf-swap in the volume stays until the last is done. An issue stopped between
#   them is reported (exit 1), renew refuses while the marker is there, and the next issue runs
#   even over a cert.pem that verifies.
# renew: no provisioner secret (refused when LIVING_OPS_PROVISIONER_PASSWORD is set). First the
#   leaf on disk must verify against LIVING_OPS_CA_ROOT for living-ops.asyla.org: one that does
#   not (expired, another issuer, another name) is refused, exit 3 (run issue), as is an absent
#   volume or leaf (a docker that cannot list volumes is exit 1, never "absent"). Then step-ca
#   renews over mTLS with the current leaf once half its life is gone (`needs-renewal
#   --expires-in 50%`; operator: keep leaves short, renew at half life). The leaf
#   stays 24h. Only cert.pem changes (the key is kept). A failed renewal is exit 1: retry or
#   repair the CA while the leaf still verifies, run issue once it has expired.
# No reload: nginx picks up a changed cert.pem/key.pem by itself within about 60 s (the entrypoint
#   above). No restart, no `docker compose`, no Living Ops secret.
# One run at a time: an exclusive flock(1) (util-linux) on ${LIVING_OPS_LEAF_STATE}/living-ops-leaf.lock,
#   held until the script exits, so a scheduled renew and an issue by hand never write the same
#   .new files. A run that finds it held is refused (exit 3); without flock nothing runs (exit 1).
#
# step runs in the pinned smallstep/step-cli (multi-arch index digest, as openldap-leaf.sh) as root,
# with the volume read-write at /certs and the root read-only at /ca/root_ca.crt; only the two runs
# that talk to step-ca have a network (LIVING_OPS_LEAF_NETWORK, default `bridge`, d06's default
# docker bridge, egress to ca.asyla.org), every other run has none. Each new file is written as a
# .new beside its target, given its owner (0:0) and mode (key.pem 0400, cert.pem and root_ca.crt
# 0444), and only then renamed over the target: a chown that fails (userns-remap, rootless docker)
# replaces nothing. nginx's master runs as root and reads key.pem before it drops privileges.
#
# Environment: LIVING_OPS_CA_ROOT (required: the absolute host path of step-ca's root, which asyla
# places and pins; copied into the volume as root_ca.crt), LIVING_OPS_LEAF_STATE (required: an
# existing directory for the lock), STEP_CA_URL (default https://ca.asyla.org:9000). A lab may set
# LIVING_OPS_TLS_VOLUME (default living-ops-tls-certs) and LIVING_OPS_LEAF_NETWORK (default bridge).
# Exit: 0 done (or nothing due); 1 a step failed; 2 usage; 3 refused.
set -euo pipefail

STEP_CLI_IMAGE="smallstep/step-cli:0.30.2@sha256:c75414251d4d8234945fb01e1374707dcc6a7adced88679bae4f0fd526331e74"
LEAF_NAME="living-ops.asyla.org"
PROVISIONER="living-ops"
NOT_AFTER="24h"
RENEW_AT="50%"
SWAP=".living-ops-leaf-swap"

say() { printf 'living-ops-leaf: %s\n' "$*" >&2; }
die() { local code="$1"; shift; say "$*"; exit "$code"; }

usage() { say "usage: living-ops-leaf.sh issue|renew (issue reads the provisioner password on stdin)"; exit 2; }

[ "$#" -eq 1 ] || usage
MODE="$1"
case "$MODE" in issue|renew) ;; *) usage ;; esac

# Never from an environment: its presence there means the value already sits in one.
if [ -n "${LIVING_OPS_PROVISIONER_PASSWORD+x}" ]; then
  [ "$MODE" = renew ] && die 3 "refused: renew needs no provisioner password; unset LIVING_OPS_PROVISIONER_PASSWORD"
  die 3 "refused: LIVING_OPS_PROVISIONER_PASSWORD is set in the environment; unset it and write the password to issue's stdin instead"
fi
if [ "$MODE" = issue ]; then
  [ ! -t 0 ] || die 3 "refused: issue reads the provisioner password on stdin, and stdin is a terminal (OpenBao secret/v2/certificate-management/step-ca/provisioners/living-ops, field password, piped in by the deployer)"
  # No trace of the value (also when xtrace came in as SHELLOPTS=xtrace or bash -x) and no export
  # of it (allexport): both stay off for the rest of the run.
  { set +x; } 2>/dev/null
  set +a
  unset -v provisioner_pw
  IFS= read -r provisioner_pw || true
  [ -n "$provisioner_pw" ] || die 3 "refused: issue read no provisioner password on stdin (OpenBao secret/v2/certificate-management/step-ca/provisioners/living-ops, field password)"
fi
# No later process holds the deployer's pipe (or the scheduler's stdin).
exec </dev/null

CA_ROOT="${LIVING_OPS_CA_ROOT:-}"
STATE="${LIVING_OPS_LEAF_STATE:-}"
[ -n "$CA_ROOT" ] || die 2 "LIVING_OPS_CA_ROOT is not set (the host path of step-ca's root)"
[ -n "$STATE" ] || die 2 "LIVING_OPS_LEAF_STATE is not set (a directory for the lock)"
# docker reads a relative -v source as a volume name: only an absolute path is the file.
case "$CA_ROOT" in /*) ;; *) die 2 "LIVING_OPS_CA_ROOT must be an absolute path, not $CA_ROOT" ;; esac
CA_URL="${STEP_CA_URL:-https://ca.asyla.org:9000}"
VOLUME="${LIVING_OPS_TLS_VOLUME:-living-ops-tls-certs}"
NETWORK="${LIVING_OPS_LEAF_NETWORK:-bridge}"
LOCK="$STATE/living-ops-leaf.lock"
[ -d "$STATE" ] || die 1 "no directory $STATE"
[ -f "$CA_ROOT" ] || die 1 "no step-ca root at $CA_ROOT"

# The lock, on fd 9 for the rest of the run.
command -v flock >/dev/null 2>&1 || die 1 "flock (util-linux) is not on PATH: refusing to run without the lock"
exec 9>>"$LOCK" || die 1 "cannot open the lock file $LOCK"
flock -n 9 || die 3 "refused: another living-ops-leaf.sh run holds $LOCK; try again once it has ended"

# One-off step-cli: the volume read-write at /certs, the root read-only at /ca/root_ca.crt, as root.
step_run() {
  local net="$1"; shift
  docker run --rm --network "$net" --user 0 --cpus 1 \
    -v "$VOLUME:/certs" -v "$CA_ROOT:/ca/root_ca.crt:ro" "$@"
}

# 0 when the volume exists, 1 when it is absent. Asked without `docker run -v`, which would create
# an empty one. A docker that cannot answer (dockerd down, no access to its socket) is exit 1 here,
# never "absent": that would send renew to "run issue" (exit 3) and issue to creating the volume.
volume_exists() {
  local out rc=0 name
  out="$(docker volume ls -q --filter "name=^${VOLUME}\$")" || rc=$?
  [ "$rc" -eq 0 ] || die 1 "docker could not list volumes (exit $rc; dockerd down, or this user may not use docker?), so whether volume $VOLUME exists is unknown"
  while IFS= read -r name; do
    [ "$name" != "$VOLUME" ] || return 0
  done <<<"$out"
  return 1
}

# A leaf on disk that verifies against the root, for living-ops.asyla.org, now.
leaf_valid() {
  step_run none "$STEP_CLI_IMAGE" step certificate verify /certs/cert.pem \
    --roots /ca/root_ca.crt --host "$LEAF_NAME" >/dev/null 2>&1
}

# 0 when an earlier issue stopped between its renames (the marker is there), 1 when not.
swap_left() {
  local rc=0
  step_run none "$STEP_CLI_IMAGE" test -e "/certs/$SWAP" || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
    *) die 1 "could not look for $SWAP in volume $VOLUME (exit $rc)" ;;
  esac
}

needs_renewal() {
  step_run none "$STEP_CLI_IMAGE" step certificate needs-renewal /certs/cert.pem --expires-in "$RENEW_AT" \
    >/dev/null 2>&1
}

issue() {
  if ! volume_exists; then
    say "volume $VOLUME is absent: creating it"
    docker volume create "$VOLUME" >/dev/null || die 1 "could not create volume $VOLUME"
  elif swap_left; then
    say "an earlier issue stopped between its renames ($SWAP in volume $VOLUME): issuing again"
  elif leaf_valid; then
    die 3 "refused: cert.pem in volume $VOLUME is a valid leaf for $LEAF_NAME; renew it instead"
  fi
  local rc=0
  say "issuing $LEAF_NAME (${NOT_AFTER}) from $CA_URL"
  # The password reaches the container on its stdin only (`-i`, no `-e`). Inside, rm runs on
  # /dev/null; then the pipe moves to fd 3 and stdin becomes /dev/null, step reads it on `<&3`,
  # and fd 3 is closed before anything else runs: only step holds the pipe.
  # shellcheck disable=SC2016  # expanded inside the container, not here
  builtin printf '%s' "$provisioner_pw" | step_run "$NETWORK" -i "$STEP_CLI_IMAGE" bash -c '
      set -euo pipefail
      umask 077
      rm -f /certs/cert.pem.new /certs/key.pem.new /certs/root_ca.crt.new </dev/null
      exec 3<&0 </dev/null
      step ca certificate "$1" /certs/cert.pem.new /certs/key.pem.new \
        --provisioner "$2" --provisioner-password-file /dev/stdin --not-after "$3" \
        --ca-url "$4" --root /ca/root_ca.crt --san "$1" --force <&3 3<&-
      exec 3<&-
      cp /ca/root_ca.crt /certs/root_ca.crt.new
      chown 0:0 /certs/cert.pem.new /certs/key.pem.new /certs/root_ca.crt.new
      chmod 0400 /certs/key.pem.new
      chmod 0444 /certs/cert.pem.new /certs/root_ca.crt.new
      # Every file is complete and owned; the renames are the one window (see the header):
      # key.pem first, cert.pem last.
      : > "/certs/$5"
      mv -f /certs/key.pem.new /certs/key.pem
      mv -f /certs/root_ca.crt.new /certs/root_ca.crt
      mv -f /certs/cert.pem.new /certs/cert.pem
      rm -f "/certs/$5"
      ' _ "$LEAF_NAME" "$PROVISIONER" "$NOT_AFTER" "$CA_URL" "$SWAP" || rc=$?
  unset -v provisioner_pw
  if [ "$rc" -ne 0 ]; then
    if swap_left; then
      die 1 "issue stopped between its renames (exit $rc): key.pem may not match cert.pem; run issue again"
    fi
    die 1 "issue failed (exit $rc) before replacing any file: step-ca at $CA_URL unreachable or refused, or the owner 0:0 could not be set (userns-remap, rootless docker)"
  fi
  say "issued: cert.pem, key.pem, root_ca.crt in volume $VOLUME (nginx reloads within about 60 s)"
}

renew() {
  local rc=0
  volume_exists || die 3 "no volume $VOLUME: run issue"
  if swap_left; then
    die 3 "refused: an earlier issue stopped between its renames ($SWAP in volume $VOLUME), so key.pem may not match cert.pem: run issue"
  fi
  if ! leaf_valid; then
    needs_renewal || rc=$?
    [ "$rc" -ne 2 ] || die 3 "no leaf at cert.pem in volume $VOLUME: run issue"
    die 3 "refused: cert.pem in volume $VOLUME does not verify against $CA_ROOT for $LEAF_NAME (expired, another issuer, or another name): run issue"
  fi
  needs_renewal || rc=$?
  case "$rc" in
    0)
      say "due (${RENEW_AT} of its life left or less): renewing from $CA_URL"
      # shellcheck disable=SC2016  # expanded inside the container, not here
      step_run "$NETWORK" "$STEP_CLI_IMAGE" bash -c '
          set -euo pipefail
          umask 077
          rm -f /certs/cert.pem.new
          step ca renew /certs/cert.pem /certs/key.pem --out /certs/cert.pem.new \
            --ca-url "$1" --root /ca/root_ca.crt --force
          chown 0:0 /certs/cert.pem.new
          chmod 0444 /certs/cert.pem.new
          mv -f /certs/cert.pem.new /certs/cert.pem
          ' _ "$CA_URL" || rc=$?
      if [ "$rc" -ne 0 ]; then
        if leaf_valid; then
          die 1 "renew failed (exit $rc), nothing replaced; cert.pem in volume $VOLUME still verifies, so it has not expired: step-ca at $CA_URL unreachable or refused, or the owner 0:0 could not be set; retry, or repair the CA"
        fi
        die 1 "renew failed (exit $rc) and cert.pem in volume $VOLUME no longer verifies (expired): run issue"
      fi
      say "renewed: cert.pem in volume $VOLUME (nginx reloads within about 60 s)" ;;
    1) say "not due" ;;
    2) die 3 "no leaf at cert.pem in volume $VOLUME: run issue" ;;
    *) die 1 "needs-renewal failed (exit $rc)" ;;
  esac
}

"$MODE"
