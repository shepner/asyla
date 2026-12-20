#!/usr/bin/env python3
"""Offline test of d06/apps/communications/intake_mail_watch.py (asyla #2380): what it reads from the mail
relay's metrics, how it counts over its readings (resets included), what it calls a problem, the status
file, and its install (stdlib unittest).

    python3 scripts/tests/test_intake_mail_watch.py </dev/null

No relay and no systemd: the relay is a stand-in http.server on 127.0.0.1 (an ephemeral port, its URL
given to the script), and install gets a fake runner and a temporary unit folder.

The metrics are in the text form of the relay's prometheus_client (theOrg communications
mail-relay/relay.py Metrics at 76fcb224, the pinned image): the Counter "mail_relay_messages" with the labels
caller and result, every known caller's series made at start at 0.0 (theOrg tests/test_mail_relay.py
asserts that text), and its _created series. Other callers carry addresses here on purpose (the relay's
never do), so the test proves none leaves the script.

The status file is checked against host-maintenance's own parser (runner/maint.py status_problems) when a
host-maintenance clone sits next to this one (projects/host-maintenance, or HOST_MAINTENANCE_DIR); else that
one test is skipped and the shape test still runs.
"""
from __future__ import annotations

import contextlib
import datetime as dt
import http.server
import importlib.util
import io
import json
import os
import re
import socket
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
APP = REPO / "d06" / "apps" / "communications"
_spec = importlib.util.spec_from_file_location("intake_mail_watch", APP / "intake_mail_watch.py")
iw = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(iw)
iw.URL = "http://127.0.0.1:9/never"   # never the real relay; each test that reads gives its stand-in

T = dt.datetime(2026, 12, 19, 18, 0, tzinfo=dt.timezone.utc)
CLOCK = [T]
iw.now = lambda: CLOCK[0]

RESULTS = ("sent", "upstream_temp", "upstream_perm", "auth_failed", "rate_limited", "refused_recipient",
           "refused_content")
STARTED = 1766160000.5        # the relay's _created for every series of one start
RESTARTED = 1766166600.25     # another start
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+")
ADDRESSES = ("visitor@example.org", "someone.else@example.net")


def metrics(intake=None, created=STARTED, others=True, caller=iw.CALLER):
    """The relay's /metrics text. `intake`: {result: value} of the intake caller (None: no such caller)."""
    lines = ["# HELP mail_relay_messages_total Messages by caller and outcome.",
             "# TYPE mail_relay_messages_total counter"]
    callers = {}
    if intake is not None:
        callers[caller] = {r: float(intake.get(r, 0)) for r in RESULTS}
    if others:
        callers["keycloak"] = {r: 4.0 if r == "rate_limited" else 0.0 for r in RESULTS}
        callers[ADDRESSES[0]] = {"rate_limited": 9.0}          # an address as a caller: never kept
    callers["unknown"] = {"auth_failed": 2.0}
    for c, values in callers.items():
        for r, v in values.items():
            lines.append(f'mail_relay_messages_total{{caller="{c}",result="{r}"}} {v}')
    for c, values in callers.items():
        for r in values:
            lines.append(f'mail_relay_messages_created{{caller="{c}",result="{r}"}} {created:.10e}')
    if others:
        lines += ["# TYPE mail_relay_upstream_login_ok gauge", "mail_relay_upstream_login_ok 1.0",
                  f'mail_relay_refused_content_total{{caller="{caller}",reason="to {ADDRESSES[1]}"}} 1.0',
                  f'mail_relay_messages_total{{caller="{caller}",result="{ADDRESSES[1]}"}} 3.0',
                  'mail_relay_svid_logins_total{caller="breeding-research-intake",result="ok"} 7.0']
    return "\n".join(lines) + "\n"


class Relay:
    """A stand-in relay /metrics on 127.0.0.1, an ephemeral port: set .body, .code or .delay per test."""

    def __init__(self, tc):
        relay = self
        self.body, self.code, self.delay = metrics({}), 200, 0.0

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):  # noqa: N802
                time.sleep(relay.delay)
                body = relay.body.encode()
                self.send_response(relay.code)
                self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, *a):
                pass

        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.url = f"http://127.0.0.1:{self.server.server_address[1]}/metrics"
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        tc.addCleanup(self.server.server_close)
        tc.addCleanup(self.server.shutdown)
        self.dir = Path(tc.enterContext(tempfile.TemporaryDirectory()))
        self.status = self.dir / "out" / "status.json"
        self.state = self.dir / "out" / "state.json"

    def run(self, intake=None, at=0, url=None, **kw):
        """One run `at` minutes after T, the relay serving `intake` when given. Returns the status data."""
        if intake is not None:
            self.body = metrics(intake, **kw)
        CLOCK[0] = T + dt.timedelta(minutes=at)
        return iw.run(self.status, self.state, url=url or self.url, timeout=1)

    def onfile(self):
        return json.loads(self.status.read_text()), json.loads(self.state.read_text())


def keys(problems):
    return [p["key"] for p in problems]


def closed_port_url():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return f"http://127.0.0.1:{port}/metrics"


class Parse(unittest.TestCase):
    def test_only_the_intake_callers_messages(self):
        got = iw.parse(metrics({"sent": 3, "rate_limited": 1}))
        self.assertEqual(set(got), set(RESULTS))
        self.assertEqual(got["sent"], [3.0, STARTED])
        self.assertEqual(got["rate_limited"], [1.0, STARTED])
        self.assertEqual(got["auth_failed"], [0.0, STARTED])

    def test_without_created_or_with_a_timestamp(self):
        text = (f'mail_relay_messages_total{{result="rate_limited",caller="{iw.CALLER}"}} 2.0 1766167200000\n'
                f'mail_relay_messages_total{{caller="{iw.CALLER}",result="sent"}} NaN\n'
                f'mail_relay_messages_total{{caller="{iw.CALLER}",result="sent2"}} -1\n'
                f'mail_relay_messages_total{{caller="{iw.CALLER}"}} 5\n'
                f'mail_relay_messages_total{{caller="x\\"{iw.CALLER}",result="sent"}} 5\n')
        self.assertEqual(iw.parse(text), {"rate_limited": [2.0, None]})

    def test_nothing(self):
        self.assertEqual(iw.parse(""), {})
        self.assertEqual(iw.parse(metrics(None)), {})


class Counting(unittest.TestCase):
    def setUp(self):
        self.relay = Relay(self)

    def test_growth_gives_a_warning(self):
        first = self.relay.run({"sent": 10, "rate_limited": 0})
        self.assertEqual(first["problems"], [])
        self.assertEqual(first["counts"], {r: 0 for r in RESULTS})   # a baseline only
        data = self.relay.run({"sent": 12, "rate_limited": 2}, at=5)
        self.assertEqual(data["counts"]["rate_limited"], 2)
        self.assertEqual(data["counts"]["sent"], 2)
        (p,) = data["problems"]
        self.assertEqual((p["key"], p["severity"]), ("rate-limited", "warn"))
        self.assertIn("refused 2 message(s) of breeding-research-intake", p["message"])
        self.assertIn("in the last 60 min", p["message"])
        # it stays until the growth is older than the window, then clears
        self.assertEqual(keys(self.relay.run(at=60)["problems"]), ["rate-limited"])
        self.assertEqual(self.relay.run(at=66)["problems"], [])

    def test_no_growth(self):
        self.relay.run({"sent": 10, "rate_limited": 3})
        for at in (5, 10, 15):
            data = self.relay.run({"sent": 10, "rate_limited": 3}, at=at)
            self.assertEqual(data["problems"], [])
            self.assertEqual(data["counts"]["rate_limited"], 0)
        self.assertEqual(len(self.relay.onfile()[1]["readings"]), 4)

    def test_a_reset_by_a_lower_value(self):
        self.relay.run({"sent": 10, "rate_limited": 5})
        data = self.relay.run({"sent": 2, "rate_limited": 1}, at=5)            # same _created
        self.assertEqual(data["counts"]["sent"], 2)
        self.assertEqual(data["counts"]["rate_limited"], 1)                     # never -4
        self.assertEqual(keys(data["problems"]), ["rate-limited"])
        self.relay.state.unlink()
        self.relay.run({"rate_limited": 5}, at=10)
        data = self.relay.run({"rate_limited": 0}, at=15)
        self.assertEqual(data["counts"]["rate_limited"], 0)
        self.assertEqual(data["problems"], [])
        data = self.relay.run({"rate_limited": 1}, at=20)                       # the new baseline is 0
        self.assertEqual(data["counts"]["rate_limited"], 1)
        self.assertTrue(all(n >= 0 for n in data["counts"].values()))

    def test_a_reset_by_a_changed_created(self):
        self.relay.run({"rate_limited": 1})
        data = self.relay.run({"rate_limited": 3}, at=5, created=RESTARTED)
        self.assertEqual(data["counts"]["rate_limited"], 3)                     # not 2: it started again at 0
        self.relay.state.unlink()
        self.relay.run({"rate_limited": 1})
        data = self.relay.run({"rate_limited": 1}, at=5, created=RESTARTED)
        self.assertEqual(data["counts"]["rate_limited"], 1)                     # one refusal since the restart
        data = self.relay.run({"rate_limited": 1}, at=10, created=RESTARTED)
        self.assertEqual(data["counts"]["rate_limited"], 1)                     # the restart is the baseline

    def test_state_older_than_the_window_is_pruned(self):
        self.relay.run({"rate_limited": 0})
        self.relay.run({"rate_limited": 1}, at=30)
        data = self.relay.run({"rate_limited": 1}, at=70)
        self.assertEqual(data["counts"]["rate_limited"], 0)
        self.assertEqual(data["problems"], [])
        times = [r["time"] for r in self.relay.onfile()[1]["readings"]]
        self.assertEqual(times, ["2026-12-19T18:30:00+00:00", "2026-12-19T19:10:00+00:00"])
        # everything older than the window: the next reading is a baseline only
        data = self.relay.run({"rate_limited": 9}, at=200)
        self.assertEqual(data["counts"]["rate_limited"], 0)
        self.assertEqual(len(self.relay.onfile()[1]["readings"]), 1)

    def test_a_broken_state_file_is_a_fresh_start(self):
        self.relay.state.parent.mkdir(parents=True)
        for broken in ("", "{", "[]", '{"readings": 3}',
                       '{"readings": [{"time": "nope", "series": {}}, {"time": "2026-12-19T17:59:00"}]}'):
            with self.subTest(broken):
                self.relay.state.write_text(broken)
                data = self.relay.run({"rate_limited": 4})
                self.assertEqual(data["problems"], [])
                self.assertEqual(len(self.relay.onfile()[1]["readings"]), 1)

    def test_the_window_option(self):
        self.relay.run({"rate_limited": 0})
        self.relay.run({"rate_limited": 1}, at=10)
        CLOCK[0] = T + dt.timedelta(minutes=20)
        data = iw.run(self.relay.status, self.relay.state, minutes=15, url=self.relay.url, timeout=1)
        self.assertEqual(data["window_minutes"], 15)
        self.assertEqual(data["counts"]["rate_limited"], 0)                     # 18:00 is outside 15 min


class Unreadable(unittest.TestCase):
    def setUp(self):
        self.relay = Relay(self)

    def test_an_unreachable_endpoint(self):
        self.relay.run({"rate_limited": 0})
        self.relay.run({"rate_limited": 2}, at=5)
        data = self.relay.run(at=10, url=closed_port_url())
        self.assertEqual(keys(data["problems"]), ["metrics-unreadable", "rate-limited"])
        p = data["problems"][0]
        self.assertEqual(p["severity"], "warn")
        self.assertIn("(ConnectionRefusedError)", p["message"])
        self.assertEqual(data["counts"]["rate_limited"], 2)                     # the kept readings still count
        self.assertEqual(len(self.relay.onfile()[1]["readings"]), 2)            # no reading for a failed read

    def test_each_way_it_fails(self):
        cases = {"http": dict(code=503, delay=0.0, why="HTTP 503"),
                 "timeout": dict(code=200, delay=2.0, why="timed out")}
        for name, c in cases.items():
            with self.subTest(name):
                self.relay.code, self.relay.delay = c["code"], c["delay"]
                self.relay.body = f"{ADDRESSES[0]} said no\n"
                data = self.relay.run(at=0)
                self.assertEqual(keys(data["problems"]), ["metrics-unreadable"])
                self.assertIn(f"({c['why']})", data["problems"][0]["message"])
                self.assertIsNone(EMAIL.search(self.relay.status.read_text()))

    def test_an_injected_fetch_that_raises(self):
        def fetch(url, timeout):
            raise RuntimeError(f"boom for {ADDRESSES[0]}")
        CLOCK[0] = T
        data = iw.run(self.relay.status, self.relay.state, fetch=fetch)
        self.assertEqual(keys(data["problems"]), ["metrics-unreadable"])
        self.assertIn("(RuntimeError)", data["problems"][0]["message"])
        self.assertIsNone(EMAIL.search(self.relay.status.read_text()))

    def test_too_large(self):
        self.relay.body = "#" * (iw.MAX_BYTES + 10)
        data = self.relay.run()
        self.assertIn("(ValueError)", data["problems"][0]["message"])

    def test_a_missing_series(self):
        # The relay makes every caller it knows at start, at 0 (relay.py Metrics): missing is never normal.
        self.relay.run({"rate_limited": 1})
        self.relay.body = metrics(None)
        data = self.relay.run(at=5)
        self.assertEqual(keys(data["problems"]), ["no-series"])
        self.assertIn("no mail_relay_messages_total series for the caller breeding-research-intake",
                      data["problems"][0]["message"])
        self.relay.body = ""
        self.assertEqual(keys(self.relay.run(at=10)["problems"]), ["no-series"])
        # back after a restart: everything it counted since then is new
        data = self.relay.run({"rate_limited": 2}, at=15, created=RESTARTED)
        self.assertEqual(data["counts"]["rate_limited"], 2)
        self.assertEqual(keys(data["problems"]), ["rate-limited"])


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
    """The shape host-maintenance's monitor reads ([[status]] intake-mail-watch, max_age_minutes 20)."""

    def setUp(self):
        self.relay = Relay(self)

    def written(self):
        self.relay.run({"rate_limited": 0})
        self.relay.run({"rate_limited": 3}, at=5)
        self.relay.run(at=10, url=closed_port_url())
        return self.relay.onfile()[0]

    def test_the_shape(self):
        data = self.written()
        self.assertEqual(set(data), {"time", "checker", "window_minutes", "counts", "problems"})
        self.assertEqual(data["checker"], "intake-mail-watch")
        self.assertEqual(data["window_minutes"], 60)
        self.assertEqual(data["time"], "2026-12-19T18:10:00+00:00")
        self.assertIsNotNone(dt.datetime.fromisoformat(data["time"]).tzinfo)
        self.assertEqual(set(data["counts"]), set(RESULTS))
        self.assertTrue(all(isinstance(n, int) for n in data["counts"].values()))
        for p in data["problems"]:
            self.assertEqual(set(p), {"key", "severity", "message"})
            self.assertEqual(p["severity"], "warn")
            self.assertTrue(p["key"] and p["message"])

    def test_host_maintenance_reads_it(self):
        maint = _maint()
        if maint is None:
            self.skipTest("no host-maintenance clone next to this one")
        data = self.written()
        entry = {"name": "intake-mail-watch", "host": "d06", "path": iw.STATUS, "max_age_minutes": 20}
        maint.now = lambda: (T + dt.timedelta(minutes=14)).astimezone()
        got = maint.status_problems({"status": [entry]}, "d06", {"status": {"intake-mail-watch": data}}, False)
        self.assertEqual(got, {f"status:intake-mail-watch:{p['key']}": ("warn", p["message"], 1)
                               for p in data["problems"]})
        self.assertEqual(sorted(got), ["status:intake-mail-watch:metrics-unreadable",
                                       "status:intake-mail-watch:rate-limited"])
        maint.now = lambda: (T + dt.timedelta(minutes=31)).astimezone()
        got = maint.status_problems({"status": [entry]}, "d06", {"status": {"intake-mail-watch": data}}, False)
        self.assertEqual(got["d06:status:intake-mail-watch:stale"][0], "urgent")


class NoAddress(unittest.TestCase):
    def test_no_email_address_in_any_output(self):
        relay = Relay(self)
        relay.body = metrics({"rate_limited": 0})
        outs = []
        for at, body, url in ((0, metrics({"rate_limited": 0}), relay.url),
                              (5, metrics({"rate_limited": 2}), relay.url),
                              (10, metrics(None), relay.url),
                              (15, f"refused {ADDRESSES[0]}\n", closed_port_url())):
            relay.body = body
            CLOCK[0] = T + dt.timedelta(minutes=at)
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = iw.main(["run", "--status", str(relay.status), "--url", url])
            self.assertEqual(rc, 0)
            outs += [out.getvalue(), err.getvalue(), relay.status.read_text(), relay.state.read_text()]
        self.assertEqual(outs[-4].strip(), "intake-mail-watch: 2 problem(s): metrics-unreadable, rate-limited")
        for text in outs:
            self.assertIsNone(EMAIL.search(text), text)
            self.assertNotIn("example.", text)
            self.assertNotIn("keycloak", text)                                  # no other caller either

    def test_an_unwritable_status_file_is_an_error(self):
        relay = Relay(self)
        blocker = relay.dir / "file"
        blocker.write_text("")
        err = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
            rc = iw.main(["run", "--status", str(blocker / "status.json"), "--url", relay.url])
        self.assertEqual(rc, 1)
        self.assertIn("status file not written", err.getvalue())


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
        return iw.install(self.dir, user="docker", runner=self.runner)

    def test_units_are_filled_in(self):
        u = iw.units("docker", Path("/home/docker/scripts/d06/apps/communications/intake_mail_watch.py"))
        self.assertEqual(set(u), {"intake-mail-watch.service", "intake-mail-watch.timer"})
        self.assertIn("\nUser=docker\n", u["intake-mail-watch.service"])
        self.assertIn("\nExecStart=/home/docker/scripts/d06/apps/communications/intake_mail_watch.py run\n",
                      u["intake-mail-watch.service"])
        self.assertIn("\nRequiresMountsFor=/mnt/docker\n", u["intake-mail-watch.service"])
        self.assertNotRegex(u["intake-mail-watch.service"], r"@[A-Z]+@")
        self.assertIn("\nOnCalendar=*:0/5\n", u["intake-mail-watch.timer"])
        self.assertTrue(os.access(APP / "intake_mail_watch.py", os.X_OK), "ExecStart runs the script itself")

    def test_install_writes_only_what_differs(self):
        enable = ["sudo", "systemctl", "enable", "--now", "intake-mail-watch.timer"]
        reload = ["sudo", "systemctl", "daemon-reload"]
        self.assertEqual(self.install(), ["intake-mail-watch.service", "intake-mail-watch.timer"])
        self.assertEqual(self.calls[-2:], [reload, enable])
        self.assertEqual(self.install(), [])
        self.assertEqual(self.calls, [enable])
        (self.dir / "intake-mail-watch.timer").write_text("old\n")
        self.assertEqual(self.install(), ["intake-mail-watch.timer"])
        self.assertEqual([c[:2] for c in self.calls], [["sudo", "install"], ["sudo", "systemctl"],
                                                       ["sudo", "systemctl"]])

    def test_install_and_remove_refuse_root_and_other_hosts(self):
        geteuid, hostname = iw.os.geteuid, iw.socket.gethostname
        try:
            iw.os.geteuid, iw.socket.gethostname = (lambda: 0), (lambda: "d06")
            self.assertIn("not as root", iw.refuse_here("install"))
            iw.os.geteuid, iw.socket.gethostname = (lambda: 1000), (lambda: "test01.asyla.org")
            self.assertIn("not d06", iw.refuse_here("remove"))
            iw.socket.gethostname = lambda: "d03"
            self.assertIn("not d06", iw.refuse_here("install"))
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(iw.main(["install"]), 1)
                self.assertEqual(iw.main(["remove"]), 1)
            iw.socket.gethostname = lambda: "d06.asyla.org"
            self.assertIsNone(iw.refuse_here("install"))
        finally:
            iw.os.geteuid, iw.socket.gethostname = geteuid, hostname


if __name__ == "__main__":
    unittest.main(verbosity=1)
