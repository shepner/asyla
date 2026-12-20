#!/bin/bash
# Update Docker scripts from repository
# One shallow clone (a single pack, about 4 HTTP requests), then mirrors this host's trees into
# ~/scripts/<host>/ and ~/scripts/docker/.
#
# GitLab.com rate limits (Free plan from 2026-10-19, GitLab blog 2026-09-17: a burst of 100
# requests a minute per user, 400 per top-level group): the earlier blob-less clone fetched
# every checked-out file on its own, about 3 requests a file, 256 a run for d01; d01-d03 got
# HTTP 429 on 2026-10-20 and 2026-10-21. The whole tree is about 1 MB, so the clone takes all
# of it and every checkout below is local.
#
# Source: private GitLab asyla/asyla-hosts. The read credential comes on stdin, as the lines
# "username=..." and "password=...": host-maintenance's scripts task hands its GitLab job token
# (user gitlab-ci-token, valid only while that job runs), build_host.py's bootstrap the deploy
# token. Nothing is stored on the host: git gets the credential from a helper that echoes this
# process's environment, so the token is never in argv, a URL, a git config or a file. With no
# credential on stdin (a terminal, /dev/null) it refuses before anything changes.
#
# Mirror rule: a path under ~/scripts/<host>/ or ~/scripts/docker/ is deleted
# unless the repo tracks it or one of the repo's .gitignore files matches it.
# .gitignore is the preserve list: secrets (*.env), runtime files (__pycache__/)
# and app folders that other repos deploy onto this host (d03/apps/.gitignore:
# internal-access/, external-access/ from asyla/projects/*/scripts/deploy-host.sh).
#
# Replica: when <host>/host.toml has [replica] of = "dNN" (test01 or d04 as a d03 replica; d03 is none), the source
# host's tree is checked out, pruned and installed too, as ~/scripts/dNN/, so its app scripts run
# from the same paths as on the source. Only this host's update*.sh are installed in ~.
#
# Build files: setup/ and host.toml are removed from every installed tree after the copy.
#
# Usage: CREDENTIAL | update_scripts.sh [--dry-run]
#   --dry-run  list what would be deleted and what is preserved; change nothing

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1" >&2
}

DRY_RUN=false
for arg in "$@"; do
    case "$arg" in
        --dry-run|-n) DRY_RUN=true ;;
        -h|--help) sed -n '2,22p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) log_error "Unknown argument: $arg"; exit 1 ;;
    esac
done

if [ "$EUID" -ne 0 ]; then
    exec sudo "$0" "$@"
fi

REPO_URL="${ASYLA_HOSTS_REPO_URL:-https://gitlab.com/asyla/asyla-hosts.git}"
HOSTNAME=$(hostname -s)
TARGET_USER="docker"
TARGET_HOME="/home/$TARGET_USER"
TARGET_SCRIPTS="$TARGET_HOME/scripts"
TMPDIR_ROOT=$(mktemp -d)
WORKDIR="$TMPDIR_ROOT/repo"
trap 'cd /; rm -rf "$TMPDIR_ROOT"' EXIT

log_info "Updating scripts from repository..."

# >>> credential (scripts/tests/test_update_scripts_stdin_auth.py runs this block alone)
# The read credential from stdin (header). read -t: an open pipe that never ends cannot hang the run.
ASYLA_HOSTS_GIT_USER="" ASYLA_HOSTS_GIT_TOKEN=""
if [ ! -t 0 ]; then
    while IFS= read -r -t 30 cred_line || [ -n "$cred_line" ]; do
        case "$cred_line" in
            username=*) ASYLA_HOSTS_GIT_USER="${cred_line#username=}" ;;
            password=*) ASYLA_HOSTS_GIT_TOKEN="${cred_line#password=}" ;;
        esac
    done
    unset cred_line
fi
if [ -z "$ASYLA_HOSTS_GIT_USER" ] || [ -z "$ASYLA_HOSTS_GIT_TOKEN" ]; then
    log_error "No GitLab read credential on stdin (username= and password= lines): this host stores none; host-maintenance's scripts task and build_host.py bootstrap hand one over"
    exit 1
fi
export ASYLA_HOSTS_GIT_USER ASYLA_HOSTS_GIT_TOKEN

# Every git call below (only the clone reaches the network) resets inherited
# credential helpers, then answers from the two variables above (single quotes: the helper
# expands them when git calls it, so the value is in no command line).
export GIT_TERMINAL_PROMPT=0 GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0=
export GIT_CONFIG_KEY_1=credential.helper
export GIT_CONFIG_VALUE_1='!f() { test "$1" = get || return 0; echo "username=$ASYLA_HOSTS_GIT_USER"; echo "password=$ASYLA_HOSTS_GIT_TOKEN"; }; f'
# <<< credential

log_info "Cloning repository (shallow, one pack) from $REPO_URL..."
git clone -q --depth 1 --single-branch --branch master --no-tags --no-checkout "$REPO_URL" "$WORKDIR"

cd "$WORKDIR"

# checkout_tree <tree>: check out <tree> from master, or warn if master has no such directory.
# A checkout that fails or comes out incomplete stops the run before anything is pruned: on
# 2026-10-07 a checkout of docker/ broke partway (blobs were then fetched lazily), the old
# `|| log_warn` carried on, prune_tree deleted 45 host files, and cp put back only the 14
# written before the break.
checkout_tree() {
    local tree="$1" want have
    if [ -z "$(git ls-tree -d --name-only master -- "$tree")" ]; then
        log_warn "No $tree directory found in repository"
        return 0
    fi
    if ! git checkout master -- "$tree"; then
        log_error "Checkout of $tree failed; stopping before anything is pruned or installed"
        exit 1
    fi
    want=$(git ls-tree -r --name-only master -- "$tree" | wc -l)
    have=$(git ls-files -- "$tree" | while IFS= read -r f; do [ -e "$f" ] || [ -L "$f" ] && echo "$f"; done | wc -l)
    if [ "$want" -ne "$have" ]; then
        log_error "Checkout of $tree is incomplete ($have of $want files); stopping before anything is pruned or installed"
        exit 1
    fi
}

log_info "Checking out host-specific scripts ($HOSTNAME)..."
checkout_tree "$HOSTNAME"

# The replica source (if any), from the spec just checked out; a bad value stops the run.
REPLICA_OF=""
if [ -f "$HOSTNAME/host.toml" ]; then
    REPLICA_OF=$(python3 -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb")).get("replica", {}).get("of", ""))' "$HOSTNAME/host.toml")
fi
if [ -n "$REPLICA_OF" ]; then
    if ! [[ "$REPLICA_OF" =~ ^(d0[0-9]|ns0[12])$ ]] || [ "$REPLICA_OF" = "$HOSTNAME" ]; then
        log_error "$HOSTNAME/host.toml: [replica] of = '$REPLICA_OF' is not another dNN or ns0N host"
        exit 1
    fi
    log_info "Checking out replica source scripts ($REPLICA_OF)..."
    checkout_tree "$REPLICA_OF"
fi

log_info "Checking out docker scripts..."
checkout_tree docker

# Not optional: the root .gitignore holds the *.env / secret patterns that keep
# host-local secrets from being pruned below.
git checkout master -- .gitignore

# Delete everything under $TARGET_SCRIPTS/<tree> that the repo neither tracks nor ignores.
# Only runs for trees present in the clone, so a missing checkout never empties a host dir.
prune_tree() {
    local tree="$1"
    local host_list="$TMPDIR_ROOT/$tree.host" repo_list="$TMPDIR_ROOT/$tree.repo"
    local untracked="$TMPDIR_ROOT/$tree.untracked" ignored="$TMPDIR_ROOT/$tree.ignored"
    local doomed="$TMPDIR_ROOT/$tree.delete" rc=0 path dir

    [ -d "$WORKDIR/$tree" ] && [ -d "$TARGET_SCRIPTS/$tree" ] || return 0

    (cd "$TARGET_SCRIPTS" && find "$tree" \( -type f -o -type l \) -print0) | sort -z > "$host_list"
    git -C "$WORKDIR" ls-files -z -- "$tree" | sort -z > "$repo_list"
    comm -z -23 "$host_list" "$repo_list" > "$untracked"

    # check-ignore exits 1 when nothing matches; anything above that is a real failure.
    git -C "$WORKDIR" check-ignore --no-index -z --stdin < "$untracked" > "$ignored" || rc=$?
    if [ "$rc" -gt 1 ]; then
        log_error "git check-ignore failed for $tree; not pruning"
        return 1
    fi
    sort -z -o "$ignored" "$ignored"
    comm -z -23 "$untracked" "$ignored" > "$doomed"

    while IFS= read -r -d '' path; do
        if $DRY_RUN; then
            echo "  would delete: $TARGET_SCRIPTS/$path"
        else
            rm -f "$TARGET_SCRIPTS/$path"
            echo "  deleted (not in repo): $TARGET_SCRIPTS/$path"
            # Remove directories this left empty (rmdir refuses non-empty ones).
            dir=$(dirname "$path")
            while [ "$dir" != "$tree" ] && [ "$dir" != "." ] && rmdir "$TARGET_SCRIPTS/$dir" 2>/dev/null; do
                dir=$(dirname "$dir")
            done
        fi
    done < "$doomed"

    local n_preserved n_doomed
    n_preserved=$(tr -cd '\0' < "$ignored" | wc -c)
    n_doomed=$(tr -cd '\0' < "$doomed" | wc -c)
    log_info "$TARGET_SCRIPTS/$tree: $n_doomed path(s) not in repo$($DRY_RUN && echo ' (dry run)')"
    if $DRY_RUN; then
        while IFS= read -r -d '' path; do
            echo "  preserve (gitignored): $TARGET_SCRIPTS/$path"
        done < "$ignored"
    elif [ "$n_preserved" -gt 0 ]; then
        log_info "Preserved $n_preserved gitignored path(s) under $TARGET_SCRIPTS/$tree (--dry-run lists them)"
    fi
}

log_info "Pruning files no longer in the repository..."
mkdir -p "$TARGET_SCRIPTS"
prune_tree "$HOSTNAME"
[ -z "$REPLICA_OF" ] || prune_tree "$REPLICA_OF"
prune_tree docker

if $DRY_RUN; then
    log_info "Dry run: nothing changed."
    exit 0
fi

log_info "Installing scripts to $TARGET_SCRIPTS and $TARGET_HOME..."
if [ -d "$WORKDIR/$HOSTNAME" ]; then
    cp -r "$WORKDIR/$HOSTNAME" "$TARGET_SCRIPTS/"
    # IMPORTANT: use install(1), not cp, because update_scripts.sh is itself
    # one of the files being replaced. cp truncates the destination inode
    # in place, which corrupts the running bash's open file descriptor and
    # produces "syntax error near unexpected token" mid-run. install(1)
    # writes to a tempfile and rename(2)s atomically, leaving our running
    # inode alone (bash keeps reading the original via its open fd).
    for f in update.sh update_scripts.sh update_all.sh; do
        if [ -f "$TARGET_SCRIPTS/$HOSTNAME/$f" ]; then
            install -m 744 -p "$TARGET_SCRIPTS/$HOSTNAME/$f" "$TARGET_HOME/$f"
        fi
    done
fi

if [ -n "$REPLICA_OF" ] && [ -d "$WORKDIR/$REPLICA_OF" ]; then
    cp -r "$WORKDIR/$REPLICA_OF" "$TARGET_SCRIPTS/"
fi

# Install the shared docker/ tree (common.env, common.sh, backup_all.sh, etc.).
if [ -d "$WORKDIR/docker" ]; then
    cp -r "$WORKDIR/docker" "$TARGET_SCRIPTS/"
fi

if getent passwd "$TARGET_USER" >/dev/null 2>&1; then
    chown -R "$TARGET_USER:" "$TARGET_SCRIPTS" "$TARGET_HOME"/update.sh "$TARGET_HOME"/update_scripts.sh "$TARGET_HOME"/update_all.sh 2>/dev/null || true
fi
find "$TARGET_SCRIPTS" -name "*.sh" -exec chmod 744 {} \;
chmod 744 "$TARGET_HOME"/update.sh "$TARGET_HOME"/update_scripts.sh "$TARGET_HOME"/update_all.sh 2>/dev/null || true

# Build files do not stay on this host (asyla hub, the rules gap "build new and cut over"): the
# build sends build/setup/ and host.toml when it needs them (scripts/build_host.py). Remove each
# installed tree's setup/ and host.toml; a replica source's tree carries both in the repo. Also
# docker/setup/, the legacy hosts' copy of the base build scripts (d01 to d03 keep it).
for tree in "$HOSTNAME" $REPLICA_OF; do
    [ -d "$TARGET_SCRIPTS/$tree" ] || continue
    rm -rf -- "${TARGET_SCRIPTS:?}/${tree:?}/setup" "${TARGET_SCRIPTS:?}/${tree:?}/host.toml"
done
rm -rf -- "${TARGET_SCRIPTS:?}/docker/setup"
rm -f -- "${TARGET_HOME:?}/setup_manual.sh"

log_info "Scripts updated successfully (no build files kept: setup/, host.toml and docker/setup/ are the build's)"

# >>> gitea keep-pins (scripts/tests/test_update_scripts_keep_pins.sh runs this block alone)
# asyla #2224: on the host whose own tree has Gitea's keeper (d04), write down every theOrg image
# that this clone's hosts pin (no host keeps the clone) and have `gitea.sh keep-pins` give each a
# `deploy-` tag before Gitea's nightly cleanup. Same code on every host; it does nothing without
# the keeper. The keeper runs as the docker user and never sees the GitLab credential. It may write
# only where gitea.asyla.org is served (gitea.sh checks): its exit 3, no Gitea here or not the one that
# is served, only warns. Any other failure fails the scripts run, whose exit code is all that
# host-maintenance reports; the install above is complete by then. A failed list leaves the last one
# in place and skips the keeper. An incomplete one (list exits 2, its reasons on stderr) is installed
# and the keeper runs for the pins in it; then the run fails. An empty list is a failed one, whatever
# its exit code: python itself exits 2 when it cannot open the script. The time limits stay under the
# 480 s host-maintenance gives this whole script: the list 55 s, keep-pins 260 s, then image pruning's
# scan 20 s and prune-images 130 s, 465 s. A failure's [ERROR] line goes to GITEA_KEEP_ERROR, which is
# told after image pruning (below).
keep_gitea_pins() {
    local app="$HOSTNAME/apps/gitea" pins="$TMPDIR_ROOT/theorg-pins.txt" list_rc=0 rc=0 also=""
    [ -f "$WORKDIR/$app/keep_pins.py" ] || return 0
    unset ASYLA_HOSTS_GIT_USER ASYLA_HOSTS_GIT_TOKEN ${!GIT_CONFIG_@}

    log_info "Keeping the theOrg images that the hosts pin (gitea.sh keep-pins)..."
    timeout -k 10 45 python3 "$WORKDIR/$app/keep_pins.py" list --repo "$WORKDIR" </dev/null >"$pins" || list_rc=$?
    if [ "$list_rc" -eq 2 ]; then also="; the pin list is incomplete too"; fi
    if [ ! -s "$pins" ] || { [ "$list_rc" -ne 0 ] && [ "$list_rc" -ne 2 ]; }; then
        GITEA_KEEP_ERROR="keep_pins.py list failed: the pin list is not updated and keep-pins does not run; the scripts are installed"
        return 1
    fi
    if ! install -o "$TARGET_USER" -m 644 "$pins" "$TARGET_SCRIPTS/$app/theorg-pins.txt"; then
        GITEA_KEEP_ERROR="Could not install $TARGET_SCRIPTS/$app/theorg-pins.txt; keep-pins does not run; the scripts are installed"
        return 1
    fi
    (cd / && sudo -u "$TARGET_USER" -H timeout -k 30 230 "$TARGET_SCRIPTS/$app/gitea.sh" keep-pins </dev/null) || rc=$?
    case "$rc" in
        0) ;;
        3) log_warn "gitea.sh keep-pins did not run: Gitea does not run here, or another host serves it" ;;
        *) GITEA_KEEP_ERROR="gitea.sh keep-pins failed (exit $rc): a pinned theOrg image may have no deploy- tag$also; the scripts are installed; see d04/apps/gitea/README.md, How a pinned image is kept"
           return 1 ;;
    esac
    if [ "$list_rc" -eq 2 ]; then
        GITEA_KEEP_ERROR="The pin list is incomplete: the images that keep_pins.py list could not explain (above) get no deploy- tag; the scripts are installed; see d04/apps/gitea/README.md, How a pinned image is kept"
        return 1
    fi
}
# asyla #2393: then `gitea.sh prune-images`, which keeps latest and every build under 7 days old of every owner's
# images and deletes the rest; GITEA_PRUNE_IMAGES=0 in gitea.sh turns it off. Same host rule and exits as
# keep-pins: 3 only warns, any other failure fails the run. asyla #2395: it keeps every pinned build itself,
# from the installed theOrg pin list, however old, and from the repo pin list, which prune_images.py scan
# writes first from this clone: every owner's literal pins in every host's files, not only the checked-out
# ones. So it runs also when keep-pins failed. A failed or empty scan, or a failed install, leaves the last
# repo list in place and prunes nothing. keep-pins' [ERROR] line is told after it, so that it stays the
# last, which host-maintenance reports.
prune_gitea_images() {
    local app="$HOSTNAME/apps/gitea" pins="$TMPDIR_ROOT/repo-pins.txt" rc=0
    [ -f "$WORKDIR/$app/prune_images.py" ] || return 0
    unset ASYLA_HOSTS_GIT_USER ASYLA_HOSTS_GIT_TOKEN ${!GIT_CONFIG_@}
    log_info "Pruning old container images (gitea.sh prune-images)..."
    if ! timeout -k 5 15 python3 "$WORKDIR/$app/prune_images.py" scan --repo "$WORKDIR" </dev/null >"$pins" || [ ! -s "$pins" ]; then
        log_error "prune_images.py scan failed: the repo pin list is not updated and prune-images does not run; the scripts are installed"
        return 1
    fi
    if ! install -o "$TARGET_USER" -m 644 "$pins" "$TARGET_SCRIPTS/$app/repo-pins.txt"; then
        log_error "Could not install $TARGET_SCRIPTS/$app/repo-pins.txt; prune-images does not run; the scripts are installed"
        return 1
    fi
    (cd / && sudo -u "$TARGET_USER" -H timeout -k 10 120 "$TARGET_SCRIPTS/$app/gitea.sh" prune-images </dev/null) || rc=$?
    case "$rc" in
        0) ;;
        3) log_warn "gitea.sh prune-images did not run: Gitea does not run here, or another host serves it" ;;
        *) log_error "gitea.sh prune-images failed (exit $rc): old images may remain; the scripts are installed; see d04/apps/gitea/README.md, Image pruning"
           return 1 ;;
    esac
}
GITEA_KEEP_ERROR="" gitea_prune_rc=0
keep_gitea_pins || GITEA_KEEP_ERROR="${GITEA_KEEP_ERROR:-gitea keep-pins failed}"
prune_gitea_images || gitea_prune_rc=1
if [ -n "$GITEA_KEEP_ERROR" ]; then log_error "$GITEA_KEEP_ERROR"; exit 1; fi
[ "$gitea_prune_rc" -eq 0 ] || exit 1
# <<< gitea keep-pins
