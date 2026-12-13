#!/usr/bin/env python3
"""Keep the theOrg container images that the hosts pin, without editing Gitea's cleanup rule.

Gitea's cleanup rule for theOrg deletes a tag after 7 days unless the rule's keep pattern matches it.
The pattern keeps every tag that starts with "deploy-"; this script gives each pinned image such a tag
and deletes "deploy-" tags that nothing has pinned for a long time (asyla #2224).

  keep_pins.py list --repo DIR [--ref REF]            print the theOrg images that the repo pins
  keep_pins.py plan   --pins FILE --keep-pattern TEXT  say what apply would do; changes nothing
  keep_pins.py apply  --pins FILE --keep-pattern TEXT  add missing deploy- tags, renew and prune old ones
  keep_pins.py verify --pins FILE --keep-pattern TEXT  warn about pins that no kept tag covers; exit 0

TEXT is the keep pattern of the cleanup rule that Gitea runs. Exit 0: every pin is covered; 1: not, or
something else needs a look (the last lines say what). One apply runs at a time: a second one exits 1.
`list` exits 2 when a line of the repo names a theOrg image that no pin explains: the list then holds every pin
it found and says problems=<n>, and the tags of those pins are added and renewed, but nothing is pruned. It
exits 1 when there is no list at all.

The tag for a pin:
  name:T@sha256:D          deploy-<T>.<first 12 hex of D>, holding D
  name:T                   deploy-<T>, holding T's digest (the pin itself still needs T to be kept)
  name:deploy-X[@sha256:D] deploy-X itself, copied from D or X when missing
  name:latest              none: Gitea always keeps latest
A deploy- tag is never moved to another digest.

Pruning goes by a tag's age, which Gitea counts from the last PUT of the tag. So a pinned deploy- tag is
PUT again, unchanged, once it is over a week old: "older than 30 days" then means "not pinned for about
30 days" (23 to 30). If the keeper did not run for weeks, an image that was pinned all that time looks
old. So no image is pruned in a run that adds or renews one of its tags, which the first run after a new
pin or a gap does; that gives such an image one more night, not 30 days. Not covered: after a gap of over
3 weeks, a pin that goes away with no other pin of the same image in its place, or whose successor has a
deploy- tag younger than a week (made by hand). That image can go at once. Always: the 3 newest stay.

The registry is read with read-only SQL. Only when a tag must be added, renewed or deleted is a token minted
(scope write:package); it stays in this process, goes only to Gitea on 127.0.0.1, and is deleted before
the script ends. Tests set GITEA_LOCAL_URL and put a stand-in docker on PATH.
"""

import argparse
import base64
import collections
import datetime
import fcntl
import hashlib
import http.client
import itertools
import os
import re
import resource
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request

OWNER = "theorg"
PREFIX = f"gitea.asyla.org/{OWNER}/"
ADMIN = "shepner"           # the site admin whose short-lived token adds and deletes tags
CONTAINER = "gitea"
GITEA_DB = "/data/gitea/gitea.db"
KEEP_PREFIX = "deploy-"
STALE_DAYS = 3              # an older pin list never prunes
REFRESH_DAYS = 7            # a pinned deploy- tag older than this is PUT again, which restarts its age
PRUNE_DAYS = 30             # a deploy- tag younger than this stays
PRUNE_KEEP = 3              # so do the newest unpinned digests that deploy- tags hold, for each image
RUN_LABEL = "keep-pins-"   # what the temporary tokens' names start with
TOKEN_OLD_S = 600           # no run lasts this long: an older token was left behind
ACCEPT = ", ".join(("application/vnd.oci.image.index.v1+json", "application/vnd.oci.image.manifest.v1+json",
                    "application/vnd.docker.distribution.manifest.list.v2+json",
                    "application/vnd.docker.distribution.manifest.v2+json"))
MAX_MANIFEST = 10 * 1024 * 1024   # Gitea's own limit
CALL_TIMEOUT_S = 60

NAME = r"[a-z0-9]+(?:[._/-]+[a-z0-9]+)*"
TAG = r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}"
DIGEST = r"sha256:[0-9a-f]{64}"
REF_RE = re.compile(rf"{re.escape(PREFIX)}({NAME})(?::({TAG}))?(?:@({DIGEST}))?")
HEADER_RE = re.compile(r"# theOrg image pins: commit=([0-9a-f]{40}) "
                       r"time=(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ) count=(\d+)(?: problems=(\d+))?")
LOCAL_URL_RE = re.compile(r"http://127\.0\.0\.1:[0-9]{1,5}")
TOKEN_RE = re.compile(r"[0-9a-f]{40}")

# Every tag of theOrg's container images, its age and its manifest's digest. Checked against the registry's
# own answers on Gitea 1.27.3 and 28.4.0 (asyla #2224). ref_type 0 is a version, 1 a file. Each + keeps
# sqlite off the weak name and ref_type indexes, so that it looks properties up by ref_id.
VERSIONS_SQL = f"""SELECT p.lower_name AS image, pv.lower_version AS tag, pv.created_unix AS created_unix, d.value AS digest
FROM "user" u
JOIN package p           ON p.owner_id = u.id AND p.type = 'container'
JOIN package_version pv  ON pv.package_id = p.id AND pv.is_internal = 0
JOIN package_property t  ON +t.ref_type = 0 AND t.ref_id = pv.id AND +t.name = 'container.manifest.tagged'
JOIN package_file pf     ON pf.version_id = pv.id AND pf.lower_name = 'manifest.json' AND pf.is_lead = 1
JOIN package_property d  ON +d.ref_type = 1 AND d.ref_id = pf.id AND +d.name = 'container.digest'
WHERE u.lower_name = '{OWNER}'
ORDER BY image, tag;"""

Pin = collections.namedtuple("Pin", "ref name tag digest files")
Version = collections.namedtuple("Version", "digest created")


class KeepError(Exception):
    """A failure with a message for the operator; never holds a secret."""


def info(text):
    print(f"[INFO] {text}", flush=True)


def warn(text):
    print(f"[WARN] {text}", file=sys.stderr, flush=True)


def error(text):
    print(f"[ERROR] {text}", file=sys.stderr, flush=True)


def short(digest):
    return digest.split(":", 1)[1][:12]


def parse_ref(ref):
    """(name, tag, digest) of a theOrg reference, tag in lower case as Gitea stores it; None if invalid."""
    found = REF_RE.fullmatch(ref)
    if not found:
        return None
    name, tag, digest = found.groups()
    return name, tag.lower() if tag else None, digest


# ---------------------------------------------------------------- list: the pins in the repo

OPEN = "\0"       # stands for a part that could not be resolved
MAX_MEMORY = 1 << 30   # bytes, for list on Linux
MAX_VALUES = 64   # more possible values than this for one reference: unresolved
IMAGE_RE = re.compile(r"""^\s*(?:-\s+)?["']?image["']?\s*:\s+(.+?)\s*$""")
LITERAL_RE = re.compile(r"(?<!http://)(?<!https://)" + re.escape(PREFIX) +r"""[^\s"',}\]]+""", re.I)
LEAD_RE = re.compile(r"\s*(?:(?:if|elif|while|until|then|else|do|!|\{|\()\s+)*"
                     r"(?:(?:export|readonly|local|declare|typeset)(?:\s+-\w+)*\s+)?")
ASSIGN_RE = re.compile(r"""([A-Za-z_]\w*)=(?:"((?:[^"\\]|\\.)*)"|'([^']*)'|([^\s;"'|&()]*))(?=[\s;|&)]|$)\s*;?\s*""")
SKIP_DIRS = {"lab", "test", "tests"}
DOCS = (".md", ".mdc")

# A word of a line in any file: ${...} whole, with one level of ${...} inside. A quote that ends it stays on.
WORD_RE = re.compile(r"""(?:\$\{(?:[^{}]|\{[^{}]*\})*\}|\$\(|\$\w+|[^\s"'`=,;|&()<>$])+["']?""")
DEFAULT_RE = re.compile(r"\$\{\w+:?[-=?+](.*)\}", re.S)
# The text of an expanded word that names a theOrg image: the registry or an unresolved part (OPEN, the {...} or
# %s of another language) before /theorg/, then <image>: or <image>@sha256:. Not a web address, a pattern
# (theorg/.*:.*), a help text (x:<sha>), a mount (x:/path, x:y:ro), nor theorg/... with another word before it.
_PART = r"""(?:\{[^{}\s]*\}|[^\s"'`,;|&()<>\[\]{}:@*+\\^])*+"""
_TAGGED = rf"""(?=[a-z0-9{OPEN}{{%]){_PART}(?::(?=[\w{OPEN}{{"'%]){_PART}(?:@sha256:{_PART})?+|@sha256:{_PART})(?!:)"""
NAMED_RE = re.compile(rf"(?<!http://)(?<!https://)(?:(?<![\w.-])gitea\.asyla\.org|{OPEN}|\}}|%s)/{OWNER}/{_TAGGED}", re.I)
# The same with one unresolved part in the place of registry and owner: the whole word, in a line about images.
BARE_RE = re.compile(rf"""["']?({OPEN}/{_TAGGED})["']?""", re.I)
IMAGES_RE = re.compile(r"docker|podman|skopeo|crane|image|\bimg\b|^from\b", re.I)
# (file, text of the line, why its image needs no pin of its own). Keep this short: pin in a compose file
# or an app script's assignment instead. `list` reads this file too, so leave the registry and owner out of the text.
ALLOWED = (
    ("d05/apps/identity-platform/identity-platform.sh", '/identity-platform-$svc:$IDENTITY_PLATFORM_TAG"',
     "svc is openldap-backup or keycloak-backup; compose.yml pins both at this tag"),
)


def assignments(line):
    """[(name, raw value, literal)] of the assignments that a shell line starts with."""
    out = []
    pos = LEAD_RE.match(line).end()
    while True:
        found = ASSIGN_RE.match(line, pos)
        if not found:
            return out
        name, double, single, bare = found.groups()
        if single is not None:
            out.append((name, single, True))
        else:
            out.append((name, double if double is not None else bare, False))
        pos = found.end()


def yaml_image(line):
    """The value of a compose `image:` line, or None."""
    found = IMAGE_RE.match(line)
    if not found:
        return None
    value = re.sub(r"^&\S+\s+", "", found.group(1))      # an anchor; the alias repeats the same value
    if value.startswith("*"):
        return None
    if value[0] in "\"'":
        return value[1:].split(value[0], 1)[0]
    return re.split(r"\s+#", value, maxsplit=1)[0]


def words(text):
    """The words of a line that may name an image, also those inside a ${VAR:-default}."""
    for word in WORD_RE.findall(text):
        yield word
        for inner in DEFAULT_RE.findall(word):
            yield from words(inner)


def without_comment(line):
    """A line without its trailing ` # ...` comment. A # inside quotes is no comment."""
    quote = ""
    for pos, char in enumerate(line):
        if quote:
            if char == quote and line[pos - 1] != "\\":
                quote = ""
        elif char in "\"'" and line[pos - 1:pos] != "\\":
            quote = char
        elif char == "#" and line[pos - 1:pos].isspace():
            return line[:pos]
    return line


def named(value, images=False):
    """The theOrg images that an expanded word names, each as written there. `images`: its line is about images."""
    bare = images and BARE_RE.fullmatch(value)
    if bare and not bare.group(1).endswith(":"):
        return [bare.group(1)]
    return [found.group() for found in NAMED_RE.finditer(value)]


def unresolved(word):
    """A word with OPEN for each of its variables."""
    size = 0
    while size != len(word):
        size = len(word)
        word = re.sub(r"\$\{[^{}]*\}|\$\w+", OPEN, word)
    return word


def joined(line):
    """A line of a script with a reference that is quoted in parts as one word, and with an unresolved part in the
    place of a command or of a string that a program adds before the owner. (No example: `list` reads this file.)"""
    line = re.sub(r"""(?<=[\w}])["'](?=/)|(?<=:)["'](?=\$)""", "", line)
    return re.sub(rf"""(?:[)`]|[\w\])]\s*\+\s*f?["'])(?=/{OWNER}/)""", OPEN, line, flags=re.I)


def scope_of(name):
    """Whose variables a file sees: (host, app) for an app's file, its own folder's for any other."""
    parts = name.split("/")
    if len(parts) >= 4 and parts[1] == "apps":
        return parts[0], parts[2]
    return "//" + os.path.dirname(name), ""


class Repo:
    """The text files of one commit, without docs, tests and lab/, and the variables that its scripts set."""

    def __init__(self, directory, ref):
        self.directory = directory
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")}
        self.commit = self.git("rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}").strip()
        self.all = self.read()
        self.files = {name: lines for name, lines in self.all.items()      # where pins are captured
                      if name.endswith((".yml", ".yaml", ".sh", ".conf")) and not scope_of(name)[0].startswith("//")}
        self.defs = {}       # scope -> name -> [(raw, literal)]
        for name, lines in self.all.items():
            if name.endswith((".sh", ".conf")):
                scope = self.defs.setdefault(scope_of(name), {})
                for line in lines:
                    for var, raw, literal in assignments(line):
                        scope.setdefault(var, []).append((raw, literal))

    def read(self):
        """{name: lines} of every text file that is not documentation, a test or in a lab/ folder."""
        wanted = []
        for entry in self.git("ls-tree", "-r", "-z", self.commit).split("\0"):
            about, _, name = entry.partition("\t")
            if " blob " in about and not name.endswith(DOCS) and not SKIP_DIRS & set(name.split("/")[:-1]):
                wanted.append((name, about.split()[2]))
        data = self.git("cat-file", "--batch", give="".join(f"{sha}\n" for _, sha in wanted).encode(), raw=True)
        out, pos = {}, 0
        for name, sha in wanted:
            end = data.index(b"\n", pos)
            found, kind, size = data[pos:end].decode().split()
            if (found, kind) != (sha, "blob"):
                raise KeepError(f"git cat-file in {self.directory}: no content for {name}")
            body = data[end + 1:end + 1 + int(size)]
            pos = end + 2 + int(size)
            if b"\0" not in body:
                out[name] = body.decode(errors="replace").splitlines()
        return out

    def git(self, *args, give=b"", raw=False):
        try:
            done = subprocess.run(["git", "-C", self.directory, *args], env=self.env, input=give,
                                  capture_output=True, timeout=CALL_TIMEOUT_S)
        except (OSError, subprocess.SubprocessError) as exc:
            raise KeepError(f"git {args[0]} in {self.directory}: {type(exc).__name__}") from None
        if done.returncode:
            why = done.stderr.decode(errors="replace").strip()[:200]
            raise KeepError(f"git {args[0]} in {self.directory} failed: {why or args[-1]}")
        return done.stdout if raw else done.stdout.decode(errors="replace")

    def lookup(self, var, scope, busy):
        """Every value `var` can have in this app folder, else the one value the host's other folders agree on."""
        def values(where):
            out = set()
            for raw, literal in self.defs.get(where, {}).get(var, []):
                out |= {raw} if literal else self.expand(raw, where, busy | {var})
            return out - {""} or out

        if var in self.defs.get(scope, {}):
            return values(scope)
        others = set()
        for where in self.defs:
            if where[0] == scope[0] and where != scope:
                others |= values(where)
        return others if len(others) == 1 else set()

    def expand(self, text, scope, busy=frozenset()):
        """Every value of `text`. OPEN marks an unresolved part; a variable defined only by itself gives none."""
        pieces = []
        pos = 0
        while pos < len(text):
            char = text[pos]
            if char == "\\" and pos + 1 < len(text):
                pieces.append({text[pos + 1]})
                pos += 2
            elif char == "`" or text.startswith("$(", pos):
                pieces.append({OPEN})
                break
            elif text.startswith("$$", pos):
                pieces.append({"$"})
                pos += 2
            elif char != "$":
                end = min((i for i in (text.find(c, pos + 1) for c in "$`\\") if i >= 0), default=len(text))
                pieces.append({text[pos:end]})
                pos = end
            elif text.startswith("${", pos):
                depth, end = 1, pos + 2
                while end < len(text) and depth:
                    depth += {"{": 1, "}": -1}.get(text[end], 0)
                    end += 1
                pieces.append(self.parameter(text[pos + 2:end - 1], scope, busy) if not depth else {OPEN})
                pos = end
            else:
                name = re.compile(r"[A-Za-z_]\w*").match(text, pos + 1)
                pieces.append(self.parameter(name.group(), scope, busy) if name else {OPEN})
                pos = name.end() if name else pos + 2
        total = 1
        for piece in pieces:
            total *= len(piece)
        if total > MAX_VALUES:
            return {OPEN}
        return {"".join(parts) for parts in itertools.product(*pieces)}

    def parameter(self, inner, scope, busy):
        found = re.fullmatch(r"([A-Za-z_]\w*)(?:(:?[-=?])(.*))?", inner, re.S)
        if not found:
            return {OPEN}
        var, operator, argument = found.groups()
        default = operator is not None and operator[-1] in "-="
        if var in busy:
            return self.expand(argument, scope, busy) if default else set()
        if default and var not in self.defs.get(scope, {}):
            return self.expand(argument, scope, busy)
        return self.lookup(var, scope, busy) or {OPEN}

    def pins(self):
        """({ref: {file}}, ["file:line: problem"])"""
        pins, problems = {}, []

        def take(value, where, what, strict, image=False):
            place = f"{where[0]}:{where[1]}"
            lower = value.lower()
            if OPEN in value:
                head = lower.split(OPEN, 1)[0]
                if head.startswith(PREFIX) or (strict and PREFIX.startswith(head)):
                    problems.append(f"{place}: unresolved variable in {what}")
                return
            if not lower.startswith(PREFIX):
                return
            parsed = parse_ref(value)
            if not parsed and not image and not named(value):
                return                # a pattern or a help text
            if parsed and parsed[1] is None:
                if not strict:
                    return            # a name without a tag: the line that uses it is judged on its own
                if not parsed[2]:
                    value, parsed = f"{value}:latest", (parsed[0], "latest", None)
            if not parsed or parsed[1] is None:
                problems.append(f"{place}: not an image reference with a tag: {what}")
                return
            pins.setdefault(value, set()).add(where[0])

        for name, lines in self.files.items():
            scope = scope_of(name)
            for number, line in enumerate(lines, 1):
                if line.lstrip().startswith("#"):
                    continue
                where = (name, number)
                if name.endswith((".yml", ".yaml")):
                    image = yaml_image(line)
                    found = [image] if image else LITERAL_RE.findall(re.split(r"\s#", line, maxsplit=1)[0])
                    for raw in found:
                        for value in sorted(self.expand(raw, scope) or {OPEN}):
                            take(value, where, raw, True, bool(image))
                else:
                    for var, raw, literal in assignments(line):
                        values = {raw} if literal else self.expand(raw, scope, frozenset({var}))
                        for value in sorted(values):
                            for word in value.split():
                                take(word, where, f"{var}=", False)
        known = {problem.split(": ", 1)[0] for problem in problems}
        problems += [f"{place}: {text}" for place, text in self.missed(pins) if place not in known]
        return pins, sorted(set(problems))

    def missed(self, pins):
        """[("file:line", problem)] for each theOrg image that a line names (NAMED_RE) and `pins` does not hold."""
        out = []
        # Only a line about images, with the owner's name, or with a variable whose value can hold it: to expand
        # every variable of the repo would take minutes.
        raws = [(var, raw) for scope in self.defs.values() for var, values in scope.items() for raw, _ in values]
        carry, size = {var for var, raw in raws if OWNER in raw.lower()}, 0
        while len(carry) > size:
            size = len(carry)
            carry |= {var for var, raw in raws if carry & set(re.findall(r"\$\{?(\w+)", raw))}
        for name, lines in self.all.items():
            for number, line in enumerate(lines, 1):
                if line.lstrip().startswith("#"):
                    continue
                images = bool(IMAGES_RE.search(line))
                if not images and f"{OWNER}/" not in line.lower() and not carry & set(re.findall(r"\$\{?(\w+)", line)):
                    continue
                if any(name == file and text in line for file, text, _ in ALLOWED):
                    continue
                for word in words(joined(without_comment(line))):
                    if not re.search(r"[:@]", word):
                        continue
                    values = self.expand(word, scope_of(name)) - {OPEN} or {unresolved(word)}
                    for ref in (found for value in values for found in named(value, images)):
                        if ref not in pins:
                            shown = ref.replace(OPEN, "?")
                            out.append((f"{name}:{number}", f"names {shown}, which no image: line and no assignment pins"))
        return out


def cmd_list(args):
    repo = Repo(args.repo, args.ref)
    pins, problems = repo.pins()
    for problem in problems:
        error(problem)
    if problems:
        error(f"the pin list is incomplete: {len(problems)} problem(s) above, theOrg images that no pin explains. For "
              "each one: pin the image in a compose image: line or in an assignment of an app script, or reword the "
              "line, or add it to ALLOWED in keep_pins.py (d04/apps/gitea/README.md, How a pinned image is kept)")
    if not pins:
        error(f"no theOrg image is pinned at {repo.commit}; refusing to write an empty list")
        return 1
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"# theOrg image pins: commit={repo.commit} time={now} count={len(pins)}"
          + (f" problems={len(problems)}" if problems else ""))
    for ref in sorted(pins):
        print(f"{ref}\t{','.join(sorted(pins[ref]))}")
    return 2 if problems else 0


# ---------------------------------------------------------------- the pin list

def read_pins(path):
    """(pins, reason it must not prune or ""). Raises KeepError when the list is missing or damaged."""
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except (OSError, UnicodeDecodeError) as exc:
        raise KeepError(f"pin list {path}: {getattr(exc, 'strerror', None) or 'not text'}") from None
    header = HEADER_RE.fullmatch(lines[0])
    if not header or lines[-1] != "":
        raise KeepError(f"pin list {path} is damaged: no valid header, or cut off")
    pins = []
    for number, line in enumerate(lines[1:-1], 2):
        ref, tab, files = line.partition("\t")
        parsed = parse_ref(ref)
        if not parsed or parsed[1] is None or not tab or not files:
            raise KeepError(f"pin list {path} is damaged at line {number}")
        pins.append(Pin(ref, *parsed, files))
    if not pins or len(pins) != int(header.group(3)) or len({pin.ref for pin in pins}) != len(pins):
        raise KeepError(f"pin list {path} is damaged: it holds {len(pins)} pins, its header says {header.group(3)}")
    try:
        written = datetime.datetime.strptime(header.group(2), "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        raise KeepError(f"pin list {path} is damaged: bad time in its header") from None
    age = time.time() - written.replace(tzinfo=datetime.timezone.utc).timestamp()
    why = []
    if int(header.group(4) or 0):
        why.append(f"pin list {path} is incomplete: the repo names theOrg images that it does not hold ({header.group(4)} "
                   "problem(s)). The nightly scripts run's log names each line, as does `keep_pins.py list` (README, "
                   "How a pinned image is kept)")
    if age > STALE_DAYS * 86400:
        why.append(f"pin list {path} is stale: written {header.group(2)}, over {STALE_DAYS} days ago; a nightly scripts "
                   "run should have renewed it")
    elif age < -3600:
        why.append(f"pin list {path} is dated in the future: {header.group(2)}")
    return pins, "; ".join(why)


# ---------------------------------------------------------------- Gitea

def docker(*args, timeout=CALL_TIMEOUT_S):
    """Run docker in its own session, so a signal to our process group does not cut a call short."""
    try:
        return subprocess.run(["docker", *args], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              errors="replace", timeout=timeout, start_new_session=True)
    except (OSError, subprocess.SubprocessError) as exc:
        raise KeepError(f"docker {args[0]}: {type(exc).__name__}") from None


def sql(query):
    done = docker("exec", "-u", "git", CONTAINER, "sqlite3", "-readonly", "-cmd", ".timeout 5000", GITEA_DB, query)
    if done.returncode:
        raise KeepError(f"Gitea's database could not be read: {done.stderr.strip()[:200] or done.returncode}")
    return done.stdout


def read_registry():
    """{image: {tag: Version}} of theOrg's container images."""
    images = {}
    for line in sql(VERSIONS_SQL).splitlines():
        fields = line.split("|")
        if len(fields) != 4 or not fields[2].isdigit() or not re.fullmatch(DIGEST, fields[3]):
            raise KeepError("Gitea's database gave a package row this script does not understand")
        tags = images.setdefault(fields[0], {})
        if fields[1] in tags:
            raise KeepError(f"Gitea's database gave two manifests for {fields[0]}:{fields[1]}")
        tags[fields[1]] = Version(fields[3], int(fields[2]))
    return images


def web_delete(name):
    return f"Delete it on the web: sign in as {ADMIN}, Settings > Applications, token '{name}'"


def old_tokens():
    """A message for each temporary token that an earlier run left behind. Never its value."""
    rows = sql(f"select created_unix, name from access_token where name like '{RUN_LABEL}%' "
               f"and created_unix < {int(time.time()) - TOKEN_OLD_S} order by name;")
    out = []
    for created, _, name in (row.partition("|") for row in rows.splitlines()):
        made = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(created)))
        name = re.sub(r"[^\w.-]", "?", name)
        out.append(f"Temporary token '{name}' of an earlier run is still there (made {made}; it can write theOrg's "
                   f"packages). {web_delete(name)}")
    return out


def only_run(pins_file):
    """Let one apply run at a time: a lock on the pin list's folder, which no install replaces. Held until exit."""
    folder = os.path.dirname(os.path.abspath(pins_file))
    try:
        held = os.open(folder, os.O_RDONLY | os.O_DIRECTORY)
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        raise KeepError("another keep-pins run is going on; this one changed nothing. Run it again when "
                        "that one has ended") from None
    except OSError as exc:
        raise KeepError(f"no lock on {folder}: {exc.strerror}") from None


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_args, **_kwargs):
        return None


class Gitea:
    """Tag changes over Gitea's local listener. The token is minted at the first request."""

    def __init__(self):
        self.base = os.environ.get("GITEA_LOCAL_URL") or "http://127.0.0.1:3000"
        if not LOCAL_URL_RE.fullmatch(self.base):
            raise KeepError("GITEA_LOCAL_URL must be http://127.0.0.1:<port>")
        self.opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
        self.token_name = ""
        self._token = ""
        self.holding = False     # a mint is running: a signal waits for it, or the value would be lost
        self.waiting = None
        self.unsure = False      # the minting call was cut short: Gitea may still finish it later

    def on_signal(self, number, _frame):
        for each in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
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
            value = done.stdout.strip()
            if done.returncode == 0 and TOKEN_RE.fullmatch(value):
                self._token = value
        finally:
            self.holding = False
        if self.waiting:
            raise SystemExit(128 + self.waiting)
        if not self._token:
            raise KeepError("Gitea did not give a temporary token; no tag was changed with it")
        info(f"Temporary token '{self.token_name}' minted (write:package; value not shown)")

    def call(self, method, path, body=None, headers=None, api=False):
        """(status, headers, body) of one request. Redirects are not followed and are returned as they are."""
        if not self._token:
            self.mint()
        if api:                  # the registry takes only Basic; the API deletes a token only in this form
            auth = f"token {self._token}"
        else:
            auth = "Basic " + base64.b64encode(f"{ADMIN}:{self._token}".encode()).decode()
        request = urllib.request.Request(self.base + path, data=body, method=method,
                                         headers={**(headers or {}), "Authorization": auth})
        try:
            with self.opener.open(request, timeout=CALL_TIMEOUT_S) as reply:
                return reply.status, reply.headers, reply.read(MAX_MANIFEST + 1)
        except urllib.error.HTTPError as exc:
            with exc:
                return exc.code, exc.headers, b""
        except (OSError, http.client.HTTPException) as exc:
            raise KeepError(f"{method} {path}: {type(getattr(exc, 'reason', exc)).__name__}") from None

    def held(self, image, tag):
        """The digest that the tag holds now, "" when there is no such tag."""
        status, headers, _ = self.call("HEAD", f"/v2/{OWNER}/{image}/manifests/{tag}", headers={"Accept": ACCEPT})
        if status not in (200, 404):
            raise KeepError(f"{image}:{tag}: HEAD manifest gave HTTP {status}")
        return headers.get("Docker-Content-Digest") or "an unknown digest" if status == 200 else ""

    def copy(self, image, digest, tag):
        """PUT the manifest `digest` of `image` as `tag`: a new tag, or the same tag again with a new age."""
        if not tag.startswith(KEEP_PREFIX):
            raise KeepError(f"refusing to write {image}:{tag}: not a {KEEP_PREFIX} tag")
        path = f"/v2/{OWNER}/{image}/manifests/"
        before = self.held(image, tag)
        if before not in ("", digest):
            raise KeepError(f"{image}:{tag} now holds {before}, not {digest}; a deploy- tag is never moved")
        status, headers, body = self.call("GET", path + digest, headers={"Accept": ACCEPT})
        if status != 200:
            raise KeepError(f"{image}@{short(digest)}: GET manifest gave HTTP {status}")
        if "sha256:" + hashlib.sha256(body).hexdigest() != digest:
            raise KeepError(f"{image}@{short(digest)}: the manifest that Gitea served has another digest; not tagged")
        kind = headers.get("Content-Type") or ""
        if not kind.startswith("application/vnd."):
            raise KeepError(f"{image}@{short(digest)}: the manifest has no media type; not tagged")
        status, headers, _ = self.call("PUT", path + tag, body=body, headers={"Content-Type": kind})
        if status != 201:
            raise KeepError(f"{image}:{tag}: PUT manifest gave HTTP {status}")
        if headers.get("Docker-Content-Digest") != digest:
            raise KeepError(f"{image}:{tag}: Gitea stored another digest than {digest}")
        after = self.held(image, tag)
        if after != digest:
            raise KeepError(f"{image}:{tag} holds {after or 'nothing'} after its PUT, not {digest}")

    def delete(self, image, tag):
        """Delete one tag. By tag only: a delete by digest removes every tag that holds it."""
        if not (tag.startswith(KEEP_PREFIX) and re.fullmatch(TAG, tag)):
            raise KeepError(f"refusing to delete {image}:{tag}: not a {KEEP_PREFIX} tag")
        status, _, _ = self.call("DELETE", f"/v2/{OWNER}/{image}/manifests/{tag}")
        if status != 202:
            raise KeepError(f"{image}:{tag}: DELETE manifest gave HTTP {status}")

    def drop_token(self):
        """Delete the token with itself and check that its row is gone. True when none remains."""
        for each in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(each, signal.SIG_IGN)
        if not self.token_name:
            return True
        status = "its value was never read"
        if self._token:
            try:
                status = f"DELETE /api/v1/token: HTTP {self.call('DELETE', '/api/v1/token', api=True)[0]}"
            except KeepError as exc:
                status = str(exc)
        self._token = ""
        try:
            left = sql("select count(*) from access_token t join \"user\" u on u.id = t.uid "
                       f"where u.lower_name = '{ADMIN}' and t.name = '{self.token_name}';").strip()
        except KeepError:
            left = "unknown"
        name, self.token_name = self.token_name, ""
        if self.unsure:          # whatever the count says now
            status = "the call that makes it was cut short, so it can also appear later"
        elif left == "0":
            info(f"Temporary token '{name}' is gone ({status}; no access_token row of that name)")
            return True
        error(f"Temporary token '{name}' may remain ({status}; rows of that name: {left}). {web_delete(name)}")
        return False


# ---------------------------------------------------------------- what to change

def keep_test(pattern):
    """A function: does Gitea's cleanup keep this tag? As Gitea compiles it (package_cleanup_rule.go)."""
    try:
        matcher = re.compile(rf"\A{pattern}\Z", re.I) if pattern else None
    except re.error as exc:
        raise KeepError(f"the keep pattern is not a valid expression: {exc}") from None
    return lambda tag: tag == "latest" or bool(matcher and matcher.match(tag))


def uncovered(pins, images, kept):
    """[(pin, why)] for each pin that Gitea's cleanup can delete or has deleted."""
    out = []
    for pin in pins:
        tags = images.get(pin.name, {})
        if pin.digest:
            holders = [tag for tag, version in tags.items() if version.digest == pin.digest]
            if not holders:
                out.append((pin, "the registry does not have this digest"))
            elif not any(kept(tag) for tag in holders):
                out.append((pin, "no tag that holds this digest is kept by the cleanup rule"))
        elif pin.tag not in tags:
            out.append((pin, "the registry does not have this tag"))
        elif not kept(pin.tag):
            out.append((pin, "the cleanup rule does not keep this tag, and the pin has no digest"))
    return out


Plan = collections.namedtuple("Plan", "wanted add refresh errors moved")


def make_plan(pins, images):
    """The deploy- tag that each pin needs: wanted {(image, tag): digest}, add (the missing ones), refresh (the
    right ones that are over a week old), errors, moved."""
    old = time.time() - REFRESH_DAYS * 86400
    plan = Plan({}, [], [], [], [])
    clash = set()
    for pin in pins:
        tags = images.get(pin.name, {})
        source = None
        if pin.tag.startswith(KEEP_PREFIX):
            tag = pin.tag
            digest = pin.digest
            if not digest:
                source = tag if tag in tags else tag[len(KEEP_PREFIX):]
        elif pin.digest:
            tag, digest = f"{KEEP_PREFIX}{pin.tag}.{short(pin.digest)}", pin.digest
        elif pin.tag == "latest":
            continue
        else:
            tag, digest, source = KEEP_PREFIX + pin.tag, None, pin.tag
        if not digest:
            if source not in tags:
                plan.errors.append(f"{pin.ref}: the registry has no tag {source!r} to copy")
                continue
            digest = tags[source].digest
        if len(tag) > 128:
            plan.errors.append(f"{pin.ref}: the tag {tag} would be too long")
            continue
        key = (pin.name, tag)
        if plan.wanted.setdefault(key, digest) != digest:
            clash.add(key)
            plan.errors.append(f"{pin.ref}: another pin wants {tag} to hold another digest")
        elif tag in tags and tags[tag].digest != digest:
            text = f"{pin.ref}: {tag} holds {short(tags[tag].digest)}, not {short(digest)}; a deploy- tag is never moved"
            if pin.digest:
                plan.errors.append(text)
            else:
                plan.moved.append(text)
        elif not any(version.digest == digest for version in tags.values()):
            plan.errors.append(f"{pin.ref}: the registry has no image with this digest to copy")
        elif tag not in tags and (*key, digest) not in plan.add:
            plan.add.append((*key, digest))
        elif tag in tags and tags[tag].created < old and (*key, digest) not in plan.refresh:
            plan.refresh.append((*key, digest))
    for items in (plan.add, plan.refresh):
        items[:] = [item for item in items if item[:2] not in clash]
    return plan


def prunable(pins, wanted, images, now, touched=()):
    """[(image, tag)] of the deploy- tags that no pin uses. Judged by digest, as old as its newest deploy- tag: it
    is old enough, and not among the newest of its image. None of an image in `touched` (the docstring above)."""
    used = {pin.name: set() for pin in pins}
    for pin in pins:
        tags = images.get(pin.name, {})
        used[pin.name].add(pin.digest or (tags[pin.tag].digest if pin.tag in tags else ""))
    out = []
    for image, tags in sorted(images.items()):
        free = {}
        for tag, version in tags.items():
            if (tag.startswith(KEEP_PREFIX) and (image, tag) not in wanted and image not in touched
                    and version.digest not in used.get(image, ())):
                free.setdefault(version.digest, []).append((version.created, tag))
        for held in sorted(free.values(), key=max, reverse=True)[PRUNE_KEEP:]:
            if now - max(held)[0] > PRUNE_DAYS * 86400:
                out += [(image, tag) for _, tag in sorted(held)]
    return out


def unconfirmed(plan, images):
    return [f"{image}:{tag}" for (image, tag), digest in plan.wanted.items()
            if tag not in images.get(image, {}) or images[image][tag].digest != digest]


def finish(pins, images, kept, errors):
    """Print the result; 0 when every pin is covered and nothing failed."""
    missing = uncovered(pins, images, kept)
    for pin, why in missing:
        error(f"{pin.ref} is not covered: {why} ({pin.files})")
    if missing or errors:
        error(f"{len(pins) - len(missing)} of {len(pins)} pins covered; {errors} other error(s)")
        return 1
    info(f"All {len(pins)} pins are covered by a tag that the cleanup rule keeps")
    return 0


def cmd_plan(args):
    kept = keep_test(args.keep_pattern)
    pins, no_prune = read_pins(args.pins)
    images = read_registry()
    plan = make_plan(pins, images)
    now = int(time.time())
    for text in plan.errors:
        error(text)
    for text in plan.moved:
        warn(text)
    for image, tag, digest in plan.add:
        print(f"[PLAN] add {image}:{tag} -> {digest}")
        images[image][tag] = Version(digest, now)
    for image, tag, _ in plan.refresh:
        print(f"[PLAN] renew {image}:{tag} (over {REFRESH_DAYS} days old; its age restarts)")
    why = no_prune or ("a pin has no confirmed deploy- tag" if unconfirmed(plan, images) or plan.errors else "")
    doomed = [] if why else prunable(pins, plan.wanted, images, now, {item[0] for item in plan.add + plan.refresh})
    if why:
        warn(f"nothing would be pruned: {why}")
    for image, tag in doomed:
        print(f"[PLAN] delete {image}:{tag}")
    if not plan.add and not plan.refresh and not doomed:
        print("[PLAN] no change")
    return finish(pins, images, kept, len(plan.errors))


def change(gitea, pins, no_prune, kept):
    images = read_registry()
    plan = make_plan(pins, images)
    errors = len(plan.errors)
    for text in plan.errors:
        error(text)
    for text in plan.moved:
        warn(text)
    changes = plan.add + plan.refresh
    for image, tag, digest in changes:
        try:
            gitea.copy(image, digest, tag)
            info(f"{'Renewed' if tag in images[image] else 'Added'} {image}:{tag} -> {digest}")
        except KeepError as exc:
            errors += 1
            error(str(exc))
            if not gitea.token_name or not gitea._token:
                raise
    if changes:
        before, images = images, read_registry()
        for image, tag, _ in plan.refresh:
            if not errors and tag in images.get(image, {}) and images[image][tag].created <= before[image][tag].created:
                errors += 1
                error(f"{image}:{tag} was PUT again, but its age did not restart")
    open_tags = unconfirmed(plan, images)
    why = no_prune or ("a pin has no confirmed deploy- tag" if errors or open_tags else "")
    doomed = [] if why else prunable(pins, plan.wanted, images, time.time(), {item[0] for item in changes})
    if why:
        warn(f"nothing is pruned: {why}")
    for image, tag in doomed:
        try:
            gitea.delete(image, tag)
            info(f"Deleted {image}:{tag} (no pin, over {PRUNE_DAYS} days old)")
        except KeepError as exc:
            errors += 1
            error(str(exc))
            break
    if doomed:
        images = read_registry()
        for image, tag in doomed:
            if not errors and tag in images.get(image, {}):
                errors += 1
                error(f"{image}:{tag} is still there after its deletion")
        for name in unconfirmed(plan, images):
            errors += 1
            error(f"{name} is gone or changed after the prune")
    if not changes and not doomed:
        info("No change needed")
    return finish(pins, images, kept, errors)


def cmd_apply(args):
    kept = keep_test(args.keep_pattern)
    only_run(args.pins)
    pins, no_prune = read_pins(args.pins)
    left = old_tokens()
    for text in left:
        error(text)
    gitea = Gitea()
    for each in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(each, gitea.on_signal)
    code = 1
    clean = None
    try:
        try:
            code = change(gitea, pins, no_prune, kept)
        except KeepError as exc:
            error(str(exc))
        finally:
            clean = gitea.drop_token()
    finally:
        if clean is None:         # a signal cut the first call short at its start; signals are ignored now
            clean = gitea.drop_token()
    return code if clean and not left else 1


def cmd_verify(args):
    try:
        for text in old_tokens():
            warn(text)
    except KeepError as exc:
        warn(f"temporary tokens not checked: {exc}")
    try:
        kept = keep_test(args.keep_pattern)
        pins, no_prune = read_pins(args.pins)
        if no_prune:
            warn(no_prune)
        missing = uncovered(pins, read_registry(), kept)
    except KeepError as exc:
        warn(f"theOrg image pins not checked: {exc}")
        return 0
    for pin, why in missing:
        warn(f"theOrg image {pin.ref} is not covered: {why} ({pin.files}). Run: gitea.sh keep-pins")
    if not missing:
        info(f"All {len(pins)} pinned theOrg images have a tag that the cleanup rule keeps")
    return 0


def limit_memory():
    """At most 1 GB on Linux: an error here must end this run, not take the memory of Gitea beside it."""
    if sys.platform == "linux":
        resource.setrlimit(resource.RLIMIT_AS, (MAX_MEMORY, resource.getrlimit(resource.RLIMIT_AS)[1]))


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    commands = parser.add_subparsers(dest="command", required=True)
    lister = commands.add_parser("list", help="print the theOrg images that a repo's hosts pin")
    lister.add_argument("--repo", required=True, metavar="DIR")
    lister.add_argument("--ref", default="HEAD")
    lister.set_defaults(run=cmd_list)
    for name, run, text in (("plan", cmd_plan, "say what apply would do"),
                            ("apply", cmd_apply, "add missing deploy- tags and prune old ones"),
                            ("verify", cmd_verify, "warn about pins that no kept tag covers")):
        command = commands.add_parser(name, help=text)
        command.add_argument("--pins", required=True, metavar="FILE")
        command.add_argument("--keep-pattern", required=True, metavar="TEXT")
        command.set_defaults(run=run)
    args = parser.parse_args(argv)
    if args.run is cmd_list:   # only list: the docker client that the others start reserves more than this
        limit_memory()
    try:
        return args.run(args)
    except KeepError as exc:
        error(str(exc))
        return 1


if __name__ == "__main__":
    sys.exit(main())
