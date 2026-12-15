# workload-identity-agent (d03, d05, d06)

The host's side of theOrg's SPIRE: an agent that gives containers on this host an identity, and the host's own
certificate, whose key stays in the VM's virtual TPM. The server's side is on d05:
[`d05/apps/workload-identity`](../../../d05/apps/workload-identity/README.md). asyla ticket #1745.

This directory is the same on d03, d05 and d06 (this file too), but for the host's name and address in
`host-certificate.conf`. `scripts/tests/test_workload_identity_files.sh` checks that. Change one, copy it to the others.

| What | From |
| --- | --- |
| `compose.yml`, `host-certificate.sh`, `.service`, `.timer`, `spire/agent.conf`, `smoke/smoke.sh` | theOrg/workload-identity `main` `08d7fb6e`, unchanged. Its `DEPLOY.md` is the author's instruction, and says why things are as they are |
| `host-certificate.conf` | asyla: the host, its address, and `HOSTID_IMAGE`, the one pin of the hostid image per host. No secret |
| `host-certificate.env` | Not in the repo. `up`, `enrol` and `images` copy `host-certificate.conf` to it on the host, once the images are there. theOrg's `host-certificate.sh` and the timer read it. Never change it by hand |
| `workload-identity-agent.sh`, `lib.sh`, `metrics-firewall.*`, `docker-credential-workload-identity-env` | asyla. d05's `workload-identity.sh` uses them too |

What runs: the container `spire-agent`, and every 5 minutes `host-certificate.timer`, which runs a short container
when the certificate is due (half of its 24 hours) and restarts what reads the new one. Data: `/mnt/docker/WorkloadIdentity`.

## Switches

On the host, as the user `docker`, in `~/scripts/<host>/apps/workload-identity-agent`:

| Command | What it does |
| --- | --- |
| `./workload-identity-agent.sh up` | Places what changed, puts in the firewall of the metrics ports, fetches missing images, starts the agent if the host has a certificate. Restarts it only for a changed file. It also starts an agent that somebody stopped on purpose |
| `./workload-identity-agent.sh enrol` | What `up` does, then asks for the first certificate and waits up to 2 hours for its approval |
| `./workload-identity-agent.sh verify` | Read-only. 0 with "not enrolled" before the first certificate. After that it fails until the timer is installed: without it the certificate ends in a day |
| `./workload-identity-agent.sh status` | The same to read, with no judgement |
| `./workload-identity-agent.sh down` | Removes the container. The volumes stay, and so does the timer, which reports the agent and leaves it down |
| `./workload-identity-agent.sh firewall-status`, `firewall-remove` | The rules of the metrics ports. `remove` refuses while a container has one of the ports |
| `./host-certificate.sh tpm`, `run`, `status` | theOrg's: the value of this host's TPM; one run of the timer by hand; the last run |
| `./host-certificate.sh install`, `remove` | The timer. **Nothing else installs it**: not `up`, not the updater, not a build |

Use `workload-identity-agent.sh enrol`, never `host-certificate.sh enrol` by itself: the metrics port listens on the LAN
address, and only our switch makes sure of the firewall first.

From the workstation, `verify`, `status` and `firewall-status` with `scripts/app_switch.sh <host> workload-identity-agent ...`.
A deploy from there is `build_host.py <host> build --only apps --app NAME --apply`: it alone sends `up` the pull token, in its environment.

On a host that is not the one in `host-certificate.conf` (a replica), `up` places files and fetches images, and starts
nothing. A replica's spec names the app in `[replica] app_verify`, or leaves it out with `apps`.

## First deploy of a host

d05 first: its server's side has to run and its Caddy has to answer at `https://spiffe.asyla.org`
([its README](../../../d05/apps/workload-identity/README.md#first-deploy)).

1. The VM has a virtual TPM (`/dev/tpmrm0`), and the certificate of its hypervisor is in d05's `ca/ek-ca.crt`.
2. From the workstation, for d06 (for d05 with its name; both need the operator's approval):

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d06 build --apply --only apps --app workload-identity-agent
   ```

   It ends with "not enrolled".
3. On the host, over your own SSH: `./host-certificate.sh tpm`. It prints 64 digits. Never take them from the issuer's
   list or log: any machine can ask there, with any name.
4. On d05, with the host's name and those digits. It prints nothing when it worked:

   ```bash
   docker exec workload-identity-hostid-issuer-1 /hostid record-tpm HOST TPM
   ```

5. On the host: `./workload-identity-agent.sh enrol`. It prints the id of its request and waits.
6. On d05, in `~/scripts/d05/apps/workload-identity`: `./reenrol.sh show`. The line with that id has to say
   `same TPM as recorded`. It can be approved 12 minutes after step 5; until then the line says `NOT YET, wait until` and a
   time. Then `./reenrol.sh approve ID`. `enrol` ends with `the agent has attested`.
7. On the host, once the operator has approved the schedule for this host: `./host-certificate.sh install`.
8. `./workload-identity-agent.sh verify`, and `smoke/smoke.sh` (on d05 `smoke/smoke.sh --server`).
   In the first minute `--server` can fail one check, `the SPIRE server knows this host's agent`: the controller sets
   that value at its next run. Run it again after a minute.

## A rebuilt host

`build_host.py` builds a VM with a **new** TPM, so to the issuer it is another machine until somebody says otherwise.
The build runs `up`. It does not enrol, and it does not install the timer.

1. Build the host. Its `apps` phase runs `up`, which ends with "not enrolled". By hand: `./workload-identity-agent.sh up`.
2. **Only if it was d05**, or if d05's volume `hostid-state` is lost: the issuer's CA and its record of hosts are new. Do
   [When d05 was rebuilt](../../../d05/apps/workload-identity/README.md#when-d05-was-rebuilt) now. It takes the place of steps 3 to 5.
3. On the host, over your own SSH, read the new value: `./host-certificate.sh tpm`.
4. On the host: `./workload-identity-agent.sh enrol`. It prints the id of its own request and waits.
5. On d05, `./reenrol.sh show`, and find the line with that id. What it says about the TPM decides:

   | The line says | What to do |
   | --- | --- |
   | `DIFFERENT TPM from the one recorded`, and the value is the one from step 3. A rebuild looks like this | `./reenrol.sh approve-different-tpm HOST ID`. It retires the old TPM, every copy of it and its certificates |
   | `DIFFERENT TPM`, and another value, or nobody gave this host a new TPM | **Do not approve.** Another machine uses its name |
   | `same TPM as recorded`: the VM kept its TPM and lost its files | With an ended certificate `./reenrol.sh approve ID`. With one that is still valid `./reenrol.sh approve-still-valid HOST ID`, and only if you know that it was rebuilt or lost `devid/` |
   | `NOT YET, wait until` and a time | Wait until then, then the row above that fits |
   | `TWO MACHINES ASK WITH ONE TPM` | The request from before may still be there for 30 minutes. If the line stays, there is a copy: DEPLOY.md, "A copy alert" |

6. On the host, once the operator has approved the schedule: `./host-certificate.sh install`. A rebuild removed the timer.
7. `./workload-identity-agent.sh verify`, then `smoke/smoke.sh` (d05: `--server`), also with the names of holders on this host.
8. Delete the old TPM's volume. `qm set ID --delete tpmstate0` only detaches it: `qm config ID` on the hypervisor then
   shows it as `unused0` or the next number. It is still a copy of the host. `qm set ID --delete unusedN` deletes it, with the
   operator's approval of exactly that. After a build that destroyed the VM, check that the storage has no
   volume of the old one: `pvesm list local-data2 --vmid ID`.

The same steps, from 3, are for a VM that was only given a new TPM.

**No vzdump of VM 113 (d03), VM 105 (d05) or VM 106 (d06), no clone, and no snapshot rollback.** A copy of the TPM's volume is a copy of the host, and a
rollback looks like one: the issuer raises `HostTPMCopied` and refuses the host. Read DEPLOY.md, "A copy alert",
before you roll one back, not after.

## Ports and monitoring

`spire-agent` publishes 9989 on the host's LAN address: metrics, with no password and no TLS. They hold no secret.
`up` installs the firewall first (`workload-identity-metrics-firewall.service`, before Docker at each boot) and starts
nothing without it. It covers 9987 to 9989 on every host. On d03 and d05 only d06 (10.0.0.65, Prometheus) may come in. On d06 nobody from outside may, and its
own containers may. If the unit fails at a boot, Docker and the agent start all the same: `verify` says so, and
`systemctl --failed`.

- Prometheus on d06 scrapes job `workload-identity-agent`. Add a host to it only after its agent answers.
- host-maintenance's monitor reads `/mnt/docker/WorkloadIdentity/host-certificate/status.json`, which every run of
  the timer writes. An old file means that the timer does not run, or that the deploy lock is never given back.
- The timer's runs: `journalctl -u host-certificate`. Exit 3, waiting for approval, counts as success there.

`up`, `down` and `enrol` hold `/mnt/docker/WorkloadIdentity/host-certificate/lock`, and a run of the timer that finds it held does nothing.

## A new pin

**`HOSTID_IMAGE`.** theOrg's release prints the line. d04's registry has to keep that tag (`gitea.sh verify` on d04 shows the
pattern). Change the line in every host's `host-certificate.conf`, in one commit.

The hosts keep no registry login, so only `up`, with the pull token, can fetch the new image. Until that has worked the timer
goes on with the old pin from `host-certificate.env`, also after the updater (02:30 each night) has brought the new line. So there is
no hurry; `verify` says `run up` meanwhile. Once the files are on the host (`~/update_scripts.sh`, or the night), d05 first:

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app workload-identity --app workload-identity-agent
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d06 build --apply --only apps --app workload-identity-agent
cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d03 build --apply --only apps --app workload-identity-agent
```

A restart of the issuer drops the waiting requests. The hosts ask again within 5 minutes. To go back, put the old line back and do the same.

**A new revision of theOrg/workload-identity** (also a new SPIRE).

1. Read what changed in its `DEPLOY.md`. Copy the files as they are (`compose.yml` is its `compose.example.yml`), to d05 and d06.
2. Write the new checksums, from the repo's root, and look at the difference. A path that is new upstream is added by hand:

   ```bash
   F=scripts/tests/fixtures/workload-identity-upstream.sha256
   awk '{print $2}' "$F" | xargs shasum -a 256 > "$F.new" && mv "$F.new" "$F" && git diff "$F"
   ```

3. Change the revision in the comment of `scripts/tests/test_workload_identity_files.sh`, in both READMEs and in both `host.toml`.
4. Run `test_workload_identity_files.sh` and `test_workload_identity_sh.sh`, then the rehearsal,
   `scripts/tests/test_workload_identity_test01.sh`.
5. Deploy as above, d05 first: an agent must not be newer than the server, and the server goes up one minor version at a time.
6. After a change of `host-certificate.service` or `.timer`, run `./host-certificate.sh install` again. A changed schedule needs the
   operator's approval first.

Then the smoke test on each host, a minute after the deploy.

## Never backed up

There is no `backup` switch here, on purpose, so `docker/backup_all.sh` passes this app by.

- The host's key is in its TPM. `devid/` is no use without it, and SPIRE's own keys are new at each start.
- Everything else comes from this repo.
- A lost certificate is asked for again ([A rebuilt host](#a-rebuilt-host)).

## Removing it

Give every holder on this host another way to its secrets first, and take the agent's socket volume out of their compose files.
Take the host out of the scrape jobs and the monitor. Then, on the host:

1. `./host-certificate.sh remove`. Before everything else: a timer that is left goes on calling a project that is gone.
2. `./workload-identity-agent.sh down` (on d05 `workload-identity.sh down` too).
3. `./workload-identity-agent.sh firewall-remove`.
4. `docker compose --env-file host-certificate.conf -f compose.yml down -v`, for the volumes.
5. `rm host-certificate.env`. The updater never deletes it, because git ignores it.
6. Take the `[[app]]` out of `host.toml` and the directory out of the repo. On d05 last of all: its
   [own list](../../../d05/apps/workload-identity/README.md#removing-it).
7. `sudo rm -r /mnt/docker/WorkloadIdentity`, once nothing of the two apps is left on the host.

One host that goes while the others stay is also removed from d05's record: DEPLOY.md, "Removing a host".
