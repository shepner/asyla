#!/bin/bash
# The host side of the operator's run "re-enrol hosts", on d05. asyla's pipeline calls it over SSH
# (../asyla-pipeline.example.yml); a person can too.
#
#   reenrol.sh show
#       One line for each waiting host: which TPM asks, since when, and what stands in the way. The last
#       line is "approvable:" and the ids of the requests that `approve` would take: from the recorded
#       TPM, of a host whose certificate has ended, with no copy alert, and no second key or
#       name that asked with that TPM in the last 30 minutes, and that has come for 12 minutes without a longer
#       pause. The line of one that is only too early says "NOT YET, wait until" and the time right after the id.
#   reenrol.sh approve ID...
#       Approves exactly these requests if they are still what `show` calls approvable, then waits until
#       those hosts have attested. A host looks for its certificate every 5 minutes.
#
# For one host, by a person who knows why. Both take HOST and ID from `show`, and wait as above:
#   reenrol.sh approve-different-tpm HOST ID   the host has a new TPM: it was rebuilt, or given one after a
#                                              copy alert. The old TPM and its certificates are retired
#   reenrol.sh approve-still-valid HOST ID     the host lost its files while its certificate was valid
#
# Exit codes: 0 every host named is back, 1 not every one, 2 wrong words, 3 nothing is wrong, but it is too early
# for some: try again at the time it says. Those that were not too early are back. The issuer does all the judging;
# nothing here signs or decides. No secret.
set -u -o pipefail
export LC_ALL=C   # [a-z] means a to z

usage() {
  echo "usage: reenrol.sh show | approve ID... | approve-different-tpm HOST ID | approve-still-valid HOST ID" >&2
  exit 2
}

# The words come through SSH, so each one is checked before anything runs.
is_id() { [[ "$1" =~ ^[0-9a-f]{24}$ ]]; }
is_host() { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]{0,30}[a-z0-9])?$ ]]; }

hostid() {
  local id
  id="$(docker ps -q --no-trunc --filter label=com.docker.compose.project=workload-identity \
    --filter label=com.docker.compose.service=hostid-controller)"
  if [ -z "$id" ]; then
    echo "hostid-controller does not run on $(hostname -s)" >&2
    return 1
  fi
  docker exec "$id" /hostid "$@"
}

# `hostid pending` indents what belongs to the line above.
show() {
  local ids text
  # The ids first: a request that comes in between is shown and is not approvable yet, never the reverse.
  ids="$(hostid pending --ids)" && text="$(hostid pending)" || return 1
  awk '
    /^  / { sub(/^ +/, ""); line = line ". " $0; next }
    { if (NR > 1) print line; line = $0 }
    END { print line }
  ' <<<"$text"
  echo "approvable:${ids:+ ${ids//$'\n'/ }}"
}

# approve_and_wait WORDS...: prints what the issuer says, then waits for the hosts it approved, also when
# it refused others.
approve_and_wait() {
  local text rc hosts early=
  text="$(hostid approve "$@")"
  rc=$?
  echo "$text"
  # Only when every refusal is for this one reason, at the place where the issuer writes the reason. And only with
  # hostid's own code for "not all approved": the text of a docker exec that was killed may not be all of it.
  if [ "$rc" = 1 ] && grep -q ': NOT approved ' <<<"$text" &&
    ! grep ': NOT approved ' <<<"$text" | grep -Evq '^[a-z0-9-]*: NOT approved \(request [0-9a-f]{24}\): NOT YET, '; then
    early=1 rc=0
  fi
  mapfile -t hosts < <(sed -n 's/^\([a-z0-9-]*\): approved as .*/\1/p' <<<"$text")
  if [ "${#hosts[@]}" != 0 ]; then
    echo "waiting for ${hosts[*]}, up to 15 minutes"
    hostid wait-attested -timeout 15m "${hosts[@]}" || rc=1
  fi
  [ "$rc" = 0 ] || { echo "not every host is back: run 'show' again" >&2; return 1; }
  if [ -n "$early" ]; then
    if [ "$1" = --same-tpm ]; then
      echo "too early for those NOT approved, and nothing is broken: run 'show' again at the time above, then approve what it calls approvable"
    else
      echo "too early: give the same command again at the time above"
    fi
    return 3
  fi
}

what="${1:-}"
[ $# = 0 ] || shift
case "$what" in
  show)
    [ $# = 0 ] || usage
    show
    ;;
  approve)
    if [ $# = 0 ] || [ $# -gt 20 ]; then usage; fi
    for a in "$@"; do is_id "$a" || usage; done
    approve_and_wait --same-tpm "$@"
    ;;
  approve-different-tpm | approve-still-valid)
    if [ $# != 2 ] || ! is_host "$1" || ! is_id "$2"; then usage; fi
    approve_and_wait "--${what#approve-}" "$1" "$2"
    ;;
  *) usage ;;
esac
