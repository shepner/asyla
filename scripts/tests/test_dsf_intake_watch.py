#!/usr/bin/env python3
"""Offline test of d03/apps/breeding-research/dsf_intake_watch.py (asyla #2380): what it counts in the logs,
what it calls a problem, the status file, and its install (stdlib unittest).

    python3 scripts/tests/test_dsf_intake_watch.py </dev/null

No Docker and no systemd: `docker` is a stand-in script run as [sys.executable, fake_docker.py, spec.json],
and install gets a fake runner and a temporary unit folder.

The Caddy lines are in the JSON form Caddy writes when its stderr is not a terminal (a container), with the
fields projects/caddy dsftarpit/dsftarpit.go logVerdict gives zap: key, score, held, held_key (max_keys for
a full table); logger is the module ID http.handlers.dsf_tarpit. The intake_limit lines are in the format of
breeding-research's launch PR, not merged when this was written. Client addresses are documentation ranges.

The status file is checked against host-maintenance's own parser (runner/maint.py status_problems) when a
host-maintenance clone sits next to this one (projects/host-maintenance, or HOST_MAINTENANCE_DIR); else that
one test is skipped and the shape test still runs.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import importlib.util
import io
import json
import os
import re
import sys
import tempfile
import unittest
from collections import Counter
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
APP = REPO / "d03" / "apps" / "breeding-research"
_spec = importlib.util.spec_from_file_location("dsf_intake_watch", APP / "dsf_intake_watch.py")
dw = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(dw)
dw.DOCKER = ["/nonexistent/docker"]   # never the real CLI; each test that runs gives its stand-in
REAL_FIREWALL = dw.FIREWALL
dw.FIREWALL = [sys.executable, "-c", ""]   # never sudo; a check that passes, but in class Firewall

T = dt.datetime(2026, 12, 19, 18, 0, tzinfo=dt.timezone.utc)
dw.now = lambda: T

# An IPv4 dotted quad or an IPv6 address with at least three groups: neither may leave the script.
IP = re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b|\b[0-9a-f]{1,4}(?::[0-9a-f]{0,4}){2,7}\b", re.I)

FAKE_DOCKER = r'''
import json, sys, time
spec = json.load(open(sys.argv[1]))
args = sys.argv[2:]
assert args[:2] == ["logs", "--since"] and args[2].endswith("s") and len(args) == 4, args
c = spec.get(args[3])
if c is None:
    sys.stderr.write("Error response from daemon: No such container: " + args[3] + "\n")
    sys.exit(1)
for line in c.get("lines", []):
    print(line, flush=True)
if c.get("stderr"):
    sys.stderr.write(c["stderr"] + "\n")
    sys.stderr.flush()
time.sleep(c.get("sleep", 0))
sys.exit(c.get("rc", 0))
'''


def caddy(msg, key="203.0.113.7", level="info", **extra):
    """One dsf_tarpit line as Caddy's JSON logger writes it."""
    fields = {"score": 241, "held": 0, "held_key": 0} if "table full" not in msg else {"max_keys": 50000}
    return json.dumps({"level": level, "ts": 1766167200.123456, "logger": "http.handlers.dsf_tarpit",
                       "msg": msg, "key": key, **fields, **extra})


DELAY = caddy("dsf_tarpit: key entered delay band")
OVER = caddy("dsf_tarpit: key over hard limit; refusing", key="2001:db8:5:6::", level="warn")
FULL = caddy("dsf_tarpit: key table full; refusing new keys", key="198.51.100.23", level="warn")
NOISE = json.dumps({"level": "info", "ts": 1766167200.2, "logger": "tls", "msg": "certificate obtained",
                    "identifier": "dsf-intake.asyla.org"})


def refused(scope, window="h", retry="120"):
    return f"intake_limit refused scope={scope} window={window} retry_after={retry}"


def delaying(limit, window="min", delay="2.5"):
    return f"intake_limit delaying scope=global limit={limit} window={window} delay={delay}"


def counts(lines, kind):
    c = Counter()
    for line in lines:
        dw.count_line(line, kind, c)
    return dict(c)


def keys(problems):
    return [p["key"] for p in problems]


class Docker:
    """A stand-in docker CLI for one test: run(spec) is dw.run with it, in a temporary folder."""

    def __init__(self, tc):
        self.dir = Path(tc.enterContext(tempfile.TemporaryDirectory()))
        (self.dir / "fake_docker.py").write_text(FAKE_DOCKER)
        self.status = self.dir / "out" / "status.json"

    def cmd(self, spec):
        (self.dir / "spec.json").write_text(json.dumps(spec))
        return [sys.executable, str(self.dir / "fake_docker.py"), str(self.dir / "spec.json")]

    def run(self, spec, **kw):
        data = dw.run(self.status, docker=self.cmd(spec), **kw)
        return data, json.loads(self.status.read_text()), self.status.read_text()


def spec(caddy_lines=(), page_lines=()):
    return {dw.CADDY: {"lines": list(caddy_lines)}, dw.INTAKE[0]: {"lines": list(page_lines)}}


class Tarpit(unittest.TestCase):
    def test_each_caddy_json_line_counts_once(self):
        self.assertEqual(counts([DELAY, DELAY, OVER, FULL, NOISE], "caddy"),
                         {"delay_band": 2, "over_hard": 1, "table_full": 1})

    def test_a_kind_is_looked_for_only_in_its_own_container(self):
        self.assertEqual(counts([DELAY, OVER, FULL], "intake"), {})
        self.assertEqual(counts([refused("global_message"), delaying("global_model")], "caddy"), {})

    def test_the_messages_are_the_handlers(self):
        # The texts dsftarpit.go logs, when that clone is here: a rename there must fail this test.
        go = REPO.parent / "caddy" / "dsftarpit" / "dsftarpit.go"
        if not go.exists():
            self.skipTest(f"{go} not here")
        src = go.read_text()
        for text in dw.TARPIT:
            self.assertIn(f'"{text}"', src)


class IntakeLimit(unittest.TestCase):
    def test_every_known_scope_counts_under_its_own_name(self):
        got = counts([refused(s) for s in sorted(dw.SCOPES)], "intake")
        self.assertEqual(got, {f"refused:{s}": 1 for s in dw.SCOPES})
        self.assertEqual(len(dw.SCOPES), 15)

    def test_every_window_and_retry_form(self):
        lines = [refused("address_form", "min", "30"), refused("db_capture", "day", "none"),
                 refused("db_code_resend", "any", "none")]
        self.assertEqual(counts(lines, "intake"),
                         {"refused:address_form": 1, "refused:db_capture": 1, "refused:db_code_resend": 1})

    def test_delaying_counts_by_its_limit(self):
        got = counts([delaying("global_message"), delaying("global_message", "h", "10.0"),
                      delaying("global_new_conversation")], "intake")
        self.assertEqual(got, {"delaying:global_message": 2, "delaying:global_new_conversation": 1})

    def test_an_unknown_scope_still_counts_but_never_by_its_text(self):
        got = counts([refused("global_brand_new"), refused("address_brand_new"), refused("GLOBAL_MESSAGE"),
                      "intake_limit refused window=h retry_after=none", refused("203.0.113.9"),
                      delaying("weird_limit"), delaying("global_x")], "intake")
        self.assertEqual(got, {"refused:global_other": 1, "refused:other": 3, "refused:global_message": 1,
                               "delaying:other": 1, "delaying:global_other": 1})

    def test_a_line_inside_a_json_log_or_with_a_prefix(self):
        lines = [json.dumps({"level": "WARNING", "msg": refused("global_model")}),
                 "2026-12-19 18:00:00,123 WARNING intake " + refused("address_lookup"),
                 "intake_limits refused scope=global_model", "intake_limit allowed scope=global_model"]
        self.assertEqual(counts(lines, "intake"), {"refused:global_model": 1, "refused:address_lookup": 1})


class Problems(unittest.TestCase):
    def judge(self, **c):
        return dw.problems_of(Counter(c), {}, 60)

    def test_nothing_is_no_problem(self):
        self.assertEqual(dw.problems_of(Counter(), {}, 60), [])

    def test_any_tarpit_refusal_or_full_table(self):
        self.assertEqual(keys(self.judge(over_hard=1)), ["tarpit-refusing"])
        self.assertEqual(keys(self.judge(table_full=1)), ["tarpit-table-full"])

    def test_delay_band_over_five(self):
        self.assertEqual(self.judge(delay_band=dw.DELAY_MAX), [])
        (p,) = self.judge(delay_band=dw.DELAY_MAX + 1)
        self.assertEqual(p["key"], "tarpit-delaying")
        self.assertIn("6 client(s)", p["message"])

    def test_any_global_refusal_or_delaying(self):
        (p,) = self.judge(**{"refused:global_tarpit": 1, "refused:global_other": 2})
        self.assertEqual(p["key"], "limit-global-refused")
        self.assertIn("3 request(s)", p["message"])
        self.assertIn("global_other 2, global_tarpit 1", p["message"])
        (p,) = self.judge(**{"delaying:global_message": 1})
        self.assertEqual(p["key"], "limit-global-delaying")

    def test_per_address_db_and_other_refusals_over_twenty(self):
        under = {"refused:address_message": 10, "refused:db_code_resend": 5, "refused:other": 5}
        self.assertEqual(self.judge(**under), [])
        (p,) = self.judge(**{**under, "refused:other": 6})
        self.assertEqual(p["key"], "limit-refused")
        self.assertIn("21 request(s)", p["message"])
        # global refusals are not part of that sum
        self.assertEqual(keys(self.judge(**under, **{"refused:global_message": 30})), ["limit-global-refused"])

    def test_model_cap_and_address_tarpit_count_at_the_threshold(self):
        # global_model holds and refuses no one: no ticket at once, only past REFUSED_MAX with the rest
        self.assertEqual(self.judge(**{"refused:global_model": 1}), [])
        under = {"refused:global_model": 10, "refused:address_tarpit": 10}
        self.assertEqual(self.judge(**under), [])
        (p,) = self.judge(**{**under, "refused:address_tarpit": 11})
        self.assertEqual(p["key"], "limit-refused")
        self.assertIn("address_tarpit 11, global_model 10", p["message"])
        self.assertEqual(counts([refused("address_tarpit", "any", "30")], "intake"), {"refused:address_tarpit": 1})

    def test_every_problem_is_a_warn(self):
        found = dw.problems_of(Counter({"over_hard": 1, "table_full": 1, "delay_band": 9,
                                        "refused:global_message": 1, "delaying:global_model": 1,
                                        "refused:address_form": 50}),
                               {dw.CADDY: "exit 1"}, 60)
        self.assertEqual(keys(found), [f"logs:{dw.CADDY}", "tarpit-refusing", "tarpit-table-full",
                                       "tarpit-delaying", "limit-global-refused", "limit-global-delaying",
                                       "limit-refused"])
        self.assertEqual({p["severity"] for p in found}, {"warn"})


class Firewall(unittest.TestCase):
    """`dsf-intake-firewall check` in each run (asyla #2505): its failure is the one urgent problem."""

    def problem(self, code, **kw):
        return dw.firewall_problem([sys.executable, "-c", code], **kw)

    def test_the_command_is_the_installed_check(self):
        self.assertEqual(REAL_FIREWALL, ["sudo", "-n", "/usr/local/sbin/dsf-intake-firewall", "check"])

    def test_a_clean_check_is_no_problem(self):
        self.assertEqual(self.problem(""), [])

    def test_every_other_end_is_urgent(self):
        say = "the chain DSF-INTAKE is missing or not as it should be"
        cases = {
            "missing": (self.problem(f"import sys; print({say!r}); sys.exit(1)"), say),
            "stderr": (self.problem("import sys; sys.exit('sudo: a password is required')"), "a password is required"),
            "silent": (self.problem("import sys; sys.exit(3)"), "exit 3"),
            "slow": (self.problem("import time; time.sleep(30)", timeout=1), "timed out after 1 s"),
            "none": (dw.firewall_problem(["/nonexistent/sudo"]), "did not start (FileNotFoundError)"),
        }
        for name, (got, why) in cases.items():
            with self.subTest(name):
                (p,) = got
                self.assertEqual((p["key"], p["severity"]), ("firewall", "urgent"))
                self.assertIn(why, p["message"])
                self.assertIn("breeding-research.sh intake-firewall", p["message"])
                self.assertIsNone(IP.search(p["message"]))

    def test_run_writes_it_first_and_the_monitor_reads_it_as_urgent(self):
        docker, clean = Docker(self), dw.FIREWALL
        dw.FIREWALL = [sys.executable, "-c", "import sys; print('INPUT does not have the rule'); sys.exit(1)"]
        try:
            data, onfile, _ = docker.run(spec([OVER]))
        finally:
            dw.FIREWALL = clean
        self.assertEqual(onfile, data)
        self.assertEqual([(p["key"], p["severity"]) for p in data["problems"]],
                         [("firewall", "urgent"), ("tarpit-refusing", "warn")])
        maint = _maint()
        if maint is None:
            self.skipTest("no host-maintenance clone next to this one")
        maint.now = lambda: T.astimezone() + dt.timedelta(minutes=4)
        entry = {"name": "dsf-intake-watch", "host": "d03", "path": dw.STATUS, "max_age_minutes": 20}
        got = maint.status_problems({"status": [entry]}, "d03", {"status": {"dsf-intake-watch": data}}, False)
        self.assertEqual(got["status:dsf-intake-watch:firewall"][0], "urgent")


class Run(unittest.TestCase):
    def setUp(self):
        self.docker = Docker(self)

    def test_empty_logs_write_a_clean_status(self):
        data, onfile, _ = self.docker.run(spec())
        self.assertEqual(onfile, data)
        self.assertEqual(onfile, {"time": "2026-12-19T18:00:00+00:00", "checker": "dsf-intake-watch",
                                  "window_minutes": 60, "counts": {}, "problems": []})

    def test_both_containers_are_counted_with_the_window(self):
        data, _, _ = self.docker.run(spec([DELAY, OVER, NOISE], [refused("global_message"), DELAY]), minutes=15)
        self.assertEqual(data["counts"], {"delay_band": 1, "over_hard": 1, "refused:global_message": 1})
        self.assertEqual(keys(data["problems"]), ["tarpit-refusing", "limit-global-refused"])
        self.assertIn("in the last 15 min", data["problems"][0]["message"])
        self.assertEqual(data["window_minutes"], 15)

    def test_a_failed_docker_logs_is_a_problem_each_way(self):
        cases = {
            "exit": ({dw.CADDY: {"lines": [OVER], "rc": 125, "stderr": "Error: dial 203.0.113.1:2376"}},
                     "exit 125"),
            "missing": ({dw.CADDY: None}, "no such container"),
            "timeout": ({dw.CADDY: {"lines": [DELAY], "sleep": 30}}, "timed out after 1 s"),
        }
        for name, (failing, why) in cases.items():
            with self.subTest(name):
                s = {**spec(page_lines=[refused("global_message")]), **failing}
                data, _, text = self.docker.run(s, timeout=1)
                self.assertEqual(keys(data["problems"]), [f"logs:{dw.CADDY}", "limit-global-refused"])
                self.assertIn(f"({why})", data["problems"][0]["message"])
                self.assertEqual(data["problems"][0]["severity"], "warn")
                # a failed read counts nothing of its lines; the other container still counts
                self.assertEqual(data["counts"], {"refused:global_message": 1})
                self.assertIsNone(IP.search(text), text)

    def test_the_page_missing_too(self):
        data, _, _ = self.docker.run({})
        self.assertEqual(keys(data["problems"]), [f"logs:{dw.INTAKE[0]}", f"logs:{dw.CADDY}"])   # sorted

    def test_docker_that_cannot_start(self):
        got, why = dw.read_logs(dw.CADDY, "caddy", 60, ["/nonexistent/docker"])
        self.assertEqual((got, why), (None, "docker did not start (FileNotFoundError)"))

    def test_no_address_leaves_the_script(self):
        ips = ["203.0.113.7", "198.51.100.23", "2001:db8:5:6::", "2001:db8::1"]
        cl = [caddy("dsf_tarpit: key entered delay band", key=ip) for ip in ips] * 2
        cl += [caddy("dsf_tarpit: key over hard limit; refusing", key=ip, level="warn") for ip in ips]
        cl += [caddy("dsf_tarpit: key table full; refusing new keys", key=ip, level="warn") for ip in ips]
        pl = [f"{ip} - intake_limit refused scope=address_message window=h retry_after=60 client={ip}"
              for ip in ips] * 6
        pl += [refused(ip) for ip in ips] + [refused(f"global_{ip}") for ip in ips] + [delaying(ips[0])]
        out, err = io.StringIO(), io.StringIO()
        dw.DOCKER = self.docker.cmd(spec(cl, pl))
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = dw.main(["run", "--status", str(self.docker.status)])
        finally:
            dw.DOCKER = ["/nonexistent/docker"]
        self.assertEqual(rc, 0)
        text = self.docker.status.read_text()
        data = json.loads(text)
        self.assertEqual(keys(data["problems"]), ["tarpit-refusing", "tarpit-table-full", "tarpit-delaying",
                                                  "limit-global-refused", "limit-global-delaying",
                                                  "limit-refused"])
        self.assertEqual(data["counts"]["refused:address_message"], 24)
        self.assertEqual(data["counts"]["refused:other"], 4)
        self.assertEqual(data["counts"]["refused:global_other"], 4)
        for where in (text, out.getvalue(), err.getvalue()):
            self.assertIsNone(IP.search(where), where)
            self.assertNotIn("2001:db8", where)
        self.assertEqual(out.getvalue().strip(), "dsf-intake-watch: 6 problem(s): tarpit-refusing, "
                         "tarpit-table-full, tarpit-delaying, limit-global-refused, limit-global-delaying, "
                         "limit-refused")

    def test_an_unwritable_status_file_is_an_error(self):
        dw.DOCKER = self.docker.cmd(spec())
        blocker = self.docker.dir / "file"
        blocker.write_text("")
        err = io.StringIO()
        try:
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
                rc = dw.main(["run", "--status", str(blocker / "status.json")])
        finally:
            dw.DOCKER = ["/nonexistent/docker"]
        self.assertEqual(rc, 1)
        self.assertIn("status file not written", err.getvalue())


def _maint():
    base = Path(os.environ.get("HOST_MAINTENANCE_DIR") or REPO.parent / "host-maintenance")
    script = base / "runner" / "maint.py"
    if not script.exists():
        return None
    spec_ = importlib.util.spec_from_file_location("maint", script)
    mod = importlib.util.module_from_spec(spec_)
    spec_.loader.exec_module(mod)
    return mod


class StatusFile(unittest.TestCase):
    """The shape host-maintenance's monitor reads ([[status]] dsf-intake-watch, max_age_minutes 20)."""

    def written(self, s):
        return Docker(self).run(s)[1]

    def test_the_shape(self):
        data = self.written(spec([OVER], [refused("global_message")]))
        self.assertEqual(set(data), {"time", "checker", "window_minutes", "counts", "problems"})
        written = dt.datetime.fromisoformat(data["time"])
        self.assertIsNotNone(written.tzinfo)
        for p in data["problems"]:
            self.assertEqual(set(p), {"key", "severity", "message"})
            self.assertEqual(p["severity"], "warn")
            self.assertTrue(p["key"] and p["message"])

    def test_host_maintenance_reads_it(self):
        maint = _maint()
        if maint is None:
            self.skipTest("no host-maintenance clone next to this one")
        data = self.written({dw.CADDY: {"lines": [OVER, FULL]}})   # and no page container
        maint.now = lambda: T.astimezone() + dt.timedelta(minutes=4)
        entry = {"name": "dsf-intake-watch", "host": "d03", "path": dw.STATUS, "max_age_minutes": 20}
        got = maint.status_problems({"status": [entry]}, "d03", {"status": {"dsf-intake-watch": data}}, False)
        self.assertEqual(got, {f"status:dsf-intake-watch:{p['key']}": ("warn", p["message"], 1)
                               for p in data["problems"]})
        self.assertEqual(len(got), 3)   # logs: of the missing page, tarpit-refusing, tarpit-table-full
        maint.now = lambda: T.astimezone() + dt.timedelta(minutes=21)
        got = maint.status_problems({"status": [entry]}, "d03", {"status": {"dsf-intake-watch": data}}, False)
        self.assertEqual(got["d03:status:dsf-intake-watch:stale"][0], "urgent")


class Install(unittest.TestCase):
    def setUp(self):
        self.dir = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.calls = []

    def runner(self, cmd, **kw):
        self.calls.append(cmd)
        if cmd[:2] == ["sudo", "install"]:
            self.assertEqual(cmd[-2], "/dev/stdin")
            Path(cmd[-1]).write_bytes(kw["input"])

    def install(self):
        self.calls = []
        return dw.install(self.dir, user="docker", runner=self.runner)

    def test_units_are_filled_in(self):
        u = dw.units("docker", Path("/home/docker/asyla/d03/apps/breeding-research/dsf_intake_watch.py"))
        self.assertEqual(set(u), {"dsf-intake-watch.service", "dsf-intake-watch.timer"})
        self.assertIn("\nUser=docker\n", u["dsf-intake-watch.service"])
        self.assertIn("\nExecStart=/home/docker/asyla/d03/apps/breeding-research/dsf_intake_watch.py run\n",
                      u["dsf-intake-watch.service"])
        self.assertNotRegex(u["dsf-intake-watch.service"], r"@[A-Z]+@")
        self.assertIn("\nOnCalendar=*:0/5\n", u["dsf-intake-watch.timer"])
        self.assertTrue(os.access(APP / "dsf_intake_watch.py", os.X_OK), "ExecStart runs the script itself")

    def test_install_writes_only_what_differs(self):
        enable = ["sudo", "systemctl", "enable", "--now", "dsf-intake-watch.timer"]
        reload = ["sudo", "systemctl", "daemon-reload"]
        self.assertEqual(self.install(), ["dsf-intake-watch.service", "dsf-intake-watch.timer"])
        self.assertEqual(self.calls[-2:], [reload, enable])
        self.assertEqual(self.install(), [])
        self.assertEqual(self.calls, [enable])
        (self.dir / "dsf-intake-watch.timer").write_text("old\n")
        self.assertEqual(self.install(), ["dsf-intake-watch.timer"])
        self.assertEqual([c[:2] for c in self.calls], [["sudo", "install"], ["sudo", "systemctl"],
                                                       ["sudo", "systemctl"]])

    def test_install_and_remove_refuse_root_and_other_hosts(self):
        geteuid, hostname = dw.os.geteuid, dw.socket.gethostname
        try:
            dw.os.geteuid, dw.socket.gethostname = (lambda: 0), (lambda: "d03")
            self.assertIn("not as root", dw.refuse_here("install"))
            dw.os.geteuid, dw.socket.gethostname = (lambda: 1000), (lambda: "test01.asyla.org")
            self.assertIn("not d03", dw.refuse_here("remove"))
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(dw.main(["install"]), 1)
            dw.socket.gethostname = lambda: "d03.asyla.org"
            self.assertIsNone(dw.refuse_here("install"))
        finally:
            dw.os.geteuid, dw.socket.gethostname = geteuid, hostname


if __name__ == "__main__":
    unittest.main(verbosity=1)
