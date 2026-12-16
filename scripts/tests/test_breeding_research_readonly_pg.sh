#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh dbreadonly against a real Postgres: the real script
# and compose.yml in a throwaway compose project (its own names, network and temp directory, no host
# port, removed afterwards). It proves that the read-only login reads every table and view, also ones
# made later; that it cannot write or create anything with its read-only setting turned off; that its
# password reaches no server log, also when the server logs every statement and when the statement
# fails; and that backup's dump, dbcheck, dbrestore (forced, and into a new cluster) still work.
# Needs a local docker that is already running; without one it says SKIP and tests nothing (exit 0).
# The image is compose.yml's pinned one, pulled when absent; TEST_PG_IMAGE=postgres:16 uses another.
# Run: bash scripts/tests/test_breeding_research_readonly_pg.sh
# BREEDING_RESEARCH_SH=PATH tests another copy of breeding-research.sh (a mutated one, to see cases fail).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
if ! docker info >/dev/null 2>&1; then
  echo "SKIP: no running docker here; nothing tested"
  exit 0
fi
N="brro-test-$$"
PG="$N-postgres"
T="$(mktemp -d)"
DOCKER_CONFIG="${DOCKER_CONFIG:-$HOME/.docker}"
export DOCKER_CONFIG
cleanup() {
  # The container's own user owns the data files on Linux: remove them from inside it.
  docker exec "$PG" sh -c 'rm -rf /var/lib/postgresql/data/* 2>/dev/null' >/dev/null 2>&1
  docker rm -f -v "$PG" >/dev/null 2>&1
  docker network rm "$N-net" >/dev/null 2>&1
  rm -rf "$T" 2>/dev/null
}
trap cleanup EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }
# Throwaway values, made here for this run only.
random() { head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n'; }
OWNER_PW="$(random)"; RO1="$(random)"; RO2="$(random)"

mkdir -p "$T/home/scripts/docker" "$T/app/lib" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL="${TEST_DL}"\nDOCKER_D1=%s\n' "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"
cp "${BREEDING_RESEARCH_SH:-$APP_SRC/breeding-research.sh}" "$T/app/breeding-research.sh"
# The services' dsf-intake-db attachments go (personal #2290): that network is external, made on d03 by
# breeding-research.sh intake-networks, and postgres needs only the test's own network here.
sed -e "s/breeding_research_net/$N-net/g" -e "s/container_name: breeding-research/container_name: $N/" \
  -e '/^      dsf-intake-db:$/{N;d;}' \
  ${TEST_PG_IMAGE:+-e "s#image: postgres:.*#image: $TEST_PG_IMAGE#"} "$APP_SRC/compose.yml" > "$T/app/compose.yml"

DL="$T/dl"
# breeding-research.sh ARGS..., stdin passed through; sets OUT.
br() {
  OUT="$(env -i PATH="$PATH" HOME="$T/home" DOCKER_CONFIG="$DOCKER_CONFIG" ${DOCKER_HOST:+DOCKER_HOST="$DOCKER_HOST"} \
    COMPOSE_PROJECT_NAME="$N" TEST_DL="$DL" ${FORCE:+RESTORE_FORCE="$FORCE"} bash "$T/app/breeding-research.sh" "$@" 2>&1)"
}
pg_up() {
  mkdir -p "$DL/breeding-research/pg-data"  # Docker Desktop makes a missing one inside its VM only
  DOCKER_DL="$DL" POSTGRES_PASSWORD="$OWNER_PW" DATABASE_URL=unused COMPOSE_PROJECT_NAME="$N" \
    docker compose -f "$T/app/compose.yml" --project-directory "$T/app" up -d --wait postgres >"$T/up.log" 2>&1 \
    || { cat "$T/up.log"; echo "FAIL postgres did not start"; exit 1; }
}
owner() { docker exec "$PG" psql -X -At -v ON_ERROR_STOP=1 -U breeding_research -d breeding_research -c "$1" </dev/null 2>&1; }
# As the read-only login with its password, over the container's network address (the pg_hba line a
# tunnel meets: scram, not the trusted socket). RO_PW is the password; each argument is one -c.
ro() {
  local a=() q
  for q in "$@"; do a+=(-c "$q"); done
  PGPASSWORD="$RO_PW" docker exec -e PGPASSWORD "$PG" sh -c 'exec psql -X -At -v ON_ERROR_STOP=1 -h "$(hostname -i)" -U breeding_research_ro -d breeding_research "$@"' sh "${a[@]}" </dev/null 2>&1
}

pg_up
owner "CREATE TABLE dogs (id serial PRIMARY KEY, name text); INSERT INTO dogs (name) VALUES ('a'), ('b');
  CREATE VIEW latest_dogs AS SELECT * FROM dogs; CREATE TABLE photos (id int, body bytea);" >/dev/null

# 1. Before: no such login. Refused input changes nothing.
RO_PW="$RO1"
refused=0
br dbreadonly </dev/null && refused=1
printf 'short\n' | br dbreadonly; [ "$(owner "SELECT count(*) FROM pg_roles WHERE rolname = 'breeding_research_ro'")" = 0 ] || refused=1
printf "%s'; DROP TABLE dogs; --\n" "$RO1" > "$T/in"; br dbreadonly < "$T/in" && refused=1
has "$OUT" "$RO1" && refused=1
[ "$(owner "SELECT count(*) FROM pg_roles WHERE rolname = 'breeding_research_ro'")" = 0 ] || refused=1
if [ "$refused" = 0 ]; then ok "an empty, short or quoted password is refused, nothing changed"; else bad "bad passwords refused" "$OUT"; fi

# 2. It works, with the server logging every statement; a second run changes nothing it should not.
owner "ALTER SYSTEM SET log_statement = 'all'" >/dev/null; owner "ALTER SYSTEM SET log_min_duration_statement = 0" >/dev/null
owner "SELECT pg_reload_conf()" >/dev/null; sleep 1
printf '%s\n' "$RO1" > "$T/in"
if br dbreadonly < "$T/in" && has "$OUT" "reads all 3 tables and views" && br dbreadonly < "$T/in"; then ok "dbreadonly, twice: reads all 3 tables and views"
else bad "dbreadonly, twice" "$OUT"; fi
has "$OUT" "$RO1" && bad "the password is not in the output"

# 3. Reads through the password login; the settings are in force; a wrong password is refused.
got="$(ro "SELECT count(*) FROM dogs" "SELECT count(*) FROM latest_dogs" "SHOW default_transaction_read_only" "SHOW statement_timeout" "SHOW idle_in_transaction_session_timeout" | tr '\n' ' ')"
if [ "$got" = "2 2 on 1min 5min " ]; then ok "reads a table and a view over the network; read-only, 1min and 5min limits in force"; else bad "reads and settings" "$got"; fi
RO_PW="$RO2"; if has "$(ro "SELECT 1")" "password authentication failed"; then ok "a wrong password is refused"; else bad "a wrong password is refused"; fi
RO_PW="$RO1"

# 4. A table and a view made later by the owner are readable with no further step.
owner "CREATE TABLE later (id int); INSERT INTO later VALUES (7); CREATE VIEW latest_later AS SELECT * FROM later" >/dev/null
if [ "$(ro "SELECT id FROM later" "SELECT id FROM latest_later" | tr '\n' ' ')" = "7 7 " ]; then ok "later tables and views are readable"; else bad "later tables and views are readable"; fi

# 5. With read-only turned off, every write is refused for lack of rights (not by the setting).
OFF="SET SESSION CHARACTERISTICS AS TRANSACTION READ WRITE"
[ "$(ro "$OFF" "SHOW transaction_read_only" | tail -1)" = off ] || bad "the session did turn read-only off"
n=0; bad_n=0
while IFS= read -r q; do
  [ -n "$q" ] || continue
  n=$((n + 1)); out="$(ro "$OFF" "$q")"
  if ! grep -qE 'permission denied|must be (owner|superuser)|must have|no privileges were granted' <<< "$out" || has "$out" "read-only transaction"; then
    bad_n=1; bad "refused with read-only off: $q" "$out"; fi
done <<'SQL'
INSERT INTO dogs (id, name) VALUES (99, 'x')
UPDATE dogs SET name = 'x'
DELETE FROM dogs
TRUNCATE dogs
UPDATE latest_dogs SET name = 'x'
INSERT INTO later VALUES (1)
SELECT * FROM dogs FOR UPDATE
DO 'BEGIN LOCK TABLE dogs IN ACCESS EXCLUSIVE MODE; END'
SELECT nextval('dogs_id_seq')
SELECT setval('dogs_id_seq', 100)
CREATE TABLE t (id int)
CREATE TEMP TABLE t (id int)
CREATE TABLE t AS SELECT * FROM dogs
CREATE VIEW v AS SELECT 1
CREATE FUNCTION f() RETURNS int LANGUAGE sql AS 'SELECT 1'
CREATE SCHEMA s
CREATE DATABASE d
CREATE ROLE r
CREATE EXTENSION pg_trgm
ALTER TABLE dogs ADD COLUMN x int
DROP TABLE dogs
COMMENT ON TABLE dogs IS 'x'
CREATE INDEX i ON dogs (name)
GRANT SELECT ON dogs TO PUBLIC
SET ROLE breeding_research
ALTER ROLE breeding_research_ro SUPERUSER
ALTER ROLE breeding_research_ro CONNECTION LIMIT 50
SELECT lo_creat(-1)
SELECT lo_create(0)
SELECT lo_from_bytea(0, 'x')
SELECT lo_import('/etc/hostname')
COPY dogs TO '/tmp/x'
COPY dogs TO PROGRAM 'true'
ALTER SYSTEM SET work_mem = '1MB'
SELECT pg_read_file('/etc/hostname')
SELECT rolpassword FROM pg_authid
SQL
[ "$bad_n" = 0 ] && ok "$n writes, creations and escalations refused for lack of rights, read-only off"
if [ "$(owner "SELECT count(*), max(name) FROM dogs")" = "2|b" ]; then ok "the data is as it was"; else bad "the data is as it was"; fi

# 6. What a role may always do to itself (settings, its own password) is undone by a re-run, which
# is also how the password is changed.
ro "$OFF" "ALTER ROLE breeding_research_ro SET default_transaction_read_only = off" "ALTER ROLE breeding_research_ro IN DATABASE breeding_research SET statement_timeout = 0" >/dev/null
[ "$(ro "SHOW default_transaction_read_only" "SHOW statement_timeout" | tr '\n' ' ')" = "off 0 " ] || bad "the role loosened its own settings (the case this test is for)"
printf '%s\n' "$RO2" > "$T/in"; br dbreadonly < "$T/in" || bad "dbreadonly with a new password" "$OUT"
old="$(ro "SELECT 1")"; RO_PW="$RO2"
if has "$old" "password authentication failed" && [ "$(ro "SHOW default_transaction_read_only" "SHOW statement_timeout" | tr '\n' ' ')" = "on 1min " ]; then
  ok "a re-run changes the password and restores the settings"
else bad "a re-run changes the password and restores the settings" "$old"; fi

# 7. The password statement failing (the superuser's sessions made read-only): reported, not logged.
owner "ALTER ROLE breeding_research SET default_transaction_read_only = on" >/dev/null
if br dbreadonly < "$T/in"; then bad "a failed psql is a failure"; elif has "$OUT" "nothing changed" && has "$OUT" "cannot execute ALTER ROLE" && ! has "$OUT" "$RO2"; then ok "a failed password statement is reported without the password"
else bad "a failed password statement is reported without the password"; fi
docker exec "$PG" psql -X -q -U breeding_research -d breeding_research -c "SET default_transaction_read_only = off" -c "ALTER ROLE breeding_research RESET default_transaction_read_only" </dev/null >/dev/null
logs="$(docker logs "$PG" 2>&1)"
if ! has "$logs" "SELECT count(*) FROM later" && has "$logs" "CREATE TABLE later" && ! has "$logs" "$RO1" && ! has "$logs" "$RO2"; then
  ok "no password in the server log, which did log every other statement"
else bad "no password in the server log, which did log every other statement"; fi

# 8. The dump: backup's own (do_pg_dump, through _backup) names no role, and dbcheck passes.
br _backup </dev/null
D="$DL/breeding-research/pgdump/breeding_research.dump"
if [ -s "$D" ] && ! docker exec -i "$PG" pg_restore -f - < "$D" | grep -q breeding_research_ro; then ok "backup's dump does not name the role"
else bad "backup's dump does not name the role" "$OUT"; fi
if br dbcheck </dev/null; then ok "dbcheck passes (a container without the role)"; else bad "dbcheck passes" "$OUT"; fi

# 9. A dump that does carry the grants (pg_dump without --no-acl): plain pg_restore fails on the
# missing role, which is why; dbcheck restores it.
docker exec "$PG" pg_dump -U breeding_research -d breeding_research -Fc </dev/null > "$T/acl.dump"
owner "CREATE DATABASE probe" >/dev/null
docker exec -i "$PG" pg_restore -f - < "$T/acl.dump" | sed 's/breeding_research_ro/no_such_role/g' > "$T/acl.sql"
if has "$(docker exec -i "$PG" psql -X -q -v ON_ERROR_STOP=1 -U breeding_research -d probe < "$T/acl.sql" 2>&1)" 'role "no_such_role" does not exist'; then
  ok "control: grants to a missing role do fail a restore"
else bad "control: grants to a missing role do fail a restore"; fi
if br dbcheck "$T/acl.dump" </dev/null; then ok "dbcheck passes on a dump that carries the grants"; else bad "dbcheck on a dump with grants" "$OUT"; fi

# 10. dbrestore over the live tables: the role still reads all of them, and still cannot write.
owner "DELETE FROM dogs" >/dev/null
if FORCE=1 br dbrestore breeding_research </dev/null && ! has "$OUT" "no breeding_research_ro role" \
    && [ "$(ro "SELECT count(*) FROM dogs" "SELECT id FROM latest_later" | tr '\n' ' ')" = "2 7 " ] \
    && has "$(ro "$OFF" "DELETE FROM dogs")" "permission denied"; then
  ok "RESTORE_FORCE=1 dbrestore: the role reads the restored tables, and cannot write"
else bad "RESTORE_FORCE=1 dbrestore keeps the role's access" "$OUT"; fi

# 11. A new cluster (a rebuilt host): either dump restores with no such role, dbrestore says so, and
# dbreadonly brings the login back.
cp "$D" "$T/own.dump"
for dump in "$T/own.dump" "$T/acl.dump"; do
  docker exec "$PG" sh -c 'rm -rf /var/lib/postgresql/data/*' >/dev/null 2>&1; docker rm -f -v "$PG" >/dev/null
  DL="$T/dl-${dump##*/}"; mkdir -p "$DL"; pg_up
  if br dbrestore "$dump" </dev/null && has "$OUT" "no breeding_research_ro role" && br dbreadonly < "$T/in" \
      && [ "$(ro "SELECT count(*) FROM dogs" "SELECT id FROM latest_later" | tr '\n' ' ')" = "2 7 " ]; then
    ok "a new cluster: ${dump##*/} restores, dbrestore names the missing role, dbreadonly restores access"
  else bad "a new cluster: ${dump##*/}" "$OUT"; fi
done

# 12. Removing the login as README.md says leaves the data.
if owner "DROP OWNED BY breeding_research_ro; DROP ROLE breeding_research_ro" >/dev/null \
    && [ "$(owner "SELECT count(*) FROM pg_roles WHERE rolname = 'breeding_research_ro'")" = 0 ] \
    && [ "$(owner "SELECT count(*) FROM dogs")" = 2 ]; then ok "README.md's removal drops the login, not the data"
else bad "README.md's removal"; fi

exit "$fail"
