"""d04/apps/gitea/keep_pins.py list: the theOrg images that this repo's hosts pin.

Run: python3 -m unittest scripts/tests/test_gitea_keep_pins.py </dev/null

Nothing here leaves this machine: each fixture is a throwaway git repo in a temporary folder.
"""

import hashlib
import importlib.util
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import textwrap
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
KEEPER = ROOT / "d04/apps/gitea/keep_pins.py"
HOST = "gitea.asyla.org/theorg/"
LIMIT_S = 60

OLD, NEW = "1" * 40, "2" * 40                       # commits


def sha(body):
    return "sha256:" + hashlib.sha256(body).hexdigest()


# ---------------------------------------------------------------- list

def run_list(repo, ref="HEAD"):
    done = subprocess.run([sys.executable, str(KEEPER), "list", "--repo", str(repo), "--ref", ref],
                          stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=LIMIT_S)
    return done.returncode, done.stdout, done.stderr


def listed(out):
    return dict(line.split("\t") for line in out.splitlines()[1:])


class ListFixture(unittest.TestCase):
    def list(self, files):
        with tempfile.TemporaryDirectory() as folder:
            for name, text in files.items():
                target = pathlib.Path(folder, name)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(textwrap.dedent(text))
            env = {**{k: v for k, v in os.environ.items() if not k.startswith("GIT_")},
                   "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
            for command in (["init", "-q"], ["add", "-A"],
                            ["-c", "user.name=t", "-c", "user.email=t@example.org", "commit", "-qm", "t"]):
                subprocess.run(["git", "-C", folder, *command], check=True, env=env, stdin=subprocess.DEVNULL)
            return run_list(folder)

    def test_sources_and_variables(self):
        digest = sha(b"x")
        code, out, err = self.list({
            "d09/apps/a/compose.yml": f"""\
                services:
                  one:
                    image: ${{A_REGISTRY:?}}/one:${{A_TAG:?}}   # a comment
                  two:
                    image: "{HOST}two:{NEW}@{digest}"
                  three: {{image: {HOST}three:{NEW}}}
                  four:
                    image: {HOST}four
                  # image: {HOST}commented:{NEW}
                  other:
                    image: ${{X_REGISTRY:-gitea.asyla.org/personal}}/other:${{X_TAG}}
                """,
            "d09/apps/a/a.sh": f"""\
                REGISTRY="gitea.asyla.org"
                A_REGISTRY="${{A_REGISTRY_OVERRIDE:-$REGISTRY/theorg}}"
                A_TAG="${{A_TAG_OVERRIDE:-{OLD}}}"
                PKG_URL="https://$REGISTRY/api/packages/theorg/generic/x"
                if FIVE="$A_REGISTRY/five:$A_TAG" true; then :; fi
                docker run "$REGISTRY/theorg/one:$A_TAG" -v "$DIR/theorg/probe.py:/probe.py"
                  # docker run "$REGISTRY/theorg/commented:$A_TAG"
                """,
            "d09/apps/a/help.py": f'FORM, RULE = "{HOST}x:<40 hex>", r"gitea\\.asyla\\.org/theorg/x:[0-9a-f]{{40}}"\n',
            "d09/apps/b/compose.yml": "    image: ${HOSTID:?}\n",
            "d09/apps/c/c.conf": f"HOSTID={HOST}hostid:hostid-20260101@{digest}\n",
            "d09/apps/c/lib.sh": 'HOSTID="${HOSTID:?is not set}"\n',
            "d09/apps/a/lab/lab.yml": f"image: {HOST}lab:{NEW}\n",
            "d09/apps/a/tests/t.yml": f"image: {HOST}test:{NEW}\n",
            "d09/apps/a/README.md": f"image: {HOST}doc:{NEW}\n",
        })
        self.assertEqual((code, err), (0, ""))
        self.assertRegex(out.splitlines()[0], r"^# theOrg image pins: commit=[0-9a-f]{40} time=\S+Z count=6$")
        self.assertEqual(listed(out), {
            f"{HOST}one:{OLD}": "d09/apps/a/compose.yml", f"{HOST}two:{NEW}@{digest}": "d09/apps/a/compose.yml",
            f"{HOST}three:{NEW}": "d09/apps/a/compose.yml", f"{HOST}four:latest": "d09/apps/a/compose.yml",
            f"{HOST}five:{OLD}": "d09/apps/a/a.sh",
            f"{HOST}hostid:hostid-20260101@{digest}": "d09/apps/b/compose.yml,d09/apps/c/c.conf"})
        self.assertEqual(out.splitlines()[1:], sorted(out.splitlines()[1:]))

    def test_a_text_cut_off_anywhere_ends(self):
        # On 2026-12-13 a value ending in a lone backslash looped without end and took 380 GB on a workstation.
        code = ("import importlib.util, sys\n"
                "spec = importlib.util.spec_from_file_location('k', sys.argv[1])\n"
                "k = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(k)\n"
                "owner = next(c for c in vars(k).values() if isinstance(c, type) and 'expand' in vars(c))\n"
                "one = object.__new__(owner)\none.parameter = lambda *a: {'v'}\n"
                "text = 'a\\\\b${X:-c}$Y$$`d`$('\n"
                "for tail in ('', '\\\\', '$', '${', '`'):\n"
                "    for end in range(len(text) + 1):\n        one.expand(text[:end] + tail, None)\nprint('ended')\n")
        done = subprocess.run([sys.executable, "-c", code, str(KEEPER)], stdin=subprocess.DEVNULL, capture_output=True,
                              text=True, timeout=10)
        self.assertEqual((done.returncode, done.stdout), (0, "ended\n"), done.stderr)

    def test_unresolved_reference_fails_with_its_place(self):
        good = f"image: {HOST}ok:{NEW}\n"
        for name, files, place in (
                ("tag", {"d09/apps/a/c.yml": good + f"image: {HOST}x:${{NOPE:?}}\n"}, "d09/apps/a/c.yml:2:"),
                ("whole", {"d09/apps/a/c.yml": good + "\nimage: ${NOPE}\n"}, "d09/apps/a/c.yml:3:"),
                ("script", {"d09/apps/a/c.yml": good, "d09/apps/a/a.sh": f'I="{HOST}x:$(cat tag)"\n'}, "d09/apps/a/a.sh:1:"),
                ("others disagree", {"d09/apps/a/c.yml": good + "image: ${V}\n", "d09/apps/b/b.sh": f"V={HOST}x:1\n",
                                     "d09/apps/c/c.sh": f"V={HOST}x:2\n"}, "d09/apps/a/c.yml:2:"),
                ("another host", {"d09/apps/a/c.yml": good + "image: ${V}\n", "d08/apps/b/b.sh": f"V={HOST}x:1\n"},
                 "d09/apps/a/c.yml:2:")):
            with self.subTest(name):
                found = {f"{HOST}{ref}" for ref in ("x:1", "x:2") if any(f"V={HOST}{ref}\n" in text for text in files.values())}
                self.incomplete(self.list(files), place, found)

    def incomplete(self, result, place, more=frozenset()):
        """Exit 2: every pin that was found (`ok` and `more`), problems=<n>, the problem with its place, what to do."""
        code, out, err = result
        self.assertEqual(code, 2, err)
        self.assertEqual(set(listed(out)), {f"{HOST}ok:{NEW}", *more})
        self.assertRegex(out.splitlines()[0], rf" count={1 + len(more)} problems={len(err.splitlines()) - 1}$")
        self.assertIn(f"[ERROR] {place}", err)
        for way in ("compose image: line", "assignment", "reword", "ALLOWED", "README.md, How a pinned image is kept"):
            self.assertIn(way, err.splitlines()[-1])

    def test_a_list_with_problems_still_holds_every_pin(self):
        code, out, err = self.list({
            "d09/apps/a/c.yml": f"image: {HOST}a:{NEW}\nimage: {HOST}bad:${{NOPE:?}}\nimage: {HOST}b:{NEW}\n",
            "d09/apps/b/b.sh": f'TAG={OLD}\nC="{HOST}c:$TAG"\ndocker pull {HOST}bad:1\n'})
        self.assertEqual(code, 2)
        self.assertEqual(set(listed(out)), {f"{HOST}a:{NEW}", f"{HOST}b:{NEW}", f"{HOST}c:{OLD}"})
        self.assertIn(" count=3 problems=2\n", out)
        for place in ("d09/apps/a/c.yml:2: ", "d09/apps/b/b.sh:3: "):
            self.assertIn(place, err)

    def test_a_line_that_names_no_image_is_no_problem(self):
        one, digest = f"{HOST}x:{NEW}", sha(b"x")
        pinned = f"TAG={OLD}\nREGISTRY=gitea.asyla.org\nP=$REGISTRY/theorg/p-one:$TAG\n"
        shell = {
            "a file and its line": 'echo "theorg/check_nats.sh:12 failed"',
            "the name alone": 'echo "pulling theorg/x:$UNKNOWN"',
            "trailing comment": f"x=1  # before: {one}",
            "trailing comment after quotes": f"echo \"a 'b' # c\" # before: {one}",
            "web address": 'echo "see https://gitea.asyla.org/theOrg/x/pulls/64:12"',
            "another registry": f"docker pull docker.io/theorg/x:{NEW}",
            "a mount": 'docker run -v "$DIR/theorg/probe.py:/probe.py:ro" -v "$DIR/theorg/probe.py:$TARGET:ro" nginx',
            "help text": f'echo "usage: {HOST}x:<sha>"',
            "help text in a variable": f'USAGE="{HOST}x:<sha>"',
            "pinned, in a message": 'echo "pulling $REGISTRY/theorg/p-one:$TAG"',
            "pinned, run": 'docker run --rm "$REGISTRY/theorg/p-one:$TAG" true',
            "pinned, quoted in parts": 'docker run "$REGISTRY"/theorg/p-one:"$TAG"',
        }
        cases = {name: ("d09/apps/z/z.sh", pinned + text) for name, text in shell.items()}
        cases.update({
            "a secret's path": ("d09/apps/z/z.yml", 'path: "kv/theorg/comms:password"'),
            "a monitoring pattern": ("d09/apps/z/z.json", '{"expr": "x{image=~\\"theorg/x:.*\\"}"}'),
            "a pattern with the registry": ("d09/apps/z/z.yml", f'regex: "{HOST}.*:.*"\nregexes: "{HOST}(.+):(.+)"'),
            "a web address in YAML": ("d09/apps/z/z.yml", 'x: "https://gitea.asyla.org/theorg/x"\n'
                                      'y: "https://gitea.asyla.org/theOrg/x/issues/64#issuecomment-1"'),
            "a mount in YAML": ("d09/apps/z/z.yml", "volumes:\n  - ./theorg/probe.py:${TARGET}:ro"),
            "a mount target in YAML": ("d09/apps/z/z.yml", "volumes:\n  - ./a.crt:/run/theorg/root-ca-v2.pem:ro\n"
                                       "  - ./b:/run/theorg/b.pem:rw"),
            "YAML comment": ("d09/apps/z/z.yml", f"image: {HOST}ok:{NEW}  # was {one}@{digest}"),
            "python": ("d09/apps/z/z.py", f'x = 1  # was {one}\nprint(f"theorg/x:{{tag}}")'),
        })
        for name, (file, text) in cases.items():
            with self.subTest(name):
                code, out, err = self.list({"d09/apps/a/c.yml": f"image: {HOST}ok:{NEW}\n", file: text + "\n"})
                self.assertEqual((code, err), (0, ""))
                self.assertEqual(set(listed(out)) - {f"{HOST}p-one:{OLD}"}, {f"{HOST}ok:{NEW}"})
                self.assertNotIn("problems", out)

    def test_an_image_that_no_pin_captures_fails_with_its_place(self):
        one = f"{HOST}x:{NEW}"
        shell = {
            "docker run": f"docker run --rm {one} true",
            "registry variable": f'REG=gitea.asyla.org\ndocker pull "$REG/theorg/x:{NEW}"',
            "registry and owner variable": f'PRE=gitea.asyla.org/theorg\ndocker pull "${{PRE}}/x:{NEW}"',
            "unresolved name": 'docker run "gitea.asyla.org/theorg/x-$svc:1"',
            "unresolved tag": 'REGISTRY=gitea.asyla.org\nf() {\n  docker pull "$REGISTRY/theorg/x:$tag"\n}',
            "unresolved registry and tag": 'docker pull "$reg/theorg/x:$tag"',
            "unresolved registry, quoted in parts": 'docker pull "$reg"/theorg/x:"$tag"',
            "registry of a command": f"docker pull $(registry)/theorg/x:{NEW}",
            "unresolved registry and owner": 'docker pull "$reg/x:$tag"',
            "a digest of its own": f'docker pull "$reg/theorg/x@{sha(b"x")}"',
            "another form": f"skopeo copy docker://{one} dir:/x",
            "quoted #": f"echo 'a # b' && docker run {one} 'a # b'",
            "command substitution": f"docker run {HOST}x:$(cat tag)",
            "array": f"IMAGES=({one} {HOST}y:{NEW})",
            "for loop": f"for i in {one}; do docker pull $i; done",
            "local after a bare name": f'f() {{\n  local svc img="{one}"\n}}',
            "after &&": f'[ -n "$A" ] && IMG="{one}"',
            "case branch": f'case $1 in\n  a) IMG="{one}" ;;\nesac',
            "colon default": f': "${{IMG:={one}}}"',
            "over two lines": f'IMGS="\n{one}\n"',
            "argument": f"sudo env IMG={one} ./run",
            "default beside another value": f'IMG={HOST}ok:{NEW}\nIMG2="${{IMG:-{one}}}"',
            "pinned only with a digest": f'P="{one}@{sha(b"x")}"\ndocker run {one}',
        }
        cases = {name: ("d09/apps/z/z.sh", text) for name, text in shell.items()}
        cases.update({
            "deploy- tag": ("d09/apps/z/z.sh", f"docker run {HOST}x:deploy-{NEW}"),
            "Dockerfile": ("d09/apps/z/Dockerfile", f"FROM {one}"),
            ".env.example": ("d09/apps/z/.env.example", f"IMG={one}"),
            "python": ("d09/apps/z/z.py", f'IMG = "{one}"'),
            "python f-string": ("d09/apps/z/z.py", 'IMG = f"{REG}/theorg/x:{TAG}"'),
            "python sum": ("d09/apps/z/z.py", f'IMG = "{HOST}x:" + TAG'),
            "python sum with the registry": ("d09/apps/z/z.py", 'IMG = REG + "/theorg/x:" + TAG'),
            "python %s": ("d09/apps/z/z.py", 'IMG = "%s/theorg/x:%s" % (REG, TAG)'),
            "systemd unit": ("d09/apps/z/z.service", f"ExecStart=/usr/bin/docker run {one}"),
            "shared docker/ tree": ("docker/z.sh", f'IMG="{one}"'),
            "outside apps": ("d09/setup/z.sh", f'PRE=gitea.asyla.org/theorg\ndocker pull "$PRE/x:{NEW}"'),
        })
        for name, (file, text) in cases.items():
            with self.subTest(name):
                number = next(n for n, line in enumerate(text.split("\n"), 1)
                              if re.search(r"/x|theorg/y", line) and not line.startswith("P="))
                files = {"d09/apps/a/c.yml": f"image: {HOST}ok:{NEW}\n", file: text + "\n"}
                code, out, err = self.list(files)
                if text.startswith("P="):                        # that one is a pin
                    self.assertEqual(code, 2)
                    self.assertIn(f"{file}:{number}: ", err)
                else:
                    self.incomplete((code, out, err), f"{file}:{number}: ")

    def test_docs_tests_and_lab_may_name_any_image(self):
        self.assertEqual(self.list({
            "d09/apps/a/c.yml": f"image: {HOST}ok:{NEW}\n",
            **{name: f"docker run {HOST}x:{NEW}\n" for name in ("README.md", "scripts/tests/t.sh", "d09/apps/a/lab/l.sh",
                                                              ".cursor/rules/r.mdc")}})[0], 0)

    def test_no_pin_at_all_fails(self):
        for text in ("image: nginx:1\n", f"image: {HOST}x:${{NOPE:?}}\n"):     # also when the only one is a problem
            code, out, _ = self.list({"d09/apps/a/c.yml": text})
            self.assertEqual((code, out), (1, ""))

    def test_no_repo(self):
        with tempfile.TemporaryDirectory() as folder:
            code, out, err = run_list(folder)
        self.assertEqual((code, out), (1, ""))
        self.assertIn("[ERROR]", err)


class ThisRepo(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.code, cls.out, cls.err = run_list(ROOT)

    def test_no_literal_reference_is_missed(self):
        self.assertEqual((self.code, self.err), (0, ""))
        done = subprocess.run(
            ["git", "-C", str(ROOT), "grep", "-hiE", "theorg/[^ ]+:", "HEAD", "--",
             ":(exclude)*.md", ":(exclude)*/tests/*", ":(exclude)*/lab/*"],
            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=LIMIT_S, check=True)
        variable = r"\$\w+|\$\{[^}]*\}"
        named = set()
        for line in done.stdout.splitlines():
            if not line.lstrip().startswith("#"):
                for found in re.finditer(rf"theorg/(?:[a-z0-9._-]|{variable})+:(?:[0-9a-z._-]|{variable})+"
                                         r"(?:@sha256:[0-9a-f]{64})?", line, re.I):
                    # A mount target (x:/run/theorg/f.pem:ro) names a file, not an image: list skips it too.
                    if not (re.search(r":/[^\s:]*/$", line[:found.start()]) and re.search(r":r[ow]$", found.group())):
                        named.add(found.group())
        for part in (r":[0-9a-f]{40}$", r":[0-9a-f]{40}@", r":\$\w", r":\$\{"):     # each form is in the repo today,
            self.assertTrue([ref for ref in named if re.search(part, ref)] or part == r":[0-9a-f]{40}$", part)
        have = {ref.split("/", 1)[1] for ref in listed(self.out)}

        def held(ref):                                           # a variable may be anything here
            parts = re.split(f"({variable})", ref)
            match = re.compile("".join("[a-z0-9._-]+" if n % 2 else re.escape(part) for n, part in enumerate(parts)))
            return any(match.fullmatch(each) for each in have)

        self.assertEqual([ref for ref in sorted(named) if not held(ref)], [])
        self.assertFalse(held(f"theorg/no-such-image:deploy-{NEW}"))    # that check can fail

    def test_the_allow_list_is_short_and_in_use(self):
        spec = importlib.util.spec_from_file_location("keep_pins", KEEPER)
        keeper = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(keeper)
        self.assertLess(len(keeper.ALLOWED), 4)
        for file, text, reason in keeper.ALLOWED:
            self.assertIn(text, (ROOT / file).read_text())
            self.assertGreater(len(reason), 20)


if __name__ == "__main__":
    unittest.main()
