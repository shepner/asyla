#!/bin/bash
# Offline test of d01/apps/homebridge/homebridge.sh `backup` against files only root can read
# (asyla #2236). Touches no host and no NAS: the app directory and the mirror are in a temp dir.
# It needs real file owners, so it runs as root on Linux with bash, rsync, sudo and util-linux, in a
# throwaway container:
#
#   docker run --rm -v "$PWD:/repo:ro" debian:trixie-slim bash -c \
#     'apt-get -qq update && apt-get -qq install -y rsync sudo >/dev/null && bash /repo/scripts/tests/test_homebridge_backup.sh'
#
# Exit 0 when every case passes.
set -uo pipefail

[ "$(uname -s)" = Linux ] && [ "$(id -u)" = 0 ] && [ -f /.dockerenv ] || {
  echo "run this as root in a Linux container (see the header)" >&2; exit 2; }

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
FAILS=0
check() {  # check <what> <command ...>
  local what="$1"; shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; FAILS=$((FAILS + 1)); fi
}

useradd --uid 1003 --create-home --home-dir "$T/home" bkup
APP="$T/home/scripts/d01/apps/homebridge/homebridge.sh"
LIVE="$T/docker/homebridge"
MIRROR="$T/nas/homebridge/mirror"
mkdir -p "$T/home/scripts/docker" "$(dirname "$APP")" "$LIVE"/{persist,accessories,node_modules/x,logs,"odd dir"} "$T/nas"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/docker" "$T/nas" > "$T/home/scripts/docker/common.env"
cp "$REPO/d01/apps/homebridge/homebridge.sh" "$REPO/d01/apps/homebridge/compose.yml" "$(dirname "$APP")/"
echo '{}' > "$LIVE/config.json"
ln -s /nowhere "$LIVE/dangling"
chown -R bkup:bkup "$T/home" "$T/docker" "$T/nas"
chmod 755 "$T"

root_write() {  # root_write <file> <text>: as hap-nodejs does, a 0600 temp file renamed over the target
  (umask 077; printf '%s' "$2" > "$1.tmp") && mv "$1.tmp" "$1"
}
backup() {  # sets RC and OUT
  OUT="$(setpriv --reuid 1003 --regid "$(id -g bkup)" --init-groups env HOME="$T/home" bash "$APP" backup </dev/null 2>&1)"; RC=$?
}
is() { [ "$1" = "$2" ] || { echo "     got '$1', want '$2'"; return 1; }; }
status() { cut -d" " -f1 "$MIRROR/.backup-status"; }

root_write "$LIVE/persist/AccessoryInfo.AA.json" first
root_write "$LIVE/odd dir/with space.json" spaced
mkdir -m 700 "$LIVE/rootdir"; root_write "$LIVE/rootdir/in.json" inner
root_write "$LIVE/node_modules/x/private" skipped

# The control: without sudo rights the files stay unreadable, and that must still be a failed backup.
backup
check "no sudo rights: the backup fails with rsync's 23" is "$RC" 23
check "no sudo rights: the mirror says FAILED" is "$(status)" FAILED
check "no sudo rights: a warning names the cause" grep -q "could not take over" <<<"$OUT"
check "no sudo rights: the readable files are still copied" test -f "$MIRROR/config.json"

echo 'bkup ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/bkup   # as docker on d01
backup
check "root's 0600 files: the backup succeeds" is "$RC" 0
check "root's 0600 files: the mirror says OK" is "$(status)" OK
check "the pairing file is in the mirror" is "$(cat "$MIRROR/persist/AccessoryInfo.AA.json")" first
check "its mode stays 0600, live and in the mirror" is \
  "$(stat -c %a "$LIVE/persist/AccessoryInfo.AA.json" "$MIRROR/persist/AccessoryInfo.AA.json" | tr '\n' ' ')" "600 600 "
check "a name with a space is copied" is "$(cat "$MIRROR/odd dir/with space.json")" spaced
check "a directory only root can read is copied" is "$(cat "$MIRROR/rootdir/in.json")" inner
check "node_modules is left alone" is "$(stat -c %U "$LIVE/node_modules/x/private")" root
check "node_modules is not in the mirror" test ! -e "$MIRROR/node_modules"

root_write "$LIVE/persist/AccessoryInfo.AA.json" second
check "Homebridge's next write is root's again" is "$(stat -c %U "$LIVE/persist/AccessoryInfo.AA.json")" root
backup
check "the next backup succeeds too" is "$RC" 0
check "the next backup has the new content" is "$(cat "$MIRROR/persist/AccessoryInfo.AA.json")" second
backup
check "nothing to take over: the backup succeeds" is "$RC" 0

# A directory swapped for a symlink after find saw the file in it: chown must not follow it out.
mkdir -p "$T/outside" "$T/bin"; root_write "$T/outside/shadow" outside
mkdir "$LIVE/persist/x"; root_write "$LIVE/persist/x/shadow" planted
chown bkup "$LIVE/persist/x"
cat > "$T/bin/sudo" <<SHIM
#!/bin/bash
[ -L "$LIVE/persist/x" ] || { mv "$LIVE/persist/x" "$LIVE/persist/x.moved"; ln -s "$T/outside" "$LIVE/persist/x"; }
exec /usr/bin/sudo "\$@"
SHIM
chmod 755 "$T/bin/sudo"
PATH="$T/bin:$PATH" backup
check "swapped directory: the swap happened" test -L "$LIVE/persist/x"
check "swapped directory: the file outside is still root's" is "$(stat -c %U "$T/outside/shadow")" root

[ "$FAILS" = 0 ] && echo "all passed" || { echo "$FAILS failed"; printf '%s\n' "$OUT" | tail -20; exit 1; }
