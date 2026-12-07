# Claude Code working context

Control-node repo for the homelab's Ansible-managed hosts (14 in `inventory.ini`), living
at `/opt/ansible` on `cockpit.home.lan`. Full detail is in **[README.md](README.md)**
(topology, roles, playbook table, version pinning, vault) — read it before deep work,
don't duplicate it here.

## The one rule that governs everything else

**OpenClaw nodes read; Ansible writes; Argo CD writes the cluster.** Anything found by
debugging on a host gets fixed by a playbook in this repo, never by hand on the host —
that is what makes the change reviewable and survivable across a rebuild. See
**[docs/execution-model.md](docs/execution-model.md)** for the reasoning, the current
enforcement gap, and the TODO to close it.

Corollary: **never grant the `openclaw` user sudo** to make a debugging task easier. The one
sanctioned exception (Lester, 2026-12-07) is on cockpit: openclaw may run the same
`claude-ansible` wrapper as claude, as the `ansible` user, **dry runs only** (`--check`, probes,
inventory; the wrapper refuses anything else for openclaw). No root grant, anywhere.

## Access path

The `claude` user on cockpit (`10.0.5.10`, ssh alias `cockpit`) has no `sudo`/`wheel`
membership and is not in the `ansible` group. Its only escalation (since 2026-12-07, Lester's
"option 1": committed playbooks only) is `sudo -u ansible /usr/local/sbin/claude-ansible`, a
root-owned copy of [scripts/claude-ansible](scripts/claude-ansible) that runs **committed,
unmodified** playbooks and probes from `/opt/ansible` and allow-lists every option and `-e`
switch. Every change therefore goes: PR → merge → `sync` → dry run → `--apply`. There is no
ad-hoc `ansible` and no running a working tree. Full runbook in
[docs/claude-access.md](docs/claude-access.md).

**Always connect as `claude@` explicitly** (`ssh claude@cockpit`, never bare `ssh cockpit`).
`~/.ssh/config` only applies the `id_claude` key under `Match user claude`, so the bare
alias resolves to the human `lfoss` account. `.claude/settings.json` denies every other
ssh form; if a command is blocked, fix the command — do not route around the rule.

- **Use the committed wrapper instead of inline ssh.** The access hook rejects odd quoting (a
  stray quote character in a comment is enough), so all quoting lives in
  `scripts/ansible-on-cockpit.sh`: `playbook [--apply] playbooks/<play>.yml ...` (dry run unless
  `--apply`), `probe <name> [pattern]` (committed read-only probes, `probe list` shows them),
  `inventory --list|--graph|--host`, and `sync`. A new playbook or probe must be merged and synced
  before it can run. Never inline `ssh claude@cockpit "<complex command>"`. Under `--check`,
  `command` tasks are skipped unless they set `check_mode: false`.
- **Extra vars are allow-listed** by name in `scripts/claude-ansible` (targets, confirmations,
  versions, snapshot names); keys naming accounts, groups, keys, sudo, paths or commands are
  refused, and values may not contain `/`, spaces, quotes or Jinja. A new run-time switch needs a
  change there (and in `scripts/test-claude-ansible.sh`).
- **Dry-run first.** `--check --diff` before any real apply.
- **Sync cockpit's checkout with `scripts/ansible-on-cockpit.sh sync`** (fetch + fast-forward of
  `main`, run as the `ansible` user, never root). cockpit has no push credentials. Anything that
  writes `/opt/ansible` as *root* leaves root-owned objects that break the next unattended
  `git pull` (2026-08-02: 335 root-owned paths in one run); `playbooks/openclaw-automation.yml`
  repairs it.

## Naming rule: single-run playbooks are `once-<what>.yml`, and are deleted once applied

A playbook that does a job once (a migration, a cleanup, a one-time repair) and is pointless to
re-run is named `once-<what>.yml` and starts with a marker line right after `---`:

```yaml
---
# Single-run: pending - <what it will do>
```

- Once it has been applied and verified, **delete it** in the same change that records the result in
  the vault (incident note, `VMs/` changelog or DONE.md). Git history keeps the playbook; do not leave
  a finished one in `playbooks/`, where it reads like current automation and can be re-run against a
  host that no longer matches its assumptions. Comments elsewhere that point at it say "deleted, see
  git history".
- A playbook meant to be re-run (standing automation, or a fix needed again after every release
  upgrade, like `fix-apt-repos.yml`) is not single-run and keeps a descriptive name.
- `scripts/lint-playbook-names.py` enforces this: a `once-` name needs the `pending` marker, the marker
  needs the name, and a `completed` marker is an error (delete the file). Run it before committing.

## Gotchas that have already cost time

- **`ansible.cfg`'s key is `collections_path` (singular).** ansible-core 2.19.4 silently
  ignores `collections_paths` with no warning, and falls back to a stale galaxy copy in
  `~ansible/.ansible/collections`. **Verify with `ansible --version` after any
  `ansible.cfg` change** — the "ansible collection location" line is the only proof.
- **The gateway's npm global prefix is `/usr/local`; every other node's is `/usr`.** Never
  hardcode `/usr/bin/openclaw` — resolve it via `openclaw_npm_prefix.stdout`, as the
  `common` role does.
- **Approving a pending node is `openclaw nodes approve <id>`**, not `devices approve` —
  different tables (`nodes status --json` vs `devices list --json`).
- **`pve-router` joined `openclaw_nodes` 2026-08-04**, after previously being deliberately
  excluded. It had been running an independently-managed node this repo never touched; now
  it converges normally via `deploy-openclaw.yml`/`update-openclaw.yml`/`validate-openclaw.yml`,
  including the weekly timer. It hosts the OPNsense VM for the whole house network, so treat
  it carefully — see README.md and `homelab-vault` TODO.md for the fuller writeup.
- **`opnsense.home.lan` IS in the inventory but has no SSH.** It is API-managed
  (`ansible_connection: local` + REST calls from cockpit). **Every `hosts: all` play must be
  `hosts: all:!api_managed`.** This is not cosmetic: because the connection is `local`, an
  `apt`/`useradd` task aimed at it does not fail — it *succeeds against the control node*,
  silently. Use a host pattern, never an `include_tasks` guard, since a pattern is evaluated
  before task selection and cannot be bypassed by `--tags`.
- **OPNsense plays need `become: false`.** `ansible.cfg` sets `become = True` globally, and
  with `ansible_connection: local` that sudos every API call to root on cockpit for no
  reason. It is set both as a play keyword (primary — beats vars and config) and in
  `group_vars/network_appliances.yml` (backstop for ad-hoc runs).
- **The OPNsense API goes through HAProxy at `opnsense.home.lan`, not `10.0.5.1:8443`.**
  The direct listener serves the *public* Let's Encrypt wildcard, so it validates neither by
  IP nor against the internal CA. Do not "fix" a TLS error there with
  `validate_certs: false`. Verified 2026-08-06; reasoning is in
  `group_vars/network_appliances.yml`.
- **OPNsense's `config.xml` contains the internal CA's private key**, every certificate's
  private key, ACME account keys and hashed passwords. Backups go to `/var/backups/opnsense`
  (0700/0600, root) on cockpit — never into git, never into `/opt/ansible`. `.gitignore` has
  a backstop pattern, but don't rely on it.
- **`oxlorg.opnsense.unbound_host` needs `match_fields: [hostname, domain]`.** Its default
  is `[hostname, domain, record_type, value, prio]`, which means a *changed* value makes the
  module treat the record as brand-new and **create a duplicate** instead of updating it.
  Verified against the module source, not the docs.
- **`haos` is not in the inventory at all, on purpose.** It is Home Assistant OS — immutable,
  no apt, read-only `/usr`, no persistent `useradd`, no sshd — so the openclaw roles cannot
  run on it and adding it would only break every `hosts: all` play. Don't "fix" its absence.
- **`openclaw_optional` hosts (currently `desktop`) are normal nodes that may be powered
  off.** Strict plays use `openclaw_nodes:!openclaw_optional`; a second play repeats the
  work with `ignore_unreachable: true`. Any new play over the fleet must keep that split, or
  the weekly convergence timer goes red whenever the desktop is off.
- **`common` does not configure the NodeSource repo**, and Debian 13's own `nodejs`
  candidate (20.19) is below `openclaw_node_min_version`. A new host needs
  `playbooks/bootstrap/nodesource-repo.yml` before `deploy-openclaw.yml`, or the Node.js
  floor task silently installs something too old.
- **The whole fleet is on `2026.7.1-2`** as of 2026-08-01, npm layout everywhere. A host
  still holding a legacy `~openclaw/.openclaw/memory/main.sqlite` fails its startup
  migration when it crosses 2026.5.x — move the file aside, don't delete it. None of the
  12 had one, but a rebuilt-from-backup host could.
- **`/opt/ansible` is a group-shared checkout** (`core.sharedRepository=group`) because
  the weekly timer pulls it as the `ansible` user. Never run a playbook there as root —
  it leaves root-owned files in `.git` and `/home/ansible/.ansible/tmp` that break every
  later run as `ansible`. `openclaw.node.control` repairs this, but don't recreate it.
  This is not theoretical: it killed the 2026-08-02 scheduled run at `git pull`.
- **`command` tasks always report "skipping" under `--check`.** The message is
  `Command would have run if not in check mode` — that is the module having no check
  mode, *not* the `when` evaluating false. Read the `-v` output before concluding a
  guarded repair task didn't fire.
- **The fleet timer notifies via `OnFailure=`/`OnSuccess=`** into
  `openclaw-fleet-update-notify@.service` (Zabbix trapper + optional webhook +
  a `last-failure` file). The Zabbix trapper item must exist server-side or values are
  silently discarded — see README. Anything reading `/opt/ansible` as root needs
  `git -c safe.directory=`, or it gets dubious-ownership errors.
