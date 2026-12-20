#!/usr/bin/env python3
"""List the theOrg container images that the hosts pin, with their variables resolved.

  keep_pins.py list --repo DIR [--ref REF]   print the theOrg images that the repo pins

d04's update_scripts.sh writes the list to theorg-pins.txt each night, and `gitea.sh prune-images`
(prune_images.py) keeps every build in it (README, "Image pruning"; asyla #2224, #2395). The list is a
header line, then one "ref<TAB>files" line per pin. Exit 2 when a line of the repo names a theOrg image
that no pin explains: the list then holds every pin it found and says problems=<n>. Exit 1 when there is
no list at all.
"""

import argparse
import datetime
import itertools
import os
import re
import resource
import subprocess
import sys

OWNER = "theorg"
PREFIX = f"gitea.asyla.org/{OWNER}/"
CALL_TIMEOUT_S = 60

NAME = r"[a-z0-9]+(?:[._/-]+[a-z0-9]+)*"
TAG = r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}"
DIGEST = r"sha256:[0-9a-f]{64}"
REF_RE = re.compile(rf"{re.escape(PREFIX)}({NAME})(?::({TAG}))?(?:@({DIGEST}))?")


class KeepError(Exception):
    """A failure with a message for the operator; never holds a secret."""


def error(text):
    print(f"[ERROR] {text}", file=sys.stderr, flush=True)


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
    args = parser.parse_args(argv)
    limit_memory()
    try:
        return args.run(args)
    except KeepError as exc:
        error(str(exc))
        return 1


if __name__ == "__main__":
    sys.exit(main())
