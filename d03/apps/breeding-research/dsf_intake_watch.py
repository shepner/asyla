#!/usr/bin/env python3
"""dsf-intake watch (asyla #2380): the dog-info page's refusals, counted from Docker's logs, and whether its
firewall is in place (asyla #2505), into the status file that host-maintenance's monitor reads ([[status]]
dsf-intake-watch, config/maintenance.toml). One switch:

  run      what dsf-intake-watch.timer does every 5 minutes: check the firewall, count the last WINDOW minutes,
           write status.json.
           Safe by hand at any time
  status   the timer and the last status.json. Changes nothing
  install  install and start the timer, once the operator has approved its schedule for d03. Nothing else
           installs it. Idempotent: a unit is written only when it differs
  remove   stop and remove the timer

It runs as the user docker (the docker group may read `docker logs`; its sudo needs no password), needs only
Python's standard library, the docker CLI and the installed firewall script, and handles no secret.

What `run` counts, in `docker logs --since WINDOW` of each container (stdout and stderr):
  caddy-internal-d03 (internal-access hosts/d03; the dsf_tarpit handler, projects/caddy dsftarpit/dsftarpit.go
  logVerdict, one line when a client key first enters a band in an episode):
    "dsf_tarpit: key entered delay band"          (info)  delay_band
    "dsf_tarpit: key over hard limit; refusing"   (warn)  over_hard
    "dsf_tarpit: key table full; refusing new keys" (warn) table_full
  breeding-research-intake-page (breeding-research's own limits; it also logs the backend's database refusals).
  The format is its launch PR's, not merged when this was written: matched on the prefix, `scope=` and `limit=`
  read loosely, so a later detail does not break the count:
    "intake_limit refused scope=<scope> window=<min|h|day|any> retry_after=<seconds|none>"   one per refusal
    "intake_limit delaying scope=global limit=<scope> window=<min|h> delay=<s.s>"   at most once a minute
  Scopes (SCOPES): per address (the page's tarpit past 2 held per visitor is address_tarpit), site-wide
  (global_*), the tarpit's hard refusal (global_tarpit) and the database caps (db_*). The model cap
  (global_model) holds and refuses no one: it switches the chat to its fixed questions, so it counts with
  the per-address scopes, at the threshold (THRESHOLD_ONLY). A scope not in SCOPES still counts: as "global_other" when it starts with global,
  else as "other", so a new scope never vanishes.

The one "urgent" problem it writes:
  firewall               `dsf-intake-firewall check` (dsf-intake-firewall.sh, the installed copy) says that a rule
                         is missing, or cannot run. Without the rules the page, its backend and the Sheets job's
                         relay reach the internet and the LAN, and they and the Sheets job reach d03 itself.
                         It changes nothing: `breeding-research.sh intake-firewall` puts the rules back

The others, all "warn" (a work item, never mail; operator: urgent only for action needed now):
  logs:<container>       docker logs of that container failed (exit code, no such container, timed out)
  tarpit-refusing        any over_hard
  tarpit-table-full      any table_full
  tarpit-delaying        delay_band over DELAY_MAX
  limit-global-refused   any refused with a global_* scope but global_model, counted per scope
  limit-global-delaying  any delaying line, with the count and the limit= values
  limit-refused          refused per address, db_*, global_model and other over REFUSED_MAX, counted per scope
A problem clears by itself once its lines are older than the window.

Never a log line in the output or the file: the tarpit's lines carry the client's address (a visitor's IP,
personal data). Only counts leave this script, and a scope is one of SCOPES, "global_other" or "other".
"""
from __future__ import annotations

import argparse
import datetime as dt
import getpass
import json
import os
import re
import socket
import subprocess
import sys
import threading
from collections import Counter
from pathlib import Path

HOST = "d03"
NAME = "dsf-intake-watch"
STATUS = "/mnt/docker/dsf-intake-watch/status.json"
WINDOW_MINUTES = 60      # longer than the monitor's 15 minutes plus the timer's 5, so no burst falls between
DELAY_MAX = 5            # delay-band entries in the window before a warn (normal use never meets soft)
# The page's per-address and db_* refusals in the window before a warn. Its per-address limits sit above
# normal use (internal-access hosts/d03 Caddyfile: messages 60 then 300/h, forms 30/h, ...), so a person
# who meets one, or clicks "resend code" twice (db_code_resend, window=min), adds a few lines; more than 20
# in an hour is a scripted client, or a cap too low for real visitors, and either wants a look.
REFUSED_MAX = 20
LOGS_TIMEOUT = 120       # seconds for one container's `docker logs`
DOCKER = ["docker"]      # the docker CLI (the tests put a stand-in here)
FIREWALL = ["sudo", "-n", "/usr/local/sbin/dsf-intake-firewall", "check"]   # changes nothing (a stand-in in the tests)
FIREWALL_TIMEOUT = 60    # seconds; its iptables calls wait up to 10 s each for the lock
CADDY = "caddy-internal-d03"
INTAKE = ("breeding-research-intake-page",)
HERE = Path(__file__).resolve().parent
SYSTEMD_DIR = Path("/etc/systemd/system")
UNITS = (f"{NAME}.service", f"{NAME}.timer")

TARPIT = {
    "dsf_tarpit: key entered delay band": "delay_band",
    "dsf_tarpit: key over hard limit; refusing": "over_hard",
    "dsf_tarpit: key table full; refusing new keys": "table_full",
}
SCOPES = frozenset({
    "address_message", "conversation_message", "address_new_conversation", "address_form", "address_lookup",
    "address_model", "address_tarpit",                                   # per address
    "global_message", "global_new_conversation", "global_model",         # site-wide
    "global_tarpit",                                                     # the page's tarpit, over hard
    "db_capture", "db_file", "db_code_send", "db_code_resend",           # database caps
})
# Site-wide scopes that hold or refuse no one (breeding-research, 2026-12-20): counted at the threshold.
THRESHOLD_ONLY = frozenset({"global_model"})
LIMIT = re.compile(r"intake_limit\s+(refused|delaying)\b(.*)")


def field(rest: str, name: str) -> str:
    m = re.search(rf"""\b{name}\s*[=:]\s*["']?([A-Za-z0-9_.-]+)""", rest)
    return m.group(1).lower() if m else ""


def known(scope: str) -> str:
    """The scope as counted: one of SCOPES, else "global_other" or "other" (never the raw text)."""
    if scope in SCOPES:
        return scope
    return "global_other" if scope.startswith("global") else "other"


def count_line(line: str, kind: str, counts: Counter) -> None:
    """Add one log line to `counts`: tarpit lines from Caddy ("caddy"), intake_limit lines from the page
    ("intake"). Each kind is looked for only in its own containers. A refusal counts as refused:<scope>,
    a delaying line as delaying:<its limit= scope>."""
    if kind == "caddy":
        for text, key in TARPIT.items():
            if text in line:
                counts[key] += 1
                return
    elif kind == "intake":
        m = LIMIT.search(line)
        if m:
            what, rest = m.groups()
            counts[f"{what}:{known(field(rest, 'limit' if what == 'delaying' else 'scope'))}"] += 1


def read_logs(container: str, kind: str, minutes: int, docker: list[str], timeout: int = LOGS_TIMEOUT):
    """(Counter, None) or (None, why): `docker logs --since` of one container, streamed line by line (a flood
    must not fill memory). `why` names the failure only, never a line of the log."""
    try:
        p = subprocess.Popen([*docker, "logs", "--since", f"{minutes * 60}s", container],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    except OSError as e:
        return None, f"docker did not start ({type(e).__name__})"
    timed_out = threading.Event()

    def kill():
        timed_out.set()
        p.kill()

    timer = threading.Timer(timeout, kill)
    timer.start()
    counts, missing = Counter(), False
    try:
        for raw in p.stdout:
            line = raw.decode("utf-8", "replace")
            count_line(line, kind, counts)
            missing = missing or "No such container" in line
        rc = p.wait()
    finally:
        timer.cancel()
        p.stdout.close()
    if timed_out.is_set():
        return None, f"timed out after {timeout} s"
    if rc != 0:
        return None, "no such container" if missing else f"exit {rc}"
    return counts, None


def problems_of(counts: Counter, failed: dict, minutes: int, delay_max: int = DELAY_MAX,
                refused_max: int = REFUSED_MAX) -> list[dict]:
    """The status file's problems from the counts and the failed reads ({container: why})."""
    out = []

    def warn(key, message):
        out.append({"key": key, "severity": "warn", "message": message})

    span = f"in the last {minutes} min"
    for container, why in sorted(failed.items()):
        warn(f"logs:{container}", f"dsf-intake watch: cannot read docker logs of {container} ({why}); "
                                  "its refusals are not counted")
    if counts["over_hard"]:
        warn("tarpit-refusing", f"dsf-intake tarpit: {counts['over_hard']} client(s) went over the hard limit "
                                f"and were refused (429) {span}")
    if counts["table_full"]:
        warn("tarpit-table-full", f"dsf-intake tarpit: its key table was full and it refused new clients "
                                  f"({counts['table_full']} time(s) {span})")
    if counts["delay_band"] > delay_max:
        warn("tarpit-delaying", f"dsf-intake tarpit: {counts['delay_band']} client(s) entered the delay band "
                                f"{span} (more than {delay_max})")
    def by(d):
        return ", ".join(f"{s} {n}" for s, n in sorted(d.items()))

    refused = {k.split(":", 1)[1]: n for k, n in counts.items() if k.startswith("refused:") and n}
    site = {s: n for s, n in refused.items() if s.startswith("global") and s not in THRESHOLD_ONLY}
    rest = {s: n for s, n in refused.items() if s not in site}
    if site:
        warn("limit-global-refused", f"dsf-intake page: its site-wide limits refused {sum(site.values())} "
                                     f"request(s) {span} (by scope: {by(site)})")
    delaying = {k.split(":", 1)[1]: n for k, n in counts.items() if k.startswith("delaying:") and n}
    if delaying:
        warn("limit-global-delaying", f"dsf-intake page: its site-wide tarpit was holding requests: "
                                      f"{sum(delaying.values())} report(s) {span}, at most one a minute "
                                      f"(by limit: {by(delaying)})")
    if sum(rest.values()) > refused_max:
        warn("limit-refused", f"dsf-intake page: its per-address, database and model-cap limits refused "
                              f"{sum(rest.values())} request(s) {span} (more than {refused_max}; by scope: {by(rest)})")
    return out


def firewall_problem(cmd: list[str], timeout: int = FIREWALL_TIMEOUT) -> list[dict]:
    """[] when the firewall's check passes, else the one urgent problem. It covers every br-dsf-* bridge: the page's,
    the backend's and those of the Sheets job and its relay."""
    try:
        p = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace",
                           timeout=timeout)
    except subprocess.TimeoutExpired:
        why = f"its check timed out after {timeout} s"
    except OSError as e:
        why = f"its check did not start ({type(e).__name__})"
    else:
        if p.returncode == 0:
            return []
        said = (p.stdout.strip() or p.stderr.strip()).splitlines()
        why = said[-1][:200] if said else f"its check ended with exit {p.returncode}"
    return [{"key": "firewall", "severity": "urgent",
             "message": f"dsf-intake firewall not in place on {HOST}: {why}. The public dog-info page, its backend and the "
                        "Sheets job may reach the LAN, the internet or d03. Put it back: breeding-research.sh intake-firewall"}]


def now() -> dt.datetime:
    return dt.datetime.now(dt.timezone.utc)


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    os.replace(tmp, path)


def run(status: Path, minutes: int = WINDOW_MINUTES, docker: list[str] | None = None,
        delay_max: int = DELAY_MAX, refused_max: int = REFUSED_MAX, timeout: int = LOGS_TIMEOUT) -> dict:
    """Count, judge, write `status` ({"time", "problems", ...}, the form the monitor reads). Returns it."""
    docker = docker or DOCKER
    firewall = firewall_problem(FIREWALL)
    counts, failed = Counter(), {}
    for container, kind in [(CADDY, "caddy"), *((c, "intake") for c in INTAKE)]:
        got, why = read_logs(container, kind, minutes, docker, timeout)
        if why:
            failed[container] = why
        else:
            counts.update(got)
    data = {"time": now().isoformat(timespec="seconds"), "checker": NAME, "window_minutes": minutes,
            "counts": {k: counts[k] for k in sorted(counts)},
            "problems": firewall + problems_of(counts, failed, minutes, delay_max, refused_max)}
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
    ap.add_argument("--window", type=int, default=WINDOW_MINUTES, help="minutes of log to count")
    args = ap.parse_args(argv)
    status = Path(args.status)
    if args.switch == "run":
        try:
            data = run(status, args.window)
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
            print(f"{NAME}.timer is not installed. Nothing counts the page's refusals or checks its firewall now")
    except subprocess.CalledProcessError as e:
        print(f"[ERROR] {args.switch}: {' '.join(e.cmd[:3])} failed (exit {e.returncode})", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
