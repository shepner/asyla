"""d04/apps/gitea/prune_images.py: keep latest, every pinned build and every build under 7 days old of each
image, for every owner (asyla #2395).

Run: python3 -m unittest scripts/tests/test_gitea_prune_images.py </dev/null

Nothing here leaves this machine: `docker` is a stub on PATH that runs the script's real SQL on a small
sqlite file, and the registry is a stand-in on 127.0.0.1 modelled on test_gitea_keep_pins.py's (asyla
#2224): /v2/ takes only Basic, the API only `Authorization: token`, a manifest DELETE by digest removes
every version on that digest, and the package API's DELETE removes the one version of that name.
"""

import base64
import hashlib
import http.server
import pathlib
import re
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "d04/apps/gitea/prune_images.py"
LIMIT_S = 60
SLOW_S = 1.0

SCHEMA = """
create table "user" (id integer primary key, lower_name text);
create table package (id integer primary key autoincrement, owner_id int, type text, lower_name text);
create table package_version (id integer primary key autoincrement, package_id int, lower_version text,
                              created_unix int, is_internal int);
create table package_file (id integer primary key autoincrement, version_id int, lower_name text, is_lead int);
create table package_property (id integer primary key autoincrement, ref_type int, ref_id int, name text,
                               value text);
create table access_token (id integer primary key autoincrement, uid int, name text, value text, created_unix int);
insert into "user" values (1, 'shepner'), (2, 'theorg'), (3, 'personal'), (4, 'asyla'), (5, 'empty');
"""

DOCKER_STUB = """\
#!{python}
import json, pathlib, secrets, sqlite3, sys, time
here = pathlib.Path({here!r})
args = sys.argv[1:]
with open(here / "argv.log", "a") as log:
    log.write(json.dumps(args) + "\\n")
if args == ["container", "inspect", "-f", "{{{{.State.Running}}}}", "gitea"]:     # gitea.sh's check
    print("true")
    sys.exit(0)
if args[:4] != ["exec", "-u", "git", "gitea"]:
    sys.exit("stub: unexpected docker call")
if args[4] == "sqlite3":
    if args[5:9] != ["-readonly", "-cmd", ".timeout 5000", "/data/gitea/gitea.db"]:
        sys.exit("stub: not a read-only query")
    db = sqlite3.connect((here / "gitea.db").as_uri() + "?mode=ro", uri=True, timeout=10)
    for row in db.execute(args[9]):
        print("|".join(str(value) for value in row))
elif args[4:8] == ["gitea", "admin", "user", "generate-access-token"]:
    assert args[8:10] == ["-u", "shepner"] and args[12:] == ["--scopes", "write:package", "--raw"], args
    value = secrets.token_hex(20)
    db = sqlite3.connect(here / "gitea.db", timeout=10)
    db.execute("insert into access_token (uid, name, value, created_unix) values (1, ?, ?, ?)",
               (args[11], value, int(time.time())))
    db.commit()
    (here / "values.log").open("a").write(value + "\\n")
    print(value)
else:
    sys.exit("stub: unexpected command")
"""

VERSIONS = """select v.id from package_version v join package p on p.id = v.package_id
join "user" u on u.id = p.owner_id join package_file f on f.version_id = v.id
join package_property d on d.ref_type = 1 and d.ref_id = f.id where u.lower_name = ? and p.lower_name = ?"""


def sha(body):
    return "sha256:" + hashlib.sha256(body).hexdigest()


class Registry(http.server.BaseHTTPRequestHandler):
    """The stand-in. The server object carries `fixture` (the test case) and `fault`."""

    def log_message(self, *_args):
        pass

    def reply(self, status):
        self.send_response(status)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def handle_any(self):
        fixture, fault = self.server.fixture, self.server.fault
        fixture.requests.append((self.command, self.path))
        given = self.headers.get("Authorization", "")
        with fixture.db() as db:
            values = [row[0] for row in db.execute("select value from access_token where uid = 1")]
            if self.path == "/api/v1/token":
                held = [value for value in values if given == f"token {value}"]
                if self.command != "DELETE" or not held:
                    return self.reply(404)
                db.execute("delete from access_token where value = ?", held)
                return self.reply(204)
            if self.path.startswith("/api/"):
                found = re.fullmatch(r"/api/v1/packages/([^/]+)/container/([^/]+)/([^/]+)", self.path)
                if given not in [f"token {value}" for value in values] or not found or self.command != "DELETE":
                    return self.reply(401 if found else 404)
                if fault == "DELETE":
                    return self.reply(500)
                owner, image, version = (urllib.parse.unquote(part) for part in found.groups())
                gone = db.execute(VERSIONS + " and v.lower_version = ?", (owner, image, version)).fetchall()
                db.executemany("delete from package_version where id = ?", gone)
                return self.reply(204 if gone else 404)
            allowed = ["Basic " + base64.b64encode(f"shepner:{value}".encode()).decode() for value in values]
            if given not in allowed:
                return self.reply(401)
            found = re.fullmatch(r"/v2/([a-z0-9]+)/([a-z0-9/-]+)/manifests/(\S+)", self.path)
            if not found or self.command != "DELETE":
                return self.reply(404)
            if fault == "slow":
                time.sleep(SLOW_S)
            if fault == "DELETE":
                return self.reply(500)
            owner, image, target = found.groups()
            column = "d.value" if target.startswith("sha256:") else "v.lower_version"
            gone = db.execute(VERSIONS + f" and {column} = ?", (owner, image, target)).fetchall()
            db.executemany("delete from package_version where id = ?", gone)
            return self.reply(202 if gone else 404)

    do_GET = do_PUT = do_DELETE = do_HEAD = do_POST = handle_any


class Case(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = pathlib.Path(folder.name).resolve()
        (self.dir / "bin").mkdir()
        stub = self.dir / "bin/docker"
        stub.write_text(DOCKER_STUB.format(python=sys.executable, here=str(self.dir)))
        stub.chmod(0o755)
        with self.db() as db:
            db.executescript(SCHEMA)
        self.pins = self.dir / "theorg-pins.txt"     # no pins, and no repo files, unless a case adds some
        self.pin_list()
        self.repo = self.dir / "repo"                # a git repo; run_script writes repo-pins.txt from it
        self.repo.mkdir()
        self.repo_pins = self.dir / "repo-pins.txt"
        self.repo_pins_fixed = False                 # True: a case wrote repo-pins.txt itself
        self.requests = []
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Registry)
        self.server.daemon_threads = True
        self.server.fixture, self.server.fault = self, ""
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def db(self):
        class Session:
            def __enter__(session):
                session.link = sqlite3.connect(self.dir / "gitea.db", timeout=10)
                return session.link

            def __exit__(session, *_exc):
                session.link.commit()
                session.link.close()
        return Session()

    def version(self, owner, image, name, text, days, tagged=True, refs=()):
        """A version as Gitea stores it: a tag, or (tagged=False) an untagged piece named by its digest."""
        body = text.encode()
        name = sha(body) if name is None else name
        with self.db() as db:
            owner_id = db.execute('select id from "user" where lower_name = ?', (owner,)).fetchone()[0]
            row = db.execute("select id from package where lower_name = ? and owner_id = ?", (image, owner_id)).fetchone()
            package = row[0] if row else db.execute(
                "insert into package (owner_id, type, lower_name) values (?, 'container', ?)", (owner_id, image)).lastrowid
            version = db.execute("insert into package_version (package_id, lower_version, created_unix, is_internal) "
                                 "values (?, ?, ?, 0)", (package, name, int(time.time() - days * 86400))).lastrowid
            file = db.execute("insert into package_file (version_id, lower_name, is_lead) values (?, 'manifest.json', 1)",
                              (version,)).lastrowid
            db.execute("insert into package_property (ref_type, ref_id, name, value) values "
                       "(1, ?, 'container.digest', ?)", (file, sha(body)))
            if tagged:
                db.execute("insert into package_property (ref_type, ref_id, name, value) values "
                           "(0, ?, 'container.manifest.tagged', '')", (version,))
            for digest in refs:
                db.execute("insert into package_property (ref_type, ref_id, name, value) values "
                           "(0, ?, 'container.manifest.reference', ?)", (version, digest))
        return sha(body)

    def builds(self, owner, image, count, first_days=1.0):
        """`count` builds, tagged b1 (oldest) .. b<count>, 2.5 days apart; the newest is first_days old. With
        the default, the newest 3 are under 7 days old (1, 3.5 and 6 days) and every older one is over."""
        return [self.version(owner, image, f"b{n}", f"{owner}/{image}/{n}", first_days + 2.5 * (count - n))
                for n in range(1, count + 1)]

    def names(self, owner, image):
        with self.db() as db:
            return sorted(row[0] for row in db.execute(
                "select v.lower_version from package_version v join package p on p.id = v.package_id "
                'join "user" u on u.id = p.owner_id where u.lower_name = ? and p.lower_name = ?', (owner, image)))

    def pin_list(self, *refs, problems=""):
        """The theOrg pin list as keep_pins.py list writes it: a header, then one 'ref<TAB>files' line each."""
        header = f"# theOrg image pins: commit={'0' * 40} time=2026-01-01T00:00:00Z count={len(refs)}{problems}\n"
        self.pins.write_text(header + "".join(f"{ref}\td06/apps/example/compose.yml\n" for ref in refs))

    def repo_file(self, name, text):
        path = self.repo / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
        return path

    def git(self, *args, cwd=None):
        env = {"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "HOME": str(self.dir),
               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "test",
               "GIT_AUTHOR_EMAIL": "test@example.invalid", "GIT_COMMITTER_NAME": "test",
               "GIT_COMMITTER_EMAIL": "test@example.invalid"}
        subprocess.run(["git", *args], cwd=cwd or self.repo, env=env, check=True, capture_output=True,
                       stdin=subprocess.DEVNULL, timeout=LIMIT_S)

    def commit(self):
        if not (self.repo / ".git").exists():
            self.git("init", "-q", "-b", "master")
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", "fixture")

    def scan(self, repo=None):
        """prune_images.py scan of the repo, after a commit of its files: (exit, stdout, stderr)."""
        if repo is None:
            self.commit()
        done = subprocess.run([sys.executable, str(SCRIPT), "scan", "--repo", str(repo or self.repo)],
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=LIMIT_S,
                              env={"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"})
        self.assertNotIn("Traceback", done.stderr)
        return done.returncode, done.stdout, done.stderr

    def write_repo_pins(self):
        """repo-pins.txt as d04's updater writes it with scan; with no literal pin in the repo (which scan
        refuses to write), an empty list."""
        if self.repo_pins_fixed:
            return
        if [path for path in self.repo.iterdir() if path.name != ".git"]:
            code, out, err = self.scan()
            if code == 0:
                self.repo_pins.write_text(out)
                return
            self.assertIn("[ERROR] no image is pinned in ", err)
        self.repo_pins.write_text(f"# repo image pins: commit={'0' * 40} time=2026-01-01T00:00:00Z count=0\n")

    def tokens(self):
        with self.db() as db:
            return [row[0] for row in db.execute("select name from access_token")]

    def deletes(self):
        return [path for method, path in self.requests if method == "DELETE" and path != "/api/v1/token"]

    def run_script(self, command, budget="40"):
        env = {"PATH": f"{self.dir / 'bin'}:/usr/bin:/bin", "PRUNE_BUDGET_S": budget,
               "GITEA_LOCAL_URL": f"http://127.0.0.1:{self.server.server_port}", "http_proxy": "http://127.0.0.1:9"}
        self.write_repo_pins()
        done = subprocess.run([sys.executable, str(SCRIPT), command, "--pins", str(self.pins),
                               "--repo-pins", str(self.repo_pins)],
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, env=env, timeout=LIMIT_S)
        log = self.dir / "values.log"
        seen = done.stdout + done.stderr + ((self.dir / "argv.log").read_text() if (self.dir / "argv.log").exists() else "")
        for value in (log.read_text().split() if log.exists() else []):
            self.assertNotIn(value, seen)
        self.assertNotIn("Traceback", done.stderr)
        return done.returncode, done.stdout, done.stderr

    def apply(self, budget="40", code=0):
        result = self.run_script("apply", budget)
        self.assertEqual(result[0], code, result[1] + result[2])
        self.assertEqual(self.tokens(), [], "the temporary token is always deleted")
        return result


class Tags(Case):
    def test_every_build_under_7_days_stays_and_every_older_one_goes(self):
        for days in (0.5, 1, 2, 3, 4, 5, 6.9):                 # 7 builds under 7 days: there is no count limit
            self.version("theorg", "app", f"d{days}", f"theorg/app/{days}", days)
        for days in (7.1, 30):
            self.version("theorg", "app", f"d{days}", f"theorg/app/{days}", days)
        _, out, _ = self.apply()
        self.assertEqual(self.names("theorg", "app"), sorted(f"d{days}" for days in (0.5, 1, 2, 3, 4, 5, 6.9)))
        self.assertEqual(self.deletes(), ["/v2/theorg/app/manifests/d30", "/v2/theorg/app/manifests/d7.1"],
                         "oldest build first")
        self.assertIn("Keeping latest, every pinned build and every build under 7 days old", out)

    def test_a_build_is_as_old_as_its_oldest_tag_and_keeps_all_its_tags(self):
        self.version("theorg", "app", "b1", "theorg/app/1", 10)
        self.version("theorg", "app", "v0", "theorg/app/1", 0.1)   # a new tag on an old build: it stays old
        self.version("theorg", "app", "v9", "newest", 6)           # one build, two tags
        self.version("theorg", "app", "sha-9", "newest", 1.0)
        self.apply()
        self.assertEqual(self.names("theorg", "app"), ["sha-9", "v9"])

    def test_latest_however_old_keeps_its_build_and_its_tags(self):
        self.version("theorg", "app", "v0", "old", 400)
        self.version("theorg", "app", "latest", "old", 399)
        self.builds("theorg", "app", 4)
        self.apply()
        self.assertEqual(self.names("theorg", "app"), ["b2", "b3", "b4", "latest", "v0"])

    def test_every_owner_from_the_database(self):
        for owner, image in (("theorg", "app"), ("personal", "site"), ("asyla", "tools/builder")):
            self.builds(owner, image, 5)
        self.builds("theorg", "small", 2)
        code, out, _ = self.run_script("plan")
        self.assertEqual(code, 0)
        for owner, image in (("theorg", "app"), ("personal", "site"), ("asyla", "tools/builder")):
            self.assertIn(f"[PLAN] delete {owner}/{image}:b1 ", out)
            self.assertIn(f"[PLAN] delete {owner}/{image}:b2 ", out)
        self.assertNotIn("small", out)
        self.assertIn("delete 6 of 17 tags and 0 untagged pieces, 3 owners", out)
        self.apply()
        for owner, image in (("theorg", "app"), ("personal", "site"), ("asyla", "tools/builder")):
            self.assertEqual(self.names(owner, image), ["b3", "b4", "b5"])
        self.assertEqual(self.names("theorg", "small"), ["b1", "b2"])

    def test_plan_changes_nothing_and_mints_no_token(self):
        self.builds("theorg", "app", 5)
        self.version("theorg", "app", None, "piece", 3, tagged=False)
        code, out, err = self.run_script("plan")
        self.assertEqual((code, err), (0, ""))
        self.assertEqual([line for line in out.splitlines() if line.startswith("[PLAN]")][:2],
                         ["[PLAN] delete theorg/app:b1 (build %s, over 7 days old)" % sha(b"theorg/app/1")[7:19],
                          "[PLAN] delete theorg/app:b2 (build %s, over 7 days old)" % sha(b"theorg/app/2")[7:19]])
        self.assertIn(f"[PLAN] delete theorg/app@{sha(b'piece')} (untagged", out)
        self.assertEqual(self.names("theorg", "app"), sorted(["b1", "b2", "b3", "b4", "b5", sha(b"piece")]))
        self.assertEqual(self.requests, [])
        self.assertNotIn("generate-access-token", (self.dir / "argv.log").read_text())

    def test_nothing_to_delete_mints_no_token(self):
        self.builds("theorg", "app", 3)
        _, out, _ = self.apply()
        self.assertIn("Done: 0 tags and 0 untagged pieces deleted", out)
        self.assertEqual(self.requests, [])
        self.assertNotIn("generate-access-token", (self.dir / "argv.log").read_text())


class Budget(Case):
    def test_the_budget_stops_deletions_and_the_next_run_goes_on(self):
        self.builds("theorg", "app", 8)
        self.server.fault = "slow"
        _, out, _ = self.apply(budget="1.5")
        done = len(self.deletes())
        self.assertTrue(1 <= done < 5, done)
        self.assertEqual(self.deletes(), [f"/v2/theorg/app/manifests/b{n}" for n in range(1, done + 1)])
        self.assertIn(f"Time budget (1.5 s) used: {done} tags deleted; {5 - done} tags", out)
        self.server.fault = ""
        self.apply()
        self.assertEqual(self.names("theorg", "app"), ["b6", "b7", "b8"])

    def test_a_zero_budget_deletes_nothing(self):
        self.builds("theorg", "app", 5)
        _, out, _ = self.apply(budget="0")
        self.assertEqual(self.requests, [])
        self.assertIn("2 tags and the untagged pieces are left", out)

    def test_a_bad_budget_is_refused(self):
        code, _, err = self.run_script("apply", budget="soon")
        self.assertEqual(code, 1)
        self.assertIn("PRUNE_BUDGET_S must be", err)


class Pieces(Case):
    def test_only_unreferenced_pieces_over_a_day_old(self):
        self.builds("theorg", "app", 4)                                      # b1 goes
        old = self.version("theorg", "app", None, "old piece", 2, tagged=False)
        young = self.version("theorg", "app", None, "young piece", 0.5, tagged=False)
        kept = self.version("theorg", "app", None, "used by b4", 9, tagged=False)
        self.version("theorg", "app", "b4-index", "theorg/app/4", 0.2, refs=[kept])   # a tag of b4: stays
        freed = self.version("theorg", "app", None, "used by b0", 9, tagged=False)
        self.version("theorg", "app", "b0", "b0 index", 30, refs=[freed])      # an old build: goes
        child = self.version("theorg", "app", None, "child", 9, tagged=False)
        parent = self.version("theorg", "app", None, "parent", 9, tagged=False, refs=[child])
        _, out, _ = self.apply()
        self.assertEqual(self.names("theorg", "app"), sorted(["b2", "b3", "b4", "b4-index", young, kept]))
        self.assertIn("Done: 2 tags and 4 untagged pieces deleted", out)
        api = [urllib.parse.unquote(path.rsplit("/", 1)[1]) for path in self.deletes() if path.startswith("/api/")]
        self.assertEqual(sorted(api), sorted([old, freed, child, parent]))
        self.assertLess(api.index(parent), api.index(child), "a referrer goes before what it references")
        self.assertTrue(all(not path.startswith("/v2/") or "sha256" not in path for path in self.deletes()))

    def test_a_piece_on_a_kept_tags_digest_goes_alone(self):
        self.builds("theorg", "app", 3)
        self.version("theorg", "app", None, "theorg/app/3", 5, tagged=False)     # b3's manifest, pushed by digest
        self.apply()
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b3"])

    def test_a_piece_of_an_image_with_a_slash(self):
        self.builds("asyla", "tools/builder", 3)
        piece = self.version("asyla", "tools/builder", None, "slash piece", 5, tagged=False)
        self.apply()
        self.assertIn(f"/api/v1/packages/asyla/container/tools%2Fbuilder/{piece.replace(':', '%3A')}", self.deletes())
        self.assertEqual(self.names("asyla", "tools/builder"), ["b1", "b2", "b3"])


class Pins(Case):
    """asyla #2395: a build that a host pins stays, from the theOrg pin list and from the repo files."""

    def test_a_pin_over_7_days_old_stays_by_tag_and_by_digest(self):
        digests = self.builds("theorg", "app", 6)                 # b1..b3: 13.5, 11 and 8.5 days old
        self.pin_list("gitea.asyla.org/theorg/app:b1")
        self.repo_file("d06/apps/app/compose.yml", f"    image: gitea.asyla.org/theorg/app@{digests[1]}\n")
        _, out, err = self.apply()
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b4", "b5", "b6"])
        self.assertEqual(self.deletes(), ["/v2/theorg/app/manifests/b3"])
        self.assertNotIn("[WARN]", err)
        self.assertIn("2 builds in the registry; those stay", out)

    def test_a_list_pin_that_only_a_variable_names_stays(self):
        self.builds("theorg", "comms", 5)
        self.version("theorg", "comms", "deploy-abc", "comms-deployed", 30)
        self.pin_list("gitea.asyla.org/theorg/comms:deploy-abc")     # keep_pins.py list resolved COMMS_TAG
        self.repo_file("d06/apps/comms/compose.yml", "    image: gitea.asyla.org/theorg/comms:${COMMS_TAG}\n")
        _, _, err = self.apply()
        self.assertEqual(self.names("theorg", "comms"), ["b3", "b4", "b5", "deploy-abc"])
        self.assertNotIn("[WARN]", err, "a half-resolved reference is no pin")

    def test_a_personal_pin_that_only_d03s_compose_names_stays(self):
        digests = self.builds("personal", "site", 6)
        self.repo_file("d03/apps/site/compose.yml",
                       f"services:\n  site:\n    image: gitea.asyla.org/personal/site:{'7' * 40}@{digests[0]}\n")
        self.repo_file("d03/apps/site/site.env.example", "SITE_IMAGE=${SITE_IMAGE:-gitea.asyla.org/personal/site:b2}\n")
        for skipped in ("tests/test_site.sh", "d03/apps/site/lab/compose.yml", "docs/site.yml", "d03/apps/site/notes.txt"):
            self.repo_file(skipped, "gitea.asyla.org/personal/site:b3\n")
        _, _, err = self.apply()
        self.assertEqual(self.names("personal", "site"), ["b1", "b2", "b4", "b5", "b6"])
        self.assertNotIn("[WARN]", err, "b1's digest is there, so its pin holds without its tag")

    def test_a_missing_or_damaged_pin_list_prunes_nothing(self):
        self.builds("theorg", "app", 5)
        self.builds("personal", "site", 5)
        self.repo_file("d03/apps/site/compose.yml", "image: gitea.asyla.org/personal/site:b1\n")
        self.write_repo_pins()
        self.repo_pins_fixed = True
        good = {self.pins: self.pins.read_text(), self.repo_pins: self.repo_pins.read_text()}
        theorg = f"# theOrg image pins: commit={'0' * 40} time=2026-01-01T00:00:00Z count="
        repo = f"# repo image pins: commit={'0' * 40} time=2026-01-01T00:00:00Z count="
        damages = (
            (self.pins, "missing", None),
            (self.pins, "count", theorg + "2\ngitea.asyla.org/theorg/app:b1\td06/apps/app/compose.yml\n"),
            (self.pins, "cut off", theorg + "1\ngitea.asyla.org/theorg/app:b1"),
            (self.repo_pins, "missing", None),
            (self.repo_pins, "count", repo + "2\ngitea.asyla.org/personal/site:b1\td03/apps/site/compose.yml\n"),
            (self.repo_pins, "cut off", repo + "1\ngitea.asyla.org/personal/site:b1"),
            (self.repo_pins, "the theOrg header", theorg + "1\ngitea.asyla.org/personal/site:b1\td03/compose.yml\n"),
            (self.repo_pins, "no tag, no digest", repo + "1\ngitea.asyla.org/personal/site\td03/compose.yml\n"),
        )
        for path, damage, text in damages:
            for each, content in good.items():
                each.write_text(content)
            if text is None:
                path.unlink()
            else:
                path.write_text(text)
            for command in ("plan", "apply"):
                code, out, err = self.run_script(command)
                self.assertEqual(code, 1, f"{path.name} {damage}")
                self.assertIn(f"[ERROR] pin list {path}", err)
                self.assertIn("nothing pruned", err)
                self.assertNotIn("[PLAN]", out)
        self.assertEqual(self.requests, [])
        self.assertFalse((self.dir / "argv.log").exists(), "not even the registry is read")
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b3", "b4", "b5"])
        self.assertEqual(self.names("personal", "site"), ["b1", "b2", "b3", "b4", "b5"])

    def test_a_pin_no_longer_in_the_registry_warns_once_and_changes_nothing(self):
        self.builds("theorg", "app", 5)
        self.pin_list("gitea.asyla.org/theorg/app:deploy-gone")
        self.repo_file("d05/apps/app/compose.yml", f"image: gitea.asyla.org/personal/site@sha256:{'e' * 64}\n")
        self.repo_file("d06/apps/app/app.sh", f'IMAGE="gitea.asyla.org/personal/site@sha256:{"e" * 64}"\n')
        first, second = "d05/apps/app/compose.yml", "d06/apps/app/app.sh"
        _, _, err = self.apply()
        self.assertEqual(self.names("theorg", "app"), ["b3", "b4", "b5"])
        warnings = [line for line in err.splitlines() if line.startswith("[WARN]")]
        self.assertEqual(len(warnings), 2, err)
        self.assertIn("theorg/app:deploy-gone is not in the registry", warnings[1] + warnings[0])
        site = [line for line in warnings if "personal/site@" in line]
        self.assertEqual(len(site), 1)
        self.assertIn(first, site[0])
        self.assertIn(second, site[0])

    def test_plan_shows_no_pinned_tag(self):
        digests = self.builds("theorg", "app", 6)
        self.version("theorg", "app", "v1", "theorg/app/1", 0.5)      # a second tag on pinned b1
        self.pin_list("gitea.asyla.org/theorg/app:b1")
        self.repo_file("d06/apps/app/compose.yml", f"image: gitea.asyla.org/theorg/app:b2@{digests[1]}\n")
        code, out, _ = self.run_script("plan")
        self.assertEqual(code, 0)
        planned = [line for line in out.splitlines() if line.startswith("[PLAN]")]
        self.assertEqual(planned, [f"[PLAN] delete theorg/app:b3 (build {digests[2][7:19]}, over 7 days old)"])
        self.assertIn("delete 1 of 7 tags", out)


class Scan(Case):
    """asyla #2395: prune_images.py scan writes the repo pin list from git, so every host's files count."""

    def test_the_list_is_written_from_the_whole_repo(self):
        digest = "sha256:" + "a" * 64
        self.repo_file("d03/apps/br/compose.yml", f"    image: gitea.asyla.org/personal/br:{'7' * 40}@{digest}\n"
                                                  "    image: gitea.asyla.org/personal/br:${BR_TAG}\n")
        self.repo_file("d03/apps/br/compose.intake-rollback.yml", f"image: gitea.asyla.org/personal/br@{digest}\n")
        self.repo_file("d06/apps/comms/compose.yml", "image: gitea.asyla.org/theorg/comms:Deploy-1\n")
        self.repo_file("d05/apps/x/x.sh", 'X="gitea.asyla.org/asyla/x:v2"  # and gitea.asyla.org/asyla/x untagged\n')
        for skipped in ("tests/t.sh", "d03/apps/br/lab/compose.yml", "docs/a.yml", "d03/apps/br/README.md"):
            self.repo_file(skipped, "gitea.asyla.org/personal/br:skipped\n")
        self.commit()
        clone = self.dir / "clone"        # as d04's updater clones: nothing checked out but its own tree
        self.git("clone", "-q", "--no-checkout", "--depth", "1", self.repo.as_uri(), str(clone), cwd=self.dir)
        self.repo_file("d03/apps/br/new.yml", "image: gitea.asyla.org/personal/br:uncommitted\n")
        code, out, err = self.scan(clone)
        self.assertEqual((code, err), (0, ""))
        lines = out.split("\n")
        self.assertRegex(lines[0], r"^# repo image pins: commit=[0-9a-f]{40} time=\S+Z count=4$")
        self.assertEqual(lines[1:], [
            "gitea.asyla.org/asyla/x:v2\td05/apps/x/x.sh",
            f"gitea.asyla.org/personal/br:{'7' * 40}@{digest}\td03/apps/br/compose.yml",
            f"gitea.asyla.org/personal/br@{digest}\td03/apps/br/compose.intake-rollback.yml",
            "gitea.asyla.org/theorg/comms:deploy-1\td06/apps/comms/compose.yml",
            ""])

    def test_an_empty_list_is_refused(self):
        self.repo_file("d03/apps/br/compose.yml", "image: gitea.asyla.org/personal/br:${BR_TAG}\n")
        code, out, err = self.scan()
        self.assertEqual((code, out), (1, ""))
        self.assertIn("[ERROR] no image is pinned in ", err)

    def test_no_git_repo_fails(self):
        code, out, err = self.scan(self.dir / "nowhere")
        self.assertEqual((code, out), (1, ""))
        self.assertIn("[ERROR] git rev-parse in ", err)


class Token(Case):
    def test_a_failed_delete_stops_the_run_and_the_token_goes(self):
        self.builds("theorg", "app", 5)
        self.server.fault = "DELETE"
        _, _, err = self.apply(code=1)
        self.assertIn("[ERROR] theorg/app:b1: DELETE manifest gave HTTP 500", err)
        self.assertEqual(len(self.deletes()), 1)
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b3", "b4", "b5"])

    def test_a_left_token_of_an_earlier_run_fails_the_run(self):
        with self.db() as db:
            db.execute("insert into access_token (uid, name, value, created_unix) values (1, 'prune-images-old', 'x', 1)")
        code, _, err = self.run_script("apply")
        self.assertEqual(code, 1)
        self.assertIn("Temporary token 'prune-images-old' of an earlier run is still there", err)


class Switch(Case):
    """gitea.sh prune-images-plan and prune-images; getent and hostname say that this host serves Gitea."""

    GITEA_SH = ROOT / "d04/apps/gitea/gitea.sh"
    OFF, ON = "\nGITEA_PRUNE_IMAGES=0\n", "\nGITEA_PRUNE_IMAGES=1\n"   # live since the operator's yes, 2026-12-20

    def gitea_sh(self, switch, on=False):
        home = self.dir / "home"
        if not home.exists():
            home.mkdir()
            (home / "scripts").symlink_to(ROOT)     # gitea.sh loads ~/scripts/docker/backup_lib.sh
            for name, text in (("getent", "echo '127.0.0.9 STREAM gitea.asyla.org'"), ("hostname", "echo '127.0.0.9 '")):
                (self.dir / "bin" / name).write_text(f"#!/bin/sh\n{text}\n")
                (self.dir / "bin" / name).chmod(0o755)
        script = self.dir / "app/gitea.sh"                  # a copy with the switch as the case wants it
        script.parent.mkdir(exist_ok=True)
        text = self.GITEA_SH.read_text().replace(self.ON, self.OFF)
        script.write_text(text.replace(self.OFF, self.ON) if on else text)
        (script.parent / SCRIPT.name).write_text(SCRIPT.read_text())
        env = {"HOME": str(home), "PATH": f"{self.dir / 'bin'}:{pathlib.Path(sys.executable).parent}:/usr/bin:/bin",
               "GITEA_LOCAL_URL": f"http://127.0.0.1:{self.server.server_port}", "http_proxy": "http://127.0.0.1:9",
               "GITEA_PINS_FILE": str(self.pins), "GITEA_REPO_PINS_FILE": str(self.repo_pins)}
        self.write_repo_pins()
        done = subprocess.run(["bash", str(script), switch], stdin=subprocess.DEVNULL, capture_output=True, text=True,
                              env=env, timeout=LIMIT_S)
        return done.returncode, done.stdout, done.stderr

    def test_gitea_sh_ships_it_on_and_off_does_nothing(self):
        self.assertEqual(self.GITEA_SH.read_text().count(self.ON), 1)
        self.builds("theorg", "app", 5)
        code, out, err = self.gitea_sh("prune-images")
        self.assertEqual((code, err), (0, ""))
        self.assertIn("[INFO] Image pruning is off (GITEA_PRUNE_IMAGES=0", out)
        self.assertFalse((self.dir / "argv.log").exists(), "no docker call")
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b3", "b4", "b5"])

    def test_plan_switch(self):
        self.builds("theorg", "app", 5)
        code, out, err = self.gitea_sh("prune-images-plan")
        self.assertEqual((code, err), (0, ""))
        self.assertIn("[PLAN] delete theorg/app:b1 ", out)
        self.assertEqual(self.requests, [])

    def test_switched_on_it_prunes(self):
        self.builds("theorg", "app", 5)
        code, out, err = self.gitea_sh("prune-images", on=True)
        self.assertEqual(code, 0, out + err)
        self.assertIn("Done: 2 tags and 0 untagged pieces deleted", out)
        self.assertEqual(self.names("theorg", "app"), ["b3", "b4", "b5"])
        self.assertEqual(self.tokens(), [])

    def test_it_passes_both_pin_sources(self):
        self.builds("theorg", "app", 6)
        self.pin_list("gitea.asyla.org/theorg/app:b1")
        self.repo_file("d05/apps/app/compose.yml", "    image: gitea.asyla.org/theorg/app:b2\n")
        code, out, err = self.gitea_sh("prune-images", on=True)
        self.assertEqual((code, err), (0, ""), out + err)
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b4", "b5", "b6"])
        self.repo_pins_fixed = True
        for missing in (self.repo_pins, self.pins):
            missing.unlink()
            code, out, err = self.gitea_sh("prune-images", on=True)
            self.assertEqual(code, 1, out + err)
            self.assertIn(f"[ERROR] pin list {missing}", err)
        self.assertEqual(self.names("theorg", "app"), ["b1", "b2", "b4", "b5", "b6"])


if __name__ == "__main__":
    unittest.main()
