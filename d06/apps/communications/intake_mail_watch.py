#!/usr/bin/env python3
"""intake-mail watch (asyla #2380): the mail relay's refusals of the dog-info page's code emails, from the
relay's own metrics, into the status file that host-maintenance's monitor reads ([[status]] intake-mail-watch,
config/maintenance.toml). One switch:

  run      what intake-mail-watch.timer does every 5 minutes: read the metrics once, add the reading to
           state.json, count the last WINDOW minutes, write status.json. Safe by hand at any time
  status   the timer and the last status.json. Changes nothing
  install  install and start the timer, once the operator has approved its schedule for d06. Nothing else
           installs it. Idempotent: a unit is written only when it differs
  remove   stop and remove the timer

It runs as the user docker, needs only Python's standard library, reads one URL on loopback and handles no
secret.

What `run` reads: GET http://127.0.0.1:9116/metrics, the relay's /metrics (compose.yml publishes it on
127.0.0.1 only), with a short timeout. Of all that, only two series of the caller breeding-research-intake
(the dog-info page's backend, which sends the sign-in codes):
  mail_relay_messages_total{caller="breeding-research-intake",result="<result>"}     the count
  mail_relay_messages_created{caller="breeding-research-intake",result="<result>"}   when it started
theOrg communications mail-relay/relay.py (Metrics, at the pinned image's commit 76fcb224): a Counter
"mail_relay_messages" with the labels caller and result, in the relay's own CollectorRegistry, so there is
no process_start_time; the _created series is the restart marker. The relay makes every known caller's
series at start, at 0, one per result in RESULTS: sent, upstream_temp, upstream_perm, auth_failed,
rate_limited, refused_recipient, refused_content. A result is kept only when it is a plain lower-case word.

A counter reset is a value that went down, or a changed _created (the relay restarted between two
readings). It is never a negative increase: the series started again at 0, so the new value is what it
counted since the restart, and the new reading is the baseline from then on. The first reading (no
state, or all of it older than the window) is only a baseline.

The problems it writes, all "warn" (a work item, never mail; operator: urgent only for action needed now):
  rate-limited        result="rate_limited" grew in the window. The relay counts both of its limits
                      under it: the caller's (20 an hour, 100 a day) and one recipient's (3 an hour, 5 a
                      day), theOrg mail-relay-clients.toml [clients.breeding-research-intake]. Each is a
                      code email not sent
  metrics-unreadable  the GET failed (refused, timed out, not 200, too large). Nothing is counted for it
  no-series           the metrics were read, but the caller has no _total series. The relay creates every
                      caller's series at start, before any message, so this is never normal: the running
                      relay does not know the caller (its clients file) or the metric was renamed
A problem clears by itself once its readings are older than the window.

Never an address or a message: the relay's metrics carry neither, and only this caller's counts per
result leave this script, into the state and the status file.
"""
from __future__ import annotations

import argparse
import datetime as dt
import getpass
import json
import math
import os
import re
import socket
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

HOST = "d06"
NAME = "intake-mail-watch"
DIR = "/mnt/docker/IntakeMailWatch"
STATUS = f"{DIR}/status.json"
STATE = f"{DIR}/state.json"
URL = "http://127.0.0.1:9116/metrics"   # the relay's, on loopback only (compose.yml, mail-relay ports)
FETCH_TIMEOUT = 5                       # seconds: one GET on loopback
MAX_BYTES = 4 * 1024 * 1024             # a /metrics larger than this is not the relay's
WINDOW_MINUTES = 60   # longer than the monitor's 15 minutes plus the timer's 5, so no refusal falls between
CALLER = "breeding-research-intake"
TOTAL = "mail_relay_messages_total"
CREATED = "mail_relay_messages_created"
HERE = Path(__file__).resolve().parent
SYSTEMD_DIR = Path("/etc/systemd/system")
UNITS = (f"{NAME}.service", f"{NAME}.timer")

SAMPLE = re.compile(r"^([a-zA-Z_:][a-zA-Z0-9_:]*)\{(.*)\}\s+(\S+)(?:\s+\S+)?\s*$")
LABEL = re.compile(r'([a-zA-Z_][a-zA-Z0-9_]*)="((?:[^"\\]|\\.)*)"')
RESULT = re.compile(r"[a-z][a-z_]{0,39}")


# ---- reading -----------------------------------------------------------------------------------------


def fetch_metrics(url: str, timeout: float) -> str:
    """The text of `url`, or an exception. No proxy: the relay is on loopback."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(url, timeout=timeout) as r:
        body = r.read(MAX_BYTES + 1)
    if len(body) > MAX_BYTES:
        raise ValueError("larger than 4 MiB")
    return body.decode("utf-8")


def why_failed(e: BaseException) -> str:
    """The failure's kind only (never a response body)."""
    if isinstance(e, urllib.error.HTTPError):
        e.close()   # its body is never read
        return f"HTTP {e.code}"
    if isinstance(e, urllib.error.URLError):
        e = e.reason if isinstance(e.reason, BaseException) else e
    if isinstance(e, (socket.timeout, TimeoutError)):
        return "timed out"
    return type(e).__name__


def parse(text: str) -> dict[str, list]:
    """{result: [total, created or None]} of CALLER's series; other callers and metrics are not kept."""
    totals, created = {}, {}
    for line in text.splitlines():
        if not (line.startswith(TOTAL + "{") or line.startswith(CREATED + "{")):
            continue
        m = SAMPLE.match(line)
        if not m:
            continue
        name, labels, value = m.groups()
        lab = dict(LABEL.findall(labels))
        result = lab.get("result", "")
        if lab.get("caller") != CALLER or not RESULT.fullmatch(result):
            continue
        try:
            v = float(value)
        except ValueError:
            continue
        if math.isnan(v) or math.isinf(v) or v < 0:
            continue
        (totals if name == TOTAL else created)[result] = v
    return {r: [v, created.get(r)] for r, v in totals.items()}


def increase(prev: dict, cur: dict) -> dict[str, float]:
    """Per result, how much each series grew from `prev` to `cur` (two readings' series). A reset (lower, or
    another _created) or a series new in `cur` counts its whole value: every series starts at 0."""
    out = {}
    for result, (value, created) in cur.items():
        before = prev.get(result)
        if before is None:
            out[result] = value
            continue
        old, old_created = before
        reset = value < old or (created is not None and old_created is not None and created != old_created)
        out[result] = value if reset else value - old
    return out


def window_counts(readings: list[dict]) -> dict[str, int]:
    """Per result, the growth over the readings (oldest first). A result seen in any reading is listed."""
    counts = {}
    for r in readings:
        for result in r["series"]:
            counts.setdefault(result, 0.0)
    for prev, cur in zip(readings, readings[1:]):
        for result, n in increase(prev["series"], cur["series"]).items():
            counts[result] = counts.get(result, 0.0) + n
    return {k: int(round(v)) for k, v in sorted(counts.items())}


def load_state(state: Path, since: dt.datetime, until: dt.datetime) -> list[dict]:
    """The readings in state.json from `since` to `until`, oldest first. Missing or broken: none."""
    try:
        raw = json.loads(state.read_text()).get("readings", [])
    except (OSError, ValueError, AttributeError):
        return []
    keep = []
    for r in raw if isinstance(raw, list) else []:
        try:
            t = dt.datetime.fromisoformat(r["time"])
            series = {str(k): [float(v[0]), None if v[1] is None else float(v[1])]
                      for k, v in r["series"].items() if RESULT.fullmatch(str(k))}
        except (KeyError, TypeError, ValueError, IndexError, AttributeError):
            continue
        if t.tzinfo is not None and since <= t <= until:
            keep.append({"time": r["time"], "series": series, "_t": t})
    keep.sort(key=lambda r: r["_t"])
    for r in keep:
        del r["_t"]
    return keep


# ---- judging and writing -----------------------------------------------------------------------------


def problems_of(counts: dict, unreadable: str | None, missing: bool, minutes: int, url: str = URL) -> list[dict]:
    out = []

    def warn(key, message):
        out.append({"key": key, "severity": "warn", "message": message})

    if unreadable:
        warn("metrics-unreadable", f"intake-mail watch: cannot read the mail relay's metrics at {url} "
                                   f"({unreadable}); this run counted nothing")
    if missing:
        warn("no-series", f"intake-mail watch: the mail relay's metrics have no {TOTAL} series for the "
                          f"caller {CALLER}. The relay creates every caller it knows at start, so the running "
                          "relay does not know it (its clients file), or the metric was renamed")
    n = counts.get("rate_limited", 0)
    if n > 0:
        warn("rate-limited", f"dsf-intake code emails: the mail relay refused {n} message(s) of {CALLER} for "
                             f"a rate limit in the last {minutes} min (the caller's 20/h and 100/day, or 3/h "
                             "and 5/day to one recipient); those codes were not sent")
    return out


def now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def write_json(target: Path, data: dict) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(target.name + ".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    os.replace(tmp, target)


def run(status: Path, state: Path | None = None, minutes: int = WINDOW_MINUTES, url: str = URL,
        fetch=None, timeout: float = FETCH_TIMEOUT) -> dict:
    """Read, keep, count, judge; write state.json and then status.json (the form the monitor reads)."""
    state = state or status.with_name("state.json")
    t = now()
    readings = load_state(state, t - dt.timedelta(minutes=minutes), t)
    unreadable, missing = None, False
    try:
        text = (fetch or fetch_metrics)(url, timeout)
    except Exception as e:   # any failure of the read is the same problem; its kind is named
        unreadable = why_failed(e)
    else:
        series = parse(text)
        missing = not series
        readings.append({"time": t.isoformat(timespec="seconds"), "series": series})
    counts = window_counts(readings)
    write_json(state, {"caller": CALLER, "readings": readings})
    data = {"time": t.isoformat(timespec="seconds"), "checker": NAME, "window_minutes": minutes,
            "counts": counts, "problems": problems_of(counts, unreadable, missing, minutes, url)}
    write_json(status, data)
    return data


# ---- the timer -----------------------------------------------------------------------------------------


def sh(cmd: list[str], **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, **kw)


def units(user: str, script: Path) -> dict[str, str]:
    """{unit file name: its text}: the service template filled in, the timer as it is."""
    service = (HERE / f"{NAME}.service").read_text().replace("@USER@", user).replace("@SCRIPT@", str(script))
    return {f"{NAME}.service": service, f"{NAME}.timer": (HERE / f"{NAME}.timer").read_text()}


def install(systemd_dir: Path = SYSTEMD_DIR, user: str | None = None, runner=sh) -> list[str]:
    """Write each unit that differs, reload once if any did, enable and start the timer. Returns the written."""
    written = []
    for name, text in units(user or getpass.getuser(), HERE / Path(__file__).name).items():
        dest = systemd_dir / name
        try:
            same = dest.read_text() == text
        except OSError:
            same = False
        if not same:
            runner(["sudo", "install", "-m", "0644", "/dev/stdin", str(dest)], input=text.encode())
            written.append(name)
    if written:
        runner(["sudo", "systemctl", "daemon-reload"])
    runner(["sudo", "systemctl", "enable", "--now", f"{NAME}.timer"])
    return written


def refuse_here(what: str) -> str | None:
    if os.geteuid() == 0:
        return f"{what}: run it as the user docker, not as root: the timer runs as docker"
    if socket.gethostname().split(".")[0] != HOST:
        return f"{what}: this is {socket.gethostname()}, not {HOST}. Not on a replica"
    return None


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("switch", choices=["run", "status", "install", "remove"])
    ap.add_argument("--status", default=STATUS, help=f"the status file (default {STATUS})")
    ap.add_argument("--state", default=None, help="the readings (default: state.json beside --status)")
    ap.add_argument("--window", type=int, default=WINDOW_MINUTES, help="minutes of readings to count")
    ap.add_argument("--url", default=URL, help=f"the relay's metrics (default {URL})")
    args = ap.parse_args(argv)
    status = Path(args.status)
    if args.switch == "run":
        try:
            data = run(status, Path(args.state) if args.state else None, args.window, args.url)
        except OSError as e:
            print(f"[ERROR] {NAME}: status file not written ({type(e).__name__}: {e.strerror})", file=sys.stderr)
            return 1
        print(f"{NAME}: {len(data['problems'])} problem(s): "
              + (", ".join(p["key"] for p in data["problems"]) or "none"))
        return 0
    if args.switch == "status":
        subprocess.run(["systemctl", "list-timers", f"{NAME}.timer", "--no-pager"], stdin=subprocess.DEVNULL)
        try:
            print(status.read_text(), end="")
        except OSError as e:
            print(f"{status}: {type(e).__name__}")
        return 0
    why = refuse_here(args.switch)
    if why:
        print(f"[ERROR] {why}", file=sys.stderr)
        return 1
    try:
        if args.switch == "install":
            written = install()
            print(f"{NAME}.timer is installed and started" + (f" (wrote {', '.join(written)})" if written else ""))
        else:
            if (SYSTEMD_DIR / f"{NAME}.timer").exists():
                sh(["sudo", "systemctl", "disable", "--now", f"{NAME}.timer"])
            sh(["sudo", "rm", "-f", *(str(SYSTEMD_DIR / u) for u in UNITS)])
            sh(["sudo", "systemctl", "daemon-reload"])
            print(f"{NAME}.timer is not installed. Nothing watches the relay's limits for the code emails now")
    except subprocess.CalledProcessError as e:
        print(f"[ERROR] {args.switch}: {' '.join(e.cmd[:3])} failed (exit {e.returncode})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
