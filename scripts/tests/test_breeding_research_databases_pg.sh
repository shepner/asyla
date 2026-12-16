#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh backup, dbcheck, dbrestore and a restored host's
# load with two databases, against a real Postgres: the real script and compose.yml in a throwaway
# compose project (its own names, network and temp directory, no host port, removed afterwards).
# Made-up data only. It proves that breeding_research and dsf (pictures as bytea, identity, views,
# foreign keys, grants to the desktop login) are dumped, mirrored and restore with every table and
# row; that pg_dump really failing on dsf (a table's data file gone) is an exit 1 that keeps dsf's
# last good dump while breeding_research's is new; that dbcheck sees a live change; that dbrestore
# touches only the database it names; and that a new cluster gets both databases back.
# The failure cases one by one: test_breeding_research_backup_sh.sh (offline).
# Needs a local docker that is already running; without one it says SKIP and tests nothing (exit 0).
# The image is compose.yml's pinned one, pulled when absent.
# Run: bash scripts/tests/test_breeding_research_databases_pg.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
if ! docker info >/dev/null 2>&1; then
  echo "SKIP: no running docker here; nothing tested"
  exit 0
fi
N="brdb-test-$$"
PG="$N-postgres"
T="$(mktemp -d)"
DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export DOCKER_CONFIG
wipe() {
  # The container's own user owns the data files on Linux: remove them from inside it.
  docker exec "$PG" sh -c 'rm -rf /var/lib/postgresql/data/* 2>/dev/null' >/dev/null 2>&1
  docker rm -f -v "$PG" >/dev/null 2>&1
}
cleanup() { wipe; docker network rm "$N-net" >/dev/null 2>&1; rm -rf "$T" 2>/dev/null; }
trap cleanup EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }
OWNER_PW="$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')"

mkdir -p "$T/home/scripts/docker" "$T/app/lib" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
# backup_lib.sh needs bash 4.1 (exec {fd}>), flock, GNU stat and date; macOS has none of them.
mkdir "$T/bin"
if [ "$(env PATH="$PATH" bash -c 'echo $((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))')" -lt 401 ] || ! command -v flock >/dev/null; then
  printf '\n# test only: no flock or bash < 4.1 here\n_backup_lock() { :; }\n' >> "$T/home/scripts/docker/backup_lib.sh"
fi
if ! stat -c %a / >/dev/null 2>&1; then
  printf '#!/bin/bash\necho "755 1 1"\n' > "$T/bin/stat"
  printf '#!/bin/bash\nif [ "${1:-}" = -Is ]; then exec /bin/date +%%Y-%%m-%%dT%%H:%%M:%%S%%z; fi\nexec /bin/date "$@"\n' > "$T/bin/date"
  chmod +x "$T/bin/stat" "$T/bin/date"
fi
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"
cp "$APP_SRC/breeding-research.sh" "$T/app/breeding-research.sh"
# The services' dsf-intake-db attachments go (personal #2290): that network is external, made on d03 by
# breeding-research.sh intake-networks, and postgres needs only the test's own network here.
sed -e "s/breeding_research_net/$N-net/g" -e "s/container_name: breeding-research/container_name: $N/" \
  -e '/^      dsf-intake-db:$/{N;d;}' "$APP_SRC/compose.yml" > "$T/app/compose.yml"
if ! grep -q "container_name: $PG\$" "$T/app/compose.yml" || grep -q 'container_name: breeding-research' "$T/app/compose.yml" \
    || grep -q '^      dsf-intake-db:$' "$T/app/compose.yml"; then
  echo "FAIL the test's own container names are not in place; nothing started"; exit 1
fi

APP="$T/dl/breeding-research"; DUMPS="$APP/pgdump"; MIRROR="$T/d1/breeding-research/mirror"
br() {
  OUT="$(env -i PATH="$T/bin:$PATH" HOME="$T/home" DOCKER_CONFIG="$DOCKER_CONFIG" ${DOCKER_HOST:+DOCKER_HOST="$DOCKER_HOST"} \
    COMPOSE_PROJECT_NAME="$N" BACKUP_LOCK_DIR="$T" ${FORCE:+RESTORE_FORCE="$FORCE"} bash "$T/app/breeding-research.sh" "$@" </dev/null 2>&1)"
}
pg_up() {
  mkdir -p "$APP/pg-data"
  DOCKER_DL="$T/dl" POSTGRES_PASSWORD="$OWNER_PW" DATABASE_URL=unused COMPOSE_PROJECT_NAME="$N" \
    docker compose -f "$T/app/compose.yml" --project-directory "$T/app" up -d --wait postgres >"$T/up.log" 2>&1 \
    || { cat "$T/up.log"; echo "FAIL postgres did not start"; exit 1; }
}
sql() { docker exec -i "$PG" psql -X -q -At -v ON_ERROR_STOP=1 -U breeding_research -d "$1" 2>&1; }
# Every row of every made-up table, as one checksum per database.
sum_dsf() { echo "SELECT md5(string_agg(d::text, '|' ORDER BY id)) FROM dogs d; SELECT md5(string_agg(i::text, '|' ORDER BY id)) FROM inbox i;" | sql dsf; }
sum_br() { echo "SELECT md5(string_agg(n::text, '|' ORDER BY id)) FROM nodes n;" | sql breeding_research; }

pg_up
sql breeding_research >/dev/null <<'SQL'
CREATE ROLE breeding_research_ro LOGIN;
CREATE DATABASE dsf OWNER breeding_research;
CREATE TABLE nodes (id int PRIMARY KEY, name text);
INSERT INTO nodes SELECT g, 'node ' || g FROM generate_series(1, 5000) g;
CREATE TABLE empty_one (id int);
SQL
sql dsf >/dev/null <<'SQL'
CREATE TABLE dogs (id int GENERATED ALWAYS AS IDENTITY PRIMARY KEY, name text, notes text);
INSERT INTO dogs (name, notes) SELECT 'Test dog ' || g, E'line one\nline two\ttab \\. æøå' FROM generate_series(1, 2000) g;
CREATE TABLE inbox (id int PRIMARY KEY, dog int REFERENCES dogs (id), picture bytea);
INSERT INTO inbox SELECT g, g, decode(string_agg(md5(g::text || s), ''), 'hex') FROM generate_series(1, 4) g, generate_series(1, 200000) s GROUP BY g;
CREATE TABLE "Mixed Case" (id int);
INSERT INTO "Mixed Case" VALUES (1);
CREATE VIEW named AS SELECT name FROM dogs;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO breeding_research_ro;
ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO breeding_research_ro;
SQL
DSF1="$(sum_dsf)"; BR1="$(sum_br)"
[ "$(echo "SELECT sum(length(picture)) FROM inbox" | sql dsf)" = 12800000 ] || { echo "FAIL the test's own data"; exit 1; }

# 1. Both dumped, mirrored, restore-tested, equal to the live databases.
if br backup && cmp -s "$DUMPS/dsf.dump" "$MIRROR/pgdump/dsf.dump" && cmp -s "$DUMPS/breeding_research.dump" "$MIRROR/pgdump/breeding_research.dump" \
    && [ ! -e "$MIRROR/pg-data" ]; then ok "backup: both dumps made and mirrored"; else bad "backup: both dumps" "$OUT"; fi
if br dbcheck && has "$OUT" "dsf.dump restores: 3 table(s), 2005 row(s)" && has "$OUT" "breeding_research.dump restores: 2 table(s), 5000 row(s)" \
    && [ "$(grep -c 'has the same tables and row counts' <<< "$OUT")" = 2 ]; then ok "dbcheck: both restore, 12.8 MB of pictures included, and equal the live databases"
else bad "dbcheck: both" "$OUT"; fi
if [ -z "$(docker ps -aq --filter name=breeding-research-dbcheck-)" ]; then ok "dbcheck left no container"; else bad "dbcheck left no container"; fi

# Another session's temporary table is not a table to check (its rows cannot be read from here).
docker exec -i "$PG" psql -X -q -U breeding_research -d dsf -c "CREATE TEMP TABLE scratch AS SELECT 1 AS id" -c "SELECT pg_sleep(40)" </dev/null >/dev/null 2>&1 &
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ "$(echo "SELECT count(*) FROM pg_tables WHERE tablename = 'scratch'" | sql dsf)" = 1 ] && break; sleep 1
done
if br dbcheck dsf && [ "$(echo "SELECT count(*) FROM pg_tables WHERE tablename = 'scratch'" | sql dsf)" = 1 ] && has "$OUT" "has the same tables and row counts"; then
  ok "dbcheck: another session's temporary table is left out"
else bad "dbcheck: another session's temporary table" "$OUT"; fi
wait

# 2. A live change after the dump: a warning that names the table.
echo "INSERT INTO dogs (name) VALUES ('later')" | sql dsf
if br dbcheck dsf && has "$OUT" "[WARN] dbcheck: dsf: the live database differs" && has "$OUT" "public.dogs	2001"; then ok "dbcheck: a live change is a warning with the table and counts"
else bad "dbcheck: a live change" "$OUT"; fi

# 3. dbrestore dsf: refused over tables; forced, dsf is as dumped, the desktop login still reads it,
# breeding_research is untouched.
echo "INSERT INTO nodes VALUES (9999, 'later')" | sql breeding_research
BR2="$(sum_br)"
if ! br dbrestore dsf && has "$OUT" "dsf has 3 user table(s); refusing" && ! br dbrestore; then ok "dbrestore: refused over tables, and without a name"; else bad "dbrestore refusals" "$OUT"; fi
if FORCE=1 br dbrestore dsf && [ "$(sum_dsf)" = "$DSF1" ] && [ "$(sum_br)" = "$BR2" ] && ! has "$OUT" "breeding_research_ro" \
    && [ "$(echo "SELECT bool_and(has_table_privilege('breeding_research_ro', c.oid, 'SELECT')) FROM pg_class c WHERE relnamespace = 'public'::regnamespace AND relkind IN ('r', 'v')" | sql dsf)" = t ]; then
  ok "RESTORE_FORCE=1 dbrestore dsf: dsf as dumped, its read rights kept, breeding_research untouched"
else bad "RESTORE_FORCE=1 dbrestore dsf" "$OUT"; fi

# 4. pg_dump really fails on dsf: one table's data file is gone from under the server.
cp "$DUMPS/dsf.dump" "$T/good.dump"
rel="$(echo "SELECT pg_relation_filepath('\"Mixed Case\"')" | sql dsf)"
echo CHECKPOINT | sql dsf
docker exec "$PG" mv "/var/lib/postgresql/data/$rel" /tmp/gone
if br backup; then bad "backup fails when dsf's pg_dump fails" "$OUT"
elif has "$OUT" "pg_dump of dsf failed" && cmp -s "$T/good.dump" "$DUMPS/dsf.dump" && cmp -s "$T/good.dump" "$MIRROR/pgdump/dsf.dump" \
    && cmp -s "$DUMPS/breeding_research.dump" "$MIRROR/pgdump/breeding_research.dump" \
    && br dbcheck breeding_research && has "$OUT" "5001 row(s)" && has "$OUT" "has the same tables"; then
  ok "pg_dump of dsf really failing: exit 1, dsf's last good dump kept in both places, breeding_research's is new"
else bad "pg_dump of dsf really failing" "$OUT"; fi
docker exec "$PG" mv /tmp/gone "/var/lib/postgresql/data/$rel"
if br backup; then ok "backup passes again once dsf can be dumped"; else bad "backup passes again" "$OUT"; fi

# 5. A new cluster with the mirror's dumps (a rebuilt host): both databases come back, and the missing
# login is named. (up itself also starts the app, whose image this test does not pull: its order is
# test_breeding_research_backup_sh.sh's.)
SEQ1="$(echo "SELECT last_value, is_called FROM dogs_id_seq" | sql dsf)"
wipe; rm -rf "$DUMPS"; cp -R "$MIRROR/pgdump" "$DUMPS"; pg_up
if br dbrestore breeding_research && br dbrestore dsf && has "$OUT" "creating it" && has "$OUT" "no breeding_research_ro role" && has "$OUT" "dsf_db.py --apply" \
    && [ "$(sum_dsf)" = "$DSF1" ] && [ "$(sum_br)" = "$BR2" ] \
    && SEQ2="$(echo "SELECT last_value, is_called FROM dogs_id_seq" | sql dsf)" && [ "$SEQ1" = "2000|t" ] && [ "$SEQ2" = "$SEQ1" ] \
    && NEXT="$(echo "INSERT INTO dogs (name) VALUES ('next') RETURNING id" | sql dsf)" && [ "$NEXT" = 2001 ]; then
  ok "a new cluster: both databases restored, every row, and dsf's next id follows on"
else bad "a new cluster" "dsf's id sequence before '$SEQ1', after '${SEQ2:-}', next id '${NEXT:-}': $OUT"; fi

exit "$fail"
