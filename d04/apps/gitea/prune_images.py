#!/usr/bin/env python3
"""Prune old container images in Gitea's registry, for every owner that has some (asyla #2393).

For each image: keep `latest`, every build a host pins and every build under 7 days old (the operator's rule,
asyla #2395), delete every other tag, then
delete the untagged pieces (sha256: versions) that no remaining version references. Nothing else prunes
the registry: Gitea has no cleanup rules since 2026-12-20 (asyla #2395).

  prune_images.py plan  --pins FILE --repo-pins FILE   print what apply would delete; read-only, mints no token
  prune_images.py apply --pins FILE --repo-pins FILE   delete it, oldest build first, for at most
                                                       PRUNE_BUDGET_S seconds (default 40)
  prune_images.py scan  --repo DIR                     print the repo pin list of the git clone DIR

A build is a manifest digest: all tags that hold it are one build, as old as its oldest tag. The build
that `latest` holds always stays, and so does every tag of a kept build. A pinned build stays whatever its
age (asyla #2395). The pins come from two lists that d04's nightly scripts run writes from its clone of the
whole repo; only their lines are read, their age does not matter. --pins is the theOrg pin list
(keep_pins.py list), which also resolves variables; --repo-pins is the repo pin list (scan): every literal
gitea.asyla.org/<owner>/<name>:<tag> or @sha256:<digest>, of any owner, in the *.yml, *.yaml, *.sh, *.conf
and *.env* files of the clone's HEAD commit (tests/, lab/ and docs/ skipped), read from git so that every
host's files count, not only the checked-out ones. A missing or damaged list stops the run before anything
is read or deleted (exit 1); scan refuses to print an empty list (exit 1). A pin the registry no longer has
changes nothing: a [WARN].
Each deletion briefly locks
Gitea's sqlite, so apply starts no deletion once its time budget is used; the next run goes on from
there. An untagged piece goes only when no remaining version references it ('container.manifest.reference')
and it is over a day old: a push uploads its pieces before its tag.

The registry is read with read-only SQL. Only when there is something to delete does apply mint a token
of the site admin (scope write:package); it stays in this process, goes only to Gitea on 127.0.0.1, and
is deleted before the script ends. One apply runs at a time. Exit 0: done, or stopped by the budget; 1:
something failed (the last lines say what). Tests set GITEA_LOCAL_URL and put a stand-in docker on PATH.
The registry SQL and the token handling were first written for keep_pins.py (asyla #2224), which now only
lists the pins.
"""

import argparse
import base64
import collections
import fcntl
import fnmatch
import http.client
import os
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ADMIN = "shepner"            # the site admin whose short-lived token deletes
CONTAINER = "gitea"
GITEA_DB = "/data/gitea/gitea.db"
KEEP_DAYS = 7                # a build younger than this stays (the operator's rule, asyla #2395); Renovate
                             # proposes a build once it is 3 days old
PIECE_AGE_S = 86400          # an untagged piece younger than this stays: its tag may still be on its way
BUDGET_S = 40.0              # no deletion starts after this many seconds; PRUNE_BUDGET_S overrides it
RUN_LABEL = "prune-images-"  # what the temporary tokens' names start with
TOKEN_OLD_S = 600            # no run lasts this long: an older token was left behind
CALL_TIMEOUT_S = 60
SIGNALS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)

OWNER_RE = re.compile(r"[a-z0-9][a-z0-9_.-]*")
NAME_RE = re.compile(r"[a-z0-9]+(?:[._/-]+[a-z0-9]+)*")
TAG_RE = re.compile(r"[a-z0-9_][a-z0-9_.-]{0,127}")     # Gitea's lower_version
DIGEST_RE = re.compile(r"sha256:[0-9a-f]{64}")
LOCAL_URL_RE = re.compile(r"http://127\.0\.0\.1:[0-9]{1,5}")
TOKEN_RE = re.compile(r"[0-9a-f]{40}")

# A pinned reference: owner, name, then a tag, a digest or both. Nothing may follow that would make it a
# longer word (a variable, a longer name), so a half-resolved reference is no pin.
PIN_RE = re.compile(r"(?<![\w.])gitea\.asyla\.org/([a-z0-9][a-z0-9_.-]*)/([a-z0-9]+(?:[._/-]+[a-z0-9]+)*)"
                    r"(?::([A-Za-z0-9_][A-Za-z0-9_.-]{0,127}))?(?:@(sha256:[0-9a-f]{64}))?(?![\w.$@:{/-])")
PINS_HEADER_RE = re.compile(r"# theOrg image pins: commit=[0-9a-f]{40} time=\S+ count=(\d+)(?: problems=\d+)?")
REPO_PINS_HEADER_RE = re.compile(r"# repo image pins: commit=[0-9a-f]{40} time=\S+ count=(\d+)")
SCAN_FILES = ("*.yml", "*.yaml", "*.sh", "*.conf", "*.env*")
SCAN_SKIP = {"tests", "lab", "docs", ".git"}

# All owners' container versions; checked against Gitea 1.27.3 (asyla #2224). ref_type 0 is
# a version, 1 a file. Each + keeps sqlite off the weak name and ref_type indexes.
FROM = """FROM "user" u
JOIN package p          ON p.owner_id = u.id AND p.type = 'container'
JOIN package_version pv ON pv.package_id = p.id AND pv.is_internal = 0"""
TAGS_SQL = f"""SELECT u.lower_name, p.lower_name, pv.lower_version, pv.created_unix, d.value {FROM}
JOIN package_property t ON +t.ref_type = 0 AND t.ref_id = pv.id AND +t.name = 'container.manifest.tagged'
JOIN package_file pf    ON pf.version_id = pv.id AND pf.lower_name = 'manifest.json' AND pf.is_lead = 1
JOIN package_property d ON +d.ref_type = 1 AND d.ref_id = pf.id AND +d.name = 'container.digest'
ORDER BY 1, 2, 3;"""
PIECES_SQL = f"""SELECT u.lower_name, p.lower_name, pv.lower_version, pv.created_unix {FROM}
WHERE pv.lower_version LIKE 'sha256:%' AND NOT EXISTS (SELECT 1 FROM package_property t
  WHERE t.ref_id = pv.id AND +t.ref_type = 0 AND +t.name = 'container.manifest.tagged')
ORDER BY 1, 2, 3;"""
# Gitea sets this property on an index's version, one per manifest it lists; the value is that manifest's
# digest, the name of its version in the same package (ShouldBeSkipped in services/packages/container/cleanup.go).
REFS_SQL = f"""SELECT u.lower_name, p.lower_name, pv.lower_version, lower(r.value) {FROM}
JOIN package_property r ON +r.ref_type = 0 AND r.ref_id = pv.id AND +r.name = 'container.manifest.reference'
ORDER BY 1, 2, 3;"""

Tag = collections.namedtuple("Tag", "owner image tag created digest")
Piece = collections.namedtuple("Piece", "owner image version created")


class PruneError(Exception):
    """A failure with a message for the operator; never holds a secret."""


def info(text):
    print(f"[INFO] {text}", flush=True)


def warn(text):
    print(f"[WARN] {text}", file=sys.stderr, flush=True)


def error(text):
    print(f"[ERROR] {text}", file=sys.stderr, flush=True)


def short(digest):
    return digest.split(":", 1)[1][:12]


def day(unix):
    return time.strftime("%Y-%m-%d", time.gmtime(unix))


def docker(*args):
    """Run docker in its own session, so a signal to our process group does not cut a call short."""
    try:
        return subprocess.run(["docker", *args], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              errors="replace", timeout=CALL_TIMEOUT_S, start_new_session=True)
    except (OSError, subprocess.SubprocessError) as exc:
        raise PruneError(f"docker {args[0]}: {type(exc).__name__}") from None


def sql(query):
    done = docker("exec", "-u", "git", CONTAINER, "sqlite3", "-readonly", "-cmd", ".timeout 5000", GITEA_DB, query)
    if done.returncode:
        raise PruneError(f"Gitea's database could not be read: {done.stderr.strip()[:200] or done.returncode}")
    return done.stdout


def rows(query, *checks):
    """The rows of a query, each column checked against its pattern: owner, image, version, then checks."""
    patterns = (OWNER_RE, NAME_RE) + checks
    out = []
    for line in sql(query).splitlines():
        row = line.split("|")
        if len(row) != len(patterns) or not all(p.fullmatch(value) for p, value in zip(patterns, row)):
            raise PruneError(f"Gitea's database gave a package row this script does not understand: {line[:120]!r}")
        out.append(row)
    return out


def read_registry():
    """(tags, pieces, refs) of every owner's container images. refs: {(owner, image, version, digest)}."""
    number = re.compile(r"\d+")
    tags = [Tag(o, i, t, int(c), d) for o, i, t, c, d in rows(TAGS_SQL, TAG_RE, number, DIGEST_RE)]
    pieces = [Piece(o, i, v, int(c)) for o, i, v, c in rows(PIECES_SQL, DIGEST_RE, number)]
    refs = {tuple(row) for row in rows(REFS_SQL, re.compile(r"sha256:[0-9a-f]{64}|" + TAG_RE.pattern), DIGEST_RE)}
    return tags, pieces, refs


def read_pin_list(path, repo=False):
    """{(owner, image, tag, digest): [where]} of the theOrg pin list, or (repo=True) of the repo pin list that
    scan writes. Raises PruneError if missing or damaged."""
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except (OSError, UnicodeDecodeError) as exc:
        raise PruneError(f"pin list {path}: {getattr(exc, 'strerror', None) or 'not text'}; nothing pruned") from None
    header = (REPO_PINS_HEADER_RE if repo else PINS_HEADER_RE).fullmatch(lines[0])
    if not header or lines[-1] != "" or len(lines) - 2 != int(header.group(1)):
        raise PruneError(f"pin list {path} is damaged (header, count or end); nothing pruned")
    out = collections.defaultdict(list)
    for number, line in enumerate(lines[1:-1], 2):
        ref, _, files = line.partition("\t")
        found = PIN_RE.fullmatch(ref)
        if (not found or not files or not (found.group(3) or found.group(4))
                or not repo and (found.group(1) != "theorg" or not found.group(3))):
            raise PruneError(f"pin list {path} is damaged at line {number}; nothing pruned")
        owner, image, tag, digest = found.groups()
        out[owner, image, tag.lower() if tag else None, digest].append(f"{path} ({files})")
    return out


def git(repo, *args, give=b""):
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")}
    try:
        done = subprocess.run(["git", "-C", repo, *args], env=env, input=give, capture_output=True,
                              timeout=CALL_TIMEOUT_S)
    except (OSError, subprocess.SubprocessError) as exc:
        raise PruneError(f"git {args[0]} in {repo}: {type(exc).__name__}") from None
    if done.returncode:
        why = done.stderr.decode(errors="replace").strip()[:200]
        raise PruneError(f"git {args[0]} in {repo} failed: {why or args[-1]}")
    return done.stdout


def scan_repo(repo):
    """(commit, {(owner, image, tag, digest): [file]}) of every literal pin in the repo files of the HEAD
    commit of the git clone repo. Read from git, so a file that is not checked out counts too."""
    commit = git(repo, "rev-parse", "--verify", "--quiet", "HEAD^{commit}").decode().strip()
    wanted = []
    for entry in git(repo, "ls-tree", "-r", "-z", commit).decode(errors="replace").split("\0"):
        about, _, name = entry.partition("\t")
        parts = name.split("/")
        if (" blob " in about and not SCAN_SKIP & set(parts[:-1])
                and any(fnmatch.fnmatch(parts[-1], pattern) for pattern in SCAN_FILES)):
            wanted.append((name, about.split()[2]))
    data = git(repo, "cat-file", "--batch", give="".join(f"{sha}\n" for _, sha in wanted).encode())
    out, pos = collections.defaultdict(list), 0
    for name, sha in wanted:
        end = data.find(b"\n", pos)
        head = data[pos:end].decode(errors="replace").split() if end >= 0 else []
        if len(head) != 3 or head[:2] != [sha, "blob"] or not head[2].isdigit():
            raise PruneError(f"git cat-file in {repo}: no content for {name}")
        body = data[end + 1:end + 1 + int(head[2])]
        pos = end + 2 + int(head[2])
        for found in PIN_RE.finditer(body.decode(errors="replace")):
            owner, image, tag, digest = found.groups()
            if tag or digest:
                key = (owner, image, tag.lower() if tag else None, digest)
                if name not in out[key]:
                    out[key].append(name)
    return commit, out


def pin_ref(owner, image, tag, digest):
    return f"gitea.asyla.org/{owner}/{image}" + (f":{tag}" if tag else "") + (f"@{digest}" if digest else "")


def cmd_scan(repo):
    commit, pins = scan_repo(repo)
    if not pins:
        error(f"no image is pinned in {repo} at {commit}; refusing to write an empty list")
        return 1
    now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    lines = [f"# repo image pins: commit={commit} time={now} count={len(pins)}"]
    lines += [f"{pin_ref(*key)}\t{','.join(pins[key])}" for key in sorted(pins, key=lambda key: pin_ref(*key))]
    sys.stdout.write("\n".join(lines) + "\n")
    return 0


def read_pins(path, repo_path):
    pins = read_pin_list(path)
    for key, where in read_pin_list(repo_path, repo=True).items():
        pins[key] += where
    return pins


def pinned_builds(pins, tags, pieces):
    """{(owner, image, digest)} that the pins hold: a tag gives its digest, a digest itself. A pin that the
    registry no longer has changes nothing; it gets one [WARN] with its files."""
    by_tag = {(tag.owner, tag.image, tag.tag): tag.digest for tag in tags}
    there = {(tag.owner, tag.image, tag.digest) for tag in tags} | {piece[:3] for piece in pieces}
    out = set()
    for (owner, image, tag, digest), where in sorted(pins.items(), key=lambda each: str(each[0])):
        found = set()
        if tag and (owner, image, tag) in by_tag:
            found.add((owner, image, by_tag[owner, image, tag]))
        if digest and (owner, image, digest) in there:
            found.add((owner, image, digest))
        if not found:
            ref = f"{owner}/{image}" + (f":{tag}" if tag else "") + (f"@{digest}" if digest else "")
            warn(f"pin {ref} is not in the registry, so it keeps nothing (in {', '.join(where)})")
        out |= found
    return out


def doomed_tags(tags, now, pinned=frozenset()):
    """The tags to delete, oldest build first: those of builds made KEEP_DAYS or more before now that neither
    `latest` holds nor a host pins. pinned: {(owner, image, digest)} that stay whatever their age."""
    images = collections.defaultdict(lambda: collections.defaultdict(list))
    for tag in tags:
        images[tag.owner, tag.image][tag.digest].append(tag)
    out = []
    for (owner, image), builds in images.items():
        age = {digest: min(tag.created for tag in held) for digest, held in builds.items()}
        kept = {digest for digest in builds if now - age[digest] < KEEP_DAYS * 86400}
        kept |= {tag.digest for held in builds.values() for tag in held if tag.tag == "latest"}
        kept |= {digest for digest in builds if (owner, image, digest) in pinned}
        out += [(age[digest], digest, tag) for digest in builds if digest not in kept for tag in builds[digest]]
    out.sort(key=lambda each: (each[0], each[2].owner, each[2].image, each[1], each[2].tag))
    return [tag for _, _, tag in out]


def doomed_pieces(pieces, refs, gone, now, pinned=frozenset()):
    """The untagged pieces over a day old that no remaining version references and no host pins, with the
    versions in `gone` ({(owner, image, version)}) taken as deleted. A piece can be the last reference to
    another: so in rounds."""
    gone, out = set(gone), []
    while True:
        held = {(owner, image, digest) for owner, image, version, digest in refs if (owner, image, version) not in gone}
        held |= set(pinned)
        new = [piece for piece in pieces if piece[:3] not in gone and piece[:3] not in held
               and now - piece.created > PIECE_AGE_S]
        if not new:
            return out
        out += new
        gone |= {piece[:3] for piece in new}


def budget():
    text = os.environ.get("PRUNE_BUDGET_S") or str(BUDGET_S)
    try:
        value = float(text)
    except ValueError:
        value = -1.0
    if not 0 <= value <= 3600:
        raise PruneError("PRUNE_BUDGET_S must be a number of seconds from 0 to 3600")
    return value


def only_run():
    """One apply at a time: a lock on this script's folder, which no install replaces. Held until exit."""
    folder = os.path.dirname(os.path.abspath(__file__))
    try:
        held = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise PruneError("another run holds the lock on this folder; this one changed nothing") from None
    except OSError as exc:
        raise PruneError(f"no lock on {folder}: {exc.strerror}") from None


def web_delete(name):
    return f"Delete it on the web: sign in as {ADMIN}, Settings > Applications, token '{name}'"


def old_tokens():
    """A message for each temporary token that an earlier run left behind. Never its value."""
    found = sql(f"select created_unix, name from access_token where name like '{RUN_LABEL}%' "
                f"and created_unix < {int(time.time()) - TOKEN_OLD_S} order by name;")
    out = []
    for created, _, name in (row.partition("|") for row in found.splitlines()):
        name = re.sub(r"[^\w.-]", "?", name)
        out.append(f"Temporary token '{name}' of an earlier run is still there (made {day(int(created))}; it can "
                   f"write every owner's packages). {web_delete(name)}")
    return out


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_args, **_kwargs):
        return None


class Gitea:
    """Deletions over Gitea's local listener. The token is minted at the first request."""

    def __init__(self):
        self.base = os.environ.get("GITEA_LOCAL_URL") or "http://127.0.0.1:3000"
        if not LOCAL_URL_RE.fullmatch(self.base):
            raise PruneError("GITEA_LOCAL_URL must be http://127.0.0.1:<port>")
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
        self.token_name = self._token = ""
        self.holding = False     # a mint is running: a signal waits for it, or the value would be lost
        self.waiting = None
        self.unsure = False      # the minting call was cut short: Gitea may still finish it later

    def on_signal(self, number, _frame):
        for each in SIGNALS:
            signal.signal(each, signal.SIG_IGN)      # nothing may interrupt the token's deletion
        if self.holding:
            self.waiting = number
        else:
            raise SystemExit(128 + number)

    def mint(self):
        self.token_name = f"{RUN_LABEL}{time.strftime('%Y%m%dT%H%M%SZ', time.gmtime())}-{os.getpid()}"
        self.holding = self.unsure = True
        try:
            done = docker("exec", "-u", "git", CONTAINER, "gitea", "admin", "user", "generate-access-token",
                          "-u", ADMIN, "-t", self.token_name, "--scopes", "write:package", "--raw")
            self.unsure = done.returncode < 0
            if done.returncode == 0 and TOKEN_RE.fullmatch(done.stdout.strip()):
                self._token = done.stdout.strip()
        finally:
            self.holding = False
        if self.waiting:
            raise SystemExit(128 + self.waiting)
        if not self._token:
            raise PruneError("Gitea did not give a temporary token; nothing was deleted with it")
        info(f"Temporary token '{self.token_name}' minted (write:package; value not shown)")

    def call(self, method, path, api=False):
        """The HTTP status of one request. Redirects are not followed."""
        if not self._token:
            self.mint()
        if api:                  # the registry takes only Basic; the API takes this form
            auth = f"token {self._token}"
        else:
            auth = "Basic " + base64.b64encode(f"{ADMIN}:{self._token}".encode()).decode()
        request = urllib.request.Request(self.base + path, method=method, headers={"Authorization": auth})
        try:
            with self.opener.open(request, timeout=CALL_TIMEOUT_S) as reply:
                return reply.status
        except urllib.error.HTTPError as exc:
            with exc:
                return exc.code
        except (OSError, http.client.HTTPException) as exc:
            raise PruneError(f"{method} {path}: {type(getattr(exc, 'reason', exc)).__name__}") from None

    def delete_tag(self, tag):
        """By tag only: a registry delete by digest removes every tag that holds that digest."""
        if tag.tag == "latest" or not TAG_RE.fullmatch(tag.tag):
            raise PruneError(f"refusing to delete {tag.owner}/{tag.image}:{tag.tag}")
        status = self.call("DELETE", f"/v2/{tag.owner}/{tag.image}/manifests/{tag.tag}")
        if status != 202:
            raise PruneError(f"{tag.owner}/{tag.image}:{tag.tag}: DELETE manifest gave HTTP {status}")

    def delete_piece(self, piece):
        """Through the package API (DELETE /api/v1/packages/{owner}/container/{name}/{version}, Gitea 1.27.3
        routers/api/v1/api.go L1676-1684), not the registry's DELETE /v2/.../manifests/sha256:...: the API
        removes exactly the one version of that name, while the registry removes every version whose
        manifest has that digest, tags included. The name is one path segment, '/' as %2F (Gitea unescapes
        path params: services/context/base_path.go)."""
        if not DIGEST_RE.fullmatch(piece.version):
            raise PruneError(f"refusing to delete {piece.owner}/{piece.image}@{piece.version}: not a digest")
        path = (f"/api/v1/packages/{piece.owner}/container/{urllib.parse.quote(piece.image, safe='')}/"
                f"{urllib.parse.quote(piece.version, safe='')}")
        status = self.call("DELETE", path, api=True)
        if status != 204:
            raise PruneError(f"{piece.owner}/{piece.image}@{short(piece.version)}: DELETE version gave HTTP {status}")

    def drop_token(self):
        """Delete the token with itself and check that its row is gone. True when none remains."""
        for each in SIGNALS:
            signal.signal(each, signal.SIG_IGN)
        if not self.token_name:
            return True
        status = "its value was never read"
        if self._token:
            try:
                status = f"DELETE /api/v1/token: HTTP {self.call('DELETE', '/api/v1/token', api=True)}"
            except PruneError as exc:
                status = str(exc)
        self._token = ""
        try:
            left = sql("select count(*) from access_token t join \"user\" u on u.id = t.uid "
                       f"where u.lower_name = '{ADMIN}' and t.name = '{self.token_name}';").strip()
        except PruneError:
            left = "unknown"
        name, self.token_name = self.token_name, ""
        if self.unsure:          # whatever the count says now
            status = "the call that makes it was cut short, so it can also appear later"
        elif left == "0":
            info(f"Temporary token '{name}' is gone ({status}; no access_token row of that name)")
            return True
        error(f"Temporary token '{name}' may remain ({status}; rows of that name: {left}). {web_delete(name)}")
        return False


def kept_pins(pins, tags, pieces):
    pinned = pinned_builds(pins, tags, pieces)
    info(f"Keeping latest, every pinned build and every build under {KEEP_DAYS} days old")
    info(f"Pins: {len(pins)} references (the two pin lists), {len(pinned)} builds in the registry; those stay")
    return pinned


def cmd_plan(pins):
    tags, pieces, refs = read_registry()
    pinned = kept_pins(pins, tags, pieces)
    doomed = doomed_tags(tags, time.time(), pinned)
    for tag in doomed:
        print(f"[PLAN] delete {tag.owner}/{tag.image}:{tag.tag} (build {short(tag.digest)}, over {KEEP_DAYS} days "
              "old)", flush=True)
    later = doomed_pieces(pieces, refs, {tag[:3] for tag in doomed}, time.time(), pinned)
    for piece in later:
        print(f"[PLAN] delete {piece.owner}/{piece.image}@{piece.version} (untagged, unreferenced, "
              f"made {day(piece.created)})", flush=True)
    owners = len({tag.owner for tag in tags} | {piece.owner for piece in pieces})
    info(f"Plan: delete {len(doomed)} of {len(tags)} tags and {len(later)} untagged pieces, {owners} owners; "
         "nothing changed")
    return 0


def prune(gitea, seconds, pins):
    """Delete the doomed tags, then the pieces that are left unreferenced, until the budget is used."""
    start = time.monotonic()
    tags, pieces, _ = read_registry()
    pinned = kept_pins(pins, tags, pieces)
    doomed = doomed_tags(tags, time.time(), pinned)
    for number, tag in enumerate(doomed):
        if time.monotonic() - start >= seconds:
            info(f"Time budget ({seconds:g} s) used: {number} tags deleted; {len(doomed) - number} tags and the "
                 "untagged pieces are left for the next run")
            return 0
        gitea.delete_tag(tag)
        info(f"Deleted {tag.owner}/{tag.image}:{tag.tag} (build {short(tag.digest)})")
    _, pieces, refs = read_registry()       # what the deletions left
    later = doomed_pieces(pieces, refs, (), time.time(), pinned)
    for number, piece in enumerate(later):
        if time.monotonic() - start >= seconds:
            info(f"Time budget ({seconds:g} s) used: {len(doomed)} tags and {number} untagged pieces deleted; "
                 f"{len(later) - number} pieces are left for the next run")
            return 0
        gitea.delete_piece(piece)
        info(f"Deleted {piece.owner}/{piece.image}@{short(piece.version)} (untagged, unreferenced)")
    info(f"Done: {len(doomed)} tags and {len(later)} untagged pieces deleted")
    return 0


def cmd_apply(pins):
    seconds = budget()
    only_run()
    left = old_tokens()
    for text in left:
        error(text)
    gitea = Gitea()
    for each in SIGNALS:
        signal.signal(each, gitea.on_signal)
    code, clean = 1, None
    try:
        try:
            code = prune(gitea, seconds, pins)
        except PruneError as exc:
            error(str(exc))
        finally:
            clean = gitea.drop_token()
    finally:
        if clean is None:         # a signal cut the first call short at its start; signals are ignored now
            clean = gitea.drop_token()
    return code if clean and not left else 1


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("command", choices=("plan", "apply", "scan"))
    parser.add_argument("--pins", help="plan, apply: the theOrg pin list (gitea.sh's GITEA_PINS_FILE)")
    parser.add_argument("--repo-pins", help="plan, apply: the repo pin list (gitea.sh's GITEA_REPO_PINS_FILE)")
    parser.add_argument("--repo", help="scan: the git clone whose HEAD commit is scanned")
    args = parser.parse_args(argv)
    if args.command == "scan" and not args.repo:
        parser.error("scan needs --repo DIR")
    if args.command != "scan" and not (args.pins and args.repo_pins):
        parser.error(f"{args.command} needs --pins FILE and --repo-pins FILE")
    try:
        if args.command == "scan":
            return cmd_scan(args.repo)
        pins = read_pins(args.pins, args.repo_pins)
        return cmd_plan(pins) if args.command == "plan" else cmd_apply(pins)
    except PruneError as exc:
        error(str(exc))
        return 1


if __name__ == "__main__":
    sys.exit(main())
