#!/bin/bash
# The files of theOrg's workload-identity on d03, d05 and d06, offline:
#   - every file taken unchanged from theOrg has the sha256 recorded in
#     fixtures/workload-identity-upstream.sha256. Recorded 2026-12-03 from theOrg/workload-identity
#     main 08d7fb6e (compose.yml is its compose.example.yml) and, for hostid/spiffe-roles.json,
#     theOrg/secrets-vault main 01c2c87e. To take a new upstream revision: copy the files, run
#     shasum again over the same paths, and change the two revisions here;
#   - d03's, d05's and d06's workload-identity-agent are byte-equal, but for the host's name and address in host-certificate.conf;
#   - .gitignore does not hide the settings, the credential helpers and ca/ek-ca.crt. It does hide host-certificate.env,
#     which `up` makes on the host: so the updater does not delete it;
#   - ca/ek-ca.crt holds certificates and no key; host-certificate.conf names a hostid image by digest
#     and the host's own LAN address for the metrics, which the firewall of `up` is for.
# Run: bash scripts/tests/test_workload_identity_files.sh [REPO]   (REPO: another tree, to see it fail)
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "${1:-$HERE/../..}" || exit 2
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
verdict() { if [ "$1" = 0 ]; then ok "$2"; else bad "$2" "${3:-}"; fi; }

S=d05/apps/workload-identity
A3=d03/apps/workload-identity-agent
A5=d05/apps/workload-identity-agent
A6=d06/apps/workload-identity-agent
SUMS="$HERE/fixtures/workload-identity-upstream.sha256"

out="$(shasum -a 256 -c "$SUMS" 2>&1)"
verdict $? "theOrg's files are unchanged ($(grep -c . "$SUMS") files)" "$(grep -v ': OK$' <<<"$out")"

out="$(diff -r -x host-certificate.conf "$A5" "$A6" 2>&1)"
verdict $? "d05's and d06's workload-identity-agent are equal" "$out"
out="$(diff -r -x host-certificate.conf "$A5" "$A3" 2>&1)"
verdict $? "d05's and d03's workload-identity-agent are equal" "$out"
rest() { sed -E "1s/ on $1\\./ on HOST./; s/^(WORKLOAD_IDENTITY_HOST)=$1\$/\\1=HOST/; s/^(WORKLOAD_IDENTITY_METRICS_ADDRESS)=.*/\\1=ADDRESS/" "$1/apps/workload-identity-agent/host-certificate.conf"; }
out="$(diff <(rest d05) <(rest d06) 2>&1)"
verdict $? "their settings differ by the host's name and address only" "$out"
out="$(diff <(rest d05) <(rest d03) 2>&1)"
verdict $? "d03's settings differ from d05's by the host's name and address only" "$out"

for f in "$A3/host-certificate.conf" "$A5/host-certificate.conf" "$A6/host-certificate.conf" "$S/ca/ek-ca.crt" "$A5/docker-credential-workload-identity-env" \
  "$A6/docker-credential-workload-identity-env" "$A3/docker-credential-workload-identity-env"; do
  git check-ignore -q --no-index "$f"
  [ $? = 1 ]
  verdict $? "$f is not ignored, so it is committed, installed and kept"
done
for f in "$A3/host-certificate.env" "$A5/host-certificate.env" "$A6/host-certificate.env"; do
  git check-ignore -q --no-index "$f" && [ -z "$(git ls-files -- "$f")" ]
  verdict $? "$f is ignored and not in the repo, so the updater leaves the host's alone"
done

for h in d03:10.0.0.62 d05:10.0.0.64 d06:10.0.0.65; do
  ip="${h#*:}" h="${h%:*}"
  f="$h/apps/workload-identity-agent/host-certificate.conf"
  grep -qx "WORKLOAD_IDENTITY_HOST=$h" "$f" && grep -qxF "WORKLOAD_IDENTITY_METRICS_ADDRESS=$ip" "$f" &&
    grep -Eqx 'HOSTID_IMAGE=gitea\.asyla\.org/theorg/workload-identity-hostid:hostid-[0-9]{8}(\.[0-9]+)?@sha256:[0-9a-f]{64}' "$f"
  verdict $? "$f: the host, its address, the image by digest"
done

n="$(grep -c 'BEGIN CERTIFICATE' "$S/ca/ek-ca.crt")"
[ "$n" -ge 1 ] && [ "$n" -le 2 ] && ! grep -q 'KEY' "$S/ca/ek-ca.crt" && openssl x509 -in "$S/ca/ek-ca.crt" -noout
verdict $? "ca/ek-ca.crt holds one or two certificates and no key" "$n certificates"
python3 -I -c 'import json, sys; sys.exit(not isinstance(json.load(open(sys.argv[1])), dict))' "$S/hostid/image-digests.json"
verdict $? "hostid/image-digests.json is a JSON table"

for f in "$S/reenrol.sh" "$S/smoke/smoke.sh" "$A5/host-certificate.sh" "$A5/smoke/smoke.sh" \
  "$S/workload-identity.sh" "$A5/workload-identity-agent.sh" "$A5/metrics-firewall.sh" "$A5/docker-credential-workload-identity-env"; do
  bash -n "$f" && [ -x "$f" ]
  verdict $? "$f runs"
done
exit "$fail"
