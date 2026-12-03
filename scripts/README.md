# Scripts

## apply_iscsi_fix_d01_d02_d03.sh

Applies the iSCSI boot fix (open-iscsi override, mount-docker-iscsi.service, node startup=automatic, NFS IP) to d01, d02, and d03. Run from your **workstation** (where you have SSH to those hosts).

```bash
# Apply config only (then reboot each host yourself)
./scripts/apply_iscsi_fix_d01_d02_d03.sh

# Apply and reboot each host
./scripts/apply_iscsi_fix_d01_d02_d03.sh --reboot
```

Requires: `ssh`/`scp` to d01, d02, d03 (e.g. Host d01 in `~/.ssh/config`, or it will try `docker@10.0.0.60` etc.). After running, each host will auto-login iSCSI and mount `/mnt/docker` at boot.

## add_vm_tpm.py

Gives a running VM the virtual TPM its `host.toml` names (`[vm].tpm_storage`), by virtual hardware
alone: one stop and start, nothing done in the guest (asyla hub `standards/hosts.md`, "Virtual hardware
and ASY-HST-7"; asyla #1723, #1745). Dry by default; `--apply` needs the operator's approval for that
host. It compares the host with its state before, and prints the way back.

```bash
python3 scripts/add_vm_tpm.py d06                  # checks, state and plan; reads only
python3 scripts/add_vm_tpm.py d06 --apply --record FILE
python3 scripts/add_vm_tpm.py d06 --compare FILE   # the comparison again, later; reads only
```

After a restart d06's services with a wrapped token stay unhealthy until a deploy
(`d06/apps/observability/README.md`, Restart behaviour; `d06/apps/communications/README.md`, Mail
relay): the tool reports them and exits 1. Offline test: `scripts/tests/test_add_vm_tpm.py`.

## migrate-app.sh

Simple script to migrate Docker applications between hosts. Uses rsync to copy data from the source host's iSCSI drive to the destination host's iSCSI drive.

### Why This Exists

Each Docker host (d01, d02, d03) has its own iSCSI drive mounted at `/mnt/docker` to avoid NFS file locking issues with databases (especially SQLite). However, this makes migrating applications between hosts difficult. This script automates the migration process.

### Prerequisites

**On Source Host:**
1. SSH access as `docker` user
2. SSH keys configured for docker user (see setup scripts)
3. `rsync` installed
4. Sudo/doas access configured for rsync (see below)

**On Destination Host:**
1. SSH access as `docker` user
2. SSH keys configured for docker user (see setup scripts)
3. `rsync` installed
4. Sudo/doas access to create directories and set permissions

**One-time Setup on Source Host:**

Add rsync to sudoers/doas (required for rsync over SSH to work):

```bash
# On source host (Ubuntu/Debian)
sudo visudo
# Add this line:
docker ALL=NOPASSWD:/usr/bin/rsync

# On source host (Alpine)
doas visudo
# Add this line:
permit nopass docker as root cmd /usr/bin/rsync
```

### Usage

```bash
./migrate-app.sh <app-name> <source-host> <dest-host> [--dry-run] [--cleanup-source]
```

**Examples:**

```bash
# Dry run to see what would happen
./migrate-app.sh sonarr d01 d03 --dry-run

# Migrate sonarr from d01 to d03
./migrate-app.sh sonarr d01 d03

# Migrate and remove container from source
./migrate-app.sh sonarr d01 d03 --cleanup-source
```

### What It Does

1. **Checks** if container exists on source host
2. **Stops** the container on source host
3. **Verifies** source data path exists (`/mnt/docker/<app-name>`)
4. **Creates** destination directory on destination host
5. **Syncs** data using rsync (preserves permissions, shows progress)
6. **Sets** proper ownership (docker:asyla) on destination
7. **Optionally** removes container from source (if `--cleanup-source` flag used)

### After Migration

The script will **not** automatically start the container on the destination. You need to do this manually:

**For docker-compose (d03):**
```bash
ssh docker@d03 'cd ~/scripts/d03 && docker compose up -d sonarr'
```

**For shell scripts (d01/d02):**
```bash
ssh docker@d01 '~/scripts/docker/sonarr.sh'
```

### Important Notes

- **Always test with `--dry-run` first** to verify paths and permissions
- **Stop the old container** before starting the new one to avoid conflicts
- **Verify the migration** works before cleaning up the source
- **Data remains on source** unless you manually delete it (even with `--cleanup-source`)
- The script preserves file permissions and ownership during transfer

### Troubleshooting

**Permission denied errors:**
- Verify sudoers configuration on source host
- Check that rsync is in the correct path (`which rsync`)

**Container not found:**
- Verify the app name matches exactly (case-sensitive)
- For docker-compose apps, check `docker compose ps` output

**rsync fails:**
- Check SSH connectivity: `ssh docker@<host>`
- Verify SSH keys are configured: `ssh docker@<host> "echo 'SSH works'"` (should not prompt for password)
- **Important**: Source host must be able to SSH to destination host. Test from source: `ssh docker@<dest-host> "echo test"`
- Verify iSCSI mounts are available: `mount | grep docker`
- Check disk space on destination: `df -h /mnt/docker`
- Verify rsync is installed on source host: `ssh docker@<source-host> "which rsync"`

### Related Documentation

- See `d02/plex_migration_notes.md` for manual migration example
- See `d03/docs/runbook-migrate-from-d01.md` for application migration runbook
