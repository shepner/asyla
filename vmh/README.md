# vmh: shared scripts for the Proxmox VE nodes

One set of scripts for all three hypervisors. They pull nothing and are configured from the
workstation over root SSH (asyla decision `hypervisor-scripts`).

| Node | Role | Address | Notes |
| --- | --- | --- | --- |
| vmh01 | production, cluster vmc01 | 10.0.0.35 | ZFS root, proxmox-boot-tool (GRUB), serial ttyS1 (the port IPMI SOL carries; tested 2026-12-26) |
| vmh02 | production, cluster vmc01 | 10.0.0.36 | ZFS root, proxmox-boot-tool (GRUB), serial ttyS1 (the port IPMI SOL carries; tested 2026-12-26) |
| vmh03 | production, cluster vmc01 (since 2026-10-23); testbed and canary | 10.0.0.37 | LVM root, plain GRUB (UEFI), USB NIC, no serial (`vmh03/`) |

vmh03 runs every new version first. A production `patch` installs a package only at a version vmh03
has run for `SOAK_DAYS` (7). For a kernel the 7 days start at vmh03's first boot into it, and for ZFS
(`zfs-linux`) and QEMU (`pve-qemu-kvm`) at its first boot after the install; until then `--plan` holds
them as "not yet booted into" (asyla decision `hypervisor-maintenance`, 2026-11-02). All three are critical infrastructure (asyla CRI-1; vmh03 since it
joined vmc01): every changing mode needs the operator's approval of the exact command, and then
`--production`. `crashtest` runs on vmh03 only, and only while vmh01 and vmh02 keep quorum without it.
`health` reports `members` (every node in corosync.conf online, and the nodelist is vmh01 vmh02 vmh03).
Its `apt` line warns on vmh01/vmh02 only for a security package still pending after the last
unattended-upgrades run that saw it, or after no run in 36 hours, never one the overnight list refresh
fetched for the morning run (test: `scripts/tests/test_vmh_health_sh.sh`).
It also reads, for asyla #610 (same tests):
- **kernel journal** lines since its last run (a cursor; the first run only sets it), matched to the
  patterns of the asyla hub's `tools/export_nas_smart.py`. `crit kern.nic-removed|nvme-removed|pool-suspended`;
  `warn` for NIC ECC, resets and firmware errors, PCIe AER, MCE/EDAC, ATA/SCSI, NVMe timeouts, I/O, ZFS
  zio, filesystem and nfsd errors, OOM, oops, lockups and hung tasks. Keys are `kern.KIND.DEVICE`; each
  stays listed for 24 h after its last line.
- **SMART by serial** (`disk.SERIAL`, one `smartctl --json -a` per disk): `crit` on a FAILED verdict or
  an NVMe critical warning; `warn` on pending sectors above 0, on reallocated, offline-uncorrectable,
  reported-uncorrect, CRC or NVMe media-error counts that rose in the last 7 days, on NVMe 80% used or
  ATA wear 10 or less, and on a temperature at the drive's own limit (else 158 °F for an SSD, 131 °F for
  a disk).
Its only writes are this state, in `/var/lib/asyla-vmh-health`, and (#610 step 5) the textfile
`/var/lib/prometheus/node-exporter/asyla-vmh-health.prom`, written through a temp file and a rename:
`asyla_hw_problem{host,key,severity} 1` for each `crit` (`urgent`) or `warn` (`warning`) line whose key
is `kern*`, `disk*`, `smart*`, `bmc*` or `zfs`, and
`asyla_hw_check_last_run_timestamp_seconds{host,checker="vmh-health"}`. The node's node_exporter
(part `node_exporter`) serves it, and d06's operations Prometheus alerts on it
(`d06/apps/observability/prometheus/rules/asyla-hw.yml`).

## Commands (from the repo root)

```shell
vmh/apply.sh survey vmh01 vmh02 vmh03     # read-only facts, side by side (VMH_SURVEY_OUT=DIR keeps them)
vmh/apply.sh check vmh03 [PART...]       # read-only: does the node match setup.sh (those parts)?
vmh/apply.sh health vmh03                 # read-only: the checks host-maintenance runs
vmh/apply.sh patch vmh01 --plan           # read-only: what a patch would install or hold, and why
vmh/apply.sh setup vmh03 [PART...] --production   # repos updates crash netconsole-rx health node_exporter swap
vmh/apply.sh patch vmh03 [--dry-run] --production # apt upgrade, no reboot
vmh/apply.sh kernel vmh03 VERSION --next-boot --production   # one trial boot; a panic (panic=10) falls back
vmh/apply.sh kernel vmh03 VERSION|none --production   # pin for every boot, or remove the pin
vmh/apply.sh cleanup vmh03 [--dry-run] --production   # old kernels by PVE's own keep list, apt cache
vmh/apply.sh crashtest vmh03 [--clean] --production   # vmh03 only: sysrq crash; did kdump save a vmcore?
vmh/apply.sh crashtest vmh03 --with-guests --production   # refused (exit 3) while a guest runs, unless this: they go down too
vmh/usage.py [--node vmh01] [--window 2]  # read-only: guest load by hour of week, quietest windows
```

## Parts (`setup`)

- **repos**: pve-no-subscription on; pve-enterprise and ceph off.
- **updates**: unattended-upgrades. vmh03 takes every origin, as the canary. Production takes Debian
  security only: no kernel, no Proxmox stack, never a reboot, never a removal.
- **crash**: one `/etc/sysctl.d/99-crashdebug.conf` (panic=10 and the panic_on_* set;
  `vm.panic_on_oom = 0`, so an OOM kills one guest rather than the node), kdump-tools with
  `MODULES=most` and `crashkernel` sized by RAM, the serial console where the board has one, and
  netconsole to vmh03. The netconsole is set up through configfs after vmbr0 exists, because the
  modprobe option failed at boot on vmh02.
- **netconsole-rx**: vmh03 only. It accepts UDP 6666 from vmh01/vmh02 and writes
  `/var/log/netconsole/<node>.log` with receive times.
- **health**: `/usr/local/sbin/asyla-vmh-health` (read-only), plus one line in root's
  authorized_keys. That line lets host-maintenance's d03 runner key run the health check, and nothing
  else.
- **node_exporter**: Debian's `prometheus-node-exporter` (no recommends) on `:9100`, with the textfile
  collector on `/var/lib/prometheus/node-exporter` (health's `asyla-vmh-health.prom`), for d06's
  `asyla-hw` job. A systemd drop-in (`prometheus-node-exporter.service.d/asyla.conf`) names both flags
  and loads `/etc/asyla/node-exporter.nft` before each start: TCP 9100 from `10.0.0.0/24` and lo only.
  Table and drop-in are in place before the install, so the package's first start is filtered.
  `check` reads `:9100/metrics` for `node_textfile_scrape_error 0` and, once health has run, `asyla_hw_*`.
- **swap**: no swap on a ZFS zvol. It runs `swapoff` and comments out the fstab line, keeping the zvol
  and a copy at `/etc/fstab.before-asyla-swap`. vmh02 deadlocked on 2026-05-24 while swapping to
  `rpool/swap` (OpenZFS zvol write path, openzfs/zfs#18200, still open on 2026-10-24). It refuses if the
  swap holds more than half of MemAvailable.

## Kernel moves

A new kernel is installed by `patch` but does not boot until it is planned:

1. `kernel NODE NEW --next-boot`
2. Reboot in a window.
3. Check `uname -r` and `health`.
4. `kernel NODE NEW` to keep it, or reboot again to return to the pinned one.

The next-boot pin is PVE's: `/etc/kernel/next-boot-pin`, written into
`/etc/default/grub.d/proxmox-kernel-pin.cfg` and each ESP's grub.cfg. `proxmox-boot-cleanup.service`
removes it once the trial boot reaches systemd. A hang before that point boots the trial kernel again.
To get back, choose the old kernel under "Advanced options" in the GRUB menu at the console.

`cleanup` never removes the running, pinned, or two newest kernels (`/etc/apt/apt.conf.d/76pveconf`).
