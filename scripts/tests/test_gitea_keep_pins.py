"""d04/apps/gitea/keep_pins.py: the pin list of this repo, and the deploy- tags it keeps in Gitea.

Run: python3 -m unittest scripts/tests/test_gitea_keep_pins.py </dev/null

Nothing here leaves this machine: `docker` is a stub on PATH that runs the script's real SQL on a small
sqlite file, and the registry is a stand-in on 127.0.0.1 that follows what Gitea 1.27.3 was seen to do
(asyla #2224): /v2/ takes only Basic, DELETE /api/v1/token only `Authorization: token`, and a manifest
DELETE by digest removes every tag on that digest. Token values are made at run time.
"""

import base64
import contextlib
import datetime
import hashlib
import http.server
import importlib.util
import io
import os
import pathlib
import re
import secrets
import signal
import sqlite3
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[2]
KEEPER = ROOT / "d04/apps/gitea/keep_pins.py"
HOST = "gitea.asyla.org/theorg/"
KIND = "application/vnd.oci.image.index.v1+json"
LIMIT_S = 60

OLD, NEW = "1" * 40, "2" * 40                       # commits; OLD is in the fixture's keep pattern
PATTERN = rf"({OLD}|deploy-.+|hostid-[0-9]{{8}}(\.[0-9]+)?)"
BEFORE_PASTE = rf"({OLD}|hostid-[0-9]{{8}}(\.[0-9]+)?)"

SCHEMA = """
create table "user" (id integer primary key, lower_name text);
create table package (id integer primary key, owner_id int, type text, lower_name text);
create table package_version (id integer primary key, package_id int, lower_version text, created_unix int,
                              is_internal int);
create table package_file (id integer primary key, version_id int, lower_name text, is_lead int);
create table package_property (id integer primary key, ref_type int, ref_id int, name text, value text);
create table access_token (id integer primary key, uid int, name text, value text, created_unix int);
create table manifest (digest text primary key, body blob);
insert into "user" values (1, 'shepner'), (2, 'theorg'), (3, 'personal');
"""

DOCKER_STUB = """\
#!{python}
import json, os, pathlib, secrets, sqlite3, sys, time
here = pathlib.Path({here!r})
args = sys.argv[1:]
with open(here / "argv.log", "a") as log:
    log.write(json.dumps(args) + "\\n")
mode = (here / "mode").read_text()
if args[:4] != ["exec", "-u", "git", "gitea"]:
    sys.exit("stub: unexpected docker call")
if args[4] == "sqlite3":
    if mode == "db-fails":
        sys.exit("Error: unable to open database file")
    if args[5:9] != ["-readonly", "-cmd", ".timeout 5000", "/data/gitea/gitea.db"]:
        sys.exit("stub: not a read-only query")
    db = sqlite3.connect((here / "gitea.db").as_uri() + "?mode=ro", uri=True, timeout=10)
    for row in db.execute(args[9]):
        print("|".join(str(value) for value in row))
elif args[4:8] == ["gitea", "admin", "user", "generate-access-token"]:
    if mode == "mint-fails":
        sys.exit("Command error: no such user")
    assert args[8:10] == ["-u", "shepner"] and args[12:] == ["--scopes", "write:package", "--raw"], args
    value = secrets.token_hex(20)
    db = sqlite3.connect(here / "gitea.db", timeout=10)
    db.execute("insert into access_token (uid, name, value, created_unix) values (1, ?, ?, ?)",
               (args[11], value, int(time.time())))
    db.commit()
    (here / "values.log").open("a").write(value + "\\n")
    if mode == "mint-slow":
        (here / "minting").touch()
        time.sleep(2)
    print("no value" if mode == "mint-mute" else value)
else:
    sys.exit("stub: unexpected command")
"""


def sha(body):
    return "sha256:" + hashlib.sha256(body).hexdigest()


def stamp(days=0.0):
    moment = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(days=days)
    return moment.strftime("%Y-%m-%dT%H:%M:%SZ")


class Registry(http.server.BaseHTTPRequestHandler):
    """The stand-in. The server object carries `fixture` (the test case) and `fault`."""

    def log_message(self, *_args):
        pass

    def reply(self, status, body=b"", **headers):
        self.send_response(status)
        for name, value in headers.items():
            self.send_header(name.replace("_", "-"), value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def handle_any(self):
        fixture, fault = self.server.fixture, self.server.fault
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        fixture.requests.append((self.command, self.path))
        given = self.headers.get("Authorization", "")
        with fixture.db() as db:
            values = [row[0] for row in db.execute("select value from access_token where uid = 1")]
            if self.path == "/api/v1/token":
                held = [value for value in values if given == f"token {value}"]
                if self.command != "DELETE" or not held or fault == "token-stays":
                    return self.reply(404, given.encode())
                db.execute("delete from access_token where value = ?", held)
                return self.reply(204)
            allowed = ["Basic " + base64.b64encode(f"shepner:{value}".encode()).decode() for value in values]
            if given not in allowed:
                return self.reply(401, given.encode())
            found = re.fullmatch(r"/v2/theorg/([a-z0-9-]+)/manifests/(\S+)", self.path)
            image, target = found.groups()
            if fault == "hang":
                fixture.reached.set()
                fixture.release.wait(LIMIT_S)
                self.close_connection = True                      # the script is gone by now
                return None
            if fault == self.command:
                return self.reply(500, given.encode())           # an error page that repeats the credential
            if fault == "redirect":
                return self.reply(307, Location=f"http://127.0.0.1:{self.server.server_port}/elsewhere")
            if self.command == "HEAD":
                row = db.execute(
                    "select d.value from package_version v join package p on p.id = v.package_id and p.owner_id = 2 "
                    "join package_file f on f.version_id = v.id join package_property d on d.ref_type = 1 "
                    "and d.ref_id = f.id where p.lower_name = ? and v.lower_version = ?", (image, target)).fetchone()
                if fault == "tag-moves":
                    row = (sha(b"moved"),)
                return self.reply(200, Docker_Content_Digest=row[0]) if row else self.reply(404)
            if self.command == "GET":
                row = db.execute("select body from manifest where digest = ?", (target,)).fetchone()
                if not row:
                    return self.reply(404)
                data = row[0] + b" " if fault == "other-bytes" else row[0]
                return self.reply(200, data, Content_Type=KIND, Docker_Content_Digest=target)
            if self.command == "PUT":
                fixture.assertEqual(self.headers.get("Content-Type"), KIND)
                if fault not in ("put-lost", "age-stays"):
                    fixture.tag(db, image, target, body, 0)
                return self.reply(201, Docker_Content_Digest=sha(body))
            column = "d.value" if target.startswith("sha256:") else "v.lower_version"
            gone = db.execute(
                "select v.id from package_version v join package p on p.id = v.package_id "
                "join package_file f on f.version_id = v.id join package_property d on d.ref_type = 1 "
                f"and d.ref_id = f.id where p.lower_name = ? and {column} = ?", (image, target)).fetchall()
            db.executemany("delete from package_version where id = ?", gone)
            return self.reply(202 if gone else 404)

    do_GET = do_PUT = do_DELETE = do_HEAD = do_POST = handle_any


class RegistryCase(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.dir = pathlib.Path(folder.name).resolve()
        self.mode("")
        (self.dir / "bin").mkdir()
        stub = self.dir / "bin/docker"
        stub.write_text(DOCKER_STUB.format(python=sys.executable, here=str(self.dir)))
        stub.chmod(0o755)
        with self.db() as db:
            db.executescript(SCHEMA)
        self.requests = []
        self.reached, self.release = threading.Event(), threading.Event()
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Registry)
        self.server.daemon_threads = True
        self.server.fixture, self.server.fault = self, ""
        threading.Thread(target=self.server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True).start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.addCleanup(self.release.set)

    # -- the fixture registry

    def mode(self, text):
        (self.dir / "mode").write_text(text)

    def db(self):
        class Session:
            def __enter__(session):
                session.link = sqlite3.connect(self.dir / "gitea.db", timeout=10)
                return session.link

            def __exit__(session, *_exc):
                session.link.commit()
                session.link.close()
        return Session()

    def tag(self, db, image, tag, body, days, owner=2):
        """As Gitea does: a PUT on an existing tag replaces it and restarts its age."""
        row = db.execute("select id from package where lower_name = ? and owner_id = ?", (image, owner)).fetchone()
        package = row[0] if row else db.execute(
            "insert into package (owner_id, type, lower_name) values (?, 'container', ?)", (owner, image)).lastrowid
        db.execute("delete from package_version where package_id = ? and lower_version = ?", (package, tag))
        version = db.execute("insert into package_version (package_id, lower_version, created_unix, is_internal) "
                             "values (?, ?, ?, 0)", (package, tag, int(time.time() - days * 86400))).lastrowid
        # sqlite gives a deleted row's id out again: drop what the old version left behind
        db.execute("delete from package_file where version_id = ?", (version,))
        db.execute("delete from package_property where ref_type = 0 and ref_id = ?", (version,))
        file = db.execute("insert into package_file (version_id, lower_name, is_lead) values (?, 'manifest.json', 1)",
                          (version,)).lastrowid
        db.execute("delete from package_property where ref_type = 1 and ref_id = ?", (file,))
        db.execute("insert into package_property (ref_type, ref_id, name, value) values "
                   "(0, ?, 'container.manifest.tagged', 'true'), (1, ?, 'container.digest', ?)",
                   (version, file, sha(body)))
        db.execute("insert or ignore into manifest values (?, ?)", (sha(body), body))
        return sha(body)

    def image(self, name, tag, text="one", days=1.0, owner=2):
        with self.db() as db:
            return self.tag(db, name, tag, f'{{"image":"{name}","content":"{text}"}}'.encode(), days, owner)

    def tags(self, image):
        with self.db() as db:
            return dict(db.execute(
                "select v.lower_version, d.value from package p join package_version v on v.package_id = p.id "
                "join package_file f on f.version_id = v.id join package_property d on d.ref_type = 1 "
                "and d.ref_id = f.id where p.lower_name = ?", (image,)))

    def tokens(self):
        with self.db() as db:
            return [row[0] for row in db.execute("select name from access_token")]

    def minted(self):
        log = self.dir / "values.log"
        return log.read_text().split() if log.exists() else []

    # -- running the script

    def pins(self, *refs, days=0.0, text=None, problems=None):
        lines = [f"# theOrg image pins: commit={NEW} time={stamp(days)} count={len(refs)}"
                 + (f" problems={problems}" if problems is not None else "")]
        lines += [f"{HOST}{ref}\td06/apps/x/compose.yml" for ref in refs]
        (self.dir / "pins.txt").write_text(text if text is not None else "\n".join(lines) + "\n")

    def start(self, command, pattern=PATTERN, **env):
        full = {**os.environ, "PATH": f"{self.dir / 'bin'}:{os.environ['PATH']}",
                "GITEA_LOCAL_URL": f"http://127.0.0.1:{self.server.server_port}",
                "http_proxy": "http://127.0.0.1:9", **env}
        return subprocess.Popen([sys.executable, str(KEEPER), command, "--pins", str(self.dir / "pins.txt"),
                                 "--keep-pattern", pattern], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, text=True, env=full)

    def finish(self, process):
        try:
            out, err = process.communicate(timeout=LIMIT_S)
        except subprocess.TimeoutExpired:
            process.kill()
            out, err = process.communicate()
            self.fail(f"the script hung: {out}{err}")
        seen = out + err + (self.dir / "argv.log").read_text() if (self.dir / "argv.log").exists() else out + err
        for value in self.minted():
            self.assertNotIn(value, seen)
            self.assertNotIn(base64.b64encode(f"shepner:{value}".encode()).decode(), seen)
        self.assertNotIn("Traceback", err)
        return process.returncode, out, err

    def run_keeper(self, command, pattern=PATTERN, **env):
        return self.finish(self.start(command, pattern, **env))

    def ok(self, result):
        self.assertEqual(result[0], 0, result[1] + result[2])
        return result


class Apply(RegistryCase):
    def test_each_pin_form(self):
        one = self.image("app", NEW, "one")
        two = self.image("app", "v1.Two".lower(), "two")
        kept = self.image("plain", OLD, "plain")
        moved = self.image("ready", NEW, "ready")
        self.image("seed", "latest", "seed")
        host = self.image("hostid", "hostid-20260101.2", "host")
        self.pins(f"app:{NEW}@{one}", f"app:v1.Two@{two}", f"plain:{OLD}", f"ready:deploy-{NEW}",
                  "seed:latest", f"hostid:hostid-20260101.2@{host}", f"app:deploy-by-digest@{one}")
        code, out, err = self.ok(self.run_keeper("apply"))
        self.assertEqual(err, "")
        self.assertEqual(self.tags("app"), {NEW: one, "v1.two": two, f"deploy-{NEW}.{one[7:19]}": one,
                                            f"deploy-v1.two.{two[7:19]}": two, "deploy-by-digest": one})
        self.assertEqual(self.tags("plain"), {OLD: kept, f"deploy-{OLD}": kept})
        self.assertEqual(self.tags("ready"), {NEW: moved, f"deploy-{NEW}": moved})
        self.assertEqual(list(self.tags("seed")), ["latest"])
        self.assertIn(f"deploy-hostid-20260101.2.{host[7:19]}", self.tags("hostid"))
        self.assertEqual(len(self.minted()), 1)
        self.assertEqual(self.tokens(), [])
        self.assertIn("All 7 pins are covered", out)

    def test_second_run_changes_nothing_and_mints_no_token(self):
        one = self.image("app", NEW)
        self.pins(f"app:{NEW}@{one}")
        self.ok(self.run_keeper("apply"))
        before, self.requests[:] = self.tags("app"), []
        code, out, _ = self.ok(self.run_keeper("apply"))
        self.assertIn("No change needed", out)
        self.assertEqual(self.requests, [])
        self.assertEqual(len(self.minted()), 1)
        self.assertEqual(self.tags("app"), before)

    def test_plan_changes_nothing(self):
        one = self.image("app", NEW)
        for number in range(5):
            self.image("app", f"deploy-old{number}", f"old{number}", 40 + number)
            self.image("other", f"deploy-old{number}", f"old{number}", 40 + number)
        self.pins(f"app:{NEW}@{one}")
        before = self.tags("app")
        code, out, _ = self.ok(self.run_keeper("plan"))
        self.assertIn(f"[PLAN] add app:deploy-{NEW}.{one[7:19]} -> {one}", out)
        self.assertEqual(re.findall(r"delete (\S+)", out), ["other:deploy-old3", "other:deploy-old4"])
        self.assertEqual((self.tags("app"), self.requests, self.minted()), (before, [], []))

    def test_source_tag_gone_but_digest_held_by_another_tag(self):
        one = self.image("app", "deploy-earlier")
        self.pins(f"app:{NEW}@{one}")
        self.ok(self.run_keeper("apply"))
        self.assertEqual(self.tags("app")[f"deploy-{NEW}.{one[7:19]}"], one)

    def test_missing_source_image(self):
        one = self.image("app", NEW)
        absent = sha(b"never pushed")
        self.pins(f"app:{NEW}@{one}", f"app:{OLD}@{absent}", f"none:{OLD}", "app:deploy-nothing")
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        for ref in (f"app:{OLD}@{absent}", f"none:{OLD}", "app:deploy-nothing"):
            self.assertIn(f"{HOST}{ref} is not covered", err)
        self.assertIn(f"deploy-{NEW}.{one[7:19]}", self.tags("app"))        # the others are still done
        self.assertEqual(self.tokens(), [])

    def test_wrong_digest_is_refused(self):
        one = self.image("app", NEW)
        self.pins(f"app:{NEW}@{one}")
        self.server.fault = "other-bytes"
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("another digest; not tagged", err)
        self.assertEqual(list(self.tags("app")), [NEW])
        self.assertNotIn("PUT", [method for method, _ in self.requests])
        self.assertEqual(self.tokens(), [])

    def test_a_deploy_tag_is_never_moved(self):
        one, two = self.image("app", NEW, "one"), self.image("app", "deploy-x", "two")
        taken = f"deploy-{NEW}.{one[7:19]}"
        self.image("app", taken, "two")
        self.image("app", "deploy-y", "one")
        for pin in (f"app:deploy-x@{one}", f"app:{NEW}@{one}"):
            self.pins(pin)
            code, _, err = self.run_keeper("apply")
            self.assertEqual(code, 1)
            self.assertIn("never moved", err)
        self.assertEqual((self.tags("app")["deploy-x"], self.tags("app")[taken]), (two, two))
        self.assertEqual(self.minted(), [])

    def test_two_pins_that_want_one_tag_are_both_refused(self):
        one, two = self.image("app", NEW, "one"), self.image("app", OLD, "two")
        self.pins(f"app:deploy-x@{one}", f"app:deploy-x@{two}")
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("another pin wants deploy-x", err)
        self.assertEqual(sorted(self.tags("app")), [OLD, NEW])

    def test_a_rebuilt_tag_warns_and_blocks_the_prune(self):
        self.image("app", OLD, "rebuilt")
        first = self.image("app", f"deploy-{OLD}", "first")
        for number in range(5):
            self.image("app", f"deploy-old{number}", f"old{number}", 40)
        self.pins(f"app:{OLD}")
        code, _, err = self.ok(self.run_keeper("apply"))        # the pinned tag itself is kept
        self.assertIn("[WARN]", err)
        self.assertIn("nothing is pruned", err)
        self.assertEqual(self.tags("app")[f"deploy-{OLD}"], first)
        self.assertEqual(len(self.tags("app")), 7)

    def test_before_the_new_rule_is_pasted(self):
        one = self.image("app", NEW)
        self.pins(f"app:{NEW}@{one}")
        code, _, err = self.run_keeper("apply", BEFORE_PASTE)
        self.assertEqual(code, 1)
        self.assertIn("no tag that holds this digest is kept", err)
        self.assertIn(f"deploy-{NEW}.{one[7:19]}", self.tags("app"))

    def test_missing_or_damaged_pin_list(self):
        one = self.image("app", NEW)
        self.pins(f"app:{NEW}@{one}")
        good = (self.dir / "pins.txt").read_text()
        cases = {"cut off": good[:-30], "empty": "", "no pins": good.split("\n")[0].replace("count=1", "count=0") + "\n",
                 "too few": good.replace("count=1", "count=2"), "no header": good.split("\n", 1)[1],
                 "other text": good.replace("count=1", "count=2") + "warning: something\n",
                 "other registry": good.replace(HOST, "docker.io/theorg/")}
        for name, text in cases.items():
            with self.subTest(name):
                self.pins(text=text)
                code, _, err = self.run_keeper("apply")
                self.assertEqual(code, 1)
                self.assertIn("is damaged", err)
        (self.dir / "pins.txt").unlink()
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("No such file", err)
        self.assertEqual((self.requests, self.minted(), list(self.tags("app"))), ([], [], [NEW]))

    def test_unreadable_database(self):
        self.pins(f"app:{NEW}@{sha(b'x')}")
        self.mode("db-fails")
        for command in ("plan", "apply"):
            code, _, err = self.run_keeper(command)
            self.assertEqual(code, 1)
            self.assertIn("database could not be read", err)
        self.assertEqual((self.requests, self.minted()), ([], []))

    def test_only_the_local_listener(self):
        self.pins(f"app:{NEW}@{self.image('app', NEW)}")
        for url in ("https://gitea.asyla.org", "http://127.0.0.1:3000.example.org", "http://127.0.0.1:3000/x",
                    "http://localhost:3000"):
            code, _, err = self.run_keeper("apply", GITEA_LOCAL_URL=url)
            self.assertEqual(code, 1)
            self.assertIn("GITEA_LOCAL_URL", err)
        self.assertEqual(self.minted(), [])

    def test_other_owners_are_not_read(self):
        one = self.image("app", NEW, owner=3)
        self.pins(f"app:{NEW}@{one}")
        self.assertEqual(self.run_keeper("apply")[0], 1)
        self.assertEqual(self.minted(), [])


class Refresh(RegistryCase):
    """A pinned deploy- tag that is over a week old is PUT again, so that its age counts from its last pin."""

    def setUp(self):
        super().setUp()
        self.one = self.image("app", NEW, "one", 50)
        self.have = f"deploy-{NEW}.{self.one[7:19]}"
        self.pins(f"app:{NEW}@{self.one}", f"app:{self.have}")  # two pins of one tag: one PUT

    def age(self):
        with self.db() as db:
            return (time.time() - db.execute("select created_unix from package_version where lower_version = ?",
                                             (self.have,)).fetchone()[0]) / 86400

    def test_weekly(self):
        for days, sent in ((6.9, []), (7.1, ["HEAD", "GET", "PUT", "HEAD", "DELETE"])):
            with self.subTest(days):
                self.image("app", self.have, "one", days)
                before = self.tags("app")
                code, out, _ = self.ok(self.run_keeper("plan"))
                self.assertEqual("[PLAN] renew app:" in out, bool(sent))
                self.assertAlmostEqual(self.age(), days, 1)
                self.ok(self.run_keeper("apply"))
                self.assertEqual([method for method, _ in self.requests], sent)
                self.assertAlmostEqual(self.age(), 0 if sent else days, 1)
                self.assertEqual(self.tags("app"), before)

    def test_never_moves_a_tag(self):
        self.image("app", self.have, "one", 40)
        self.server.fault = "tag-moves"                          # between the database read and the PUT
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("is never moved", err)
        self.assertNotIn("PUT", [method for method, _ in self.requests])

    def test_says_so_when_the_age_did_not_restart(self):
        self.image("app", self.have, "one", 40)
        self.server.fault = "age-stays"
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("its age did not restart", err)


class Prune(RegistryCase):
    """Each guard starts from a registry where the same run does prune (test_prunes)."""

    def setUp(self):
        super().setUp()
        self.one = self.image("app", NEW, "one", 50)
        self.have = f"deploy-{NEW}.{self.one[7:19]}"
        self.image("app", self.have, "one", 5)                   # young: this run does not renew it
        for number in range(6):                                   # old0 is the newest
            self.image("app", f"deploy-old{number}", f"old{number}", 40 + number)
        self.image("app", OLD, "other", 90)
        self.image("app", "undeploy-9", "other", 90)
        self.all = set(self.tags("app"))
        self.pins(f"app:{NEW}@{self.one}")

    def deleted(self, code=0, **kwargs):
        result = self.run_keeper("apply", **kwargs)
        self.assertEqual(result[0], code, result[1] + result[2])
        self.assertEqual(self.tokens(), [])
        return self.all - set(self.tags("app")), result[2]

    def test_prunes_only_old_unpinned_deploy_tags_by_name(self):
        self.assertEqual(self.deleted()[0], {"deploy-old3", "deploy-old4", "deploy-old5"})
        self.assertEqual([path.rsplit("/", 1)[1] for method, path in self.requests if method == "DELETE"][:-1],
                         ["deploy-old3", "deploy-old4", "deploy-old5"])
        self.requests.clear()
        self.ok(self.run_keeper("apply"))
        self.assertEqual(self.requests, [])

    def test_pinned(self):
        self.pins(f"app:{NEW}@{self.one}", "app:deploy-old4")
        self.assertEqual(self.deleted()[0], set())               # this run renews old4
        self.assertEqual(self.deleted()[0], {"deploy-old3", "deploy-old5"})

    def test_digest_in_use_under_another_tag(self):
        self.image("app", "deploy-alias", "one", 99)
        self.all.add("deploy-alias")
        self.assertNotIn("deploy-alias", self.deleted()[0])

    def test_thirty_days(self):
        self.image("app", "deploy-old4", "old4", 29.9)            # now the newest; old2 drops out of the three
        self.assertEqual(self.deleted()[0], {"deploy-old2", "deploy-old3", "deploy-old5"})
        for number in range(6):
            self.image("app", f"deploy-old{number}", f"old{number}", 29.9)
        self.assertEqual(self.deleted()[0], set())

    def test_newest_three_per_image(self):
        for number in range(3):
            self.image("second", f"deploy-old{number}", f"old{number}", 40 + number)
        self.deleted()
        self.assertEqual(len(self.tags("second")), 3)
        self.image("second", "deploy-old3", "old3", 60)
        self.deleted()
        self.assertEqual(sorted(self.tags("second")), ["deploy-old0", "deploy-old1", "deploy-old2"])

    def test_stale_or_future_list_adds_but_never_prunes(self):
        for days, word in ((3.1, "stale"), (-1, "future")):
            with self.subTest(word):
                two = self.image("app", f"v-{word}", word)
                self.pins(f"app:{NEW}@{self.one}", f"app:v-{word}@{two}", days=days)
                gone, err = self.deleted()
                self.assertEqual(gone, set())
                self.assertIn(word, err)
                self.assertIn(f"deploy-v-{word}.{two[7:19]}", self.tags("app"))

    def test_incomplete_list_adds_and_renews_but_never_prunes(self):
        one = f"app:{NEW}@{self.one}"
        two = self.image("app", "v2", "two")
        kept = self.image("other", f"deploy-{NEW}", "kept", days=8)
        self.pins(one, f"app:v2@{two}", f"other:deploy-{NEW}@{kept}", problems=2)
        out = self.ok(self.run_keeper("plan"))
        self.assertNotIn("[PLAN] delete", out[1])
        self.assertIn("nothing would be pruned", out[2])
        gone, err = self.deleted()
        self.assertEqual(gone, set())
        self.assertIn("nothing is pruned: pin list", err)
        self.assertIn("is incomplete: the repo names theOrg images that it does not hold (2 problem(s))", err)
        self.assertIn(f"deploy-v2.{two[7:19]}", self.tags("app"))
        self.assertTrue([path for method, path in self.requests     # renewed
                         if method == "PUT" and path.endswith(f"other/manifests/deploy-{NEW}")])
        self.pins(one, f"app:v2@{two}", f"other:deploy-{NEW}@{kept}", problems=0)
        self.assertNotEqual(self.deleted()[0], set())

    def test_bad_list(self):
        self.pins(text=(self.dir / "pins.txt").read_text().replace("count=1", "count=2"))
        self.assertEqual(self.deleted(code=1)[0], set())

    def test_unconfirmed_tag(self):
        two = self.image("app", "v2", "two")
        self.pins(f"app:{NEW}@{self.one}", f"app:v2@{two}")
        for fault in ("put-lost", "PUT", "other-bytes"):
            with self.subTest(fault):
                self.server.fault = fault
                gone, err = self.deleted(code=1)
                self.assertEqual(gone, set())
                self.assertIn("nothing is pruned", err)
        self.server.fault = ""
        self.pins(f"app:{NEW}@{self.one}", f"absent:{OLD}")
        self.assertEqual(self.deleted(code=1)[0], set())

    def versions(self, days):
        """{letter: (tag, digest)}: one image per letter, its sha tag and its deploy- tag `days` old."""
        out = {}
        for letter, age in days.items():
            digest = self.image("svc", letter * 40, letter, age)
            out[letter] = (f"deploy-{letter * 40}.{digest[7:19]}", digest)
            self.image("svc", out[letter][0], letter, age)
        return out

    def test_yesterdays_pin_survives_a_new_pin(self):
        """a, tagged 45 days ago, is pinned until e replaces it; b, c and d are newer tags that nothing pins."""
        made = self.versions({"a": 45, "b": 10, "c": 8, "d": 6})
        self.pins(f"svc:{'a' * 40}@{made['a'][1]}")
        self.assertIn("Renewed svc:", self.ok(self.run_keeper("apply"))[1])
        new = self.image("svc", "e" * 40, "e", 0)
        self.pins(f"svc:{'e' * 40}@{new}")
        for _ in range(2):                                       # the run that adds e's tag, and the next night
            self.ok(self.run_keeper("apply"))
            self.assertEqual(self.tags("svc").get(made["a"][0]), made["a"][1])

    def test_after_missed_nights_the_first_run_spares_the_old_pin(self):
        """Nobody renewed a. The run that first sees it unpinned adds (e) or renews (b) another tag of its image."""
        for pinned in "eb":
            with self.subTest(pinned):
                made = self.versions({"a": 60, "b": 45, "c": 44, "d": 43, "f": 42})
                digest = made["b"][1] if pinned == "b" else self.image("svc", "e" * 40, "e", 0)
                self.pins(f"svc:{pinned * 40}@{digest}")
                self.ok(self.run_keeper("apply"))
                self.assertIn(made["a"][0], self.tags("svc"))
                self.ok(self.run_keeper("apply"))                # the limit of it: one night
                self.assertNotIn(made["a"][0], self.tags("svc"))

    def test_newest_three_are_digests_not_tags(self):
        made = self.versions({"a": 34, "b": 33, "c": 32, "d": 31})
        for letter in "cd":
            self.image("svc", f"deploy-{letter * 40}", letter, 31)   # a second tag on the same digest
        self.ok(self.run_keeper("apply"))                        # setUp's pin: touches app, not svc
        left = self.tags("svc")
        self.assertEqual([letter for letter in "abcd" if made[letter][0] in left], ["b", "c", "d"])

    def test_failed_delete_stops(self):
        self.server.fault = "DELETE"
        gone, err = self.deleted(code=1)
        self.assertEqual(gone, set())
        self.assertIn("HTTP 500", err)
        self.assertEqual(len([path for method, path in self.requests if method == "DELETE"]), 2)  # one tag, the token


class Token(RegistryCase):
    def setUp(self):
        super().setUp()
        self.pins(f"app:{NEW}@{self.image('app', NEW)}")

    def test_deleted_after_a_failure(self):
        for fault in ("GET", "PUT", "redirect"):
            with self.subTest(fault):
                self.server.fault = fault
                code, _, err = self.run_keeper("apply")
                self.assertEqual(code, 1)
                self.assertIn("HTTP 307" if fault == "redirect" else "HTTP 500", err)
                self.assertEqual(self.tokens(), [])
                self.assertNotIn("/elsewhere", [path for _, path in self.requests])
        self.assertEqual(len(self.minted()), 3)

    def test_deleted_on_a_signal(self):
        self.server.fault = "hang"
        for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            with self.subTest(number):
                self.reached.clear()
                process = self.start("apply")
                self.assertTrue(self.reached.wait(LIMIT_S))
                self.assertEqual(len(self.tokens()), 1)
                process.send_signal(number)
                self.assertEqual(self.finish(process)[0], 128 + number)
                self.assertEqual(self.tokens(), [])

    def test_deleted_on_a_signal_while_minting(self):
        self.mode("mint-slow")
        process = self.start("apply")
        limit = time.monotonic() + LIMIT_S
        while not (self.dir / "minting").exists() and time.monotonic() < limit:
            time.sleep(0.02)
        self.assertEqual(len(self.tokens()), 1)
        process.send_signal(signal.SIGTERM)
        self.assertEqual(self.finish(process)[0], 128 + signal.SIGTERM)
        self.assertEqual(self.tokens(), [])
        self.assertEqual(self.requests, [("DELETE", "/api/v1/token")])

    def test_says_so_when_the_token_remains(self):
        for mode, fault in (("mint-mute", ""), ("", "token-stays")):
            with self.subTest(mode or fault):
                with self.db() as db:
                    db.execute("delete from access_token")
                self.mode(mode)
                self.server.fault = fault
                code, _, err = self.run_keeper("apply")
                self.assertEqual(code, 1)
                name = self.tokens()[0]
                self.assertIn(f"Temporary token '{name}' may remain", err)
                self.assertIn("Settings > Applications", err)

    def test_a_mint_that_is_cut_short_may_still_make_a_token(self):
        """The count is 0 when docker times out; Gitea, inside the container, can add the row a second later."""
        spec = importlib.util.spec_from_file_location("keep_pins", KEEPER)
        keeper = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(keeper)

        def docker(*args, **_kwargs):
            if "generate-access-token" in args:
                raise keeper.KeepError("docker exec: TimeoutExpired")
            return subprocess.CompletedProcess(args, 0, "0\n", "")

        seen = io.StringIO()
        with mock.patch.object(keeper, "docker", docker), mock.patch.object(keeper.signal, "signal"), \
                contextlib.redirect_stderr(seen):
            gitea = keeper.Gitea()
            self.assertRaises(keeper.KeepError, gitea.call, "GET", "/v2/")
            self.assertFalse(gitea.drop_token())
        self.assertRegex(seen.getvalue(), r"Temporary token 'keep-pins-\S+' may remain .*Settings > Applications")

    def leave_token(self, name, seconds):
        value = secrets.token_hex(20)
        with self.db() as db:
            db.execute("insert into access_token (uid, name, value, created_unix) values (1, ?, ?, ?)",
                       (name, value, int(time.time()) - seconds))
        return value

    def test_a_token_left_by_an_earlier_run(self):
        """As after a SIGKILL. apply still does its work, and fails until someone deletes the token."""
        self.leave_token("keep-pins-young", 60)
        self.leave_token("someone-elses", 9999)
        self.ok(self.run_keeper("apply"))
        self.assertEqual(self.run_keeper("verify")[2], "")
        value = self.leave_token("keep-pins-left", 700)
        for command, level, code in (("apply", "[ERROR]", 1), ("verify", "[WARN]", 0)):
            with self.subTest(command):
                got, out, err = self.run_keeper(command)
                self.assertEqual(got, code)
                self.assertRegex(err, re.escape(level) + r" Temporary token 'keep-pins-left' .*Settings > Applications")
                self.assertNotIn(value, out + err)
                self.assertNotIn("young", err)
                self.assertNotIn("someone", err)

    def test_one_run_at_a_time(self):
        self.server.fault = "hang"
        first = self.start("apply")
        self.assertTrue(self.reached.wait(LIMIT_S))
        pins = self.dir / "pins.txt"                             # install(1) gives the list a new inode
        text = pins.read_text()
        pins.unlink()
        pins.write_text(text)
        code, _, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("another keep-pins run is going on", err)
        self.assertEqual(len(self.minted()), 1)
        first.send_signal(signal.SIGKILL)                        # the lock goes with its process
        self.finish(first)
        self.release.set()
        self.server.fault = ""
        self.ok(self.run_keeper("apply"))

    def test_mint_refused(self):
        self.mode("mint-fails")
        code, out, err = self.run_keeper("apply")
        self.assertEqual(code, 1)
        self.assertIn("did not give a temporary token", err)
        self.assertNotIn("may remain", err)
        self.assertEqual(self.requests, [])


class Verify(RegistryCase):
    def warnings(self, pattern=PATTERN):
        code, _, err = self.run_keeper("verify", pattern)
        self.assertEqual(code, 0)
        self.assertEqual((self.requests, self.minted()), ([], []))
        return err

    def test_cover_rule(self):
        one = self.image("app", NEW)
        self.image("plain", NEW)
        self.image("plain", f"deploy-{NEW}")
        self.image("seed", "latest")
        self.pins(f"app:{NEW}@{one}")
        self.assertIn("no tag that holds this digest is kept", self.warnings())
        self.image("app", "deploy-any")
        self.pins(f"app:{NEW}@{one}", "seed:latest")
        self.assertEqual(self.warnings(), "")
        self.assertIn("[WARN]", self.warnings(BEFORE_PASTE))
        # Docker asks for the tag when the pin has no digest: a deploy- copy does not help it.
        self.pins(f"plain:{NEW}")
        self.assertIn("the cleanup rule does not keep this tag, and the pin has no digest", self.warnings())
        self.image("plain", OLD)
        self.pins(f"plain:{OLD}", f"plain:deploy-{NEW}")
        self.assertEqual(self.warnings(), "")
        self.pins(f"plain:{OLD}", "gone:latest")
        self.assertIn("gone:latest is not covered: the registry does not have this tag", self.warnings())

    def test_whole_tag_must_match(self):
        self.image("app", OLD + "-x")
        self.pins(f"app:{OLD}-x")
        self.assertIn("[WARN]", self.warnings())

    def test_says_that_the_list_is_incomplete(self):
        self.image("app", OLD)
        self.pins(f"app:{OLD}", problems=1)
        err = self.warnings()
        self.assertRegex(err, r"^\[WARN\] pin list \S+ is incomplete: .*\(1 problem\(s\)\)")
        self.assertEqual(len(err.splitlines()), 1)
        self.pins(f"app:{OLD}", problems=1, days=4)             # both reasons
        self.assertRegex(self.warnings(), r"is incomplete: .*; pin list \S+ is stale: ")

    def test_only_warns(self):
        self.image("app", OLD)
        self.pins(f"app:{OLD}", days=4)
        self.assertIn("stale", self.warnings())
        self.pins(f"app:{OLD}")
        self.assertIn("not a valid expression", self.warnings("(unclosed"))
        self.mode("db-fails")
        self.assertIn("database could not be read", self.warnings())
        (self.dir / "pins.txt").unlink()
        self.assertIn("[WARN] theOrg image pins not checked", self.warnings())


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


def frozen_tags():
    """The 22 tags of the fixed keep pattern in gitea.sh, with or without its deploy- part."""
    text = (ROOT / "d04/apps/gitea/gitea.sh").read_text()
    pattern = re.search(r"^GITEA_THEORG_KEEP_PATTERN='\((.*)\)'$", text, re.M).group(1)
    found = re.fullmatch(r"((?:[0-9a-f]{40}[0-9a-z-]*\|)+)(?:deploy-\.\+\|)?hostid-\[0-9\]\{8\}\(\\\.\[0-9\]\+\)\?", pattern)
    if not found:
        raise AssertionError("gitea.sh: GITEA_THEORG_KEEP_PATTERN is not the fixed text")
    return found.group(1).rstrip("|").split("|")


def unsafe(refs, frozen):
    """Pins without a digest whose tag Gitea's cleanup may delete."""
    return [ref for ref in refs if "@" not in ref
            and not re.fullmatch("|".join(["latest", "deploy-.+", *map(re.escape, frozen)]), ref.rsplit(":", 1)[1])]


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
                named |= set(re.findall(rf"theorg/(?:[a-z0-9._-]|{variable})+:(?:[0-9a-z._-]|{variable})+"
                                        r"(?:@sha256:[0-9a-f]{64})?", line, re.I))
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

    def test_a_pin_without_a_digest_has_a_tag_that_is_kept(self):
        frozen = frozen_tags()
        self.assertEqual(len(frozen), 22, "the keep pattern is fixed: pin by digest or as deploy-<tag> instead")
        self.assertEqual(unsafe(listed(self.out), frozen), [],
                         "pin name:<tag>@sha256:<digest>, or name:deploy-<tag> after gitea.sh keep-pins")

    def test_that_check_can_fail(self):
        frozen = frozen_tags()
        good = [f"{HOST}a:latest", f"{HOST}a:deploy-{NEW}", f"{HOST}a:{frozen[0]}", f"{HOST}a:{NEW}@{sha(b'x')}"]
        bad = [f"{HOST}a:{NEW}", f"{HOST}a:hostid-20260101", f"{HOST}a:{frozen[0]}-x", f"{HOST}a:latest-1"]
        self.assertEqual(unsafe(good + bad, frozen), bad)


if __name__ == "__main__":
    unittest.main()
