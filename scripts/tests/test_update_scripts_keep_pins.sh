#!/bin/bash
# Offline test: the last block of every host's update_scripts.sh (asyla #2224), which writes the list
# of pinned theOrg images from the clone and runs `gitea.sh keep-pins` on Gitea's host.
#
# The block (between its "# >>> gitea keep-pins" and "# <<< gitea keep-pins" lines) runs alone under
# the script's own `set -euo pipefail`, after the script's own credential block, with sudo, timeout,
# install, keep_pins.py and gitea.sh replaced by stand-ins that write down how they were called. No
# host, no network, no git. Run: bash scripts/tests/test_update_scripts_keep_pins.sh
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "$(printf '%s\n' "$OUT" | tail -8)"; fi; }

block() { awk -v n="$2" '$0 ~ "^# >>> " n {p=1} p {print} $0 == "# <<< " n {p=0}' "$REPO/$1/update_scripts.sh"; }

# 1. Every updater that has the credential block has this one, the same text, once, as its last lines.
want="$(block d04 'gitea keep-pins')"
OUT="$want"
check "d04's updater has the block" '[ -n "$want" ]'
hosts=0
for f in $(cd "$REPO" && grep -l '^# >>> credential' */update_scripts.sh); do
  h=${f%%/*}; hosts=$((hosts + 1))
  if [ "$(block "$h" 'gitea keep-pins')" = "$want" ] && [ "$(tail -1 "$REPO/$f")" = "# <<< gitea keep-pins" ]; then
    ok "$f: ends with d04's block"
  else
    bad "$f: does not end with d04's block"
  fi
done
check "that is 10 updaters (d01-d07, ns01, ns02, test01)" '[ "$hosts" -eq 10 ]'
check "the next run keeps the pin list on the host (.gitignore)" \
  'git -C "$REPO" check-ignore -q --no-index d04/apps/gitea/theorg-pins.txt'
check "the .gitignore line covers the pin list only" \
  '[ "$(git -C "$REPO" check-ignore --no-index d04/apps/gitea/{gitea.sh,keep_pins.py,README.md,theorg-pins.txt})" = d04/apps/gitea/theorg-pins.txt ]'

# The stand-ins.
mkdir "$TMP/bin"
cat > "$TMP/bin/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "$1 $2 $3" = "-u docker -H" ] || exit 97
shift 3
RUN_AS=docker exec "$@"
EOF
cat > "$TMP/bin/timeout" <<'EOF'
#!/bin/bash
[ "$1" = -k ] || exit 98
shift 3
exec "$@"
EOF
cat > "$TMP/bin/install" <<'EOF'
#!/bin/bash
echo "install $*" >> "$CALLS"
[ "${INSTALL_RC:-0}" -eq 0 ] || exit "$INSTALL_RC"
cp "${@: -2:1}" "${@: -1}"
EOF
cat > "$TMP/gitea.sh" <<'EOF'
#!/bin/bash
echo "gitea.sh $* as=${RUN_AS:-root} cwd=$PWD stdin=$(wc -c | tr -d ' ')" >> "$CALLS"
env > "$CALLS.keeper-env"
exit "${KEEP_RC:-0}"
EOF
cat > "$TMP/keep_pins.py" <<'EOF'
import os, sys
with open(os.environ["CALLS"], "a") as f:
    f.write("keep_pins.py " + " ".join(sys.argv[1:]) + "\n")
with open(os.environ["CALLS"] + ".list-env", "w") as f:
    f.write("".join(f"{k}={v}\n" for k, v in os.environ.items()))
mode = os.environ.get("LIST", "ok")
if mode in ("ok", "incomplete"):
    print("# theOrg image pins: commit=0123 time=2026-12-13T00:00:00Z count=1")
    print("gitea.asyla.org/theorg/example:deploy-1\td06/apps/example/compose.yml")
elif mode == "partial":
    print("# a list that broke off")
if mode == "noscript":   # python's own exit 2: it cannot open the script
    print("python3: can't open file 'keep_pins.py': [Errno 2] No such file or directory", file=sys.stderr)
    sys.exit(2)
if mode != "ok" and mode != "empty":
    print("d06/apps/example/compose.yml:3: unresolved", file=sys.stderr)
    sys.exit(2 if mode == "incomplete" else 1)
EOF
chmod 755 "$TMP"/bin/* "$TMP/gitea.sh"

# run HOST [VAR=value ...]: the block as HOST runs it; the previous run's list is on the host. RC, OUT,
# CALLS (how the stand-ins were called) and PINS (the list on the host).
n=0
run() {
  local host="$1"; shift
  n=$((n + 1))
  local d="$TMP/run$n"
  export CALLS="$d/calls"
  PINS="$d/home/scripts/d04/apps/gitea/theorg-pins.txt"
  mkdir -p "$d/tmp/repo/d04/apps/gitea" "$d/tmp/repo/$host/apps" "$d/home/scripts/d04/apps/gitea"
  cp "$TMP/keep_pins.py" "$d/tmp/repo/d04/apps/gitea/"
  cp "$TMP/gitea.sh" "$d/home/scripts/d04/apps/gitea/"
  echo "# the last run's list" > "$PINS"
  : > "$CALLS"
  {
    echo 'set -euo pipefail'
    echo 'log_info() { echo "[INFO] $1"; }; log_warn() { echo "[WARN] $1"; }; log_error() { echo "[ERROR] $1" >&2; }'
    printf 'HOSTNAME=%q TARGET_USER=docker TARGET_SCRIPTS=%q TMPDIR_ROOT=%q WORKDIR=%q\n' \
      "$host" "$d/home/scripts" "$d/tmp" "$d/tmp/repo"
    block d04 credential
    echo 'cd "$WORKDIR"; echo "git credential set: ${#ASYLA_HOSTS_GIT_TOKEN} $GIT_CONFIG_COUNT"'
    block d04 'gitea keep-pins'
    echo 'echo "end of the updater"'
  } > "$d/block.sh"
  RC=0
  OUT="$(printf 'username=example_user\npassword=example_value\n' \
    | env PATH="$TMP/bin:$PATH" "$@" bash "$d/block.sh" 2>&1)" || RC=$?
}

ended='[ "$RC" -eq 0 ] && [ "$(tail -1 <<<"$OUT")" = "end of the updater" ]'
no_keeper='! grep -qE "^(sudo|gitea.sh)" "$CALLS"'
old_list='[ "$(cat "$PINS")" = "# the last run'"'"'s list" ]'

# 2. The list is written and the keeper runs.
run d04
check "list ok: exit 0, no warning" "$ended"' && ! grep -q WARN <<<"$OUT"'
check "list ok: the case did start with the git credential set" 'grep -qx "git credential set: 13 2" <<<"$OUT"'
check "list ok: keep_pins.py lists the clone" 'grep -qx "keep_pins.py list --repo $TMP/run$n/tmp/repo" "$CALLS"'
check "list ok: the list is installed for docker, mode 644" \
  'grep -qx "install -o docker -m 644 $TMP/run$n/tmp/theorg-pins.txt $PINS" "$CALLS" && grep -q "example:deploy-1" "$PINS"'
check "list ok: gitea.sh keep-pins runs once, as docker, from /, with nothing on stdin" \
  '[ "$(grep "^gitea.sh" "$CALLS")" = "gitea.sh keep-pins as=docker cwd=/ stdin=0" ]'
check "list ok: the order is list, install, keeper" \
  '[ "$(sed "s/ .*//" "$CALLS" | tr "\n" " ")" = "keep_pins.py install sudo gitea.sh " ]'
check "list ok: the keeper has an environment, without the git credential" \
  'grep -q "^RUN_AS=docker" "$CALLS.keeper-env" && ! grep -qE "example_value|example_user|^ASYLA_HOSTS_GIT|^GIT_CONFIG" "$CALLS.keeper-env"'
check "list ok: keep_pins.py list does not have it either" \
  '[ -s "$CALLS.list-env" ] && ! grep -qE "example_value|example_user|^ASYLA_HOSTS_GIT|^GIT_CONFIG" "$CALLS.list-env"'
check "list ok: the credential is in no output and no command" '! grep -q "example_value" "$CALLS" && ! grep -q "example_value" <<<"$OUT"'

# 3. The list fails (exit 1, also when it printed something), or is empty (exit 0, or python's own
#    exit 2): the updater fails with one [ERROR] line, its last, so that host-maintenance reports it.
#    The last list stays, no keeper.
failed='[ "$RC" -eq 1 ] && [ "$(grep -c "^\[ERROR\]" <<<"$OUT")" -eq 1 ] && tail -1 <<<"$OUT" | grep -q "^\[ERROR\]" && ! grep -q "^\[WARN\]" <<<"$OUT"'
for mode in fail partial empty noscript; do
  run d04 LIST=$mode
  check "list $mode: one error, exit 1" "$failed"' && grep -q "^\[ERROR\] keep_pins.py list failed" <<<"$OUT"'
  check "list $mode: the last list stays and the keeper does not run" "$old_list && $no_keeper"
done
run d04 INSTALL_RC=1
check "the list cannot be installed: one error, exit 1, no keeper" \
  "$failed && $old_list && $no_keeper"' && grep -q "^\[ERROR\] Could not install " <<<"$OUT"'

# 4. The keeper fails (an uncovered pin, the time limit, sudo): the same.
for rc in 1 2 124 137; do
  run d04 KEEP_RC=$rc
  check "keeper exits $rc: one error, exit 1" "$failed"' && grep -qF "[ERROR] gitea.sh keep-pins failed (exit $rc)" <<<"$OUT" && ! grep -q "incomplete" <<<"$OUT"'
done

# 4a. The keeper says with exit 3 that it does not apply (no Gitea here, or another host serves the
#     name): a warning only.
run d04 KEEP_RC=3
check "keeper exits 3: one warning, exit 0" \
  "$ended"' && [ "$(grep -c "^\[WARN\] gitea.sh keep-pins did not run" <<<"$OUT")" -eq 1 ] && ! grep -q "^\[ERROR\]" <<<"$OUT"'

# 4b. The list is incomplete (exit 2, with the pins it found): it is installed and the keeper runs, but
#     the updater fails with one [ERROR] line, its last, that says so, whatever the keeper's exit code.
installed='grep -q "example:deploy-1" "$PINS" && [ "$(sed "s/ .*//" "$CALLS" | tr "\n" " ")" = "keep_pins.py install sudo gitea.sh " ]'
run d04 LIST=incomplete
check "list incomplete: installed, the keeper runs, then one error, exit 1" \
  "$failed && $installed"' && grep -q "^\[ERROR\] The pin list is incomplete: " <<<"$OUT"'
check "list incomplete: the reason is in the output" 'grep -qx "d06/apps/example/compose.yml:3: unresolved" <<<"$OUT"'
check "list incomplete: the README quotes the error" \
  'grep -qF "\"The pin list is incomplete\"" "$REPO/d04/apps/gitea/README.md"'
run d04 LIST=incomplete KEEP_RC=1
check "list incomplete, keeper exits 1: one error that names both, exit 1" \
  "$failed && $installed"' && grep -q "^\[ERROR\] gitea.sh keep-pins failed (exit 1).*the pin list is incomplete" <<<"$OUT"'
run d04 LIST=incomplete KEEP_RC=3
check "list incomplete, keeper exits 3: its warning, then one error, exit 1" \
  "$installed"' && [ "$RC" -eq 1 ] && grep -q "^\[WARN\] gitea.sh keep-pins did not run" <<<"$OUT" &&
   [ "$(grep -c "^\[ERROR\]" <<<"$OUT")" -eq 1 ] && tail -1 <<<"$OUT" | grep -q "^\[ERROR\] The pin list is incomplete: "'
run d04 LIST=incomplete INSTALL_RC=1
check "list incomplete and not installed: one error, exit 1, no keeper" \
  "$failed && $old_list && $no_keeper"' && grep -q "^\[ERROR\] Could not install " <<<"$OUT"'

# 5. A host whose own tree has no keeper does nothing, also as d04's replica (its clone has d04's).
for h in d06 test01; do
  run "$h"
  check "$h, without keep_pins.py in its own tree: nothing runs, nothing is said" \
    "$ended && $old_list"' && [ ! -s "$CALLS" ] && [ "$(wc -l <<<"$OUT")" -eq 2 ]'
done

exit "$fail"
