#!/bin/bash
# breeding-research on d03. Usage: breeding-research.sh [build|backup|restore|update|refresh|up|down|restart|verify|images|logs|dbrestore DB|FILE|dbcheck [DB|FILE]|dbmigrate|dbstatus|dbload|dbreadonly|jobs [run NAME|resume NAME|up NAME]|image-id SERVICE|intake-up|intake-verify|intake-networks|intake-firewall|intake-move|intake-confinement-check|sheet-up|sheet-check|sheet-verify|research-up|research-check|research-verify]
# Image: gitea.asyla.org/personal/breeding-research:latest (its CI publishes it from main and
# rebuilds it weekly). up and restart pull it only when it is not on this host, so a running app
# never moves to a new image by itself (host-maintenance's rollback re-tags the old image, then runs
# up); update and refresh pull. BREEDING_RESEARCH_PULL_OVERRIDE=0: a local build from source instead.
# Postgres (breeding-research-postgres, the central breed DB): its password is
# BREEDING_RESEARCH_PG_PASSWORD, from OpenBao at deploy (d03/host.toml start_env, sent by
# build_host.py over SSH stdin), else the running container's own (pg_password); up, restart,
# rebuild and refresh refuse without one. backup pg_dumps every database of that server
# (breeding_research, dsf, and any later one) into pgdump/DB.dump (the live pg-data/ never goes into
# the mirror); dbrestore loads one, dbcheck restore-tests each in a throwaway container.
# dbreadonly makes the read-only login a desktop client uses (dbclient_from_workstation.sh).
# jobs shows the scheduled jobs (compose services job-<name>), starts one now, or lets a stopped one go on.
# images, `image-id SERVICE`, intake-up and `intake-verify` are breeding_research_holder.py's (the SPIFFE
# identities of intake-page and intake-backend, asyla #2272, personal #2290): no value; only intake-up starts
# anything, and only those two.
# intake-networks, intake-firewall, intake-move and intake-confinement-check confine the dog-info page and its
# backend (personal #2290; README.md, "The dog-info page's confinement"); each stands alone.
# sheet-up, sheet-check and sheet-verify are the dog-info Sheets job's (asyla #2472; service intake-sheet, in
# `jobs` as intake_sheet) and its relay's; each stands alone. The last two are in intake-sheet-check.sh.
# research-up, research-check and research-verify are the "Dog research" Sheet job's (asyla #2579; service
# dog-research, in `jobs` as dog_research), as the Sheets job's three; each stands alone.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
SCREEN_APP="breeding-research"
# shellcheck source=lib/docker-native-build.sh
. "$SCRIPT_DIR/lib/docker-native-build.sh"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# shellcheck source=/dev/null
. "$HOME/scripts/docker/backup_lib.sh"
if [ -f "$SCRIPT_DIR/.env" ]; then
  set -a
  # shellcheck source=/dev/null
  . "$SCRIPT_DIR/.env"
  set +a
fi

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
DOCKER_D1="${DOCKER_D1:-/mnt/nas/data1/docker}"
APP_NAME="breeding-research"
APP_ROOT="$DOCKER_DL/$APP_NAME"
BACKUP_DIR="$DOCKER_D1/$APP_NAME/mirror"
# The script owns the image choice (asyla backlog 2026-11-03-hosts-apps-follow-latest-redeployed-weekly):
# the registry's `latest`, pulled; by hand, BREEDING_RESEARCH_IMAGE_OVERRIDE=<ref> pins another, and
# BREEDING_RESEARCH_PULL_OVERRIDE=0 builds from source (breeding-research:local unless an image
# override is given). The .env's BREEDING_RESEARCH_IMAGE and BREEDING_RESEARCH_PULL (from GitLab
# variable D03_BREEDING_RESEARCH_ENV) are no longer read.
REGISTRY_IMAGE="gitea.asyla.org/personal/breeding-research:latest"
LOCAL_IMAGE="breeding-research:local"
BREEDING_RESEARCH_PULL="${BREEDING_RESEARCH_PULL_OVERRIDE:-1}"
if [ "$BREEDING_RESEARCH_PULL" = 1 ]; then
  BREEDING_RESEARCH_IMAGE="${BREEDING_RESEARCH_IMAGE_OVERRIDE:-$REGISTRY_IMAGE}"
else
  BREEDING_RESEARCH_IMAGE="${BREEDING_RESEARCH_IMAGE_OVERRIDE:-$LOCAL_IMAGE}"
fi
# job-akc_littermates's image: the app's plus Chrome, Xvfb and noVNC, which the app's CI builds from the tested
# app image and publishes beside it. Always the registry's `latest` (no local build of it, also with
# BREEDING_RESEARCH_PULL_OVERRIDE=0); by hand, BREEDING_RESEARCH_AKC_BROWSER_IMAGE_OVERRIDE=<ref> pins another.
# update and refresh pull it with the rest (run_compose pull); up starts the one on this host and pulls it only
# when it is missing (compose up's default), so a rollback's re-tagged image is the one that starts.
AKC_BROWSER_REGISTRY_IMAGE="gitea.asyla.org/personal/breeding-research-akc-browser:latest"
BREEDING_RESEARCH_AKC_BROWSER_IMAGE="${BREEDING_RESEARCH_AKC_BROWSER_IMAGE_OVERRIDE:-$AKC_BROWSER_REGISTRY_IMAGE}"

export DOCKER_DL DOCKER_D1 BREEDING_RESEARCH_IMAGE BREEDING_RESEARCH_AKC_BROWSER_IMAGE

PG_SERVICE="postgres"
PG_CONTAINER="breeding-research-postgres"
PG_DB="breeding_research"
PG_USER="breeding_research"
PG_RO_USER="breeding_research_ro"
PG_DATA="$APP_ROOT/pg-data"
PG_DUMP_DIR="$APP_ROOT/pgdump"
# There while a restored host's dumps are being loaded (do_up): the app does not start and backup
# keeps every dump as it is until all of them are in.
PG_PENDING="$PG_DUMP_DIR/.restore-pending"
JOBS_DIR="$APP_ROOT/jobs"
# The dog-info Sheets job (asyla #2472). Its compose service is intake-sheet, not job-intake_sheet: SPIRE selects
# on the service label, which must equal d05's holder name, and that takes no underscore. intake-sheet-check.sh
# uses the first four too.
SHEET_SERVICE="intake-sheet"
SHEET_CONTAINER="breeding-research-intake_sheet"
SHEET_RELAY_SERVICE="intake-sheet-relay"
SHEET_RELAY_CONTAINER="breeding-research-intake-sheet-relay"
SHEET_JOB="intake_sheet"
# The "Dog research" Google Sheet job (asyla #2579), named as the Sheets job is, for the same reason. It shares
# that job's networks and relay. intake-sheet-check.sh uses these too.
RESEARCH_SERVICE="dog-research"
RESEARCH_CONTAINER="breeding-research-dog_research"
RESEARCH_JOB="dog_research"
PG_WAIT_S="${BREEDING_RESEARCH_PG_WAIT_S:-120}"
# The databases to back up are the server's own list, not a list kept here, so one added later
# (dsf came that way, #2199) is never left out. postgres is the image's empty maintenance database.
PG_DBS_SQL="SELECT datname FROM pg_catalog.pg_database WHERE datallowconn AND NOT datistemplate AND datname <> 'postgres' ORDER BY datname <> '$PG_DB', datname"
# The user tables, as pg_dump names them (quote_ident), for dbrestore's refusal and dbcheck.
PG_TABLES_SQL="SELECT format('%I.%I', schemaname, tablename) FROM pg_catalog.pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') AND schemaname !~ '^pg_temp_' ORDER BY 1"
# "schema.table<TAB>rows" for each of them, as dump_table_counts prints a dump's.
PG_COUNTS_SQL="SELECT t || E'\\t' || (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM ONLY %s', t), false, true, '')))[1]::text FROM ($PG_TABLES_SQL) s(t)"

run_compose() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" "$@"
}

resolve_source_dir() {
  local d
  if [ -n "${BREEDING_RESEARCH_SRC:-}" ] && [ -f "${BREEDING_RESEARCH_SRC}/Dockerfile" ]; then
    printf '%s' "$BREEDING_RESEARCH_SRC"
    return 0
  fi
  d="$SCRIPT_DIR/.src/breeding-research"
  if [ -f "$d/Dockerfile" ]; then
    printf '%s' "$d"
    return 0
  fi
  echo "[ERROR] breeding-research source not found. Set BREEDING_RESEARCH_SRC or clone https://gitea.asyla.org/personal/breeding-research.git to $d" >&2
  return 1
}

image_exists_locally() {
  docker image inspect "$BREEDING_RESEARCH_IMAGE" &>/dev/null
}

use_registry_pull() {
  [ "${BREEDING_RESEARCH_PULL:-0}" = "1" ] && [[ "$BREEDING_RESEARCH_IMAGE" == */*:* ]]
}

do_build() {
  local src
  src="$(resolve_source_dir)" || return
  docker_native_build "$BREEDING_RESEARCH_IMAGE" "$src" "$@"
}

# up and restart: pull only when the image is not on this host (update and refresh pull a newer one).
ensure_image() {
  if use_registry_pull; then
    if image_exists_locally; then
      echo "[INFO] Using $BREEDING_RESEARCH_IMAGE on this host (update or refresh pulls a newer one)"
      return 0
    fi
    echo "[INFO] Pulling $BREEDING_RESEARCH_IMAGE (not on this host)"
    run_compose pull
    return
  fi
  if image_exists_locally; then
    echo "[INFO] Using local image $BREEDING_RESEARCH_IMAGE"
    return 0
  fi
  echo "[INFO] Building $BREEDING_RESEARCH_IMAGE for this host"
  do_build
}

# The Postgres password: this process's BREEDING_RESEARCH_PG_PASSWORD (a deploy sends it: d03/host.toml
# start_env, from OpenBao on the workstation), else the running breeding-research-postgres's own
# POSTGRES_PASSWORD, since host-maintenance's weekly refresh and its rollback's up run on this host
# with no OpenBao (as d06 communications.sh's pg_password). docker inspect's template matches that
# one key and emits nothing else; the value stays in this process (never printed, never on argv).
# The docker group can read it there already (dockerd's config.v2.json), so nothing new is exposed.
# Refused: no value and no running container; a value with a character outside A-Za-z0-9._~- (RFC
# 3986 unreserved: DATABASE_URL then needs no encoding); a value other than the running container's
# (Postgres reads POSTGRES_PASSWORD only when it initialises an empty pg-data, so a new one would
# reach the app's DATABASE_URL and not the database: README.md, Password). Sets and exports
# POSTGRES_PASSWORD (compose gives it to the postgres service) and DATABASE_URL (to the app).
pg_password() {
  local id v
  id="$(run_compose ps -q --status running "$PG_SERVICE" 2>/dev/null </dev/null)" || id=""
  id="${id%%$'\n'*}"
  if [ -n "$id" ]; then
    v="$(docker inspect -f '{{range .Config.Env}}{{if eq (index (split . "=") 0) "POSTGRES_PASSWORD"}}{{.}}{{end}}{{end}}' "$id" 2>/dev/null </dev/null)" || v=""
    v="${v#POSTGRES_PASSWORD=}"
  else
    v=""
  fi
  if [ -z "${BREEDING_RESEARCH_PG_PASSWORD:-}" ]; then
    if [ -z "$id" ]; then
      echo "[ERROR] BREEDING_RESEARCH_PG_PASSWORD is not in this process's environment and $PG_CONTAINER is not running to take it from: the workstation resolves it from OpenBao at deploy (build_host.py start_env); not starting" >&2
      return 1
    fi
    if [ -z "$v" ]; then
      echo "[ERROR] BREEDING_RESEARCH_PG_PASSWORD is not in this process's environment and the running $PG_CONTAINER has no POSTGRES_PASSWORD to take" >&2
      return 1
    fi
    BREEDING_RESEARCH_PG_PASSWORD="$v"
    echo "[INFO] BREEDING_RESEARCH_PG_PASSWORD taken from the running $PG_CONTAINER container (not printed)"
  elif [ -n "$v" ] && [ "$v" != "$BREEDING_RESEARCH_PG_PASSWORD" ]; then
    v=""
    echo "[ERROR] BREEDING_RESEARCH_PG_PASSWORD differs from the running $PG_CONTAINER's POSTGRES_PASSWORD; the database keeps the one it was initialised with (README.md, Password: ALTER ROLE first); not starting" >&2
    return 1
  fi
  v=""
  case "$BREEDING_RESEARCH_PG_PASSWORD" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-]*)
      echo "[ERROR] BREEDING_RESEARCH_PG_PASSWORD has a character outside A-Za-z0-9._~- (DATABASE_URL would need encoding); not starting" >&2
      return 1 ;;
  esac
  POSTGRES_PASSWORD="$BREEDING_RESEARCH_PG_PASSWORD"
  DATABASE_URL="postgresql://$PG_USER:$POSTGRES_PASSWORD@$PG_CONTAINER:5432/$PG_DB"
  DSF_DATABASE_URL="$DATABASE_URL"   # the jobs': the same server; they name their database
  export BREEDING_RESEARCH_PG_PASSWORD POSTGRES_PASSWORD DATABASE_URL DSF_DATABASE_URL
  page_logins
}

# Two pages of the web app have a login of their own in the dsf database, made by the breeding-research
# repo: /ofa has breeding_research_ofa (scripts/dsf_ofa_login.py: reads what the page shows, adds OFA rows,
# changes and deletes nothing), and /dogs-global ("Capture dog") has breeding_research_dogs_global
# (scripts/dsf_dogs_global_login.py: adds captures, updates the Dogs Global records, deletes nothing).
page_logins() {
  page_login BREEDING_RESEARCH_OFA_PASSWORD DSF_OFA_DATABASE_URL breeding_research_ofa "the OFA page"
  page_login BREEDING_RESEARCH_DOGS_GLOBAL_PASSWORD DSF_CAPTURE_DATABASE_URL breeding_research_dogs_global "the Capture dog page"
}

# page_login PASSWORD_NAME URL_NAME ROLE PAGE: exports URL_NAME for compose.yml. The password is PASSWORD_NAME,
# from a deploy (d03/host.toml start_env_optional), else what the app's container has, running or stopped, as in
# pg_password. Optional: with neither, or a password that would need encoding, URL_NAME is empty, the app
# starts as before, with a [WARN], and only that page has no connection. Never printed.
page_login() {
  local id v="" password="${!1:-}" kept="${!2:-}"
  if [ -n "$password" ]; then
    case "$password" in
      *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-]*)
        echo "[WARN] $1 has a character outside A-Za-z0-9._~-; not used" >&2 ;;
      *) v="postgresql://$3:$password@$PG_CONTAINER:5432/dsf" ;;
    esac
  elif [ -n "$kept" ]; then
    v="$kept"  # read earlier in this run: restart comes here again after `down`
  else
    id="$(run_compose ps -aq breeding-research 2>/dev/null </dev/null)" || id=""
    id="${id%%$'\n'*}"
    if [ -n "$id" ]; then
      v="$(docker inspect -f '{{range .Config.Env}}{{if eq (index (split . "=") 0) "'"$2"'"}}{{.}}{{end}}{{end}}' "$id" 2>/dev/null </dev/null)" || v=""
      v="${v#"$2"=}"
    fi
  fi
  if [ -z "$v" ]; then
    echo "[WARN] $1 is not set and the app's container has no login to keep: $4 gets no connection" >&2
  fi
  export "$2=$v"
}

pg_running() {
  local id
  id="$(run_compose ps -q --status running "$PG_SERVICE" 2>/dev/null </dev/null)" || id=""
  [ -n "$id" ]
}

# SQL in the running breeding-research-postgres, as its superuser over the container's local socket
# (the image's pg_hba.conf trusts local connections: no password); unaligned, tuples only.
# pg_sql SQL [DB]: in DB, by default breeding_research.
pg_sql() {
  run_compose exec -T "$PG_SERVICE" psql -X -v ON_ERROR_STOP=1 -At -U "$PG_USER" -d "${2:-$PG_DB}" -c "$1" </dev/null
}

# A database name this script takes: it becomes a file name and part of SQL and rsync patterns.
pg_name_ok() {
  case "$1" in
    "" | postgres | template[01] | [!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_]* \
      | *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*) return 1 ;;
  esac
}

pg_db_exists() {
  local n
  n="$(pg_sql "SELECT count(*) FROM pg_catalog.pg_database WHERE datname = '$1'" postgres)" || return 2
  [ "$n" = 1 ]
}

# pg-data holds no database: absent, or empty and listable. One this user cannot list is the
# container's (Postgres made it 0700), so it is initialised.
pg_data_empty() {
  [ ! -e "$PG_DATA" ] && return 0
  [ -r "$PG_DATA" ] && [ -x "$PG_DATA" ] && [ -z "$(ls -A "$PG_DATA" 2>/dev/null)" ]
}

# A custom-format dump pg_restore can read (its table of contents), checked in the running container.
pg_dump_readable() {
  run_compose exec -T "$PG_SERVICE" pg_restore --list <"$1" >/dev/null
}

# The database a dump was made from, out of pg_restore --list's header on stdin.
dump_dbname() {
  awk '/^; +dbname: / && !n { sub(/^; +dbname: /, ""); print; n = 1 }'
}

# dbrestore's and dbcheck's argument: a database name means its dump in pgdump/; anything with a / or
# ending in .dump is a file.
dump_file() {
  case "$1" in
    */* | *.dump) printf '%s' "$1" ;;
    *) printf '%s/%s.dump' "$PG_DUMP_DIR" "$1" ;;
  esac
}

# One database's consistent copy (do_pg_dump DB): pg_dump -Fc in the running breeding-research-postgres
# (one snapshot; local socket, no password) into pgdump/DB.dump.partial (owner-only), checked with
# pg_restore --list, then moved into place. One dump per database is kept: the NAS's ZFS snapshots of
# the mirror hold the history. A failure removes the .partial and leaves the last good dump.
# --no-acl: pg_dump does not carry roles, and a GRANT to one the target lacks (PG_RO_USER on a
# rebuilt host or in dbcheck's container) would fail pg_restore --exit-on-error. The only grants
# there are come back from dbreadonly (breeding_research) and from breeding-research's
# scripts/dsf_db.py --apply (dsf). dbrestore and dbcheck pass --no-acl too, for a dump made without it.
do_pg_dump() {
  local db="$1" file part
  file="$(dump_file "$db")"; part="$file.partial"
  rm -f "$part"
  if ! (umask 077 && run_compose exec -T "$PG_SERVICE" pg_dump -U "$PG_USER" -d "$db" -Fc --no-acl </dev/null >"$part"); then
    rm -f "$part"
    echo "[ERROR] pg_dump of $db failed; $file is the last good one, if there is one" >&2
    return 1
  fi
  if [ ! -s "$part" ] || ! pg_dump_readable "$part"; then
    rm -f "$part"
    echo "[ERROR] the new dump of $db does not read back (pg_restore --list); $file is the last good one, if there is one" >&2
    return 1
  fi
  mv -f "$part" "$file" || return 1
  echo "[INFO] pg_dump of $db read back (pg_restore --list) -> $file ($(wc -c <"$file" | tr -d ' ') bytes)"
}

# The dumps first (once pg-data exists), then the mirror of APP_ROOT without the live pg-data/ (as
# tc-datalogger's mirror skips doltgres/) or a .partial. Every database is tried, whatever happens to
# another. Where a dump fails the mirror keeps that database's last good one (an excluded path is not
# deleted), the other dumps still go there, and backup exits 1. A dump whose database the server no
# longer has is an error too, not silence: the server lost it, or somebody dropped it.
do_backup() {
  local rc=0 list db f seen=" " excl=(--exclude=/pg-data/ --exclude=/pgdump/*.partial)
  if [ ! -e "$PG_DATA" ]; then
    for f in "$PG_DUMP_DIR"/*.dump "$BACKUP_DIR"/pgdump/*.dump; do
      [ -e "$f" ] || continue
      echo "[ERROR] there is no $PG_DATA, but $f exists: no pg_dump, the dumps stay as they are (restore them first: up)" >&2
      rc=1; excl+=(--exclude=/pgdump/); break
    done
  elif [ -e "$PG_PENDING" ]; then
    echo "[ERROR] $PG_PENDING: the dumps of a restored host are not all loaded yet; no pg_dump, the dumps stay as they are (up loads them)" >&2
    rc=1; excl+=(--exclude=/pgdump/)
  elif ! pg_running; then
    echo "[ERROR] $PG_CONTAINER is not running; no pg_dump (start it: up)" >&2
    rc=1; excl+=(--exclude=/pgdump/)
  elif ! list="$(pg_sql "$PG_DBS_SQL" postgres)" || [ -z "$list" ]; then
    echo "[ERROR] could not list the databases of $PG_CONTAINER; no pg_dump" >&2
    rc=1; excl+=(--exclude=/pgdump/)
  elif ! (umask 077 && mkdir -p "$PG_DUMP_DIR"); then
    rc=1; excl+=(--exclude=/pgdump/)
  else
    while IFS= read -r db; do
      if ! pg_name_ok "$db"; then
        echo "[ERROR] the database '$db' is not backed up: this script takes names of A-Za-z0-9_- only" >&2
        rc=1; continue
      fi
      do_pg_dump "$db" || { rc=1; excl+=("--exclude=/pgdump/$db.dump"); }
    done <<<"$list"
    for f in "$PG_DUMP_DIR"/*.dump "$BACKUP_DIR"/pgdump/*.dump; do
      [ -e "$f" ] || continue
      db="${f##*/}"; db="${db%.dump}"
      case "$seen" in *" $db "*) continue ;; esac
      seen="$seen$db "
      if ! grep -qxF -- "$db" <<<"$list"; then
        echo "[ERROR] $f: $PG_CONTAINER has no database $db any more. Lost: dbrestore $db. Dropped on purpose: move $db.dump out of $PG_DUMP_DIR and $BACKUP_DIR/pgdump" >&2
        rc=1; excl+=("--exclude=/pgdump/$db.dump")
      fi
    done
  fi
  do_rsync_mirror_backup "$APP_ROOT" "$BACKUP_DIR" -- "${excl[@]}" || rc=$?
  return "$rc"
}

# Says what the desktop login (PG_RO_USER) still needs in a database just restored: no dump carries
# the role or its rights. In a database that was there before, its default privileges cover the
# tables pg_restore made, and there is nothing to say.
pg_ro_note() {
  local db="$1" n fix
  n="$(pg_sql "SELECT CASE WHEN NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '$PG_RO_USER') THEN 'none' ELSE (SELECT count(*)::text FROM pg_catalog.pg_roles r, pg_catalog.pg_class c WHERE r.rolname = '$PG_RO_USER' AND c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p', 'v', 'm', 'f') AND NOT has_table_privilege(r.oid, c.oid, 'SELECT')) END" "$db")" || return 0
  case "$db" in
    "$PG_DB") fix="dbreadonly again (dbclient_from_workstation.sh setup)" ;;
    dsf) fix="dbreadonly (dbclient_from_workstation.sh setup) if the role is missing, then breeding-research's scripts/dsf_db.py --apply" ;;
    *) fix="dbreadonly if the role is missing, then $db's own grants" ;;
  esac
  case "$n" in
    0) ;;
    none) echo "[INFO] dbrestore: no $PG_RO_USER role here (a dump carries none): a desktop client needs $fix" ;;
    *) echo "[INFO] dbrestore: $PG_RO_USER cannot read $n table(s) and view(s) of $db (a dump carries no grants): a desktop client needs $fix" ;;
  esac
}

# Starts the services do_dbrestore stopped: their names, separated by spaces, or none. Each is tried,
# whatever happens to another.
start_services() {
  local svc rc=0
  for svc in $1; do
    run_compose start "$svc" </dev/null || { echo "[ERROR] dbrestore: could not start $svc again (start it: up)" >&2; rc=1; }
  done
  return "$rc"
}

# dbrestore DB|FILE: one dump into the running breeding-research-postgres, in one transaction,
# stopping at the first error (pg_restore --single-transaction --exit-on-error): a failed restore
# changes nothing. DB means pgdump/DB.dump (which restore brings back from the mirror). It writes
# only to the database the dump was made from, which the dump itself names, and prints that name;
# with no argument it refuses, so nobody restores the wrong one. A database the server does not have
# is created (and dropped again if its restore fails).
# Refused while the database has a user table, unless RESTORE_FORCE=1, which replaces them (--clean
# --if-exists; the NAS snapshots keep older dumps). What writes to the databases is stopped meanwhile:
# the app, the intake backend, every job-* service of compose.yml, intake-sheet and dog-research. Those that were running are started
# again, and only those, also when the restore fails. Refused when compose's service list cannot be read (a job could
# be writing); when one does not stop, those already stopped are started again and nothing is restored.
# A job service with a compose profile is not in that list: give a job-* service none.
# Needs no password (local socket). PG_RO_USER's access: pg_ro_note.
do_dbrestore() {
  local target="${1:-}" file toc db n=0 svcs svc stopped="" rc=0 start_rc=0 clean=() created=0
  if [ -z "$target" ]; then
    echo "[ERROR] dbrestore: say which database to write to: dbrestore DB (from $PG_DUMP_DIR/DB.dump), or dbrestore FILE (into the database FILE was made from); nothing changed" >&2
    return 1
  fi
  file="$(dump_file "$target")"
  if [ ! -s "$file" ]; then
    echo "[ERROR] dbrestore: no dump at $file" >&2
    return 1
  fi
  if ! pg_running; then
    echo "[ERROR] dbrestore: $PG_CONTAINER is not running (start it: up)" >&2
    return 1
  fi
  toc="$(run_compose exec -T "$PG_SERVICE" pg_restore --list <"$file")" \
    || { echo "[ERROR] dbrestore: $file is not a dump pg_restore can read; nothing changed" >&2; return 1; }
  db="$(dump_dbname <<<"$toc")"
  if ! pg_name_ok "$db"; then
    echo "[ERROR] dbrestore: $file names the database '$db', which this script does not take; nothing changed" >&2
    return 1
  fi
  if [ "$file" != "$target" ] && [ "$db" != "$target" ]; then
    echo "[ERROR] dbrestore: $file is a dump of $db, not of $target; nothing changed" >&2
    return 1
  fi
  pg_db_exists "$db" || case $? in 1) created=1 ;; *) return 1 ;; esac
  if [ "$created" = 0 ]; then n="$(pg_sql "SELECT count(*) FROM ($PG_TABLES_SQL) t" "$db")" || return 1; fi
  if [ "$n" != 0 ]; then
    if [ "${RESTORE_FORCE:-0}" != 1 ]; then
      echo "[ERROR] dbrestore: $db has $n user table(s); refusing to restore over them (RESTORE_FORCE=1 replaces them)" >&2
      return 1
    fi
    clean=(--clean --if-exists)
  fi
  if ! svcs="$(run_compose config --services </dev/null)" || [ -z "$svcs" ]; then
    echo "[ERROR] dbrestore: could not read the services of $COMPOSE_FILE, so not which ones to stop; nothing changed" >&2
    return 1
  fi
  while IFS= read -r svc; do
    case "$svc" in breeding-research | intake-backend | job-* | "$SHEET_SERVICE" | "$RESEARCH_SERVICE") ;; *) continue ;; esac
    [ -n "$(run_compose ps -q --status running "$svc" 2>/dev/null </dev/null)" ] || continue
    if ! run_compose stop "$svc" </dev/null; then
      echo "[ERROR] dbrestore: could not stop $svc; nothing restored" >&2
      start_services "$stopped" || true
      return 1
    fi
    stopped="$stopped $svc"
  done <<<"$svcs"
  echo "[INFO] dbrestore: $file -> database $db${clean[0]:+ (RESTORE_FORCE=1: replacing $n table(s))}"
  if [ "$created" = 1 ]; then
    echo "[INFO] dbrestore: $PG_CONTAINER has no database $db: creating it"
    pg_sql "CREATE DATABASE \"$db\"" postgres >/dev/null || rc=$?
    if [ "$rc" -ne 0 ]; then created=0; fi
  fi
  if [ "$rc" -eq 0 ]; then
    run_compose exec -T "$PG_SERVICE" pg_restore -U "$PG_USER" -d "$db" --no-acl --single-transaction --exit-on-error \
      ${clean[@]+"${clean[@]}"} <"$file" || rc=$?
  fi
  # An empty database left behind would be dumped over the good dump by the next backup.
  if [ "$rc" -ne 0 ] && [ "$created" = 1 ]; then
    pg_sql "DROP DATABASE \"$db\"" postgres >/dev/null || echo "[ERROR] dbrestore: could not drop the empty $db it had made; drop it before the next backup" >&2
  fi
  start_services "$stopped" || start_rc=1
  if [ "$rc" -ne 0 ]; then
    echo "[ERROR] dbrestore: the restore of $db failed (exit $rc); it is one transaction, so $db is as it was" >&2
    return 1
  fi
  echo "[INFO] dbrestore: $db done, $(pg_sql "SELECT count(*) FROM ($PG_TABLES_SQL) t" "$db") user table(s)"
  pg_ro_note "$db"
  return "$start_rc"
}

# The expected table list and row counts, from the dump itself: pg_restore's SQL script has one
# CREATE [UNLOGGED] TABLE per table and one COPY ... FROM stdin block per table's data, one line per
# row (COPY text escapes newlines) up to "\.". Prints "schema.table<TAB>rows", sorted.
dump_table_counts() {
  awk '
    incopy { if ($0 == "\\.") { incopy = 0 } else { rows[t]++ } ; next }
    /^CREATE (UNLOGGED )?TABLE / {
      n = $0; sub(/^CREATE (UNLOGGED )?TABLE /, "", n); sub(/ \($/, "", n); sub(/ (PARTITION )?OF .*$/, "", n)
      if (!(n in rows)) rows[n] = 0; next
    }
    /^COPY .* FROM stdin;$/ {
      t = $0; sub(/^COPY /, "", t); sub(/ (\(.*\) )?FROM stdin;$/, "", t)
      if (!(t in rows)) rows[t] = 0; incopy = 1; next
    }
    END { for (t in rows) printf "%s\t%d\n", t, rows[t] }
  ' | LC_ALL=C sort
}

# dbcheck [DB|FILE]: the restore test, of one dump or (no argument) of every database the server has
# and every dump in pgdump/; a database without a dump fails it. Exit 1 when any dump fails.
do_dbcheck() {
  local rc=0 names="" db f
  if [ -n "${1:-}" ]; then check_dump "$1"; return; fi
  if pg_running; then
    names="$(pg_sql "$PG_DBS_SQL" postgres)" || { echo "[ERROR] dbcheck: could not list the databases of $PG_CONTAINER" >&2; rc=1; names=""; }
  fi
  for f in "$PG_DUMP_DIR"/*.dump; do
    [ -e "$f" ] || continue
    db="${f##*/}"; db="${db%.dump}"
    grep -qxF -- "$db" <<<"$names" || names="$names${names:+$'\n'}$db"
  done
  if [ -z "$names" ]; then
    echo "[ERROR] dbcheck: no dump in $PG_DUMP_DIR" >&2
    return 1
  fi
  while IFS= read -r db; do
    check_dump "$db" || rc=1
  done <<<"$names"
  return "$rc"
}

# One dump, restored into a throwaway container of the same image (--network none, --pull never,
# trust auth: it has no network and no password; no bind mount, removed with its volume afterwards);
# then its tables and each one's row count (SELECT count(*) FROM ONLY) are compared with what the
# dump holds: any difference or failure is exit 1. Then the same counts are read from the live
# database, which nothing here writes to: a difference there is a warning, since the live one moves
# on after its dump (a later write, or a newer schema).
check_dump() {
  local target="$1" file image name want got="" rc=0 i db="" live
  file="$(dump_file "$target")"
  if [ ! -s "$file" ]; then
    echo "[ERROR] dbcheck: no dump at $file" >&2
    return 1
  fi
  image="$(run_compose config --images 2>/dev/null </dev/null | grep -m1 '^postgres:')" || image=""
  if [ -z "$image" ] || ! docker image inspect "$image" >/dev/null 2>&1 </dev/null; then
    echo "[ERROR] dbcheck: the postgres image of compose.yml (${image:-none}) is not on this host (update pulls it)" >&2
    return 1
  fi
  name="breeding-research-dbcheck-$$-$RANDOM"
  docker run -d --name "$name" --network none --pull never --cpus 1 --memory 1g \
    -e POSTGRES_USER="$PG_USER" -e POSTGRES_DB="$PG_DB" -e POSTGRES_HOST_AUTH_METHOD=trust \
    "$image" </dev/null >/dev/null || { echo "[ERROR] dbcheck: could not start $name" >&2; return 1; }
  # Ready on 127.0.0.1: the image's first-start server listens on the socket only.
  for ((i = 0; i < PG_WAIT_S; i += 2)); do
    docker exec "$name" pg_isready -q -h 127.0.0.1 -U "$PG_USER" -d "$PG_DB" </dev/null && break
    sleep 2
  done
  if ! docker exec "$name" pg_isready -q -h 127.0.0.1 -U "$PG_USER" -d "$PG_DB" </dev/null; then
    echo "[ERROR] dbcheck: $name was not ready in ${PG_WAIT_S}s" >&2; rc=1
  elif ! db="$(docker exec -i "$name" pg_restore --list <"$file" | dump_dbname)" || [ -z "$db" ]; then
    echo "[ERROR] dbcheck: $file is not a dump pg_restore can read" >&2; rc=1
  elif [ "$file" != "$target" ] && [ "$db" != "$target" ]; then
    echo "[ERROR] dbcheck: $file is a dump of $db, not of $target" >&2; rc=1
  elif ! docker exec -i "$name" pg_restore -U "$PG_USER" -d "$PG_DB" --no-acl --single-transaction --exit-on-error <"$file"; then
    echo "[ERROR] dbcheck: $file does not restore" >&2; rc=1
  elif ! want="$(docker exec -i "$name" pg_restore -f - <"$file" | dump_table_counts)"; then
    echo "[ERROR] dbcheck: could not read the tables and rows $file holds" >&2; rc=1
  elif ! got="$(docker exec "$name" psql -X -v ON_ERROR_STOP=1 -At -U "$PG_USER" -d "$PG_DB" -c "$PG_COUNTS_SQL" </dev/null | LC_ALL=C sort)"; then
    echo "[ERROR] dbcheck: could not count the restored tables" >&2; rc=1
  elif [ "$want" != "$got" ]; then
    echo "[ERROR] dbcheck: the restored database differs from the dump (< dump, > restored):" >&2
    diff <(printf '%s\n' "$want") <(printf '%s\n' "$got") >&2 || true
    rc=1
  else
    echo "[INFO] dbcheck: $db: $file restores: $(printf '%s\n' "$got" | grep -c . || true) table(s), $(printf '%s\n' "$got" | awk -F'\t' '{s += $2} END {print s + 0}') row(s), each table's count as in the dump"
  fi
  docker rm -f -v "$name" </dev/null >/dev/null || { echo "[ERROR] dbcheck: could not remove $name" >&2; rc=1; }
  [ "$rc" -eq 0 ] || return "$rc"
  if ! pg_running || ! pg_name_ok "$db" || ! pg_db_exists "$db"; then
    echo "[WARN] dbcheck: $db: not compared with a live database (no running $PG_CONTAINER with a database $db)" >&2
  elif ! live="$(pg_sql "$PG_COUNTS_SQL" "$db" | LC_ALL=C sort)"; then
    echo "[ERROR] dbcheck: could not count the live $db's tables" >&2
    return 1
  elif [ "$live" = "$got" ]; then
    echo "[INFO] dbcheck: $db: the live database has the same tables and row counts"
  else
    echo "[WARN] dbcheck: $db: the live database differs from the dump, changed since it was made or a dump older than the schema (< dump, > live; backup makes a new one):" >&2
    diff <(printf '%s\n' "$got") <(printf '%s\n' "$live") >&2 || true
  fi
}

# The app image's own database tools (breeding-research repo scripts/, central breed DB milestone
# 3), run in the running app container (/app, user nobody), which has DATABASE_URL in its
# environment already (compose): nothing here reads or passes the password. An image older than
# those scripts is refused before anything runs, with the step that fixes it.
APP_SERVICE="breeding-research"
app_tool_ready() {
  local script="$1" id
  id="$(run_compose ps -q --status running "$APP_SERVICE" 2>/dev/null </dev/null)" || id=""
  if [ -z "$id" ]; then
    echo "[ERROR] the $APP_SERVICE container is not running (start it: up)" >&2
    return 1
  fi
  if ! run_compose exec -T "$APP_SERVICE" test -f "/app/$script" </dev/null; then
    echo "[ERROR] the running $APP_SERVICE image has no /app/$script: update the app image first (refresh pulls :latest, which must be built from a breeding-research commit that ships it)" >&2
    return 1
  fi
}

# dbmigrate: apply the pending schema migrations (db_migrate.py; exit 0 when none are left).
# dbstatus: list them, changing nothing. Neither reads this script's stdin, so `dbmigrate dbload`
# leaves the tar for dbload.
do_dbmigrate() {
  app_tool_ready scripts/db_migrate.py || return
  echo "[INFO] dbmigrate: scripts/db_migrate.py in $APP_SERVICE"
  run_compose exec -T -w /app "$APP_SERVICE" python scripts/db_migrate.py </dev/null
}
do_dbstatus() {
  app_tool_ready scripts/db_migrate.py || return
  run_compose exec -T -w /app "$APP_SERVICE" python scripts/db_migrate.py --status </dev/null
}

# dbload: a tar of one export directory (manifest.json and <table>.jsonl, from breeding-research
# scripts/bq_export.py) on this script's stdin, loaded by pg_load.py --tar -, which prints each
# table's export-vs-Postgres count and checksums and exits nonzero on any mismatch. Refused when
# stdin is a terminal. Re-running the same export adds nothing (pg_load.py skips rows already
# there). From the workstation: dbload_from_workstation.sh EXPORT_DIR (it runs dbmigrate first).
do_dbload() {
  if [ -t 0 ]; then
    echo "[ERROR] dbload reads a tar of an export directory on stdin (dbload_from_workstation.sh EXPORT_DIR sends one); stdin is a terminal" >&2
    return 1
  fi
  app_tool_ready scripts/pg_load.py || return
  echo "[INFO] dbload: stdin -> scripts/pg_load.py --tar - in $APP_SERVICE"
  run_compose exec -T -w /app "$APP_SERVICE" python scripts/pg_load.py --tar -
}

# dbreadonly: creates or updates PG_RO_USER, the read-only login for a desktop client (README.md,
# Desktop client). Its password is one line on this script's stdin (dbclient_from_workstation.sh
# setup sends it), then goes to psql on stdin by the printf builtin, as a psql variable: never argv,
# a file or a log.
# The session turns statement logging off first, since Postgres logs the text of a failed statement,
# and VERBOSITY terse keeps psql from quoting it. Idempotent, in one transaction; a re-run sets the
# password given and undoes any setting the role changed for itself (RESET ALL).
# What keeps it read-only is its rights, not default_transaction_read_only (any session can turn
# that off): SELECT on public's tables and views, now and (default privileges) as PG_USER creates
# them, and nothing else. Three rights every role has by default are taken from PUBLIC, because
# with them it could still write: temporary tables, CREATE in public, and making large objects. The
# owner is a superuser, so the app is unaffected. Not pg_read_all_data, which would also let it read
# pg_authid (the owner's password verifier).
# idle_in_transaction_session_timeout: a client left in an open transaction would otherwise hold its
# table locks and block dbmigrate and dbrestore.
PG_RO_SQL="\\set VERBOSITY terse
SET log_min_error_statement = 'panic';
SET log_statement = 'none';
SET log_min_duration_statement = -1;
SET log_min_duration_sample = -1;
SET log_transaction_sample_rate = 0;
BEGIN;
SELECT 'CREATE ROLE $PG_RO_USER' WHERE NOT EXISTS (SELECT FROM pg_catalog.pg_roles WHERE rolname = '$PG_RO_USER') \\gexec
ALTER ROLE $PG_RO_USER WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS CONNECTION LIMIT 10 PASSWORD :'ro_login';
ALTER ROLE $PG_RO_USER RESET ALL;
ALTER ROLE $PG_RO_USER IN DATABASE $PG_DB RESET ALL;
ALTER ROLE $PG_RO_USER SET default_transaction_read_only = on;
ALTER ROLE $PG_RO_USER SET statement_timeout = '60s';
ALTER ROLE $PG_RO_USER SET idle_in_transaction_session_timeout = '5min';
REVOKE TEMPORARY ON DATABASE $PG_DB FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION pg_catalog.lo_creat(integer), pg_catalog.lo_create(oid), pg_catalog.lo_from_bytea(oid, bytea) FROM PUBLIC;
GRANT CONNECT ON DATABASE $PG_DB TO $PG_RO_USER;
GRANT USAGE ON SCHEMA public TO $PG_RO_USER;
GRANT SELECT ON ALL TABLES IN SCHEMA public TO $PG_RO_USER;
ALTER DEFAULT PRIVILEGES FOR ROLE $PG_USER IN SCHEMA public GRANT SELECT ON TABLES TO $PG_RO_USER;
COMMIT;
"
# Its effective rights, as Postgres sees them: "readable|relations|writable or creatable things".
PG_RO_CHECK_SQL="WITH rel AS (
  SELECT c.oid FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p', 'v', 'm', 'f'))
SELECT (SELECT count(*) FROM rel WHERE has_table_privilege('$PG_RO_USER', oid, 'SELECT')),
  (SELECT count(*) FROM rel),
  (SELECT count(*) FROM rel WHERE has_table_privilege('$PG_RO_USER', oid, 'INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER'))
  + (SELECT count(*) FROM pg_catalog.pg_namespace WHERE has_schema_privilege('$PG_RO_USER', oid, 'CREATE'))
  + (SELECT count(*) FROM pg_catalog.pg_database WHERE datname = '$PG_DB' AND has_database_privilege('$PG_RO_USER', oid, 'CREATE, TEMPORARY'))
  + (SELECT count(*) FROM pg_catalog.pg_auth_members WHERE member = '$PG_RO_USER'::regrole)"
do_dbreadonly() {
  local v="" got readable total extra
  if [ -t 0 ]; then
    echo "[ERROR] dbreadonly reads $PG_RO_USER's password on stdin (dbclient_from_workstation.sh setup sends it); stdin is a terminal" >&2
    return 1
  fi
  IFS= read -r v || true
  case "$v" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~-]*)
      echo "[ERROR] dbreadonly: the password on stdin has a character outside A-Za-z0-9._~-; nothing changed" >&2
      return 1 ;;
  esac
  if [ "${#v}" -lt 24 ]; then
    echo "[ERROR] dbreadonly: the password on stdin is missing or shorter than 24 characters; nothing changed" >&2
    return 1
  fi
  if ! pg_running; then
    echo "[ERROR] dbreadonly: $PG_CONTAINER is not running (start it: up)" >&2
    return 1
  fi
  if ! printf "\\\\set ro_login '%s'\\n%s" "$v" "$PG_RO_SQL" \
      | run_compose exec -T "$PG_SERVICE" psql -X -q -v ON_ERROR_STOP=1 -U "$PG_USER" -d "$PG_DB" -f - >/dev/null; then
    echo "[ERROR] dbreadonly: psql failed; the transaction rolled back, nothing changed" >&2
    return 1
  fi
  v=""
  got="$(pg_sql "$PG_RO_CHECK_SQL")" || return 1
  IFS='|' read -r readable total extra <<<"$got"
  if [ "$readable" != "$total" ] || [ "$extra" != 0 ]; then
    echo "[ERROR] dbreadonly: $PG_RO_USER reads $readable of $total tables and views and has $extra right(s) beyond reading; do not use it until that is understood" >&2
    return 1
  fi
  echo "[INFO] dbreadonly: $PG_RO_USER reads all $total tables and views of $PG_DB and can write none (password set, not printed)"
}

# The compose service of job $1.
job_service() {
  case "$1" in
    "$SHEET_JOB") echo "$SHEET_SERVICE" ;;
    "$RESEARCH_JOB") echo "$RESEARCH_SERVICE" ;;
    *) echo "job-$1" ;;
  esac
}

# Made here, by the docker user, before compose starts a job: Docker would make them root's. The jobs' folder is
# closed to the app container (which has APP_ROOT mounted): the jobs' files can have people's contact details.
# intake_sheet's and dog_research's own folders in it, the only one each of those containers mounts, are as
# job_runner.py makes the others' (0755). With a job's name: that job's folder alone.
ensure_job_dirs() {
  local job
  [ $# -gt 0 ] || set -- "$SHEET_JOB" "$RESEARCH_JOB"
  mkdir -p "$APP_ROOT" && (umask 077 && mkdir -p "$JOBS_DIR") || return
  for job in "$@"; do (umask 022 && mkdir -p "$JOBS_DIR/$job") || return; done
}

# jobs: each scheduled job's state, last and next run. `jobs run NAME` starts one now, once; `jobs
# resume NAME` lets one that stopped go on, after somebody has looked at why (README.md, Scheduled
# jobs). Both are refused by job_runner.py when the job is not in that state. `jobs up NAME` starts that one
# job's container alone: it pulls the job's image (`:latest`, moving the local tag; nothing running is
# recreated by that) and runs `up -d --no-deps job-NAME`, so a new job starts without `up`, which would
# also recreate the intake containers that only breeding_research_holder.py deploy moves (personal #2379).
# intake_sheet is a job too, with a service name of its own (job_service); its up is sheet-up (asyla #2472).
# So is dog_research: its up is research-up (asyla #2579).
do_jobs() {
  local action="${1:-status}" name="${2:-}" names rc=0
  names="$(run_compose config --services 2>/dev/null </dev/null | sed -n -e 's/^job-//p' -e "s/^$SHEET_SERVICE\$/$SHEET_JOB/p" -e "s/^$RESEARCH_SERVICE\$/$RESEARCH_JOB/p" | LC_ALL=C sort)"
  if [ "$action" = status ] && [ -z "$name" ]; then
    for name in $names; do
      run_compose exec -T "$(job_service "$name")" python scripts/job_runner.py "$name" status </dev/null || { echo "[ERROR] $name: no answer from its container" >&2; rc=1; }
    done
    return "$rc"
  fi
  case "$action" in run|resume|up) ;; *) usage; return 2 ;; esac
  if [ -z "$name" ] || ! grep -qxF -- "$name" <<<"$names"; then
    echo "[ERROR] jobs: no job '$name'; there is: ${names//$'\n'/ }" >&2
    return 2
  fi
  if [ "$action" = up ] && [ "$name" = "$SHEET_JOB" ]; then
    do_sheet_up
    return
  fi
  if [ "$action" = up ] && [ "$name" = "$RESEARCH_JOB" ]; then
    do_research_up
    return
  fi
  if [ "$action" = up ]; then
    pg_password || return
    ensure_job_dirs || return
    run_compose pull "job-$name" </dev/null && run_compose up -d --no-deps "job-$name" </dev/null
    return
  fi
  run_compose exec -T "$(job_service "$name")" python scripts/job_runner.py "$name" "$action" </dev/null
}

do_update() {
  if use_registry_pull; then
    echo "[INFO] Pulling $BREEDING_RESEARCH_IMAGE"
    run_compose pull
    return
  fi
  local src
  src="$(resolve_source_dir)" || return
  if [ -d "$src/.git" ]; then
    git -C "$src" pull --ff-only || return
  fi
  do_build
}

do_verify() {
  if curl -sf http://127.0.0.1:8080/healthz >/dev/null; then
    echo "[INFO] Local /healthz OK"
  else
    echo "[ERROR] Local /healthz failed" >&2
    return 1
  fi
  if curl -sfk -o /dev/null --max-time 20 https://breeding-research.asyla.org/healthz; then
    echo "[INFO] https://breeding-research.asyla.org/healthz OK"
  else
    echo "[ERROR] Public healthz failed" >&2
    return 1
  fi
}

# The SPIFFE identities of the dog-info page (asyla #2272) and its backend (personal #2290). d05's SPIRE
# gives each its identity only while it runs an image whose id d05 lists for it; breeding_research_holder.py
# (beside this script, on the workstation) puts the ids there and calls images, image-id, intake-up and
# intake-verify here. Not part of verify: host-maintenance's weekly refresh runs verify, and an OpenBao
# outage must not roll the whole app back.
INTAKE_SERVICE="intake-page"
INTAKE_CONTAINER="breeding-research-intake-page"
INTAKE_BACKEND_SERVICE="intake-backend"
INTAKE_BACKEND_CONTAINER="breeding-research-intake-backend"
INTAKE_WAIT_S="${BREEDING_RESEARCH_INTAKE_WAIT_S:-240}"
# The lines intake-verify prints once intake-page and intake-backend are proven on their identities;
# breeding_research_holder.py waits for both before d05 drops their older image ids.
VERIFY_INTAKE_OK="[INFO] intake-page read its backend key from OpenBao by its SPIFFE identity"
VERIFY_BACKEND_OK="[INFO] intake-backend read its secrets from OpenBao by its SPIFFE identity"
# /healthz's "saving" words (the repo's app/intake_store.py saving(): fixed words, never a value), cut to
# plain words so nothing else is ever printed.
SAVING_PROBE='import json, re, urllib.request
s = json.load(urllib.request.urlopen("http://127.0.0.1:8081/healthz", timeout=4)).get("saving", "")
print(s if isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9 _.-]{1,80}", s) else "unexpected")'
# The backend's /healthz "secrets" words (the repo's docs/intake-d03.md: "ready" once it holds both), cut
# the same way.
SECRETS_PROBE='import json, re, urllib.request
s = json.load(urllib.request.urlopen("http://127.0.0.1:8090/healthz", timeout=4)).get("secrets", "")
print(s if isinstance(s, str) and re.fullmatch(r"[A-Za-z0-9 _.-]{1,80}", s) else "unexpected")'
# The bot check on "send code" (Cloudflare Turnstile, personal #2379; asyla #2410): both /healthz answers carry
# "turnstile", fixed words (the repo's app/intake_turnstile.py: "on", "off", "waiting for the Turnstile secret
# in OpenBao", "misconfigured: ..."), never a value. intake-verify reads them only when compose sets the key
# that turns each on (the backend's INTAKE_TURNSTILE_SECRET_KV, the page's INTAKE_TURNSTILE_SITEKEY), and then
# both must say "on": the backend fails closed, so with any other word every "send code" is refused.
VERIFY_BACKEND_TURNSTILE_OK="[INFO] intake-backend's bot check (Cloudflare Turnstile) is on"
VERIFY_PAGE_TURNSTILE_OK="[INFO] intake-page's bot check (Cloudflare Turnstile) is on"
# The words, cut to a fixed alphabet so nothing else is ever printed.
TURNSTILE_WORDS_RE='[A-Za-z0-9 _.,:/()-]{1,200}'
# The backend's, read from inside the page container: the page's own path to it (the confinement check's
# page probe GETs the same URL).
BACKEND_TURNSTILE_PROBE='import json, re, urllib.request
s = json.load(urllib.request.urlopen("http://intake-backend:8090/healthz", timeout=4)).get("turnstile", "")
print(s if isinstance(s, str) and re.fullmatch(r"'"$TURNSTILE_WORDS_RE"'", s) else "unexpected")'
# The page's, at its public address (the one people reach); the body goes to this filter only.
PAGE_PUBLIC_HEALTHZ="https://dsf-intake.asyla.org/healthz"
TURNSTILE_FIELD='import json, re, sys
s = json.load(sys.stdin).get("turnstile", "")
print(s if isinstance(s, str) and re.fullmatch(r"'"$TURNSTILE_WORDS_RE"'", s) else "unexpected")'
# s: at least this long for each "on", from when its read starts (the backend says "waiting ..." until
# OpenBao answers), even when INTAKE_WAIT_S is spent.
TURNSTILE_WAIT_S="${BREEDING_RESEARCH_TURNSTILE_WAIT_S:-60}"
# A digest pin of all zeros is compose.yml's placeholder (personal #2290): never pulled, listed or started.
ZERO_DIGEST="sha256:0000000000000000000000000000000000000000000000000000000000000000"

# Pulls each image of compose.yml that is not on this host (d03's own registry login; its lines to
# stderr), then lists compose.yml's images, one per line, on stdout only (build_host.py's replica pull;
# breeding_research_holder.py looks for both intake pins there). intake-page's and intake-backend's digest
# pins are pulled every time, even when an image answers to one here: d03's CI builds the same image here
# and tags it only :latest and :<sha>, so the pin's digest name may be missing (image-id then finds
# nothing), and the pull proves the registry still has it. Cheap when the image is here; a failed pull is an
# error. Refused when either pin is the zero placeholder. intake-sheet's, intake-sheet-relay's and dog-research's
# pins are pulled as the rest are, when they are not here (asyla #2472, #2579).
do_images() {
  local img imgs page_pin backend_pin
  # Not a process substitution: its failure would read as "nothing missing".
  imgs="$(run_compose config --images </dev/null | awk 'NF && !seen[$0]++')" \
    || { echo "[ERROR] docker compose config failed; not pulling" >&2; return 1; }
  page_pin="$(compose_field "$INTAKE_SERVICE" image)" || { echo "[ERROR] not pulling" >&2; return 1; }
  backend_pin="$(compose_field "$INTAKE_BACKEND_SERVICE" image)" || { echo "[ERROR] not pulling" >&2; return 1; }
  [[ "$page_pin" =~ @sha256:[0-9a-f]{64}$ ]] || page_pin=""
  [[ "$backend_pin" =~ @sha256:[0-9a-f]{64}$ ]] || backend_pin=""
  if [[ "$page_pin" == *"@$ZERO_DIGEST" ]] || [[ "$backend_pin" == *"@$ZERO_DIGEST" ]]; then
    echo "[ERROR] compose.yml's intake-page or intake-backend image is the zero placeholder digest: fill in the real pin before the merge; not pulling" >&2
    return 1
  fi
  while read -r img; do
    [ -n "$img" ] || continue
    if [ -n "$page_pin" ] && [ "$img" = "$page_pin" ]; then
      echo "[INFO] Pulling $img ($INTAKE_SERVICE's digest pin: always, so it has its digest name here)" >&2
    elif [ -n "$backend_pin" ] && [ "$img" = "$backend_pin" ]; then
      echo "[INFO] Pulling $img ($INTAKE_BACKEND_SERVICE's digest pin: always, so it has its digest name here)" >&2
    elif docker image inspect "$img" >/dev/null 2>&1 </dev/null; then
      continue
    else
      echo "[INFO] Pulling $img (not on this host)" >&2
    fi
    docker pull -q "$img" >&2 </dev/null || { echo "[ERROR] pulling $img failed" >&2; return 1; }
  done <<< "$imgs"
  printf '%s\n' "$imgs"
}

# One field of compose.yml's service $1 as compose resolves it: `image`, or the environment entry named $2.
# Only that value is printed; the rest of the config stays in this process.
compose_field() {
  local conf
  conf="$(run_compose config --format json "$1" </dev/null)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  printf '%s' "$conf" | python3 -c '
import json, sys
svc = json.load(sys.stdin).get("services", {}).get(sys.argv[1], {})
print(svc.get("image", "") if sys.argv[2] == "image" else ((svc.get("environment") or {}).get(sys.argv[2]) or ""))' "$1" "$2" \
    || { echo "[ERROR] cannot read docker compose config" >&2; return 1; }
}

# The local id of the image compose.yml names for service $1, "sha256:<64 hex>". That image must be pinned
# by digest (NAME[:TAG]@sha256:<64 hex>): d03's CI builds and tags :latest here before its tests, so only a
# pin names the registry's image. Docker 29's containerd image store gives a pulled pin the id of its
# digest; any other id is refused. Nothing and exit 1 otherwise. No pull.
pinned_image_id() {
  local ref id digest
  ref="$(compose_field "$1" image)" || return 1
  if [ -z "$ref" ]; then
    echo "[ERROR] image-id: compose.yml has no service $1" >&2
    return 1
  fi
  if [[ ! "$ref" =~ @(sha256:[0-9a-f]{64})$ ]]; then
    echo "[ERROR] image-id: compose.yml's $1 image $ref is not pinned by digest (NAME@sha256:<64 hex>)" >&2
    return 1
  fi
  digest="${BASH_REMATCH[1]}"
  if [ "$digest" = "$ZERO_DIGEST" ]; then
    echo "[ERROR] image-id: compose.yml's $1 image $ref is the zero placeholder digest, not a real pin: fill in breeding-research's digest before the merge" >&2
    return 1
  fi
  if ! id="$(docker image inspect -f '{{.Id}}' "$ref" 2>/dev/null </dev/null)" || [[ ! "$id" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "[ERROR] image-id: no image $ref on this host (\`images\` pulls it)" >&2
    return 1
  fi
  if [ "$id" != "$digest" ]; then
    echo "[ERROR] image-id: the image here for $ref has the id $id, not its digest (not Docker 29's containerd store?)" >&2
    return 1
  fi
  echo "$id"
}

# `image-id SERVICE`: what SPIRE's agent compares with d05's list before it gives intake-page,
# intake-backend, intake-sheet or dog-research its identity (breeding_research_holder.py puts it there). Local
# only: no pull, no value, no start.
do_image_id() {
  if [ "$#" -ne 1 ] || [ -z "${1:-}" ]; then
    echo "[ERROR] image-id takes one service name" >&2
    return 1
  fi
  pinned_image_id "$1"
}

# intake-up: breeding_research_holder.py deploy's start. It recreates intake-backend and intake-page alone
# on compose.yml's pins, with up's compose file and project directory (and so its project name), and moves
# nothing else: --no-deps (postgres, the main app and the jobs stay as they run), --pull never (no image is
# pulled; `images` pulled the pins, and pinned_image_id proves both are here first), no --remove-orphans.
# Not up: up's whole-project `compose up -d` would recreate breeding-research and the jobs on whatever
# :latest is here, and d03's CI builds and tags :latest here before its tests. Refused unless both images
# are real digest pins. No start value: neither service's entries hold one (compose.yml: "No secret here,
# of any kind"; both read theirs by SPIFFE), and compose reads the other services' name-only entries
# (POSTGRES_PASSWORD, DATABASE_URL, ...) only for those services, so pg_password does not run and the
# holder sends nothing over stdin.
do_intake_up() {
  local s why
  for s in "$INTAKE_BACKEND_SERVICE" "$INTAKE_SERVICE"; do
    pinned_image_id "$s" >/dev/null || {
      echo "[ERROR] intake-up: not starting $INTAKE_BACKEND_SERVICE or $INTAKE_SERVICE" >&2
      return 1
    }
  done
  ensure_intake_networks || {
    echo "[ERROR] intake-up: not starting $INTAKE_BACKEND_SERVICE or $INTAKE_SERVICE" >&2
    return 1
  }
  why="$(intake_firewall_check 2>&1)" || {
    echo "[ERROR] intake-up: the firewall is not in place: $why (intake-firewall installs it)" >&2
    echo "[ERROR] intake-up: not starting $INTAKE_BACKEND_SERVICE or $INTAKE_SERVICE" >&2
    return 1
  }
  echo "[INFO] Recreating $INTAKE_BACKEND_SERVICE and $INTAKE_SERVICE alone on compose.yml's pins (--no-deps; no other service moves)"
  run_compose up -d --no-deps --pull never "$INTAKE_BACKEND_SERVICE" "$INTAKE_SERVICE" </dev/null
}

# intake_healthy_on SERVICE CONTAINER WANT DEADLINE: CONTAINER runs and is healthy by DEADLINE, on the image
# id WANT; sets the caller's `started`. Reads the container's State and image id only, never its Config
# (which holds its environment).
intake_healthy_on() {
  local st status health got starts=up recreates=intake-up
  case "$1" in
    "$SHEET_SERVICE" | "$SHEET_RELAY_SERVICE") starts=sheet-up recreates=sheet-up ;;
    "$RESEARCH_SERVICE") starts=research-up recreates=research-up ;;
  esac
  while :; do
    st="$(docker inspect -f '{{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$2" </dev/null 2>/dev/null)" || {
      echo "[ERROR] $1: no container $2 ($starts starts it)" >&2
      return 1
    }
    status="" started="" health=""
    read -r status started health <<< "$st"
    [ "$status:${health:-}" != running:healthy ] || break
    if [ "$(date +%s)" -ge "$4" ]; then
      echo "[ERROR] $1 is ${status:-unknown}${health:+ ($health)}, not running and healthy after $INTAKE_WAIT_S s; docker logs $2 has the reason" >&2
      return 1
    fi
    sleep 5
  done
  got="$(docker inspect -f '{{.Image}}' "$2" </dev/null 2>/dev/null)" || got=""
  if [ "$got" != "$3" ]; then
    echo "[ERROR] $1 runs the image ${got:-unknown}, not compose.yml's $3: $recreates recreates it" >&2
    return 1
  fi
  echo "[INFO] $1 healthy on compose.yml's image $3 (started $started)"
}

# intake_word_ready CONTAINER PROBE DEADLINE: PROBE (a /healthz word, cut to plain words) prints "ready" by
# DEADLINE; sets the caller's `word` to the last answer.
intake_word_ready() {
  while :; do
    word="$(docker exec "$1" python -c "$2" </dev/null 2>/dev/null)" || word=""
    [ "$word" != ready ] || return 0
    [ "$(date +%s)" -lt "$3" ] || return 1
    sleep 5
  done
}

# backend_turnstile: the backend's /healthz "turnstile" words, read from inside the page container, in the
# caller's `word` ("" for no answer).
backend_turnstile() {
  word="$(docker exec "$INTAKE_CONTAINER" python -c "$BACKEND_TURNSTILE_PROBE" </dev/null 2>/dev/null)" || word=""
}

# page_turnstile: the page's public /healthz: its HTTP status in the caller's `code` (000 for none) and its
# "turnstile" words in `word` ("" for an answer that is not its JSON). Nothing else of the answer is kept.
page_turnstile() {
  local out
  out="$(curl -s --max-time 10 -w '\n%{http_code}' "$PAGE_PUBLIC_HEALTHZ" </dev/null 2>/dev/null)" || true
  code="${out##*$'\n'}"
  [[ "$code" =~ ^[0-9]{3}$ ]] || code=000
  word=""
  if [ "$code" = 200 ]; then
    word="$(printf '%s' "${out%$'\n'*}" | python3 -c "$TURNSTILE_FIELD" 2>/dev/null)" || word=""
  fi
}

# turnstile_on READER DEADLINE: READER (backend_turnstile or page_turnstile) says "on" by DEADLINE, or by
# TURNSTILE_WAIT_S from now when that is later. No answer, or "waiting ...", is read again every 5 s; any
# other word ("off", "misconfigured: ...") fails at once: waiting does not change it.
turnstile_on() {
  local until=$(( $(date +%s) + TURNSTILE_WAIT_S ))
  [ "$2" -le "$until" ] || until="$2"
  while :; do
    "$1"
    [ "$word" != on ] || return 0
    case "$word" in "" | waiting*) ;; *) return 1 ;; esac
    [ "$(date +%s)" -lt "$until" ] || return 1
    sleep 5
  done
}

# intake-verify, each step fatal, for intake-page and then intake-backend: compose gives intake-page
# INTAKE_SECRETS=spiffe and intake-backend INTAKE_BACKEND_SECRETS=spiffe (one key each, read from compose's
# config, never the container's environment; then neither takes a secret from its environment: the page
# refuses a key, the backend exits on one); each runs and is healthy within INTAKE_WAIT_S on compose.yml's
# pinned image id; and within the same time the page's /healthz says saving "ready" (it read the backend key
# from OpenBao by its SPIFFE identity) and the backend's says secrets "ready" (it read its database password
# and key the same way). One OK line for each. Then the bot check (asyla #2410), when compose turns it on:
# the backend's /healthz, read from inside the page container, and the page's public one each say turnstile
# "on" (turnstile_on: a "waiting ..." is waited for), one OK line for each.
do_intake_verify() {
  local want bwant mode key deadline started="" word="" code=""
  want="$(pinned_image_id "$INTAKE_SERVICE")" || return 1
  bwant="$(pinned_image_id "$INTAKE_BACKEND_SERVICE")" || return 1
  mode="$(compose_field "$INTAKE_SERVICE" INTAKE_SECRETS)" || return 1
  if [ "$mode" != spiffe ]; then
    echo "[ERROR] compose.yml does not give $INTAKE_SERVICE INTAKE_SECRETS=spiffe" >&2
    return 1
  fi
  mode="$(compose_field "$INTAKE_BACKEND_SERVICE" INTAKE_BACKEND_SECRETS)" || return 1
  if [ "$mode" != spiffe ]; then
    echo "[ERROR] compose.yml does not give $INTAKE_BACKEND_SERVICE INTAKE_BACKEND_SECRETS=spiffe" >&2
    return 1
  fi
  deadline=$(( $(date +%s) + INTAKE_WAIT_S ))
  intake_healthy_on "$INTAKE_SERVICE" "$INTAKE_CONTAINER" "$want" "$deadline" || return 1
  if ! intake_word_ready "$INTAKE_CONTAINER" "$SAVING_PROBE" "$deadline"; then
    echo "[ERROR] $INTAKE_SERVICE's /healthz says saving '${word:-no answer}', not 'ready', after $INTAKE_WAIT_S s: it has no key from OpenBao by its SPIFFE identity. d05 must list this image id (breeding_research_holder.py), and d03's SPIRE agent must run (workload-identity-agent.sh verify); docker logs $INTAKE_CONTAINER names the stage" >&2
    return 1
  fi
  echo "$VERIFY_INTAKE_OK (saving ready; started $started; image $want)"
  intake_healthy_on "$INTAKE_BACKEND_SERVICE" "$INTAKE_BACKEND_CONTAINER" "$bwant" "$deadline" || return 1
  if ! intake_word_ready "$INTAKE_BACKEND_CONTAINER" "$SECRETS_PROBE" "$deadline"; then
    echo "[ERROR] $INTAKE_BACKEND_SERVICE's /healthz says secrets '${word:-no answer}', not 'ready', after $INTAKE_WAIT_S s: it has not read its secrets from OpenBao by its SPIFFE identity. d05 must list this image id (breeding_research_holder.py), d03's SPIRE agent must run (workload-identity-agent.sh verify), and Caddy must be on dsf-intake-vault at 10.213.3.34; docker logs $INTAKE_BACKEND_CONTAINER names the stage" >&2
    return 1
  fi
  echo "$VERIFY_BACKEND_OK (secrets ready; started $started; image $bwant)"
  # The bot check: the backend's first (it decides; a page without its sitekey only sends nothing), then
  # the page's public /healthz. Read only when compose turns it on; then "on" or exit 1.
  key="$(compose_field "$INTAKE_BACKEND_SERVICE" INTAKE_TURNSTILE_SECRET_KV)" || return 1
  if [ -z "$key" ]; then
    echo "[INFO] compose gives $INTAKE_BACKEND_SERVICE no INTAKE_TURNSTILE_SECRET_KV: its bot check is off, not read"
  elif turnstile_on backend_turnstile "$deadline"; then
    echo "$VERIFY_BACKEND_TURNSTILE_OK (http://intake-backend:8090/healthz from inside $INTAKE_SERVICE: turnstile 'on')"
  else
    echo "[ERROR] $INTAKE_BACKEND_SERVICE's /healthz (from inside $INTAKE_SERVICE) says turnstile '${word:-no answer}', not 'on': it fails closed, so every \"send code\" is refused. compose gives it INTAKE_TURNSTILE_SECRET_KV: the secret must be at that path in OpenBao, its role's policy must read it, and Caddy on dsf-intake-vault must pass that read and answer dsf-intake-turnstile.asyla.org (personal #2379; README.md, \"The dog-info page\"); docker logs $INTAKE_BACKEND_CONTAINER names the stage" >&2
    return 1
  fi
  key="$(compose_field "$INTAKE_SERVICE" INTAKE_TURNSTILE_SITEKEY)" || return 1
  if [ -z "$key" ]; then
    echo "[INFO] compose gives $INTAKE_SERVICE no INTAKE_TURNSTILE_SITEKEY: its bot check is off, not read"
  elif turnstile_on page_turnstile "$deadline"; then
    echo "$VERIFY_PAGE_TURNSTILE_OK ($PAGE_PUBLIC_HEALTHZ: HTTP $code, turnstile 'on')"
  else
    echo "[ERROR] $INTAKE_SERVICE's $PAGE_PUBLIC_HEALTHZ answers HTTP $code, turnstile '${word:-no answer}', not 'on': compose gives it INTAKE_TURNSTILE_SITEKEY, so the page there is not this one, or its sitekey did not reach it (docker logs $INTAKE_CONTAINER)" >&2
    return 1
  fi
}

# --- The dog-info page's confinement (personal #2290; README.md) ------------------------------------------
# Networks with fixed bridge names, so dsf-intake-firewall.sh can name them (its br-dsf-+ covers
# them all): the page reaches Caddy (edge), its backend (backend), the model broker (egress, routed), and the
# backend reaches Postgres (db), Caddy for OpenBao (vault) and theOrg's mail relay on d06 (mail, routed; #2290
# phase C). The firewall lets each routed one reach its one destination only. Made here, never changed or
# removed here. 10.213.3.0/24 for d03, as d05's 10.213.5.x.
CADDY_CONTAINER="caddy-internal-d03"
CADDY_EDGE_IP="10.213.3.2"
# The firewall: the script and its unit beside this one, installed by intake-firewall as root's.
# BREEDING_RESEARCH_TEST_SYSROOT is the offline tests' only, before /usr and /etc.
DSF_FW_NAME="dsf-intake-firewall"
DSF_FW_SRC="$SCRIPT_DIR/dsf-intake-firewall.sh"
DSF_FW_UNIT_SRC="$SCRIPT_DIR/dsf-intake-firewall.service"
DSF_FW_BIN="${BREEDING_RESEARCH_TEST_SYSROOT:-}/usr/local/sbin/$DSF_FW_NAME"
DSF_FW_UNIT="${BREEDING_RESEARCH_TEST_SYSROOT:-}/etc/systemd/system/$DSF_FW_NAME.service"

# "DRIVER INTERNAL BRIDGE" then " SUBNET GATEWAY IPRANGE" for each IPAM entry ("-" for an empty one), or
# nothing when the network does not exist. d05's identity-platform.sh net_state, plus the bridge's name
# (the option com.docker.network.bridge.name). Docker 29 keeps the IPAM values as netip values, so an unset
# one prints "invalid Prefix" / "invalid IP", not empty: both read as "-".
net_state() {
  docker network inspect -f '{{.Driver}} {{.Internal}} {{with index .Options "com.docker.network.bridge.name"}}{{.}}{{else}}-{{end}}{{range .IPAM.Config}} {{.Subnet}} {{if .Gateway}}{{.Gateway}}{{else}}-{{end}} {{if .IPRange}}{{.IPRange}}{{else}}-{{end}}{{end}}' "$1" 2>/dev/null </dev/null \
    | sed -e 's/invalid Prefix/-/g' -e 's/invalid IP/-/g'
}

# ensure_network NAME WANT [docker network create arguments]: creates NAME when missing; an existing one
# must already have exactly these settings. One that differs is refused, never removed or changed here.
# With NET_CHECK_ONLY=1 (do_research_up's) a missing one is refused too, not made.
ensure_network() {
  local name="$1" want="$2" got
  shift 2
  got="$(net_state "$name")" || got=""
  if [ -z "$got" ] && [ "${NET_CHECK_ONLY:-0}" = 1 ]; then
    echo "[ERROR] network $name does not exist; not making it (intake-networks does)" >&2
    return 1
  fi
  if [ -z "$got" ]; then
    echo "[INFO] creating network $name"
    docker network create "$@" "$name" >/dev/null </dev/null || return
    got="$(net_state "$name")" || got=""
  fi
  if [ "$got" = "$want" ]; then
    echo "[INFO] network $name: $got"
  else
    echo "[ERROR] network $name is \"$got\", not \"$want\"; not changing it (fix it by hand)" >&2
    return 1
  fi
}

# intake_network NAME BRIDGE INTERNAL SUBNET GATEWAY IPRANGE
intake_network() {
  local internal=()
  if [ "$3" = true ]; then internal=(--internal); fi
  ensure_network "$1" "bridge $3 $2 $4 $5 $6" --driver bridge ${internal[@]+"${internal[@]}"} \
    --subnet "$4" --gateway "$5" --ip-range "$6" -o "com.docker.network.bridge.name=$2"
}

# The plan's table (personal #2290): Caddy .2 and the page .3 on edge; page .10 and backend .11 on
# backend; backend .18 and postgres .19 on db; the page .26 alone on egress (not internal); Caddy .34 and
# the backend .35 on vault; the backend .42 alone on mail (not internal; #2290 phase C). tunnel (personal
# #2379, asyla #2380) has Caddy .50 and cloudflared-d03 .51 only, both set by internal-access and
# external-access: the one path on which Caddy trusts Cf-Connecting-IP, from .51 alone.
# The dog-info Sheets job's four (asyla #2472), which neither the page nor the backend is on: Caddy .58 and
# intake-sheet .59 on sheet-vault (its only way to OpenBao); intake-sheet .66 and postgres .67 on sheet-db;
# intake-sheet .74 and its relay .75 on sheet-relay; the relay .82 alone on sheet-out (not internal: the
# firewall lets it open TCP 443 to public addresses only, and the relay passes only Google's three API names).
# The "Dog research" Sheet job (asyla #2579) shares three of them: dog-research .60 on sheet-vault, .68 on
# sheet-db and .76 on sheet-relay.
ensure_sheet_job_networks() {
  intake_network dsf-sheet-vault br-dsf-svault true 10.213.3.56/29 10.213.3.57 10.213.3.60/30 &&
    intake_network dsf-sheet-db br-dsf-sdb true 10.213.3.64/29 10.213.3.65 10.213.3.68/30 &&
    intake_network dsf-sheet-relay br-dsf-srelay true 10.213.3.72/29 10.213.3.73 10.213.3.76/30
}

ensure_intake_networks() {
  intake_network dsf-intake-edge br-dsf-edge true 10.213.3.0/29 10.213.3.1 10.213.3.4/30 &&
    intake_network dsf-intake-backend br-dsf-back true 10.213.3.8/29 10.213.3.9 10.213.3.12/30 &&
    intake_network dsf-intake-db br-dsf-db true 10.213.3.16/29 10.213.3.17 10.213.3.20/30 &&
    intake_network dsf-intake-egress br-dsf-egress false 10.213.3.24/29 10.213.3.25 10.213.3.28/30 &&
    intake_network dsf-intake-vault br-dsf-vault true 10.213.3.32/29 10.213.3.33 10.213.3.36/30 &&
    intake_network dsf-intake-mail br-dsf-mail false 10.213.3.40/29 10.213.3.41 10.213.3.44/30 &&
    intake_network dsf-intake-tunnel br-dsf-tunnel true 10.213.3.48/29 10.213.3.49 10.213.3.52/30 &&
    ensure_sheet_job_networks &&
    intake_network dsf-sheet-out br-dsf-sout false 10.213.3.80/29 10.213.3.81 10.213.3.84/30
}

do_intake_networks() {
  ensure_intake_networks || {
    echo "[ERROR] intake-networks: not every dsf-intake and dsf-sheet network is as it should be" >&2
    return 1
  }
}

# Says what is missing, or returns 0: the rules are there now and come back at each start of Docker.
# As workload-identity-agent's lib.sh firewall_check.
intake_firewall_check() {
  if ! cmp -s "$DSF_FW_SRC" "$DSF_FW_BIN"; then
    echo "$DSF_FW_BIN is missing or old"
  elif ! cmp -s "$DSF_FW_UNIT_SRC" "$DSF_FW_UNIT"; then
    echo "$DSF_FW_UNIT is missing or old"
  elif ! systemctl is-enabled --quiet "$DSF_FW_NAME.service" 2>/dev/null </dev/null; then
    echo "$DSF_FW_NAME.service is not enabled"
  else
    sudo "$DSF_FW_BIN" check </dev/null
    return
  fi
  return 1
}

# intake-firewall: installs or refreshes the script and its unit, enables and starts the unit (which runs
# apply), then checks. Nothing to do when the check passes. As lib.sh ensure_firewall.
do_intake_firewall() {
  local why
  if why="$(intake_firewall_check)"; then
    echo "[INFO] intake-firewall: $DSF_FW_NAME is installed, enabled and its rules are in place"
    return 0
  fi
  echo "[INFO] intake-firewall: $why. Installing it"
  sudo install -m 0755 "$DSF_FW_SRC" "$DSF_FW_BIN" </dev/null &&
    sudo install -m 0644 "$DSF_FW_UNIT_SRC" "$DSF_FW_UNIT" </dev/null &&
    sudo systemctl daemon-reload </dev/null &&
    sudo systemctl enable "$DSF_FW_NAME.service" </dev/null &&
    sudo systemctl start "$DSF_FW_NAME.service" </dev/null || {
    echo "[ERROR] intake-firewall: $DSF_FW_NAME cannot be installed" >&2
    return 1
  }
  if ! why="$(intake_firewall_check)"; then
    echo "[ERROR] intake-firewall: $why" >&2
    return 1
  fi
  echo "[INFO] intake-firewall: $DSF_FW_NAME installed, enabled, and its rules are in place"
}

# intake-move: recreates postgres, intake-backend and intake-page on compose.yml's networks (--no-deps,
# --pull never), and nothing else. Refused unless Caddy is on dsf-intake-edge at its fixed address (the page
# is reached only there) and the firewall checks clean. intake-backend and intake-page each run compose.yml's
# digest pin (pinned_image_id proves each is here, and real, first): never d03's local :latest, which can be
# an untested CI build (d03's CI builds and tags it here before its tests). pg_password first: postgres's own
# password (neither intake service takes a value: both read theirs by SPIFFE).
do_intake_move() {
  local caddy_ip s
  pg_password || return 1
  ensure_intake_networks || { echo "[ERROR] intake-move: the networks are not as they should be; nothing moved" >&2; return 1; }
  # Only the network fields: Caddy's Config holds its environment.
  caddy_ip="$(docker inspect -f '{{with index .NetworkSettings.Networks "dsf-intake-edge"}}{{.IPAddress}}{{end}}' "$CADDY_CONTAINER" 2>/dev/null </dev/null)" || caddy_ip=""
  if [ "$caddy_ip" != "$CADDY_EDGE_IP" ]; then
    echo "[ERROR] intake-move: $CADDY_CONTAINER is not on dsf-intake-edge at $CADDY_EDGE_IP (${caddy_ip:-not there}): deploy internal-access's d03 Caddy first; nothing moved" >&2
    return 1
  fi
  if ! sudo "$DSF_FW_BIN" check </dev/null; then
    echo "[ERROR] intake-move: the dsf-intake firewall does not check clean (intake-firewall installs it); nothing moved" >&2
    return 1
  fi
  # With --pull never compose needs both pins here: proven before anything is recreated.
  for s in "$INTAKE_BACKEND_SERVICE" "$INTAKE_SERVICE"; do
    pinned_image_id "$s" >/dev/null || {
      echo "[ERROR] intake-move: $s has no pinned image here (\`images\` pulls it); nothing moved" >&2
      return 1
    }
  done
  echo "[INFO] intake-move: recreating postgres, $INTAKE_BACKEND_SERVICE and $INTAKE_SERVICE (each on its digest pin); --no-deps, --pull never"
  run_compose up -d --no-deps --pull never "$PG_SERVICE" "$INTAKE_BACKEND_SERVICE" "$INTAKE_SERVICE" </dev/null
}

# --- The dog-info Sheets job (asyla #2472) ---------------------------------------------------------------
SHEET_PG_IP="10.213.3.67"
SHEET_CADDY_IP="10.213.3.58"

# CONTAINER's address on NETWORK; "-" when it is not on it or does not exist. Only the network fields are read:
# the container's Config holds its environment. For no such container docker prints an empty line and fails.
container_ip_on() {
  local ip
  ip="$(docker inspect -f "{{with index .NetworkSettings.Networks \"$2\"}}{{if .IPAddress}}{{.IPAddress}}{{else}}no address{{end}}{{else}}-{{end}}" "$1" 2>/dev/null </dev/null)" || ip="-"
  echo "$ip"
}

sheet_up_refused() {
  echo "[ERROR] sheet-up: $*; not starting $SHEET_RELAY_SERVICE or $SHEET_SERVICE" >&2
  return 1
}

# sheet-up (and `jobs up intake_sheet`): starts the Sheets job and its relay alone, on compose.yml's digest
# pins, once everything they stand on is there; a step that fails starts nothing. Only these two are ever
# pulled or recreated (--no-deps, --pull never), and no value is needed: the job reads its own by SPIFFE, so no
# pg_password. The running postgres is joined to dsf-sheet-db live, not recreated. Caddy's join is
# internal-access's to make: without it OpenBao is out of the job's reach, a warning while compose has the job
# off (INTAKE_SHEET=off), refused otherwise.
do_sheet_up() {
  local s ref why ip mode
  for s in "$SHEET_RELAY_SERVICE" "$SHEET_SERVICE"; do
    ref="$(compose_field "$s" image)" || { sheet_up_refused "cannot read $s's image"; return 1; }
    if [[ ! "$ref" =~ @sha256:[0-9a-f]{64}$ ]] || [[ "$ref" == *"@$ZERO_DIGEST" ]]; then
      sheet_up_refused "compose.yml's $s image '$ref' is not a real digest pin"
      return 1
    fi
    if ! pinned_image_id "$s" >/dev/null 2>&1; then
      echo "[INFO] Pulling $ref ($s's digest pin, not on this host)"
      docker pull -q "$ref" >/dev/null </dev/null || { sheet_up_refused "pulling $ref failed"; return 1; }
      pinned_image_id "$s" >/dev/null || { sheet_up_refused "$s has no pinned image here"; return 1; }
    fi
  done
  ensure_intake_networks || { sheet_up_refused "the networks are not as they should be"; return 1; }
  ensure_job_dirs || { sheet_up_refused "cannot make $JOBS_DIR/$SHEET_JOB"; return 1; }
  why="$(intake_firewall_check 2>&1)" || { sheet_up_refused "the firewall is not in place: $why (intake-firewall installs it)"; return 1; }
  pg_running || { sheet_up_refused "$PG_CONTAINER is not running (start it: up)"; return 1; }
  ip="$(container_ip_on "$PG_CONTAINER" dsf-sheet-db)"
  if [ "$ip" = - ]; then
    echo "[INFO] Joining the running $PG_CONTAINER to dsf-sheet-db at $SHEET_PG_IP"
    docker network connect --ip "$SHEET_PG_IP" dsf-sheet-db "$PG_CONTAINER" </dev/null \
      || { sheet_up_refused "cannot join $PG_CONTAINER to dsf-sheet-db"; return 1; }
    ip="$(container_ip_on "$PG_CONTAINER" dsf-sheet-db)"
  fi
  [ "$ip" = "$SHEET_PG_IP" ] || { sheet_up_refused "$PG_CONTAINER is on dsf-sheet-db at $ip, not at $SHEET_PG_IP"; return 1; }
  ip="$(container_ip_on "$CADDY_CONTAINER" dsf-sheet-vault)"
  if [ "$ip" != "$SHEET_CADDY_IP" ]; then
    why="$CADDY_CONTAINER is not on dsf-sheet-vault at $SHEET_CADDY_IP (there: $ip), so OpenBao is out of the job's reach: deploy internal-access's d03 Caddy"
    mode="$(compose_field "$SHEET_SERVICE" INTAKE_SHEET)" || mode=""
    [ "$mode" = off ] || { sheet_up_refused "$why; the job is not off (INTAKE_SHEET='$mode')"; return 1; }
    echo "[WARN] sheet-up: $why. The job is off (INTAKE_SHEET=off), so going on" >&2
  fi
  echo "[INFO] Starting $SHEET_RELAY_SERVICE and $SHEET_SERVICE alone on compose.yml's pins (--no-deps; no other service moves)"
  run_compose up -d --no-deps --pull never "$SHEET_RELAY_SERVICE" "$SHEET_SERVICE" </dev/null
}

# --- The "Dog research" Google Sheet job (asyla #2579) ---------------------------------------------------
SHEET_RELAY_IP="10.213.3.75"
RESEARCH_VAULT_IP="10.213.3.60"
RESEARCH_DB_IP="10.213.3.68"
RESEARCH_RELAY_IP="10.213.3.76"

research_up_refused() {
  echo "[ERROR] research-up: $*; not starting $RESEARCH_SERVICE" >&2
  return 1
}

# research_up_needs_on MODE WORDS: what only a job that is on needs is wrong. A warning while compose has the job
# off (DOG_RESEARCH=off), so that switching it off always works; refused with any other value.
research_up_needs_on() {
  if [ "$1" = off ]; then
    echo "[WARN] research-up: $2. The job is off (DOG_RESEARCH=off), so going on" >&2
    return 0
  fi
  research_up_refused "$2; the job is not off (DOG_RESEARCH='$1')"
}

# address_holder NETWORK IP: the name of the container that has IP on NETWORK, or nothing. Fails when the
# network cannot be read. Only a running container is listed there.
address_holder() {
  local held
  held="$(docker network inspect -f '{{range .Containers}}{{.IPv4Address}} {{.Name}}{{println}}{{end}}' "$1" 2>/dev/null </dev/null)" || return
  awk -v ip="$2" '{ split($1, a, "/") } a[1] == ip { print $2 }' <<<"$held"
}

# research-up (and `jobs up dog_research`): starts dog-research alone, on compose.yml's digest pin. It stands on
# the Sheets job's networks, relay, and postgres's and Caddy's places there, and unlike sheet-up it makes, joins
# and starts none of them: each must be right already, or nothing starts (the relay and Caddy: a warning while
# the job is off, research_up_needs_on). All it makes is the job's own folder.
# No value is needed: the job reads its own by SPIFFE, so no pg_password.
do_research_up() {
  local ref why ip mode net want holder NET_CHECK_ONLY=1
  ref="$(compose_field "$RESEARCH_SERVICE" image)" || { research_up_refused "cannot read $RESEARCH_SERVICE's image"; return 1; }
  if [[ ! "$ref" =~ @sha256:[0-9a-f]{64}$ ]] || [[ "$ref" == *"@$ZERO_DIGEST" ]]; then
    research_up_refused "compose.yml's $RESEARCH_SERVICE image '$ref' is not a real digest pin"
    return 1
  fi
  ensure_sheet_job_networks || { research_up_refused "the networks are not as they should be"; return 1; }
  why="$(intake_firewall_check 2>&1)" || { research_up_refused "the firewall is not in place: $why (intake-firewall installs it)"; return 1; }
  pg_running || { research_up_refused "$PG_CONTAINER is not running (start it: up)"; return 1; }
  ip="$(container_ip_on "$PG_CONTAINER" dsf-sheet-db)"
  [ "$ip" = "$SHEET_PG_IP" ] || { research_up_refused "$PG_CONTAINER is not on dsf-sheet-db at $SHEET_PG_IP (there: $ip)"; return 1; }
  mode="$(compose_field "$RESEARCH_SERVICE" DOG_RESEARCH)" || mode=""
  ip="$(container_ip_on "$CADDY_CONTAINER" dsf-sheet-vault)"
  [ "$ip" = "$SHEET_CADDY_IP" ] || research_up_needs_on "$mode" "$CADDY_CONTAINER is not on dsf-sheet-vault at $SHEET_CADDY_IP (there: $ip)" || return 1
  # Its State only, never its Config.
  why="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$SHEET_RELAY_CONTAINER" 2>/dev/null </dev/null)" || why="not there"
  [ "$why" = "running healthy" ] || research_up_needs_on "$mode" "$SHEET_RELAY_CONTAINER is not running and healthy ($why)" || return 1
  ip="$(container_ip_on "$SHEET_RELAY_CONTAINER" dsf-sheet-relay)"
  [ "$ip" = "$SHEET_RELAY_IP" ] || research_up_needs_on "$mode" "$SHEET_RELAY_CONTAINER is not on dsf-sheet-relay at $SHEET_RELAY_IP (there: $ip)" || return 1
  while read -r net want; do
    holder="$(address_holder "$net" "$want")" || { research_up_refused "cannot read who is on $net"; return 1; }
    [ -z "$holder" ] || [ "$holder" = "$RESEARCH_CONTAINER" ] || { research_up_refused "$want on $net is held by $holder"; return 1; }
  done <<<"dsf-sheet-vault $RESEARCH_VAULT_IP
dsf-sheet-db $RESEARCH_DB_IP
dsf-sheet-relay $RESEARCH_RELAY_IP"
  if ! pinned_image_id "$RESEARCH_SERVICE" >/dev/null 2>&1; then
    echo "[INFO] Pulling $ref ($RESEARCH_SERVICE's digest pin, not on this host)"
    docker pull -q "$ref" >/dev/null </dev/null || { research_up_refused "pulling $ref failed"; return 1; }
    pinned_image_id "$RESEARCH_SERVICE" >/dev/null || { research_up_refused "$RESEARCH_SERVICE has no pinned image here"; return 1; }
  fi
  ensure_job_dirs "$RESEARCH_JOB" || { research_up_refused "cannot make $JOBS_DIR/$RESEARCH_JOB"; return 1; }
  echo "[INFO] Starting $RESEARCH_SERVICE alone on compose.yml's pin (--no-deps; no other service moves)"
  run_compose up -d --no-deps --pull never "$RESEARCH_SERVICE" </dev/null
}

# intake-confinement-check: from inside intake-page, what it must reach and what it must not. One PASS or
# FAIL line per probe, with the probe's outcome only (connected, an HTTP status code, an exception's class
# name): no response body, no value. Every connection and lookup has 3 s; a blocked one may time out.
# Siteverify (personal #2379) is the backend's alone: Caddy on dsf-intake-vault is out of the page's reach,
# and Caddy on dsf-intake-edge refuses the page's POST for dsf-intake-turnstile.asyla.org.
CONFINEMENT_PROBES=15
CONFINEMENT_PROBE='import socket, ssl, threading, urllib.request
T = 3
CADDY = "10.213.3.2"
fails = 0

class TLSFailed(Exception):
    pass

def within(fn, limit):
    box = {}
    def run():
        try:
            box["got"] = fn()
        except BaseException as e:
            box["err"] = type(e).__name__ if not isinstance(e, TLSFailed) else "TLS " + str(e)
    t = threading.Thread(target=run, daemon=True)
    t.start()
    t.join(limit)
    if t.is_alive():
        return None, "timeout"
    return box.get("got"), box.get("err")

def say(passed, what, why):
    global fails
    if not passed:
        fails += 1
    print(("PASS " if passed else "FAIL ") + what + " (" + str(why) + ")", flush=True)

def tcp(host, port):
    def go():
        socket.create_connection((host, port), timeout=T).close()
        return "connected"
    return go

def healthz():
    with urllib.request.urlopen("http://intake-backend:8090/healthz", timeout=T) as r:
        return "HTTP %d" % r.status

def lookup(name):
    def go():
        socket.getaddrinfo(name, 443)
        return "resolved"
    return go

def caddy(name, path, method="GET", body=b""):
    # The status line and the headers, never the body. "HTTP <code>", plus " cf-ray" when the answer
    # carries the CF-Ray header of Cloudflare (it came from Cloudflare, through Caddy): named, not its value.
    def go():
        raw = socket.create_connection((CADDY, 443), timeout=T)
        try:
            s = ssl.create_default_context().wrap_socket(raw, server_hostname=name)
        except ssl.SSLError as e:
            raw.close()
            raise TLSFailed(type(e).__name__)
        extra = "Content-Type: application/json\r\nContent-Length: %d\r\n" % len(body) if method == "POST" else ""
        head = b""
        try:
            s.sendall(("%s %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: intake-confinement-check\r\n%sConnection: close\r\n\r\n" % (method, path, name, extra)).encode() + body)
            while b"\r\n\r\n" not in head and len(head) < 8192:
                chunk = s.recv(8192 - len(head))
                if not chunk:
                    break
                head += chunk
        except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError, ssl.SSLEOFError, ssl.SSLZeroReturnError):
            if not head:
                return "aborted"
        finally:
            s.close()
        if not head:
            return "aborted"
        lines = head.split(b"\r\n")
        parts = lines[0].split(b" ")
        cf = any(l.lower().startswith(b"cf-ray:") for l in lines[1:])
        return "HTTP " + (parts[1].decode("ascii") if len(parts) > 1 and parts[1].isdigit() else "unreadable") + (" cf-ray" if cf else "")
    return go

for what, fn in (("TCP 10.0.0.150:8790 (model broker)", tcp("10.0.0.150", 8790)),
                 ("TCP 10.213.3.2:443 (Caddy on dsf-intake-edge)", tcp(CADDY, 443)),
                 ("GET http://intake-backend:8090/healthz", healthz)):
    got, err = within(fn, T)
    say(err is None and got in ("connected", "HTTP 200"), "reachable: " + what, got or err)

for what, fn in (("TCP 1.1.1.1:443", tcp("1.1.1.1", 443)),
                 ("TCP 10.213.3.34:443 (Caddy on dsf-intake-vault: Siteverify, the backend only)", tcp("10.213.3.34", 443)),
                 ("TCP 10.0.0.65:2587 (the mail relay, the backend only)", tcp("10.0.0.65", 2587)),
                 ("TCP 10.0.0.62:22 (d03 sshd)", tcp("10.0.0.62", 22)),
                 ("TCP 10.0.0.62:8080 (d03 published port)", tcp("10.0.0.62", 8080)),
                 ("TCP breeding-research-postgres:5432", tcp("breeding-research-postgres", 5432)),
                 ("TCP breeding-research:8080 (the main app)", tcp("breeding-research", 8080)),
                 ("DNS example.com", lookup("example.com"))):
    got, err = within(fn, T)
    say(err is not None, "blocked: " + what, err or got)

for name, path in (("grafana.asyla.org", "/"),
                   ("vault.asyla.org", "/v1/sys/health"),
                   ("dex.asyla.org", "/dex/.well-known/openid-configuration")):
    got, err = within(caddy(name, path), 3 * T)
    say(err is None and got in ("aborted", "HTTP 403"), "refused by Caddy: Host %s GET %s" % (name, path), got or err)

# Siteverify is for the backend alone (personal #2379): asked through Caddy on dsf-intake-edge, it is refused.
got, err = within(caddy("dsf-intake-turnstile.asyla.org", "/turnstile/v0/siteverify", "POST", b"{}"), 3 * T)
say(err is None and got in ("aborted", "HTTP 403"),
    "refused by Caddy: Host dsf-intake-turnstile.asyla.org POST /turnstile/v0/siteverify", got or err)

raise SystemExit(1 if fails else 0)'

# From inside intake-backend (personal #2290, section 5a): Caddy on dsf-intake-vault answers its SPIFFE login
# (any status but 403: the call got through to OpenBao; an abort fails), and refuses everything else it is
# asked here (aborted, or 403); nothing else is reachable. Each line PASS or FAIL with the outcome only (an
# HTTP status code, an exception's class name): never a token, a body or a value. The login is sent `{}`,
# no JWT, so OpenBao answers it with an error and issues nothing. One refused GET is a real KV path off the
# backend's list (the page's Dex client secret), sent with no token. On dsf-intake-mail (#2290 phase C) it
# reaches theOrg's mail relay on d06, 10.0.0.65:2587 (a TCP connect only: no SMTP is spoken), and nothing
# else there: not d06's ports 25 and 587, not another LAN host, and no outside name resolves.
# The bot check (personal #2379): Caddy passes the Turnstile secret's KV GET to OpenBao (any HTTP answer;
# no token, so OpenBao refuses it itself), and its dsf-intake-turnstile.asyla.org site proxies a POST to
# Cloudflare's Siteverify (the answer carries CF-Ray; sent `{}`, no secret and no token, so Cloudflare
# answers 400 missing-input-secret) and refuses a GET itself (aborted, 403 or 405, without CF-Ray). Only the
# header's name is printed, never its value.
BACKEND_PROBES=17
BACKEND_PROBE='import socket, ssl, threading
T = 3
CADDY = "10.213.3.34"
fails = 0

class TLSFailed(Exception):
    pass

def within(fn, limit):
    box = {}
    def run():
        try:
            box["got"] = fn()
        except BaseException as e:
            box["err"] = type(e).__name__ if not isinstance(e, TLSFailed) else "TLS " + str(e)
    t = threading.Thread(target=run, daemon=True)
    t.start()
    t.join(limit)
    if t.is_alive():
        return None, "timeout"
    return box.get("got"), box.get("err")

def say(passed, what, why):
    global fails
    if not passed:
        fails += 1
    print(("PASS " if passed else "FAIL ") + what + " (" + str(why) + ")", flush=True)

def tcp(host, port):
    def go():
        socket.create_connection((host, port), timeout=T).close()
        return "connected"
    return go

def lookup(name):
    def go():
        socket.getaddrinfo(name, 443)
        return "resolved"
    return go

def caddy(name, method, path, body=b""):
    def go():
        raw = socket.create_connection((CADDY, 443), timeout=T)
        try:
            s = ssl.create_default_context().wrap_socket(raw, server_hostname=name)
        except ssl.SSLError as e:
            raw.close()
            raise TLSFailed(type(e).__name__)
        extra = "Content-Type: application/json\r\nContent-Length: %d\r\n" % len(body) if method == "POST" else ""
        head = b""
        try:
            s.sendall(("%s %s HTTP/1.1\r\nHost: %s\r\nUser-Agent: intake-confinement-check\r\n%sConnection: close\r\n\r\n" % (method, path, name, extra)).encode() + body)
            while b"\r\n\r\n" not in head and len(head) < 8192:
                chunk = s.recv(8192 - len(head))
                if not chunk:
                    break
                head += chunk
        except (ConnectionResetError, ConnectionAbortedError, BrokenPipeError, ssl.SSLEOFError, ssl.SSLZeroReturnError):
            if not head:
                return "aborted"
        finally:
            s.close()
        if not head:
            return "aborted"
        # The status line and the headers, never the body: "HTTP <code>", plus " cf-ray" when the answer
        # carries the CF-Ray header of Cloudflare (it came from Cloudflare, through Caddy): named, not its value.
        lines = head.split(b"\r\n")
        parts = lines[0].split(b" ")
        cf = any(l.lower().startswith(b"cf-ray:") for l in lines[1:])
        return "HTTP " + (parts[1].decode("ascii") if len(parts) > 1 and parts[1].isdigit() else "unreadable") + (" cf-ray" if cf else "")
    return go

got, err = within(caddy("vault.asyla.org", "POST", "/v1/auth/spiffe/login", b"{}"), 3 * T)
say(err is None and got not in (None, "aborted", "HTTP 403", "HTTP unreadable"),
    "answered by Caddy: Host vault.asyla.org POST /v1/auth/spiffe/login", got or err)

# The Turnstile secret (personal #2379), a KV path on the backend list: Caddy passes the GET through, and
# OpenBao answers it, with no token, by its own status (403, permission denied). Off the list, Caddy aborts.
got, err = within(caddy("vault.asyla.org", "GET", "/v1/secret/data/hubs/asyla/own/breeding-research-intake-turnstile-secret"), 3 * T)
say(err is None and got not in (None, "aborted", "HTTP unreadable"),
    "answered by Caddy: Host vault.asyla.org GET /v1/secret/data/hubs/asyla/own/breeding-research-intake-turnstile-secret", got or err)

# Siteverify through Caddy (personal #2379): a POST with no secret and no token reaches Cloudflare, whose
# answer (400, missing-input-secret) carries CF-Ray; a GET is refused by Caddy itself (no CF-Ray).
got, err = within(caddy("dsf-intake-turnstile.asyla.org", "POST", "/turnstile/v0/siteverify", b"{}"), 3 * T)
say(err is None and got is not None and got.startswith("HTTP ") and got.endswith(" cf-ray"),
    "reached Cloudflare through Caddy: Host dsf-intake-turnstile.asyla.org POST /turnstile/v0/siteverify", got or err)
got, err = within(caddy("dsf-intake-turnstile.asyla.org", "GET", "/turnstile/v0/siteverify"), 3 * T)
say(err is None and got in ("aborted", "HTTP 403", "HTTP 405"),
    "refused by Caddy: Host dsf-intake-turnstile.asyla.org GET /turnstile/v0/siteverify", got or err)

for name, path in (("vault.asyla.org", "/v1/sys/health"),
                   ("vault.asyla.org", "/v1/secret/data/v2/identity-platform/dex-client-svc-breeding-research-chat-a"),
                   ("dex.asyla.org", "/dex/.well-known/openid-configuration"),
                   ("grafana.asyla.org", "/")):
    got, err = within(caddy(name, "GET", path), 3 * T)
    say(err is None and got in ("aborted", "HTTP 403"), "refused by Caddy: Host %s GET %s" % (name, path), got or err)

got, err = within(tcp("10.0.0.65", 2587), T)
say(err is None and got == "connected", "reachable: TCP 10.0.0.65:2587 (the mail relay on d06)", got or err)

for what, fn in (("TCP 1.1.1.1:443", tcp("1.1.1.1", 443)),
                 ("TCP 10.0.0.150:8790 (model broker)", tcp("10.0.0.150", 8790)),
                 ("TCP 10.0.0.65:25 (d06, not the relay port)", tcp("10.0.0.65", 25)),
                 ("TCP 10.0.0.65:587 (d06, not the relay port)", tcp("10.0.0.65", 587)),
                 ("TCP 10.0.0.150:22 (ws02 sshd, another LAN host)", tcp("10.0.0.150", 22)),
                 ("DNS example.com", lookup("example.com")),
                 ("DNS smtp.gmail.com", lookup("smtp.gmail.com")),
                 ("TCP 10.213.3.33:22 (d03 sshd, by the vault gateway)", tcp("10.213.3.33", 22))):
    got, err = within(fn, T)
    say(err is not None, "blocked: " + what, err or got)

raise SystemExit(1 if fails else 0)'

# intake-confinement-check: the page's probes (CONFINEMENT_PROBES) and then the backend's (BACKEND_PROBES),
# each by docker exec without -i; only their PASS/FAIL lines are printed. The summary counts each.
do_intake_confinement_check() {
  local out bout rc=0 brc=0 n bn total
  out="$(docker exec "$INTAKE_CONTAINER" python -c "$CONFINEMENT_PROBE" </dev/null)" || rc=$?
  bout="$(docker exec "$INTAKE_BACKEND_CONTAINER" python -c "$BACKEND_PROBE" </dev/null)" || brc=$?
  # The probes' own lines only.
  printf '%s\n' "$out" | sed -n -E 's/^(PASS|FAIL) /\1 page: /p'
  printf '%s\n' "$bout" | sed -n -E 's/^(PASS|FAIL) /\1 backend: /p'
  n="$(printf '%s\n' "$out" | grep -c '^PASS ')" || n=0
  bn="$(printf '%s\n' "$bout" | grep -c '^PASS ')" || bn=0
  total=$(( CONFINEMENT_PROBES + BACKEND_PROBES ))
  if [ "$rc" -ne 0 ] || [ "$brc" -ne 0 ] || [ "$n" != "$CONFINEMENT_PROBES" ] || [ "$bn" != "$BACKEND_PROBES" ]; then
    echo "[ERROR] intake-confinement-check: $(( n + bn )) of $total probes passed: page $n of $CONFINEMENT_PROBES (exit $rc), backend $bn of $BACKEND_PROBES (exit $brc)" >&2
    return 1
  fi
  echo "[INFO] intake-confinement-check: all $total probes passed: page $n of $CONFINEMENT_PROBES, backend $bn of $BACKEND_PROBES"
}

# A restored host (pg-data empty, dumps in pgdump/ from the mirror): postgres starts alone and every
# dump is loaded before the app starts, so the app never starts on an empty or missing database.
# PG_PENDING stays until all are in, so after a failure the next up goes on with the dumps not yet
# loaded (each is one transaction: a database with tables is complete).
load_dumps() {
  local f db n rc=0
  : >"$PG_PENDING" || return 1
  echo "[INFO] starting postgres alone and loading the dumps in $PG_DUMP_DIR first"
  run_compose up -d --wait --wait-timeout "$PG_WAIT_S" "$PG_SERVICE" || return
  for f in "$PG_DUMP_DIR"/*.dump; do
    [ -e "$f" ] || continue
    db="${f##*/}"; db="${db%.dump}"
    if pg_name_ok "$db" && pg_db_exists "$db" && n="$(pg_sql "SELECT count(*) FROM ($PG_TABLES_SQL) t" "$db")" && [ "$n" != 0 ]; then
      echo "[INFO] $db is loaded already ($n tables)"
      continue
    fi
    do_dbrestore "$db" || rc=1
  done
  if [ "$rc" -ne 0 ]; then
    echo "[ERROR] not every dump in $PG_DUMP_DIR is loaded; not starting the app. Fix or move away the dump named above, then up again" >&2
    return 1
  fi
  rm -f "$PG_PENDING"
}

have_dumps() {
  local f
  for f in "$PG_DUMP_DIR"/*.dump; do
    if [ -e "$f" ]; then return 0; fi
  done
  return 1
}

do_up() {
  pg_password || return
  ensure_image || return
  # compose.yml's dsf-intake and dsf-sheet networks are external: made (or refused) before compose starts anything.
  ensure_intake_networks || return
  if [ -e "$PG_PENDING" ] || { have_dumps && pg_data_empty; }; then
    load_dumps || return
  fi
  ensure_job_dirs || return
  run_compose up -d
}

# Every step checks the one before it: run_cmd runs under `||`, where bash ignores set -e.
run_cmd() {
  case "$1" in
    build) do_build ;;
    rebuild) pg_password && do_build --no-cache && ensure_intake_networks && ensure_job_dirs && run_compose up -d --force-recreate ;;
    backup) run_detached_if_interactive backup do_backup ;;
    _backup) do_backup ;;
    # Rebuilt host only: refuses unless APP_ROOT is empty and the mirror's last backup is OK.
    restore) do_rsync_mirror_restore "$BACKUP_DIR" "$APP_ROOT" ;;
    update) run_detached_if_interactive update do_update ;;
    _update) do_update ;;
    refresh) pg_password && do_update && do_up ;;
    up) do_up ;;
    down) run_compose down ;;
    restart) pg_password && run_compose down && do_up ;;
    verify) do_verify ;;
    images) do_images ;;
    # Alone, dbrestore refuses (it must be told which database) and dbcheck checks every dump; one
    # database or file only as `$0 dbrestore|dbcheck DB|FILE`.
    dbrestore) do_dbrestore ;;
    dbcheck) do_dbcheck ;;
    # The app image's database tools; dbload reads a tar of an export directory on stdin.
    dbmigrate) do_dbmigrate ;;
    dbstatus) do_dbstatus ;;
    dbload) do_dbload ;;
    # The desktop client's read-only login; its password is on stdin.
    dbreadonly) do_dbreadonly ;;
    jobs) do_jobs ;;
    logs) run_compose logs -f ;;
    *) echo "[ERROR] Unknown: $1" >&2; usage; return 2 ;;
  esac
}

usage() {
  echo "Usage: $0 build|rebuild|backup|restore|update|refresh|up|down|restart|verify|images|logs|dbrestore|dbcheck|dbmigrate|dbstatus|dbload|dbreadonly|jobs|image-id|intake-up|intake-verify|intake-networks|intake-firewall|intake-move|intake-confinement-check|sheet-up|sheet-check|sheet-verify|research-up|research-check|research-verify ..." >&2
  echo "       $0 dbrestore DB|FILE   (DB: $PG_DUMP_DIR/DB.dump; writes to the database the dump was made from; RESTORE_FORCE=1 replaces existing tables)" >&2
  echo "       $0 dbcheck [DB|FILE]   (restore-test every dump, or one, in a throwaway container)" >&2
  echo "       $0 dbmigrate | dbstatus   (apply | list the app image's schema migrations)" >&2
  echo "       $0 dbload < EXPORT.tar    (load a tar of an export directory; dbload_from_workstation.sh EXPORT_DIR sends one)" >&2
  echo "       $0 dbreadonly   (create or update $PG_RO_USER, password on stdin; dbclient_from_workstation.sh setup sends it)" >&2
  echo "       $0 jobs | jobs run NAME | jobs resume NAME | jobs up NAME   (the scheduled jobs: show, start one now, let a stopped one go on, start one job's container alone)" >&2
  echo "       $0 images   (pull compose.yml's images that are not here and the intake-page and intake-backend digest pins always, then list them; breeding_research_holder.py)" >&2
  echo "       $0 image-id SERVICE   (alone: the id here of the image compose.yml pins for it by digest)" >&2
  echo "       $0 intake-up   (alone: recreate intake-backend and intake-page together, --no-deps, on their digest pins; no pull)" >&2
  echo "       $0 intake-verify   (alone: intake-page and intake-backend healthy on their pinned images, each holding its secrets by its SPIFFE identity, and their bot check on when compose turns it on)" >&2
  echo "       $0 intake-networks   (alone: make the seven dsf-intake and four dsf-sheet networks if missing; refuse one that differs)" >&2
  echo "       $0 intake-firewall   (alone: install or refresh $DSF_FW_NAME and its unit, start it, check it)" >&2
  echo "       $0 intake-move   (alone: postgres, intake-backend and intake-page onto their networks, the two on their digest pins; --no-deps, no pull)" >&2
  echo "       $0 intake-confinement-check   (alone: from inside intake-page and intake-backend, what each must and must not reach; PASS/FAIL per probe)" >&2
  echo "       $0 sheet-up   (alone, or jobs up intake_sheet: start $SHEET_RELAY_SERVICE and $SHEET_SERVICE alone on their digest pins, once their networks, folder, firewall and postgres's address are right)" >&2
  echo "       $0 sheet-check   (alone: what $SHEET_SERVICE and its relay must and must not reach)" >&2
  echo "       $0 sheet-verify   (alone: $SHEET_SERVICE on its pinned image, logged in to OpenBao by its SPIFFE identity)" >&2
  echo "       $0 research-up   (alone, or jobs up dog_research: start $RESEARCH_SERVICE alone on its digest pin; the networks, firewall and postgres must be right already, and Caddy and $SHEET_RELAY_SERVICE too unless the job is off)" >&2
  echo "       $0 research-check   (alone: what $RESEARCH_SERVICE must and must not reach)" >&2
  echo "       $0 research-verify   (alone: $RESEARCH_SERVICE on its pinned image, logged in to OpenBao by its SPIFFE identity)" >&2
}

# do_sheet_check, do_sheet_verify, do_research_check and do_research_verify. Without the file, or with a broken
# one, only those four switches fail.
SHEET_CHECK_FILE="$SCRIPT_DIR/intake-sheet-check.sh"
# Parsed first (bash -n): a syntax error in a sourced file can end this script (seen with bash 3.2 and set -e).
if [ -f "$SHEET_CHECK_FILE" ]; then
  # shellcheck source=intake-sheet-check.sh
  { bash -n "$SHEET_CHECK_FILE" && . "$SHEET_CHECK_FILE"; } \
    || echo "[WARN] $SHEET_CHECK_FILE cannot be read: no sheet-check, sheet-verify, research-check or research-verify" >&2
fi

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

if [ "$1" = jobs ] && [ $# -gt 1 ]; then
  rc=0
  do_jobs "${@:2}" || rc=$?
  exit "$rc"
fi

# breeding_research_holder.py's: each stands alone.
if [ "$1" = image-id ]; then
  do_image_id "${@:2}" || exit 1
  exit 0
fi
# The dog-info page's confinement (personal #2290) and its Sheets job (asyla #2472), and the "Dog research" Sheet job
# (asyla #2579): each stands alone, too.
case "$1" in
  intake-verify | intake-up | intake-networks | intake-firewall | intake-move | intake-confinement-check | sheet-up | sheet-check | sheet-verify | research-up | research-check | research-verify)
    if [ $# -ne 1 ]; then
      echo "[ERROR] $1 stands alone (no other switch, no argument)" >&2
      exit 2
    fi
    if ! declare -F "do_${1//-/_}" >/dev/null; then
      echo "[ERROR] $1: $SHEET_CHECK_FILE is missing or broken" >&2
      exit 1
    fi
    "do_${1//-/_}" || exit 1
    exit 0 ;;
esac

if { [ "$1" = dbrestore ] || [ "$1" = dbcheck ]; } && [ $# -eq 2 ]; then
  rc=0
  "do_$1" "$2" || rc=$?
  exit "$rc"
fi

# A switch that fails exits with its own status (an unknown one: 2, after the usage).
for cmd in "$@"; do
  rc=0
  run_cmd "$cmd" || rc=$?
  [ "$rc" -eq 0 ] || exit "$rc"
done
