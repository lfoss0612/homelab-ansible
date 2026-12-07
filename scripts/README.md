# Ansible Helper Scripts

## lint-variable-scope.py

**Purpose:** Catch silent empty-variable resolution bugs before they slip into production.

Detects two related classes of issues that cause tasks to skip without error:

1. **Role-only configuration variables in playbooks:** A variable defined in a role's `defaults/main.yml` is referenced in a bare playbook with a `| default(...)` guard. The guard causes the variable to resolve to empty and the task to skip silently, with no error signal. The play still reports `failed=0`.

2. **host_vars filename mismatches:** A file like `host_vars/shortname.yml` doesn't match any inventory hostname (which may be an FQDN). Ansible only auto-loads files matching `inventory_hostname`, so the file never applies and variables silently don't get set.

### Usage

Run from the repository root:

```bash
./scripts/lint-variable-scope.py
```

Exit code 0 means no issues found. Exit code 1 means issues were detected (stderr lists them).

### Examples

**Issue 1: Role-only variable referenced in playbook**

If `openclaw_node_hardening` is defined only in a role's `defaults/main.yml` and referenced in a playbook with `| default(...)`:

```
Configuration variable 'openclaw_node_hardening' is referenced with | default(...) 
but not found in scope (group_vars/ or host_vars/). 
This will silently skip the task.
```

**Fix:** Declare it in `group_vars/` or `host_vars/`:

```yaml
# group_vars/openclaw.yml
openclaw_node_hardening: true
```

**Issue 2: host_vars file with wrong hostname**

If `host_vars/pve.yml` exists but the inventory has `pve.home.lab`:

```
host_vars/pve.yml: uses short hostname 'pve' 
but inventory has FQDN. Possible matches: pve.home.lab
```

**Fix:** Rename the file to match:

```bash
mv host_vars/pve.yml host_vars/pve.home.lab.yml
```

### How it works

1. Extracts all configuration variables from role `defaults/main.yml` files
2. Extracts all variables currently in scope from `group_vars/` and `host_vars/`
3. Finds references to role-config variables with `| default(...)` guards in playbooks
4. Reports any role-config variable that is guarded in a playbook but not in scope
5. Also checks that all `host_vars/*.yml` filenames match actual inventory hostnames

### Integration with CI/CD

Add to your CI pipeline:

```bash
./scripts/lint-variable-scope.py || exit 1
```

This ensures configuration variables don't silently skip before the playbook runs.

## claude-ansible and test-claude-ansible.sh

`claude-ansible` is the only command the `claude` account may run as the `ansible` user on
cockpit (installed root-owned as `/usr/local/sbin/claude-ansible` by
`playbooks/users/claude-user.yml`, since 2026-12-07). It runs committed, unmodified playbooks and
probes from `/opt/ansible`, `ansible-inventory --list/--graph/--host`, and a fast-forward `sync` of
`main`, and allow-lists every option and extra-var name (see its header).
`test-claude-ansible.sh` checks that allow list locally against a throwaway fake repo; run it after
any change to the wrapper.

## lint-check-mode.py

Finds `command`/`shell`/`raw`/`script` tasks that misbehave under `--check` (they are skipped, so a
read-only probe leaves its registered variable empty). Standard library only.

```bash
scripts/lint-check-mode.py                       # playbooks, the openclaw collection, roles
scripts/lint-check-mode.py playbooks/validate-openclaw.yml
scripts/lint-check-mode.py --strict              # warnings fail the run too
```

- `E1`: `changed_when: false` without `check_mode:`. A read-only probe should add
  `check_mode: false`. A task that really changes something (a backup run, a wait) is correctly
  skipped under `--check`; mark it with a `# lint-check-mode: ignore` comment instead.
- `W1`: registers output but sets neither `check_mode` nor `changed_when`.

## lint-playbook-names.py

Enforces the single-run naming rule (see CLAUDE.md): a playbook named `once-<what>.yml` carries a
`# Single-run: pending` marker in its first 5 lines, and a playbook with the marker is named
`once-<what>.yml`. A finished one is deleted, not marked. Standard library only.

```bash
scripts/lint-playbook-names.py                   # everything under playbooks/
```

- `N1`: named `once-*` but no marker. `N2`: marker but not named `once-*`. `N3`: status is not
  `pending` (a `completed` one should be deleted).

## run-lints.sh

Runs `lint-check-mode.py`, `lint-playbook-names.py` and `lint-variable-scope.py` and exits 1
if any fails. The local `.git/hooks/pre-commit` calls it whenever a staged file is under
`playbooks/`, `roles/`, `collections/` or `scripts/`, and blocks the commit on a failure.
The hook lives in `.git/hooks` (not tracked), so a fresh clone needs the call re-added: see the
"Repo lints" block in the existing hook. There is no CI.

## ansible-on-cockpit.sh and probes/

Runs committed-checkout playbooks, read-only probes, inventory queries and the checkout sync
through cockpit (via `claude-ansible`) with all quoting inside the script.

```bash
scripts/ansible-on-cockpit.sh probe list
scripts/ansible-on-cockpit.sh probe versions            # one line per host: OS, kernel, reboot, node, openclaw, zabbix
scripts/ansible-on-cockpit.sh probe failed-units k8s_workers
scripts/ansible-on-cockpit.sh playbook playbooks/validate-openclaw.yml --limit desktop.home.lan   # dry run
scripts/ansible-on-cockpit.sh playbook --apply playbooks/update-openclaw.yml --limit openclaw_nodes
scripts/ansible-on-cockpit.sh inventory --graph
scripts/ansible-on-cockpit.sh sync                       # after a merge
```

A probe is a small read-only shell script in `scripts/probes/`. Its last stdout line is the host
result. A new probe or playbook runs only once it is merged and synced. Without `--apply`,
`playbook` adds `--check --diff`; `command` tasks are skipped under `--check` unless they set
`check_mode: false`.
