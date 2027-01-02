# homelab-ansible

Control-node repo for the homelab's Ansible-managed hosts. Lives at `/opt/ansible` on
`cockpit.home.lan`, the control node; this checkout is a clone relayed to GitHub from a
workstation, since cockpit has no push credentials.

**Doing a full update?** Follow [`docs/update-cycle.md`](docs/update-cycle.md): the order, the tool for
each step, what to verify and what stays a human call.

## Topology

14 inventory hosts total (`inventory.ini`):

- **`proxmox_hosts`** — `pve`, `pve-ai`, `pve-router` (three hypervisors).
- **`qemu_vms`** — `omv`, `zabbix`, `vscode`, `openclaw` (the gateway VM), `desktop`.
- **`lxc`** — `cockpit`, `pdm`. Both are unprivileged LXC containers on `pve-router`, not
  QEMU VMs — split out of a single `vms` group 2026-08-03 because Proxmox's `pct` tooling
  writes `/etc/resolv.conf` directly into the container rootfs from host-side config on
  every start, overriding anything set inside the guest (including `systemd-resolved`'s
  own stub symlink). See `homelab-vault` TODO.md, "Standardize the fleet on
  systemd-resolved". **The host-side `pct` config is now managed by
  `playbooks/proxmox-config.yml`**, which applies the declared nameserver to both containers
  on `pve-router` — the actual `/etc/resolv.conf` inside each guest updates on the next
  container start.
- **`bare_metal`** — `pbs`. Physical, not virtualized (also previously miscategorized
  under `vms`).
- **`k8s_master` / `k8s_workers`** (parent group `k8s`) — `k8s-master`, `k8s-worker`,
  `k8s-worker-2`.

### OpenClaw fleet

`openclaw_nodes` = `openclaw_proxmox` (`pve`, `pve-ai`, `pve-router`) + `qemu_vms` + `lxc` +
`bare_metal` + `k8s` — **14 hosts**.
`openclaw.home.lan` (the gateway) is a deliberate member: it runs both
`openclaw-gateway.service` and `openclaw-node.service`, managing its own VM as well as
brokering the rest of the fleet.

**`pve-router` joined `openclaw_nodes` 2026-08-04.** It already ran a live,
independently-managed OpenClaw node (`openclaw-node.service`, registered with the gateway)
that this repo previously never touched; it now converges through the same
`deploy-openclaw.yml`/`update-openclaw.yml`/`validate-openclaw.yml` path as every other
node, including the weekly `openclaw-fleet-update` timer. This host hosts the OPNsense VM
the whole house network runs on — see `homelab-vault` TODO.md, "Bring `pve-router` and
OPNsense under Ansible management", for the broader (still unscheduled) risk writeup about
managing the *hypervisor itself*; that concern is separate from the openclaw-node agent
covered here.

**`openclaw_optional`** (currently just `desktop`) is a behavioural overlay on top of the
topology groups, not a separate tier: those hosts are full `openclaw_nodes` and are
converged identically, but they are legitimately powered off part of the time, so no play
may treat *unreachable* as a failure for them. `deploy-openclaw.yml`,
`update-openclaw.yml` and `validate-openclaw.yml` therefore run their strict pass over
`openclaw_nodes:!openclaw_optional` and pick these hosts up in a second play with
`ignore_unreachable: true`; `validate-openclaw.yml` also subtracts them from its
connected+paired assertion and reports them instead. Without this the weekly
`openclaw-fleet-update` timer would go red every time a desktop was switched off.

### Hosts Ansible does not manage

**`haos`** (VMID 112 on `pve`, `10.10.5.3`) runs **Home Assistant OS 18.0**, an immutable
appliance image: no apt, read-only `/usr`, no persistent `useradd`, nowhere to install a
systemd unit, and no sshd on either 22 or the 22222 debug port. It can never be an
Ansible-managed OpenClaw node, and it is deliberately **absent from `inventory.ini`** —
listing it would add nothing but an unreachable host to every `hosts: all` play. The only
viable route to an OpenClaw presence there is a Home Assistant add-on (a container managed
by the HA supervisor), which is outside this repo's write plane. `inventory.ini` carries a
comment where it would otherwise go, and
`playbooks/bootstrap/bootstrap-vm-guest-agent.yml` refuses any guest whose agent reports
an OS id outside `debian`/`ubuntu` — HAOS reports `haos`.

### Appliances managed over an API

**`opnsense`** (VM 106 on `pve-router`, LAB address `10.0.5.1`) is a third category,
distinct from both the SSH-managed fleet above and from `haos` immediately preceding: it
**is** in `inventory.ini`, but it has no SSH/Python transport at all.

SSH into OPNsense lands in a locked-down console menu, and it is a FreeBSD appliance with
no Python — `pkg install python` to force the standard modules to work fights the appliance
model and gets wiped by firmware upgrades, the same objection that excludes `haos`
entirely. Its write plane is instead its **REST API**, which is already proven (the traffic
shaper was reconfigured through it on 2026-07-13).

It is listed because a named inventory host is the only way to get `host_vars` auto-loading
— see `host_vars/opnsense.home.lan.yml`. Two groups carry it:

- **`[network_appliances]`** — the topology group. `group_vars/network_appliances.yml`
  sets `ansible_connection: local` (every task runs on cockpit and talks HTTP) and
  `ansible_become: false`.
- **`[api_managed]`** — a behavioural overlay. **Every `hosts: all` play must subtract it**
  (`hosts: all:!api_managed`). Because the connection is `local`, an `apt`/`useradd` task
  aimed at this host does not fail — it *succeeds*, silently, against the control node.
  The four affected plays (`users/ansible-user.yml`, `users/lfoss-user.yml`,
  `users/disable-requiretty.yml`, `bootstrap/install-acl.yml`) already do this.

`become: false` is set both as a play keyword on every OPNsense play and as a group var,
deliberately redundantly: `ansible.cfg` sets `become = True` globally, which would otherwise
sudo every API call to root on cockpit.

Scope is deliberately narrow. Reads (`opnsense-facts.yml`, `opnsense-backup-config.yml`)
use `ansible.builtin.uri` and depend on **no third-party collection**, so all read-only
value survives even if the collection proves unsuitable. Only the single write play uses
`oxlorg.opnsense`. Firewall rules, aliases, NAT, interfaces, HAProxy, VPN, the internal CA
and ACME are all **out of scope and stay manual**, and there is **no delete path** for
Unbound overrides anywhere in this repo.

Roles live in `collections/ansible_collections/openclaw/node/roles/`:

- **`common`** — shared install surface: Node.js floor (`openclaw_node_min_version`,
  guarded on installed version, not repo rewrite), `openclaw` user/group, log/state dirs,
  CLI-path collision handling, and `npm install -g openclaw@{{ openclaw_version }}`.
- **`gateway`** — backs up `~openclaw/.openclaw`, installs `common`, templates
  `openclaw-gateway.service`, health-gates on `/health` returning `{"ok":true}`.
- **`node`** — installs `common`, templates `/etc/default/openclaw-node` (gateway token +
  `OPENCLAW_ALLOW_INSECURE_PRIVATE_WS`) and `openclaw-node.service`.
- **`control`** — control-node only (group `openclaw_control` = cockpit): installs the
  weekly `openclaw-fleet-update` script/service/timer plus its `OnFailure`/`OnSuccess`
  notifier, repairs `/opt/ansible` so the `ansible` user can `git pull` unattended, and
  removes the legacy `openclaw-sync` units.

The CLI is npm-installed fleet-wide; there is no more per-host source build or
`releases/current/shared` directory tree.

## Execution model

OpenClaw nodes are the **read plane** (observe, tail, debug); Ansible is the **write
plane** for hosts; Argo CD is the write plane for anything in-cluster. Changes found by
debugging on a host are fixed by a playbook here, never by hand on the host. See
[`docs/execution-model.md`](docs/execution-model.md) — including the audit that found
root-equivalent sudo on all 12 hosts, how the roles revoke it, and the unattended arm
(`openclaw-fleet-update.timer`) that runs playbooks from git on a weekly schedule.

## Playbooks

Playbooks named `once-<what>.yml` are single-run (a migration, cleanup or one-time repair) and carry a
`# Single-run: pending` marker. They are deleted once applied and recorded in the vault; git history keeps
them. Everything else is meant to be re-run. The rule and its lint (`scripts/lint-playbook-names.py`) are
in CLAUDE.md.

| File | Purpose |
|---|---|
| `playbooks/proxmox-config.yml` | Apply declarative Proxmox `pct`/`qm` config to LXC containers and VMs. Reads current config, parses and canonicalises it, and applies only the settings that actually differ — booleans, property-string ordering and multi-valued settings all compare correctly, and the apply uses `argv` so values containing spaces are passed as one argument. Idempotent; safe with `--check --diff`, which reports the pending diff rather than staying silent. **Skips `pve-router` unless `-e confirm_pve_router=true`**, and additionally skips any VMID in `proxmox_protected_vmids` (VM 106 / OPNsense) unless `-e confirm_protected_vmids=true`. Every declared key is checked against a hardware/boot/storage **denylist** (`tasks/proxmox-assert-safe-keys.yml`) which refuses `hostpci*`, `scsi*`, `net*`, `boot*`, `efidisk*` and more, and refuses any attempt to set `protection` to a false value. Config declared per-host in `host_vars` as `proxmox_lxc_config`/`proxmox_qm_config` lists. |
| `playbooks/opnsense-facts.yml` | **Read-only.** Probes the OPNsense API, then reports Unbound host-override drift against the managed subset in `host_vars/opnsense.home.lan.yml`. Writes nothing, and is not gated on any confirm flag. Entries on the box that are not declared are reported and never touched. |
| `playbooks/opnsense-backup-config.yml` | Download OPNsense's full `config.xml` to `/var/backups/opnsense` on cockpit (0700 dir, 0600 root-owned files), validate it is real XML, and prune to the newest 14. **The file contains the internal CA's private key** — it must never reach git. Also included by the write play as its pre-write rollback artefact. |
| `playbooks/opnsense-unbound.yml` | One of two plays that write to OPNsense (the other is `opnsense-farm-tv-exit.yml`). Converges the managed subset of Unbound host overrides (create/update only — no deletes). Requires all three gates: `opnsense_unbound_overrides_manage: true`, `opnsense_unbound_overrides_enforce: converge`, and `-e confirm_opnsense_write=true`; a closed gate reports and skips. Takes a validated `config.xml` backup first and **skips every write if that backup fails**. Reconfigures Unbound once via a handler, then re-reads to assert the writes landed and runs a real `dig` to prove DNS still resolves — failing loudly with the restore path rather than attempting an automatic rollback. |
| `playbooks/zabbix-system-run-usage.yml` | Read-only. Lists every Zabbix item, script and action that relies on remote commands (`system.run`). Run before the lockdown below. |
| `playbooks/opnsense-zabbix-agent-lockdown.yml` | Turns off "Enable remote commands" on OPNsense's Zabbix agent plugin (agent currently has `AllowKey=system.run[*]`). Needs `-e confirm_opnsense_write=true`, a validated `config.xml` backup first, and the `ansible-writer` privilege "Services: Zabbix Agent". Dry run by default. |
| `playbooks/opnsense-farm-tv-exit.yml` | Lets the farm TV (192.168.8.117, behind the GL.iNet on the `Farm_vpn` WireGuard tunnel) use home's internet: adds a pass rule on the `wireguard` group and an outbound NAT rule on WAN through the firewall automation API, both tagged `farm-tv-exit`. Create-only, no deletes. Reads its API key (the opnsense MCP server's, by choice) from `/etc/ansible/secrets/opnsense-firewall.yml` on cockpit, a vault-encrypted file kept out of git and `-e confirm_opnsense_firewall=true`; takes a validated `config.xml` backup first. |
| `playbooks/bootstrap/opnsense-api-deps.yml` | Install `python3-httpx` on the control node for the `oxlorg.opnsense` collection. Uses the distro package, not pip — Debian 13 is PEP-668 externally-managed. |
| `playbooks/repair-omv-filebrowser.yml` | Brings omv's FileBrowser pod back after an unclean shutdown: removes storage-only `filebrowser*` containers Podman no longer manages (`podman rm --storage`), then restarts `filebrowser-pod.service` and checks port 3670. Does nothing when the pod is already active; never touches FileBrowser's data or config. Re-runnable. |
| `playbooks/pve-pcie-port-pm-off.yml` | Adds `pcie_port_pm=off` to pve's kernel command line through a GRUB drop-in and `proxmox-boot-tool refresh`, as a test for the recurring NVMe drops. Does not reboot; takes effect at the next boot. `-e rollback=true` removes it. |
| `playbooks/pve-cpu-idle-states.yml` | Turns off CPU idle states C2 and C3 on pve, now and at every boot (systemd unit), as a test for the recurring NVMe drops. No reboot. `-e rollback=true` turns them back on and removes the unit. |
| `playbooks/pve-pool-hang-watch.yml` | Forces pve to power off when a ZFS pool suspends (the NVMe drop), instead of hanging. Runs from memory; `-e rollback=true` removes it. |
| `playbooks/pve-backup-guests.yml` | Backs up pve's guests to PBS now, one at a time with a bandwidth limit, for when the scheduled jobs were missed. `-e backup_vmids=104,111` picks guests. Prunes nothing. |
| `playbooks/deploy-openclaw.yml` | Gateway first (`serial: 1`), then all of `openclaw_nodes` in full — no gateway subtraction, since the gateway is deliberately a node too. `openclaw_optional` hosts get the same role in a trailing `ignore_unreachable` play. **Skips `pve-router` unless `-e confirm_pve_router=true`.** |
| `playbooks/update-openclaw.yml` | Fleet convergence: verify-before-mutate (compares `openclaw --version` against the `openclaw_version` pin, not a build hash — there's no build any more), gateway first, nodes serialized with a per-host health gate, skipping any host already converged. Phase 4 repeats phase 3 for `openclaw_optional`; both share `playbooks/tasks/converge-openclaw-node.yml`. **Not gated on `confirm_pve_router`** — this is the weekly-timer path, and `pve-router`'s automatic weekly convergence is a deliberate, already-made decision (2026-08-04), not an accidental sweep. See `homelab-vault` `TODO.md` for the planned ntfy-notification-with-approval-button replacement. With `openclaw_upgrade_path` set it first walks each intermediate release (max 3). The work is in `openclaw-converge-stage.yml`, imported once per stage. After a run that changed a host it also snapshots the gateway VM first (`openclaw_pre_bump_snapshot`) and approves inventory pairings and fixes node names at the end (`openclaw_approve_after_update`). |
| `playbooks/validate-openclaw.yml` | Version pin fleet-wide, gateway `/health`, both gateway-host services active, `openclaw nodes status`/`openclaw doctor` clean, now including `pve-router` like any other node. `openclaw_optional` hosts are asserted when up and reported when off. Read-only — not gated. |
| `playbooks/openclaw-bump-rehearsal.yml` | Run before an OpenClaw bump: `-e rehearsal_version=<v>` installs that version into a scratch npm prefix on the host (`--engine-strict`) and runs `doctor --fix --non-interactive` against a COPY of the state, then reports PASS / REVIEW / FAIL / INCONCLUSIVE, the refusal lines, the declared Node range and the CHANGELOG lines about state. Pick hosts by shape with `-e rehearsal_hosts=openclaw_gateway,pve.home.lan,k8s-worker.home.lan` (default: the gateway); replay an old state with `-e rehearsal_state_tarball=/var/backups/openclaw-state-<stamp>.tar.gz`. Only writes to a scratch dir; the real state is checked unchanged. Script: `scripts/openclaw-rehearsal-host.sh`. |
| `playbooks/fleet-versions.yml` | Read-only start-of-cycle report for every SSH-managed host: OS release, running vs installed kernel, reboot-required, pending packages (phased updates excluded), Node.js and NodeSource repo, OpenClaw vs the pin and npm latest, Zabbix agent vs server and its apt repo, claude user, failed units. Prints a markdown table plus an "Attention" list and saves `latest.md`/`latest.json` in `/var/tmp/fleet-versions` on cockpit. Excludes `api_managed` hosts. Collector: `scripts/fleet-versions-collect.py`; renderer: `scripts/fleet-versions-report.py`. Bump `fleet_latest_os` in the playbook when a new OS release is out. Node.js is tracked too: apt candidate in the pinned major (a patch to take by raising `openclaw_node_min_version`), the pinned major's LTS phase and end of life (from nodejs/Release, flagged under 180 days), whether a newer major is Active LTS, and a list of other global npm packages per host. The weekly timer logs `NODE END OF LIFE SOON` and adds it to the notification when under 180 days. |
| `playbooks/pre-change-snapshot.yml` | Named safety snapshot (`pre-<change>-<date>`) of Proxmox guests before a risky change: `-e snapshot_targets=<host\|group> -e snapshot_change=<slug>`. Each guest's hypervisor, VMID and kind come from the inventory (`pve_hypervisor`, `pve_vmid`, `pve_kind`, `pve_snapshot_method`); omv uses `vzdump` to PBS because of its passthrough disks. One guest at a time; dry run by default through the wrappers. |
| `playbooks/rollback-vm.yml` | Rolls ONE guest back to a snapshot (`-e rollback_target=... -e snapshot_name=...`): shuts it down, rolls back, starts it. Discards everything since the snapshot, so it needs `-e rollback_confirm=true` on top of `--apply`; protected guests (OPNsense) also need `-e confirm_protected_vmids=true`. |
| `playbooks/vm-power.yml` | Starts or stops ONE Proxmox guest (VM or container) on any hypervisor: `-e vm_host=pve.home.lan -e vm_vmid=111 -e vm_power_target=start\|stop`. Stopping needs `-e vm_stop_go=true`; desktop (104), OPNsense (106), cockpit (107) and anything in `proxmox_protected_vmids` also need `-e confirm_protected_vmids=true`. Already in the wanted state is a no-op. |
| `playbooks/prune-snapshots.yml` | Lists the `pre-*` snapshots with their age; with `-e prune_confirm=true -e prune_older_than_days=N` and `--apply` it deletes those older than N days (default 14). Never touches snapshots named otherwise. |
| `playbooks/zabbix-audit.yml` | Read-only Zabbix audit via the API, PASS/WARN/FAIL: every inventory host exists with the right agent interface IP, the `os.update.*`, `openclaw.version` and `agent.version` items exist, are supported and fresh (it allows for a heartbeat on unchanged values), agent vs server major.minor, the server's cache usage, and that an enabled trigger watches the config cache. Saves `latest.md`/`latest.json` in `/var/tmp/zabbix-audit` on cockpit. Renderer: `scripts/zabbix-audit-report.py`. |
| `playbooks/zabbix-execute-now.yml` | Queues "Execute now" (API `task.create` type 6) for the monitored items of the given hosts, optionally narrowed by key prefix, so a dashboard can be checked the same hour: `-e '{"zbx_hosts": ["vscode.home.lan"]}' -e zbx_key_prefix=os.update`. Dry run lists the items; `--apply` queues the polls. |
| `playbooks/approve-openclaw-nodes.yml` | Explicit-invocation-only: auto-approves pending node pairing requests whose display name matches an inventory host; dry-run unless `-e openclaw_approve_confirm=true`. |
| `playbooks/decommission-openclaw-node.yml` | Tears down a single node (`-e target_host=<host>`), parameterised, no group target. Refuses the gateway host outright — its `/opt/openclaw` is the source-tree fallback, not a node install. **Refuses `pve-router` unless `-e confirm_pve_router=true`.** |
| `playbooks/openclaw-automation.yml` | Installs the weekly `openclaw-fleet-update` timer on the control node and retires the legacy self-updaters (cockpit's `openclaw-sync` units, the gateway's archived `openclaw-update` files). Installs automation only — it changes no OpenClaw install itself. After each successful run the timer also refreshes the fleet-versions report on cockpit and checks npm for an OpenClaw newer than the pin (`/var/lib/openclaw-fleet-update/newer-release`, log line `NEWER OPENCLAW RELEASE`, Zabbix key `openclaw.fleet.newer_release`); it never changes the pin. |
| `playbooks/zabbix-fleet-newer-release-item.yml` | Creates the trapper item `openclaw.fleet.newer_release` and an Information trigger on cockpit for the timer's "newer OpenClaw than the pin" flag. Idempotent; `--apply` changes the Zabbix server. |
| `playbooks/show-openclaw-version.yml` | Prints the resolved `openclaw_version`. |
| `playbooks/users/*.yml` | Per-account provisioning: `ansible-user.yml`, `claude-user.yml` (see `docs/claude-access.md`), `lfoss-user.yml`, `disable-requiretty.yml`. `hosts: all`, so these reach `pve-router` too — `ansible-user.yml`, `lfoss-user.yml`, and `disable-requiretty.yml` skip it unless `-e confirm_pve_router=true` (`claude-user.yml` defaults its target to `cockpit.home.lan` only, so it doesn't need the gate). |
| `playbooks/deploy-claude-ssh-restrictions.yml` | Templates `/etc/ssh/sshd_config.d/10-claude-restrictions.conf` on `cockpit.home.lan`: `LogLevel VERBOSE` (server-side audit trail for all users) + a `Match User claude` block (publickey-only, no forwarding). Codifies a config first applied by hand during incident recovery — see `homelab-vault` `Incidents/2026-09-23-ssh-wrapper-broke-desktop-access.md`. Replaces the abandoned global-`ssh`-wrapper and client-side `LocalCommand` approaches; **not yet extended to `zabbix.home.lan`**. |
| `playbooks/audit-claude-access.yml`, `setup-claude-audit-zabbix-items.yml`, `setup-claude-audit-timer.yml` | Written for the Claude Code access-control audit/monitoring layers (`docs/CLAUDE-INTEGRATION-SUMMARY.md`) — Zabbix trapper items and a weekly audit timer. **Not yet run against any live host** — see `homelab-vault/TODO.md` → "Ansible — Claude access control deployment". |
| `playbooks/manage-zabbix-server-conf.yml` | Targeted `lineinfile` edits to specific `/etc/zabbix/zabbix_server.conf` settings (via `-e zabbix_server_conf_settings=...`), reloading the config cache on change. Runs as `ansible` (already has unconditional root everywhere) — replaces the root sudoers grant `claude` used to hold on `zabbix.home.lan` for the same two operations. No-op by default (empty settings list). |
| `playbooks/bootstrap/install-acl.yml` | ACL package bootstrap. `hosts: all`; skips `pve-router` unless `-e confirm_pve_router=true`. |
| `playbooks/bootstrap/bootstrap-vm-guest-agent.yml` | Brings a Proxmox guest that has **no sshd at all** to the point where normal SSH-based Ansible works, by running against the *hypervisor* and pushing a rendered script in through the QEMU guest agent (`-e bootstrap_vmid=<id>`). Also sets `onboot 1`. Refuses non-Debian-family guests. |
| `playbooks/bootstrap/nodesource-repo.yml` | Configures the NodeSource 22.x apt repo and asserts the `nodejs` candidate clears `openclaw_node_min_version`. Idempotent fleet-wide; required on any new host before `deploy-openclaw.yml`. Skips `pve-router` unless `-e confirm_pve_router=true`. |

| `playbooks/smart-monitor.yml` | Installs `/usr/local/bin/smart-monitor`, its service and 30-minute timer on `[smart_monitored]` (`pbs`, `pve`, `pve-ai`, `pve-router`). Asserts `smartctl`/`zabbix_sender` are present rather than skipping a host that lacks them — the previous version gated on `/etc/zabbix/zabbix_agentd.conf`, which no longer exists anywhere since the agent2 migration, so it silently skipped all four hosts while reporting success. |
| `playbooks/smart-monitor-zabbix-setup.yml` | Server-side counterpart: per-host SMART discovery rule, item/trigger prototypes, aggregate items, value maps, per-class temperature macros and the aggregate triggers — including `nodata(smart.status,2h)`, without which a monitor that stops running is indistinguishable from healthy disks. Idempotent; derives its targets from `[smart_monitored]`. **Run both halves** — either alone is silently inert. |
| `playbooks/zabbix-smart-dashboard.yml` | Builds the "SMART Drive Health" dashboard: active SMART problems, per-host roll-up, and honeycombs giving one cell per drive for health, failed attributes and temperature. Widgets match items **by name pattern**, so renaming a prototype in the setup playbook silently empties a panel — change them together. |
| `playbooks/cpu-temp-monitor.yml` | Installs `/usr/local/bin/cpu-temp-monitor`, its service and 30-minute timer on `[cputemp_monitored]` (`pbs`, `pve`, `pve-ai`, `pve-router`). Installs `lm-sensors`/`jq` and runs `sensors-detect --auto` first, since none of the four hosts had CPU-package-temperature monitoring before this. No `confirm_pve_router` gate — same precedent as `smart-monitor.yml` — but `sensors-detect` loads kernel modules, so run the other three hosts first via `--limit`, then `pve-router` on its own reviewing its output. See docs/cpu-temp-monitoring.md. |
| `playbooks/cpu-epp.yml` | Sets the CPU governor to `powersave` and the amd-pstate energy-performance preference (EPP) to `cpu_epp_preference` on `[proxmox_hosts]` that define it (currently only `pve`: `balance_performance`), via a boot-time `cpu-epp.service`. Asserts amd-pstate is in active mode and reads every CPU back afterwards. Added 2026-12-07 because the kernel-default `performance` governor kept pve's Ryzen 9 7900 at 80-85 C while ~95% idle. Rollback steps are in the playbook header. |
| `playbooks/cpu-temp-monitor-zabbix-setup.yml` | Server-side counterpart: per-host CPU-sensor discovery rule, item/trigger prototypes, aggregate item and triggers — including `nodata(cputemp.max,2h)`. Idempotent; derives its targets from `[cputemp_monitored]`. `{$CPUTEMP.MAX}` defaults to 85°C, a starting estimate (no live reading existed on any of these hosts before this), overridable per host. **Run both halves** — either alone is silently inert. |
| `playbooks/zabbix-cpu-temp-dashboard.yml` | Builds the "CPU Temperature" dashboard: active problems, per-host roll-up, and a honeycomb giving one cell per discovered sensor, plus a temperature history graph. Same by-name-pattern widget coupling as the SMART dashboard. |
| `playbooks/oom-kill-monitor.yml` | Installs `/usr/local/bin/oom-kill-monitor`, its service and 5-minute timer on `[oom_monitored]` (`pbs`, `pve`, `pve-ai`, `pve-router` — same members as `[smart_monitored]` today, but a separate group since VMs are the likely next addition). Tails the kernel journal incrementally via a stored cursor and reports any `Out of memory: Killed process` line, pairing it with the preceding `task_memcg=` line so a killed `kvm` process resolves to a VMID. Built 2026-08-27 after the kernel killed VM 105 (`k8s-worker`) on `pve.home.lan` with zero alerting anywhere. |
| `playbooks/oom-kill-monitor-zabbix-setup.yml` | Server-side counterpart: a trapper count item, a text item for the most recent kill, and per-host triggers — including `nodata(system.oom.count,1h)`, the same "a dead monitor looks like no problem" gap that let the 2026-08-24 kill go unnoticed. Idempotent; derives its targets from `[oom_monitored]`. **Run both halves.** |
| `playbooks/claude-remote-control.yml` | Installs the `claude-remote-control` systemd unit on `[claude_remote_control]` (`desktop` alone) — `~lfoss/.local/bin/claude remote-control`, `Type=simple`, `Restart=always`/`RestartSec=10`, `WorkingDirectory=/home/lfoss/projects`. The only service in this repo that runs as an interactive user off a binary in that user's home instead of as root off `/usr/local/bin`, so the play asserts the binary and the working directory exist rather than installing them: Claude Code is installed per-user by its own installer, and writing the unit without either one leaves systemd retrying a `203/EXEC` or `200/CHDIR` failure every 10 seconds forever. Explicit-invocation-only — deliberately not in the weekly convergence timer, so `desktop` being powered off is a visible failure here rather than a red timer. Adopted 2026-08-28 from a unit created by hand on the host.
| `pbs-export-k8s-datastore.yml` (a single-run playbook, deleted after it ran; see git history) | Creates and exports `backup10tb/k8s_backups` on the ZFS mirror, alongside `host_backups`/`photo_backups`/`vm_backups`/`longhorn_backups`. Locked to `0700` — it will hold cluster CA private keys and Secret-encryption keys, the same sensitivity class as OPNsense's internal CA key. Run before `k8s-etcd-backup.yml`. |
| `playbooks/k8s-etcd-backup.yml` | Installs an hourly timer on `[k8s_master]` that copies RKE2's etcd snapshots and its `server/` directory (minus the live `db/`) to that export — the off-node half of etcd disaster recovery that RKE2's own snapshot job doesn't provide on a single-control-plane cluster. Deliberately backs up the whole `server/` tree rather than a hand-picked file list: `cred/encryption-*.json` (without which a restored snapshot's Secrets are permanently unreadable) is easy to miss if you only think to grab `tls/`. |

The `nodes status --json` and `doctor --lint --json` schemas used by
`validate-openclaw.yml` are captured from live `2026.7.1-2` output (2026-08-01) and
documented in that file's header — they were previously inferred from prose, which is
exactly what made the first real run fail. `approve-openclaw-nodes.yml` was likewise
rewritten twice against real output.

## Fleet convergence automation

`openclaw-fleet-update.timer` on cockpit runs weekly as the `ansible` user:
`git pull --ff-only`, then `update-openclaw.yml`, then `validate-openclaw.yml`, and
records `/var/lib/openclaw-fleet-update/last-success` only if all of them exit 0. It
reads the version pin and never writes it — see
[`docs/execution-model.md`](docs/execution-model.md) for why that ordering is the whole
point of the rewrite.

```bash
systemctl list-timers openclaw-fleet-update.timer
systemctl start openclaw-fleet-update.service     # run it now, out of schedule
journalctl -u openclaw-fleet-update.service -n 200
cat /var/lib/openclaw-fleet-update/last-success
cat /var/lib/openclaw-fleet-update/last-failure    # absent while the last run was green
```

### Outcome notification

The timer used to announce a failure to nobody. On **2026-08-02 03:46** the first
real scheduled run died in `git pull` (root-owned objects under `/opt/ansible/.git`
that the `ansible` user could not write), the fleet was neither converged nor
validated that week, and the only evidence was a journal entry plus a `last-success`
file that quietly stopped advancing — by the time it was found, systemd had lost even
the failed state. That is the same class of self-masking failure the old
`openclaw-sync.sh` had.

`openclaw-fleet-update.service` now carries both hooks, pointing at one instantiated
unit whose instance name is the outcome:

```ini
OnFailure=openclaw-fleet-update-notify@failed.service
OnSuccess=openclaw-fleet-update-notify@ok.service
```

`openclaw-fleet-update-notify` (root, so it can read the failing unit's journal) then:

1. **Always** writes `/var/lib/openclaw-fleet-update/last-failure` on a failure —
   timestamp, unit result, exit status, checkout commit and the last 40 journal lines.
   The durable, greppable counterpart to `last-success`: if that has stopped advancing,
   this says why, without needing journal access.
2. Pushes to a **Zabbix trapper** item — `1` on failure, `0` on success, so a trigger
   raises *and clears itself* on the next good run.
3. POSTs to a **generic webhook** if `openclaw_control_notify_webhook` is set
   (ntfy/Gotify/Home Assistant/Discord). Empty by default.

Every channel is independent and best-effort, and the script never exits non-zero: a
notifier that failed loudly would mark its own unit failed while the real failure went
unmentioned, and there is nothing left to notify with about a broken notifier. Problems
go to the journal under `SyslogIdentifier=openclaw-fleet-update-notify`.

Email is deliberately not a channel: cockpit's postfix has no `relayhost` and
`myhostname=cockpit.localdomain`, so mail reaches a local mailbox nobody reads.

The Zabbix side is created by **`playbooks/zabbix-fleet-update-item.yml`** on host
`cockpit.home.lan` — a trapper item plus both triggers:

| | |
|---|---|
| Item | Type **Zabbix trapper**, key `openclaw.fleet.update`, type of information **Numeric (unsigned)** |
| Trigger — run failed | `last(/cockpit.home.lan/openclaw.fleet.update)=1` |
| Trigger — runs stopped | `nodata(/cockpit.home.lan/openclaw.fleet.update,10d)=1` |

The second trigger is the one that would have caught 2026-08-02: a timer that stops
firing altogether sends nothing at all, so only a nodata check notices. 10d spans the
weekly schedule plus its randomized delay.

> **This was a manual TODO for months, and it cost exactly what it was predicted to.**
> The item was never created by hand, and there were *two* faults rather than one. The
> missing item is the obvious half — the server accepts each value and discards it,
> logging `processed: 0; failed: 1`. The other half is that this notifier had
> `/etc/zabbix/zabbix_agentd.conf` hardcoded, and cockpit runs **agent2**
> (`zabbix_agent2.conf`), so once that migration happened the file stopped existing,
> the script's `[ ! -r ]` guard fired, and `zabbix_sender` was never invoked at all.
> Net effect: the timer failed on **2026-08-16** and **2026-08-23** and nothing said a
> word — `last-success` still read 2026-08-09 when this was found on 2026-08-24. The
> config path is now a *list* tried in order
> (`openclaw_control_notify_zabbix_confs`), because the failure mode was the
> hardcoding, not the value. Both halves must be applied for the channel to work:
> `zabbix-fleet-update-item.yml` for the item, `openclaw-automation.yml` to re-render
> the script.

Test either path without waiting for Sunday:

```bash
systemctl start openclaw-fleet-update-notify@failed.service
journalctl -t openclaw-fleet-update-notify -n 20
```

A hand-started `@failed` is detected as a test and **does not touch
`last-failure`**. The notifier compares the outcome it was handed against the
unit's real state: started by hand, `openclaw-fleet-update.service` sits at
`result=success`/`exit_status=0`, because it never ran. Such a run is written
to `last-test` instead, carrying an extra `manual_test=yes` line, and the
journal says so explicitly.

That distinction exists because this command used to destroy evidence. Before
2026-08-25 the test wrote straight into `last-failure`, producing a file named
`last-failure` that said `result=success` — and overwriting the real record of
the last genuine failure. It happened for real: a test on 2026-08-24 wiped the
2026-08-23 record, which had to be rebuilt from the journal. A genuine failure
can never be mistaken for a test in the other direction, since `OnFailure=`
only fires when the unit actually failed.

The Zabbix value is still pushed on a test — exercising the trapper → item →
trigger chain is the point — so expect the `last run FAILED` trigger to fire.
It clears on the next successful run.

## Bumping the OpenClaw version

The version is pinned by a human commit, not derived at runtime:

1. Edit `openclaw_version` in `group_vars/openclaw.yml` (npm version string — note the
   GitHub release tag is `v`-prefixed, e.g. package `2026.7.1-2` ↔ tag `v2026.7.1`).
2. Commit and push.
3. Run `playbooks/update-openclaw.yml`, or just wait for the weekly
   `openclaw-fleet-update` timer to pick the commit up — `common`'s install task no-ops
   on any host already at that version.

## Adding or rebuilding a host

The install is npm-owned and stateless on disk (no release tree to reconcile), so onboarding
a node is:

1. **Reachability.** The host needs sshd, python3 and the `ansible` user with
   `keys/ansible.pub`. On a host that already has sshd, that is
   `playbooks/users/ansible-user.yml`. On one that does not — a fresh desktop install, say —
   use `playbooks/bootstrap/bootstrap-vm-guest-agent.yml -e bootstrap_vmid=<id>`, which
   goes in through the Proxmox guest agent instead of SSH.
2. **Node.js source.** `playbooks/bootstrap/nodesource-repo.yml --limit <host>`. Do not skip
   this: `common` raises Node.js with `apt name=nodejs state=latest` but deliberately does
   not configure the repo, and Debian 13's own candidate (20.19) is *below*
   `openclaw_node_min_version`, so `common` would appear to succeed on a host that cannot
   run the pinned CLI.
3. **Inventory.** Add it to the relevant topology group (`vms`, `k8s_workers`, …) so it
   lands in `openclaw_nodes`; add it to `openclaw_optional` as well if it is not expected
   to be powered on continuously.
4. **Deploy.** `playbooks/deploy-openclaw.yml --limit <host>`. `common` handles the Node.js
   floor, user/group, CLI-path collisions, and the npm install idempotently.
5. **Approve the pairing** once the node registers:
   `playbooks/approve-openclaw-nodes.yml -e openclaw_approve_confirm=true`.

The gateway additionally needs its `.openclaw` state directory restored from
`/var/backups/openclaw-state-*.tar.gz` if this is a disaster rebuild rather than a routine
reprovision.

## Vault

The Ansible Vault password lives at `/etc/ansible-vault-password` on cockpit
(`root:ansible`, mode `0640`) and is wired into `ansible.cfg` via `vault_password_file`, so
`--vault-password-file` no longer needs to be passed by hand. Holds `openclaw_gateway_token`
in `group_vars/openclaw.yml`, the real `gateway.auth.token` value — required on every remote
node for token-mode auth, not a placeholder.

Also holds `opnsense_api_key` / `opnsense_api_secret` in
`group_vars/network_appliances.yml`. These belong to a **dedicated `ansible-writer` API
user**, deliberately separate from the credential the vault repo's `scripts/sync-opnsense.py`
uses: one credential serving two callers could not be revoked or re-scoped independently,
and the OPNsense audit log could not tell them apart. Grant it only *System: Configuration:
Backups* and *Services: Unbound DNS*. Create with:

```bash
ansible-vault encrypt_string --name opnsense_api_key    '<key>'
ansible-vault encrypt_string --name opnsense_api_secret '<secret>'
```

Until they are filled in, the OPNsense plays fail their credentials assert with
instructions and write nothing. Note that reverting these out of git does **not** revoke the
key — delete it in the OPNsense UI as well.

## Claude Code access

See [`docs/claude-access.md`](docs/claude-access.md) for how the `claude` automation
identity is provisioned and scoped on cockpit.
