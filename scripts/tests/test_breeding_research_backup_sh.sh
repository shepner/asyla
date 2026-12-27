#!/bin/bash
# d03/apps/breeding-research/breeding-research.sh backup, dbcheck, dbrestore and a restored host's up
# with more than one database, against a docker stub whose "server" is a directory per database and a
# file per table. It proves: every database the server lists is dumped and mirrored; one database's
# failed dump is reported, makes backup exit 1, keeps that database's last good dump (here and in
# the mirror) and does not stop the other's; a dump whose database is gone is an error; dbcheck
# checks each dump against itself and the live database; dbrestore refuses without a name, over
# existing tables and for another database's dump, writes only to the one named, and stops the app and
# the running job-* services meanwhile, then starts exactly those again; a restored host's up loads every dump before the app starts, and goes on after a failure.
# The same against a real Postgres: test_breeding_research_databases_pg.sh (needs docker).
# Nothing here reaches a registry, the vault or a host.
# Run: bash scripts/tests/test_breeding_research_backup_sh.sh
# BREEDING_RESEARCH_SH=PATH tests another copy of breeding-research.sh (a mutated one, to see cases fail).
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP_SRC="$REPO/d03/apps/breeding-research"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
has() { grep -qF -- "$2" <<< "$1"; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app/lib" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$APP_SRC/compose.yml" "$T/app/"
cp "$APP_SRC/lib/docker-native-build.sh" "$T/app/lib/"
cp "${BREEDING_RESEARCH_SH:-$APP_SRC/breeding-research.sh}" "$T/app/breeding-research.sh"
# backup_lib's _backup_lock needs bash 4.1 (exec {fd}>) and flock; macOS has neither.
TBASH="$(PATH=/usr/bin:/bin command -v bash)"
if [ "$("$TBASH" -c 'echo $((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))')" -lt 401 ] || ! PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v flock >/dev/null; then
  printf '\n# test only: no flock or bash < 4.1 here\n_backup_lock() { :; }\n' >> "$T/home/scripts/docker/backup_lib.sh"
fi

# The server: $S/live/DB/TABLE, one line per row; it runs when $S/running exists. A dump is a text
# file: "DUMP DB", then "TABLE ROW" lines. $S/fail-dump-DB, $S/bad-dump-DB (a dump that does not
# read back) and $S/fail-restore-DB make that step fail; $S/lose-row makes a restore lose a row.
# compose's services are postgres, breeding-research and the job-* names in $S/jobs; one runs when
# $S/app-running or $S/job-NAME-running exists. $S/fail-services and $S/fail-stop-SERVICE fail.
S="$T/server"
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
root="$S/live"
if [ "$1" = exec ]; then root="$S/throwaway"; fi
db=""; prev=""; for a in "$@"; do case "$prev" in -d) db="$a" ;; esac; prev="$a"; sql="$a"; done
tables() { ls "$root/$db" 2>/dev/null; }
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
  *"ps -q --status running postgres") if [ -e "$S/running" ]; then echo pg1; fi ;;
  *"ps -q --status running breeding-research") if [ -e "$S/app-running" ]; then echo app1; fi ;;
  *"ps -q --status running job-"* | *"ps -q --status running intake-sheet"* | *"ps -q --status running dog-research"*) if [ -e "$S/$sql-running" ]; then echo "$sql-id"; fi ;;
  *"config --services") [ ! -e "$S/fail-services" ] || exit 1
    echo postgres; echo breeding-research; cat "$S/jobs" 2>/dev/null; exit 0 ;;
  *" stop "*) if [ -e "$S/fail-stop-$sql" ]; then echo "stub: cannot stop $sql" >&2; exit 1; fi
    case "$sql" in breeding-research) rm -f "$S/app-running" ;; job-* | intake-sheet | dog-research) rm -f "$S/$sql-running" ;; *) exit 9 ;; esac ;;
  *" start job-"* | *" start intake-sheet" | *" start dog-research") touch "$S/$sql-running" ;;
  "inspect -f"*) echo "POSTGRES_PASSWORD=stub" ;;
  *"config --images") echo "postgres:stub" ;;
  "image inspect"*) ;;
  "run -d --name"*) rm -rf "$S/throwaway"; mkdir -p "$S/throwaway/breeding_research" ;;
  "rm -f -v"*) rm -rf "$S/throwaway" ;;
  *" up -d"*) touch "$S/running"; mkdir -p "$S/live/breeding_research"; : > "$STUB_PGDATA/PG_VERSION"
    case "$*" in *" postgres") ;; *) touch "$S/app-running" ;; esac ;;
  *" start breeding-research") touch "$S/app-running" ;;
  *pg_isready*) ;;
  *" pg_dump "*)
    if [ -e "$S/fail-dump-$db" ]; then echo "DUMP $db"; echo "pg_dump: error: stub" >&2; exit 1; fi
    if [ -e "$S/bad-dump-$db" ]; then echo "garbage"; exit 0; fi
    echo "DUMP $db"; for t in $(tables); do echo "TABLE $t"; sed "s/^/ROW $t /" "$root/$db/$t"; done ;;
  *"pg_restore --list")
    read -r w name; cat >/dev/null; [ "$w" = DUMP ] || { echo "pg_restore: error: stub" >&2; exit 1; }
    printf ';\n; Archive created at 2026-01-01\n;     dbname: %s\n;     TOC Entries: 1\n' "$name" ;;
  *"pg_restore -f -")
    awk '$1 == "TABLE" { if (o) print "\\."; print "CREATE TABLE public." $2 " ("; print ");"; print "COPY public." $2 " (id) FROM stdin;"; o = 1 }
      $1 == "ROW" { print $3 } END { if (o) print "\\." }' ;;
  *" pg_restore -U "*)
    if [ ! -d "$root/$db" ]; then echo "no database $db" >&2; exit 1; fi
    read -r _ from; if [ -e "$S/fail-restore-$from" ]; then cat >/dev/null; echo "pg_restore: error: stub" >&2; exit 1; fi
    if [ -n "$(tables)" ]; then case "$*" in *" --clean "*) rm -f "$root/$db"/* ;; *) echo "relation exists" >&2; exit 1 ;; esac; fi
    while read -r k t v; do case "$k" in TABLE) : > "$root/$db/$t" ;; ROW) echo "$v" >> "$root/$db/$t" ;; esac; done
    if [ -e "$S/lose-row" ]; then t="$(tables | head -1)"; sed -i.bak 1d "$root/$db/$t"; rm -f "$root/$db/$t.bak"; fi ;;
  *"psql "*)
    case "$sql" in
      "SELECT datname FROM"*) [ ! -e "$S/fail-list" ] || exit 1
        ls "$root" | grep -x breeding_research; ls "$root" | grep -vx breeding_research; exit 0 ;;
      "SELECT count(*) FROM pg_catalog.pg_database WHERE datname = '"*) n="${sql##*= \'}"; n="${n%\'}"; if [ -d "$root/$n" ]; then echo 1; else echo 0; fi ;;
      "SELECT count(*) FROM (SELECT format"*) [ -d "$root/$db" ] || exit 2; tables | grep -c . || true ;;
      "SELECT t || "*) for t in $(tables); do printf 'public.%s\t%s\n' "$t" "$(grep -c . "$root/$db/$t")"; done ;;
      'CREATE DATABASE "'*) n="${sql#*\"}"; mkdir "$root/${n%\"}" ;;
      'DROP DATABASE "'*) n="${sql#*\"}"; rmdir "$root/${n%\"}" ;;
      "SELECT CASE WHEN NOT EXISTS"*) echo "${STUB_RO:-0}" ;;
      *) echo "stub: unknown SQL $sql" >&2; exit 9 ;;
    esac ;;
  *) echo "stub: unknown call $*" >&2; exit 9 ;;
esac
EOF
# GNU-only calls of backup_lib.sh.
cat > "$T/bin/stat" <<'EOF'
#!/bin/bash
echo "755 1 1"
EOF
cat > "$T/bin/date" <<'EOF'
#!/bin/bash
if [ "${1:-}" = -Is ]; then echo "2026-01-01T00:00:00+00:00"; exit 0; fi
exec env PATH=/usr/bin:/bin date "$@"
EOF
chmod +x "$T/bin/docker" "$T/bin/stat" "$T/bin/date"

APP="$T/dl/breeding-research"; DUMPS="$APP/pgdump"; MIRROR="$T/d1/breeding-research/mirror"
# breeding-research.sh ARGS... in a clean environment; sets OUT and LOG, returns its exit code.
br() {
  local rc
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" S="$S" STUB_LOG="$T/log" STUB_PGDATA="$APP/pg-data" \
    ${RO:+STUB_RO="$RO"} ${FORCE:+RESTORE_FORCE="$FORCE"} "$TBASH" "$T/app/breeding-research.sh" "$@" </dev/null 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
rows() { printf '%s\n' "${@:3}" > "$S/live/$1/$2"; }
# A running server with both databases and no dump yet.
fresh() {
  rm -rf "$S" "$T/dl" "$T/d1"; mkdir -p "$S/live/breeding_research" "$S/live/dsf" "$APP/pg-data" "$T/d1"
  : > "$APP/pg-data/PG_VERSION"; touch "$S/running" "$S/app-running"
  rows breeding_research nodes 1 2 3; rows dsf dogs 1 2; rows dsf inbox 1
}
same() { cmp -s "$1" "$2"; }

# 1. backup: both dumps, each in place and in the mirror; the live pg-data/ is not.
fresh
if br backup && has "$(head -1 "$DUMPS/breeding_research.dump")" "DUMP breeding_research" && has "$(head -1 "$DUMPS/dsf.dump")" "DUMP dsf" \
    && same "$DUMPS/dsf.dump" "$MIRROR/pgdump/dsf.dump" && same "$DUMPS/breeding_research.dump" "$MIRROR/pgdump/breeding_research.dump" \
    && [ ! -e "$MIRROR/pg-data" ] && has "$(cat "$MIRROR/.backup-status")" "OK" && ! ls "$DUMPS" | grep -q partial \
    && [ "$(ls -l "$DUMPS/dsf.dump" | cut -c1-10)" = "-rw-------" ]; then
  ok "backup dumps both databases (owner-only) and mirrors both dumps, not pg-data/"
else bad "backup dumps and mirrors both databases" "$OUT"; fi

# 2. One failed dump, either way round, by a failing pg_dump or a dump that does not read back:
# exit 1, reported by name, its last good dump kept here and in the mirror, the other one new.
for case in "fail dsf breeding_research" "fail breeding_research dsf" "bad dsf breeding_research" "bad breeding_research dsf"; do
  read -r how sick well <<< "$case"
  fresh; br backup || bad "backup before the failure" "$OUT"
  cp "$DUMPS/$sick.dump" "$T/good.dump"
  rows dsf dogs 1 2 3 4; rows breeding_research nodes 1 2 3 4 5
  touch "$S/$how-dump-$sick"
  if br backup; then bad "$how dump of $sick: backup fails"
  elif has "$OUT" "[ERROR]" && has "$OUT" "dump of $sick" && same "$T/good.dump" "$DUMPS/$sick.dump" && same "$T/good.dump" "$MIRROR/pgdump/$sick.dump" \
      && [ "$(grep -c ROW "$DUMPS/$well.dump")" -ge 5 ] && same "$DUMPS/$well.dump" "$MIRROR/pgdump/$well.dump" && ! ls "$DUMPS" | grep -q partial; then
    ok "$how dump of $sick: exit 1, named, last good one kept in both places; $well's new dump is in both"
  else bad "$how dump of $sick" "$OUT"; fi
done

# 3. The same with this host's own copy gone: the mirror's last good dump is not deleted.
fresh; br backup; rm "$DUMPS/dsf.dump"; touch "$S/fail-dump-dsf"
if ! br backup && [ -s "$MIRROR/pgdump/dsf.dump" ]; then ok "a failed dump with no local copy leaves the mirror's"; else bad "a failed dump with no local copy leaves the mirror's" "$OUT"; fi

# 4. No list of databases, or no server: exit 1, every dump kept.
for how in fail-list stopped; do
  fresh; br backup; rows dsf dogs 9
  if [ "$how" = stopped ]; then rm "$S/running"; else touch "$S/$how"; fi
  if ! br backup && has "$OUT" "no pg_dump" && [ "$(grep -c ROW "$MIRROR/pgdump/dsf.dump")" = 3 ] && [ -s "$MIRROR/pgdump/breeding_research.dump" ]; then
    ok "$how: exit 1, every dump kept"
  else bad "$how: exit 1, every dump kept" "$OUT"; fi
done

# The database folder and the local dumps gone: exit 1, and the mirror's dumps are not deleted.
fresh; br backup; rm -rf "$APP/pg-data" "$DUMPS"
if ! br backup && has "$OUT" "there is no $APP/pg-data" && [ "$(grep -c ROW "$MIRROR/pgdump/dsf.dump")" = 3 ] && [ -s "$MIRROR/pgdump/breeding_research.dump" ]; then
  ok "no pg-data/ and no local dumps: exit 1, the mirror's dumps kept"
else bad "no pg-data/ and no local dumps" "$OUT"; fi

# 5. A third database is dumped with no change to the script; one that disappears is an error that
# keeps its dump, until its dump is moved away.
fresh; mkdir "$S/live/third"; rows third t 1
if br backup && [ -s "$MIRROR/pgdump/third.dump" ]; then ok "a third database is backed up by itself"; else bad "a third database is backed up by itself" "$OUT"; fi
rm -rf "$S/live/third"
if ! br backup && has "$OUT" "no database third any more" && [ -s "$MIRROR/pgdump/third.dump" ] && [ "$(grep -c 'no database third' <<< "$OUT")" = 1 ]; then
  ok "a database that disappeared: exit 1, said once, its dump kept"
else bad "a database that disappeared" "$OUT"; fi
rm "$DUMPS/third.dump" "$MIRROR/pgdump/third.dump"
if br backup; then ok "its dump moved away: backup passes again"; else bad "its dump moved away" "$OUT"; fi
mkdir "$S/live/odd name"
if ! br backup && has "$OUT" "'odd name' is not backed up"; then ok "a database name the script cannot take is an error, not skipped"; else bad "an odd database name is an error" "$OUT"; fi

# 6. dbcheck: both dumps, each equal to itself and to the live database; one alone by name or file.
fresh; br backup
if br dbcheck && has "$OUT" "dsf.dump restores: 2 table(s), 3 row(s)" && has "$OUT" "breeding_research.dump restores: 1 table(s), 3 row(s)" \
    && [ "$(grep -c 'live database has the same tables and row counts' <<< "$OUT")" = 2 ] && ! has "$OUT" WARN && [ ! -e "$S/throwaway" ]; then
  ok "dbcheck checks both dumps and finds both equal to the live databases"
else bad "dbcheck checks both dumps" "$OUT"; fi
if br dbcheck dsf && has "$OUT" "dsf.dump restores" && ! has "$OUT" "breeding_research.dump" && br dbcheck "$DUMPS/dsf.dump" && has "$OUT" "dsf: the live database has the same"; then
  ok "dbcheck dsf, and dbcheck FILE, check that one"
else bad "dbcheck dsf and FILE" "$OUT"; fi
rows dsf dogs 1 2 3
if br dbcheck && has "$OUT" "[WARN] dbcheck: dsf: the live database differs" && has "$OUT" "public.dogs	3"; then ok "a live database changed since its dump: a warning with the table and counts"
else bad "a live database changed since its dump" "$OUT"; fi
touch "$S/lose-row"
if ! br dbcheck && has "$OUT" "differs from the dump"; then ok "a restore that loses a row fails dbcheck"; else bad "a restore that loses a row" "$OUT"; fi
rm "$S/lose-row"; touch "$S/fail-restore-breeding_research"
if ! br dbcheck && has "$OUT" "breeding_research.dump does not restore" && has "$OUT" "dsf.dump restores"; then ok "one dump that does not restore fails dbcheck, and the other is still checked"
else bad "one dump that does not restore" "$OUT"; fi
fresh; br backup; rm "$DUMPS/dsf.dump"
if ! br dbcheck && has "$OUT" "no dump at $DUMPS/dsf.dump"; then ok "a database with no dump fails dbcheck"; else bad "a database with no dump fails dbcheck" "$OUT"; fi

# 7. dbrestore's refusals change nothing.
fresh; br backup; cp -R "$S/live" "$T/before"
cp "$DUMPS/breeding_research.dump" "$T/other.dump"
refused=0
br dbrestore && refused=1; has "$OUT" "say which database" || refused=1
br dbrestore dsf && refused=1; has "$OUT" "dsf has 2 user table(s); refusing" || refused=1
br dbrestore nosuch && refused=1; has "$OUT" "no dump at" || refused=1
cp "$T/other.dump" "$DUMPS/dsf.dump"
FORCE=1 br dbrestore dsf && refused=1; has "$OUT" "is a dump of breeding_research, not of dsf" || refused=1
echo garbage > "$DUMPS/dsf.dump"
FORCE=1 br dbrestore dsf && refused=1; has "$OUT" "nothing changed" || refused=1
diff -r "$T/before" "$S/live" >/dev/null || refused=1
[ -e "$S/app-running" ] || refused=1
if [ "$refused" = 0 ]; then ok "dbrestore refuses with no name, over tables, with no dump, another database's dump or garbage; nothing changed"
else bad "dbrestore's refusals" "$OUT"; fi

# 8. RESTORE_FORCE=1 dbrestore dsf writes to dsf only, says so, and starts the app again; a file
# goes into the database it was made from.
fresh; br backup; rows dsf dogs 9; rows breeding_research nodes 9
if FORCE=1 br dbrestore dsf && has "$OUT" "-> database dsf (RESTORE_FORCE=1: replacing 2 table(s))" \
    && [ "$(tr '\n' ' ' < "$S/live/dsf/dogs")" = "1 2 " ] && [ "$(cat "$S/live/breeding_research/nodes")" = 9 ] && [ -e "$S/app-running" ]; then
  ok "RESTORE_FORCE=1 dbrestore dsf replaces dsf only, names it, restarts the app"
else bad "RESTORE_FORCE=1 dbrestore dsf" "$OUT"; fi
if FORCE=1 br dbrestore "$DUMPS/breeding_research.dump" && has "$OUT" "-> database breeding_research" && [ "$(grep -c . "$S/live/breeding_research/nodes")" = 3 ]; then
  ok "dbrestore FILE goes into the database the file was made from"
else bad "dbrestore FILE" "$OUT"; fi

# 9. A database the server lacks is created; when its restore fails it is dropped again, so the next
# backup cannot replace the good dump with an empty one.
rm -rf "$S/live/dsf"; touch "$S/fail-restore-dsf"
if ! br dbrestore dsf && [ ! -e "$S/live/dsf" ] && ! br backup && [ "$(grep -c ROW "$MIRROR/pgdump/dsf.dump")" = 3 ]; then
  ok "a failed restore into a new database leaves no empty one, and the good dump survives a backup"
else bad "a failed restore into a new database" "$OUT"; fi
rm "$S/fail-restore-dsf"
if RO=none br dbrestore dsf && [ "$(grep -c . "$S/live/dsf/dogs")" = 2 ] && has "$OUT" "no breeding_research_ro role" && has "$OUT" "scripts/dsf_db.py --apply"; then
  ok "dbrestore dsf creates the missing database and names dsf's own rights step"
else bad "dbrestore dsf creates the missing database" "$OUT"; fi

# 9b. dbrestore stops the app and the running job-* services before it writes, and starts again
# exactly those. STEPS: the stops, the restore and the starts, in the order they ran.
steps() { STEPS="$(sed -nE 's/^docker compose -f compose.yml (stop|start) (.*)$/\1 \2/p; s/^.* pg_restore -U .*$/restore/p' <<< "$LOG" | tr '\n' ',')"; }
restored() { [ "$(tr '\n' ' ' < "$S/live/dsf/dogs")" = "1 2 " ]; }
fresh; br backup; rows dsf dogs 9
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,restore,start breeding-research," ] && restored; then
  ok "dbrestore with no job service: only the app is stopped and started again"
else bad "dbrestore with no job service: ${STEPS:-}" "$OUT"; fi
fresh; br backup; rm "$S/app-running"; rows dsf dogs 9
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "restore," ] && restored && [ ! -e "$S/app-running" ]; then
  ok "dbrestore with nothing running starts nothing"
else bad "dbrestore with nothing running: ${STEPS:-}" "$OUT"; fi
# Two jobs, job-b running and job-a not.
with_jobs() { fresh; printf 'job-a\njob-b\n' > "$S/jobs"; touch "$S/job-b-running"; br backup; rows dsf dogs 9; }
as_before() { [ -e "$S/app-running" ] && [ -e "$S/job-b-running" ] && [ ! -e "$S/job-a-running" ]; }
with_jobs
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,stop job-b,restore,start breeding-research,start job-b," ] && restored && as_before; then
  ok "dbrestore stops the running job before it writes and starts it again; the stopped one stays stopped"
else bad "dbrestore with a running and a stopped job: ${STEPS:-}" "$OUT"; fi
with_jobs; touch "$S/fail-restore-dsf"
if ! FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,stop job-b,restore,start breeding-research,start job-b," ] && as_before; then
  ok "a failed restore: exit 1, the app and the running job are started again, only those"
else bad "a failed restore starts the job again: ${STEPS:-}" "$OUT"; fi
with_jobs; touch "$S/fail-services"
if ! FORCE=1 br dbrestore dsf && steps && [ -z "$STEPS" ] && has "$OUT" "could not read the services" && as_before && [ "$(cat "$S/live/dsf/dogs")" = 9 ]; then
  ok "an unreadable service list: refused, nothing stopped or changed"
else bad "an unreadable service list: ${STEPS:-}" "$OUT"; fi
with_jobs; touch "$S/fail-stop-job-b"
if ! FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,stop job-b,start breeding-research," ] && has "$OUT" "could not stop job-b" \
    && as_before && [ "$(cat "$S/live/dsf/dogs")" = 9 ]; then
  ok "a job that does not stop: exit 1, the app is started again, nothing restored"
else bad "a job that does not stop: ${STEPS:-}" "$OUT"; fi
# The dog-info Sheets job (asyla #2472) writes to dsf too: intake-sheet is stopped and started as a job-* is.
# Its relay has no database: it stays as it is.
with_sheet() { fresh; printf 'intake-sheet\nintake-sheet-relay\n' > "$S/jobs"; touch "$S/intake-sheet-relay-running"; br backup; rows dsf dogs 9; }
with_sheet; touch "$S/intake-sheet-running"
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,stop intake-sheet,restore,start breeding-research,start intake-sheet," ] \
    && restored && [ -e "$S/intake-sheet-running" ]; then
  ok "dbrestore stops a running intake-sheet and starts it again, and leaves its relay alone"
else bad "dbrestore with intake-sheet running: ${STEPS:-}" "$OUT"; fi
with_sheet
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,restore,start breeding-research," ] && [ ! -e "$S/intake-sheet-running" ]; then
  ok "dbrestore leaves a stopped intake-sheet stopped"
else bad "dbrestore with intake-sheet stopped: ${STEPS:-}" "$OUT"; fi
# So is the "Dog research" Sheet job's dog-research (asyla #2579).
with_research() { fresh; printf 'intake-sheet\nintake-sheet-relay\ndog-research\n' > "$S/jobs"; touch "$S/intake-sheet-relay-running"; br backup; rows dsf dogs 9; }
with_research; touch "$S/dog-research-running"
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,stop dog-research,restore,start breeding-research,start dog-research," ] \
    && restored && [ -e "$S/dog-research-running" ]; then
  ok "dbrestore stops a running dog-research and starts it again, and leaves the relay alone"
else bad "dbrestore with dog-research running: ${STEPS:-}" "$OUT"; fi
with_research
if FORCE=1 br dbrestore dsf && steps && [ "$STEPS" = "stop breeding-research,restore,start breeding-research," ] && [ ! -e "$S/dog-research-running" ]; then
  ok "dbrestore leaves a stopped dog-research stopped"
else bad "dbrestore with dog-research stopped: ${STEPS:-}" "$OUT"; fi

# 10. A restored host: both are loaded before the app starts.
lost_host() { fresh; br backup; rm -rf "$S" "$APP"; mkdir -p "$S" "$APP/pg-data"; cp -R "$MIRROR/pgdump" "$DUMPS"; }
up() {
  local rc
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" S="$S" STUB_LOG="$T/log" STUB_PGDATA="$APP/pg-data" \
    BREEDING_RESEARCH_PG_PASSWORD=stub "$TBASH" "$T/app/breeding-research.sh" up </dev/null 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
lost_host
if up && [ "$(grep -c . "$S/live/dsf/dogs")" = 2 ] && [ "$(grep -c . "$S/live/breeding_research/nodes")" = 3 ] && [ -e "$S/app-running" ] \
    && [ "$(grep -n ' up -d$' <<< "$LOG" | cut -d: -f1)" -gt "$(grep -n 'pg_restore -U' <<< "$LOG" | tail -1 | cut -d: -f1)" ] && [ ! -e "$DUMPS/.restore-pending" ]; then
  ok "a restored host: up loads both databases, then starts the app"
else bad "a restored host: up loads both databases" "$OUT"; fi
if up && ! has "$LOG" "pg_restore"; then ok "the next up loads nothing"; else bad "the next up loads nothing" "$LOG"; fi

# 11. One of them does not load: the app does not start, a backup meanwhile leaves every dump alone,
# and the next up goes on with that one.
lost_host; touch "$S/fail-restore-dsf"
if ! up && [ ! -e "$S/app-running" ] && [ -s "$S/live/breeding_research/nodes" ] && has "$OUT" "not starting the app" \
    && ! br backup && has "$OUT" "not all loaded yet" && [ "$(grep -c ROW "$DUMPS/dsf.dump")" = 3 ] && [ "$(grep -c ROW "$MIRROR/pgdump/dsf.dump")" = 3 ]; then
  ok "a restored host whose dsf does not load: no app, and a backup leaves every dump as it is"
else bad "a restored host whose dsf does not load" "$OUT"; fi
rm "$S/fail-restore-dsf"
if up && has "$OUT" "breeding_research is loaded already" && [ "$(grep -c . "$S/live/dsf/dogs")" = 2 ] && [ -e "$S/app-running" ] && br backup; then
  ok "the next up loads the rest and starts the app, and backup works again"
else bad "the next up loads the rest" "$OUT"; fi

# 12. The usage names the new forms.
br nosuch
if has "$OUT" "dbrestore DB|FILE" && has "$OUT" "dbcheck [DB|FILE]"; then ok "usage names dbrestore DB|FILE and dbcheck [DB|FILE]"; else bad "usage" "$OUT"; fi

exit "$fail"
