#!/bin/bash
# promtool over asyla's own scrape files of d06's operations Prometheus
# (d06/apps/observability/prometheus/scrape/), read as theOrg's image reads them
# (scrape_config_files). In Docker, no network: prom/prometheus:v2.55.1, the base of theOrg's image
# at 5abcf143. A file with a bad key must fail, so a check that reads nothing is seen.
#
#   bash scripts/tests/test_d06_scrape_files.sh
#
# Exit 0 when every case passes, or with "skip" when Docker does not answer.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
IMAGE="prom/prometheus:v2.55.1"
docker info >/dev/null 2>&1 || { echo "skip  promtool: Docker does not answer"; exit 0; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/scrape"
cp "$REPO"/d06/apps/observability/prometheus/scrape/*.yml "$work/scrape/"
printf 'scrape_config_files: [/w/scrape/*.yml]\n' > "$work/prometheus.yml"

promtool() {
  docker run --rm --network none -v "$work:/w:ro" --entrypoint promtool "$IMAGE" check config /w/prometheus.yml 2>&1
}

rc=0
if got="$(promtool)"; then echo "ok    promtool: the scrape files load together"
else echo "FAIL  promtool: $got"; rc=1; fi

sed 's/honor_labels:/honour_labels:/' "$work/scrape/workload-identity.yml" > "$work/bad"
mv "$work/bad" "$work/scrape/workload-identity.yml"
if got="$(promtool)"; then echo "FAIL  promtool: a bad key in workload-identity.yml passed: $got"; rc=1
elif [[ "$got" == *honour_labels* ]]; then echo "ok    promtool: a bad key in workload-identity.yml fails"
else echo "FAIL  promtool: failed, but not on the bad key: $got"; rc=1; fi
exit "$rc"
