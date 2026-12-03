#!/usr/bin/env python3
"""Offline test of add_vm_tpm.py: a fake cluster, node and guest behind build_host.ssh.

    python3 scripts/tests/test_add_vm_tpm.py

Covers every refusal, the order of the commands, a failed qm set and a failed qm start, a VM that
does not go down, the comparison, and that a dry run and --compare only read. subprocess is replaced,
so a real call would fail the test. Exit 0 when every case passes.
"""
from __future__ import annotations

import contextlib
import copy
import io
import json
import sys
import tempfile
from pathlib import Path
from subprocess import CompletedProcess

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import add_vm_tpm as t  # noqa: E402

bh = t.bh


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


bh.subprocess.run = _no_contact

SPEC = """[vm]
node = "vmh02"
vmid = 999
sockets = 1
cores = 1
memory_mb = 1024
ip = "10.0.0.99/24"
os_disk = { storage = "local-data2", size = "8G" }
cloudinit_storage = "local-data2"
"""
TPM = 'tpm_storage = "local-data2"\n'
SHUTDOWN = "qm shutdown 999 --timeout 180"
SET = "qm set 999 --tpmstate0 local-data2:1,version=v2.0"
START = "qm start 999"
DETACH = "qm set 999 --delete tpmstate0"
VOLUME = "local-data2:vm-999-disk-2,size=4M,version=v2.0"
STATE = ["container\tdb\trunning\tUp 2 days (healthy)", "container\tweb\trunning\tUp 2 days",
         "container\told\texited\tExited (0) 3 days ago", "unit\tdocker.service", "unit\tleaf.timer",
         "unit\tsystemd-hostnamed.service", "port\t0.0.0.0:443", "port\t[::]:40123"]


class Clock:
    """time, with sleep moving it."""
    now = 0.0

    def monotonic(self):
        return self.now

    def sleep(self, s):
        self.now += s

    def __getattr__(self, name):
        return getattr(REAL_TIME, name)


REAL_TIME = t.time


class World:
    """One VM. `fail` holds commands that exit 1; `after` the guest's state lines once it was restarted."""

    def __init__(self, **kw):
        self.live = {"vmid": 999, "name": "x", "node": "vmh02", "status": "running"}
        self.conf = [{"key": "scsi0", "value": "local-data2:vm-999-disk-0,size=8G"}, {"key": "cores", "value": 1}]
        self.storage = {"active": 1, "content": "images,rootdir", "avail": 100 << 30}
        self.busy, self.state, self.after, self.fail = [], STATE, STATE, []
        self.goes_down, self.swtpm, self.restarted, self.tpm_version = True, True, False, "2"
        self.log: list[str] = []   # every qm command that changes something, in order
        for k, v in kw.items():
            assert hasattr(self, k), k
            setattr(self, k, v)

    def answer(self, target, command, stdin) -> tuple[int, str]:
        if target == "x":
            if self.live["status"] != "running":
                return 255, ""
            if command == "bash -s":
                if stdin == t.BUSY_SH:
                    return 0, "\n".join([f"busy\t{b}" for b in self.busy] + ["end"])
                assert stdin == t.STATE_SH
                return 0, "\n".join([*(self.after if self.restarted else self.state), "end"])
            if command == t.TPM_SH:
                has = any(o["key"] == "tpmstate0" for o in self.conf)
                return (0, self.tpm_version) if has else (1, "")
            assert command == "true", command
            return 0, ""
        if command.startswith("pvesh get /cluster/resources"):
            return 0, json.dumps([self.live] if self.live else [])
        assert target == "root@vmh02", target
        if command.startswith("pvesh get /nodes/vmh02/qemu/999/pending "):
            return 0, json.dumps(self.conf)
        if command.startswith("pvesh get /nodes/vmh02/storage/local-data2/status "):
            return 0, json.dumps(self.storage)
        if command.startswith("command -v swtpm"):
            return (0, "") if self.swtpm else (1, "")
        if command == "qm status 999":
            return 0, f"status: {self.live['status']}\n"
        self.log.append(command)
        if command in self.fail:
            self.fail.remove(command)   # each entry fails once
            return 1, "no"
        if command == SHUTDOWN:
            if not self.goes_down:
                return 255, "timeout"
            self.live["status"] = "stopped"
        elif command == SET:
            assert self.live["status"] == "stopped", "qm set on a running VM"
            self.conf = self.conf + [{"key": "tpmstate0", "value": VOLUME}]
        elif command == DETACH:
            self.conf = [o for o in self.conf if o["key"] != "tpmstate0"] + [{"key": "unused0", "value": VOLUME}]
        elif command == START:
            self.live["status"], self.restarted = "running", True
        else:
            raise AssertionError(f"an unexpected command: {command}")
        return 0, ""

    def ssh(self, target, command, stdin=None, timeout=1800, check=True, stream=False):
        rc, out = self.answer(target, command, stdin)
        if check and rc != 0:
            raise bh.Fail(f"exit {rc}: {command}")
        return CompletedProcess([], rc, out, "")


def call(world: World, *args: str, spec: str = SPEC + TPM) -> tuple[int | str, str]:
    """main()'s exit code, or the Fail's text, and what it printed."""
    out = io.StringIO()
    with tempfile.TemporaryDirectory() as d:
        (Path(d) / "x").mkdir()
        (Path(d) / "x/host.toml").write_text(spec)
        bh.REPO, bh.ssh, t.time = Path(d), world.ssh, Clock()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
            try:
                rc: int | str = t.main(["x", *args])
            except (bh.Fail, OSError) as e:
                rc = str(e)
    return rc, out.getvalue()


RESULTS: list[bool] = []


def check(name: str, good: bool, detail: object = "") -> None:
    RESULTS.append(bool(good))
    print(f"{'ok  ' if good else 'FAIL'}  {name}" + ("" if good else f"\n        {detail}"))


def refusals() -> None:
    live, conf = World().live, World().conf
    for name, needle, world, spec in (
            ("no tpm_storage in the spec", "no [vm].tpm_storage", {}, SPEC),
            ("no such VM", "no VM 999", {"live": {}}, None),
            ("another VM's name", "name is y, not x", {"live": {**live, "name": "y"}}, None),
            ("another node", "node is vmh01, not vmh02", {"live": {**live, "node": "vmh01"}}, None),
            ("a stopped VM", "status is stopped", {"live": {**live, "status": "stopped"}}, None),
            ("a TPM already", "already has tpmstate0", {"conf": conf + [{"key": "tpmstate0", "value": VOLUME}]}, None),
            ("a locked VM", "is locked (backup)", {"conf": conf + [{"key": "lock", "value": "backup"}]}, None),
            ("another pending change", "other pending changes", {"conf": conf + [{"key": "memory", "value": 1, "pending": 2}]}, None),
            ("a pending deletion", "other pending changes", {"conf": conf + [{"key": "cpu", "value": "host", "delete": 1}]}, None),
            ("no swtpm on the node", "no swtpm", {"swtpm": False}, None),
            ("an inactive storage", "not active", {"storage": {"active": 0, "content": "images", "avail": 1 << 40}}, None),
            ("a storage not for disks", "not active for VM disks", {"storage": {"active": 1, "content": "iso", "avail": 1 << 40}}, None),
            ("a full storage", "has no room", {"storage": {"active": 1, "content": "images", "avail": 5 << 20}}, None),
            ("a host-maintenance run", "holds task-os", {"busy": ["host-maintenance holds task-os.lock"]}, None),
            ("a runner job", "runs a job", {"busy": ["gitea-runner runs a job"]}, None)):
        w = World(**copy.deepcopy(world))
        rc, out = call(w, "--apply", spec=spec or SPEC + TPM)
        check(f"refused: {name}", rc == 1 and "REFUSED" in out and needle in out and w.log == [], (rc, w.log, out))
    w = World(busy=["a", "b"], swtpm=False)
    out = call(w)[1]
    check("every reason is listed at once", all(f"\n  {r}\n" in out for r in ("vmh02 has no swtpm", "a", "b")), out)


def runs() -> None:
    w = World()
    rc, out = call(w)
    check("a dry run only reads, and prints the plan and the way back",
          rc == 0 and w.log == [] and "DRY RUN" in out and SET in out and "--delete unused0" in out and "record:" not in out,
          (rc, w.log, out))
    w = World(conf=World().conf + [{"key": "unused0", "value": "local-data2:vm-999-disk-9"}])
    check("the way back names the next free unusedN", "--delete unused1" in call(w)[1])

    with tempfile.TemporaryDirectory() as d:
        rec = str(Path(d) / "rec.json")
        w = World()
        rc, out = call(w, "--apply", "--record", rec)
        check("apply: shutdown, set, start, in this order, then nothing differs",
              rc == 0 and w.log == [SHUTDOWN, SET, START] and f"tpmstate0: {VOLUME}" in out.split("new disks:")[1]
              and "seconds from shutdown to ssh" in out and "to all as recorded" in out, (rc, w.log, out))
        saved = json.loads(Path(rec).read_text())
        check("the record has the state before, without ephemeral ports and on-demand units",
              saved["state"]["containers"]["db"] == ["running", "healthy"] and saved["state"]["ports"] == ["0.0.0.0:443"]
              and saved["state"]["units"] == ["docker.service", "leaf.timer"], saved)
        w.log.clear()
        check("compare: the same state", call(w, "--compare", rec)[0] == 0 and w.log == [])
        w.after = [STATE[0].replace("(healthy)", "(unhealthy)"), *STATE[1:]]
        rc, out = call(w, "--compare", rec)
        check("compare: a container no longer healthy", rc == 1 and w.log == [] and "container db: was running healthy, is running unhealthy" in out, out)
        w2 = World()
        rc, out = call(w2, "--apply", "--record", rec)
        check("a named record is never overwritten, and nothing was run", "exists" in str(rc) and w2.log == [], (rc, w2.log))
        Path(rec).write_text(json.dumps({**saved, "host": "y"}))
        check("compare: another host's record", "a record of y" in str(call(w, "--compare", rec)[0]))

    def applied(**kw) -> tuple[int | str, str, World]:
        w = World(**kw)
        with tempfile.TemporaryDirectory() as d:
            return *call(w, "--apply", "--record", str(Path(d) / "r.json")), w

    rc, out, w = applied(fail=[SET])
    check("a failed qm set starts the VM as it was, and exits 1",
          rc == 1 and w.log == [SHUTDOWN, SET, START] and w.live["status"] == "running" and "qm set failed" in out, (rc, w.log, out))
    rc, out, w = applied(goes_down=False)
    check("a VM that does not go down: nothing more is run, nothing forced",
          "did not go down" in str(rc) and w.log == [SHUTDOWN] and "STOPPED PART WAY" in out, (rc, w.log, out))
    rc, out, w = applied(fail=[START])
    check("a start that fails with the TPM: detached, started as it was, exit 1",
          rc == 1 and w.log == [SHUTDOWN, SET, START, DETACH, START] and "unused0" in out.split("new disks:")[1], (rc, w.log, out))
    rc, out, w = applied(fail=[START, START])
    check("a start that fails twice says the VM is down", "IS DOWN" in str(rc) and w.log[-1] == START, (rc, w.log))
    rc, out, w = applied(tpm_version="1")
    check("another TPM version is a difference", rc == 1 and "version read: 1" in out, out)
    rc, out, w = applied(after=[STATE[0].replace("(healthy)", "(health: starting)"), "container\told\trunning\tUp 1 second",
                                STATE[3], "failed\tleaf.service"])
    want = ("container db: was running healthy, is running starting", "container web: was running, is gone",
            "container old: runs now", "unit leaf.timer: not active", "unit leaf.service: failed", "port 0.0.0.0:443")
    check("every kind of difference is printed, exit 1", rc == 1 and all(x in out.split("differs:")[1] for x in want), out)


if __name__ == "__main__":
    refusals()
    runs()
    print(f"{sum(RESULTS)}/{len(RESULTS)} passed")
    sys.exit(0 if all(RESULTS) else 1)
