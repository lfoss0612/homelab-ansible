# Claude Code access — the `claude` identity

Runbook for `playbooks/users/claude-user.yml`, which provisions the account Claude Code
uses to operate this repo. A second, purpose-scoped playbook,
`playbooks/users/claude-user-zabbix.yml`, extends the same identity to
zabbix.home.lan — see [On zabbix.home.lan](#on-zabbixhomelan-exception-to-cockpit-only)
below for why that host is an explicit, reasoned exception rather than a reversal of
the policy. [On LiteLLM](#on-litellm-read-only-api-key-writes-go-through-ansible) covers
a third, differently-shaped case: no OS account at all, just a read-only API key.

## Design

| Decision | Reason |
|---|---|
| **cockpit only, plus one reasoned exception** | cockpit is the Ansible control node, so the whole fleet is reachable from there through reviewed playbooks — a second account elsewhere is normally redundant. zabbix.home.lan is the one exception (2026-09-21): real-time Zabbix server diagnostics (tailing `zabbix_server.log`, running `zabbix_server -R <subcommand>` on demand) don't fit the "capture one command's output through a reviewed playbook" shape cockpit-mediated access gives. No `claude` account exists on the other 11 hosts. |
| **Key auth, password locked** | Claude Code's shell calls have no TTY, so a password prompt cannot be answered. Every workaround (`sshpass`, a password in a file) writes the credential into the session transcript. Matches the keys-only convention from `ansible-user.yml`. |
| **Not in `sudo`/`wheel`** | The only escalation is a scoped rule permitting Ansible as the `ansible` user. No direct root on cockpit. |
| **`from=` on the key** | Restricts the key to the workstation it is used from. |
| **Two paths, two keys (2027-01-01)** | The `openclaw.node.common` role already creates `claude` on every node (no sudo, groups `adm`/`systemd-journal`, sshd AllowGroups handled) and writes its `authorized_keys`; it now writes two lines: the desktop key (`keys/claude_ed25519.pub`, `from="10.10.5.0/24"`, direct login) and the cloud key (`keys/claude_cloud_ed25519.pub`, `from="10.0.5.10"`, `restrict,pty`), which is reached by jumping with `ssh -J claude@10.0.5.10 claude@<host>`. Two keys so each path is pinned to its own source and can be revoked alone. Desktop opts out of the cloud line (`claude_cloud_key_enabled: false`); cockpit's cloud line takes the Tailscale range and `port-forwarding` (host_vars). `claude-user.yml`, `claude-user-zabbix.yml` and `claude-user-pbs.yml` write the same lines, because the role and those plays manage one file. To allow the jump, cockpit's `Match User claude` has `AllowTcpForwarding local` with `PermitOpen` limited to port 22 of the inventory hosts (`deploy-claude-ssh-restrictions.yml`); the desktop key keeps `no-port-forwarding`. Apply with `deploy-openclaw.yml --tags privileges --limit <host>`. Read-only commands go over SSH; changes still go through Ansible. |
| **Cloud backup key (2027-01-01)** | A second key, `keys/claude_cloud_ed25519.pub`, lets a cloud Claude session reach cockpit when the desktop is down. It goes over Tailscale through the OPNsense subnet router, which advertises only `10.0.5.10/32`; the tailnet policy allows only `tag:cloud` to `10.0.5.10:22`. The key is pinned with `from=` (Tailscale range and OPNsense), `restrict,pty`, and has the same wrapper-only power as the desktop key. The private half exists only in the cloud environment's variables. Revoke with `claude_cloud_key_enabled: false`. |
| **Defined in git** | Access is reproducible and reviewable, and survives a cockpit rebuild. |

### What the grant actually allows

Running `ansible-playbook` as the `ansible` user is **effectively root on all 13
inventory hosts**, because a playbook can do anything. This is not a capability
reduction. What it buys:

- **Attribution** — `journalctl _UID=$(id -u claude)`, sudo logs, and `last` separate
  Claude's actions from your own `lfoss` work and from unattended timer runs.
- **Independent revocation** — removing `claude` does not disturb automation.
- **No direct root on cockpit** outside of Ansible.

Real capability limits come from withholding the vault password and running
`--check --diff` first.

## Bootstrap

### 1. Generate the keypair (workstation, as `lfoss`)

No passphrase — Claude Code cannot type one. The private key is protected by file
permissions, the same posture as `/home/ansible/.ssh/id_ed25519`.

```bash
ssh-keygen -t ed25519 -a 100 -C 'claude-code@workstation' -f ~/.ssh/id_claude -N ''
install -m 644 ~/.ssh/id_claude.pub /mnt/projects/homelab-ansible/keys/claude_ed25519.pub
```

Only the **public** half is committed, matching `keys/ansible.pub`.

### 2. Get the playbook onto cockpit

Find out what `/opt/ansible` is first:

```bash
ls -d /opt/ansible/.git && git -C /opt/ansible remote -v
```

- **Git checkout** → commit and push from the workstation, then
  `git -C /opt/ansible pull --ff-only`
- **Not a checkout, `/mnt/projects` mounted** → copy `playbooks/users/claude-user.yml`
  and `keys/claude_ed25519.pub` into the matching paths under `/opt/ansible`
- **Neither** → paste the file in via the Cockpit web terminal

### 3. Dry run, then apply

Run on cockpit as the `ansible` user, whose key already lives there — no
chicken-and-egg with an account that does not exist yet.

```bash
sudo -iu ansible
cd /opt/ansible
ansible-playbook playbooks/users/claude-user.yml --limit cockpit.home.lan --check --diff
ansible-playbook playbooks/users/claude-user.yml --limit cockpit.home.lan
```

Requires the `ansible.posix` collection, already a dependency of `lfoss-user.yml`:

```bash
ansible-galaxy collection list ansible.posix
```

The playbook self-tests at the end, printing `claude -> ansible OK: ansible [core …]`.

### 4. Wire up the client side (workstation)

Add to `~/.ssh/config`:

```
Host cockpit
    HostName 10.0.5.10
    User claude
    IdentityFile ~/.ssh/id_claude
    IdentitiesOnly yes
    ControlMaster auto
    ControlPath ~/.ssh/cm-%r@%h:%p
    ControlPersist 10m
```

`ControlPersist` matters: a discovery sweep is ~20 commands over one connection instead
of 20 handshakes. `IdentitiesOnly yes` stops SSH from offering other keys in the agent,
so the `from=`-pinned key is the only one tried.

Trust the host key explicitly rather than accepting it blind on first connect. On cockpit:

```bash
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Compare against `ssh-keyscan -t ed25519 10.0.5.10 | ssh-keygen -lf -` from the
workstation before appending it to `~/.ssh/known_hosts`.

Verify end to end:

```bash
scripts/ansible-on-cockpit.sh inventory --graph openclaw_control
```

It must print cockpit. `id claude` on cockpit must show **no** `sudo`, `wheel` or `ansible`
group; if it does, the wrapper is not the only escalation path and something else granted it.

### 5. Reduce permission prompts

Add `Bash(ssh claude@*)` to `.claude/settings.json` in this repo so routine calls do not
prompt. Note the **space** before `*`, not a colon — that is the prefix-wildcard form
Claude Code generates and honors.

## Operating

Claude works through `scripts/ansible-on-cockpit.sh` (playbook / probe / inventory / sync),
never as root directly.

### Committed playbooks only (since 2026-12-07)

Lester's decision ("option 1"): Claude may run only what is committed to `main`. The single
sudoers rule is

```
claude ALL=(ansible) NOPASSWD: /usr/local/sbin/claude-ansible
```

`/usr/local/sbin/claude-ansible` is a root-owned copy of `scripts/claude-ansible`. It `cd`s to
`/opt/ansible` itself, and refuses:

- playbooks that are not tracked by git there or have local modifications, and paths outside
  `playbooks/`;
- any option outside a short allow list (no `-i`, `--vault-*`, `-u`, `--become-user`,
  `--private-key`, `--ssh-*-args`, `-M`);
- extra vars whose name is not an allow-listed run-time switch (targets, confirmations,
  versions, snapshot names), any `ansible_*` name except `ansible_user=ansible`, and values
  containing `/`, spaces, quotes or Jinja;
- ad-hoc `ansible` (only `probe <name>` runs a committed `scripts/probes/<name>.sh`).

openclaw has the same rule (`/etc/sudoers.d/openclaw-ansible`, also from `claude-user.yml`) but
is **dry-run only**: the wrapper reads the caller from `SUDO_USER` (set by sudo, not by the
caller) and refuses openclaw any playbook run without `--check` (or `--syntax-check`/`--list-*`)
and `sync`. Applies stay with claude or Lester.

`claude` is no longer in the `ansible` group, so it cannot write `/opt/ansible` (which stays
world-readable). The flow for every change is PR → merge → `sync` → dry run → `--apply`.
`scripts/test-claude-ansible.sh` tests the allow list.

What this does **not** stop: a committed playbook still runs as root on its targets, and Claude
operates GitHub with Lester's own login, so "committed" means reviewed only as long as merges
wait for Lester. That rule is procedural (and enforced by Claude Code's auto-mode classifier),
not technical.

Audit what it did:

```bash
journalctl _UID=$(id -u claude) --since today
grep claude /var/log/auth.log
```

## Revoking

```bash
sudo rm -f /etc/sudoers.d/claude
sudo userdel -r claude
```

Automation is unaffected — the `ansible` identity is untouched. To re-grant, re-run the
playbook.

## On zabbix.home.lan (exception to cockpit-only)

`playbooks/users/claude-user-zabbix.yml` grants a narrower, purpose-built version of the
same identity directly on zabbix.home.lan, reusing the same keypair
(`keys/claude_ed25519.pub`) so `~/.ssh/config`'s `IdentityFile ~/.ssh/id_claude` covers
both hosts unchanged. It differs from `claude-user.yml` in what it actually grants:

| | cockpit (`claude-user.yml`) | zabbix.home.lan (`claude-user-zabbix.yml`) |
|---|---|---|
| Escalates to | `ansible` user, through the `claude-ansible` wrapper (committed playbooks and probes only) | **Nothing — no sudo at all** |
| Extra group | `ansible` (read `/opt/ansible`) | `zabbix` (read `/var/log/zabbix/zabbix_server.log`, mode `0640 zabbix:zabbix` — no sudo needed for this) |
| Grants | Effectively full fleet control via reviewed playbooks | Read-only: `zabbix_server.log` via group membership only |

**2026-09-23:** this used to also grant `claude` root escalation for two fixed, read-only
`zabbix_server -R config_cache_reload`/`-R ha_status` commands (`zabbix_server.conf` is
`0600 root:root`, so even a read-only `-R` call needs root to open it). Removed per policy:
`claude` never gets a root or `lfoss` escalation path anywhere, even a narrowly-scoped one — the
only escalation path anywhere for `claude` is `cockpit` → `ansible`. Re-running
`claude-user-zabbix.yml` actively strips this grant from any host it was previously applied to.

Bootstrap: same shape as cockpit's steps 3–5 above, run from cockpit as the `ansible`
user (which already manages zabbix.home.lan, like every other inventory host):

```bash
sudo -iu ansible
cd /opt/ansible
ansible-playbook playbooks/users/claude-user-zabbix.yml --check --diff
ansible-playbook playbooks/users/claude-user-zabbix.yml
```

Add a second block to `~/.ssh/config` on the workstation:

```
Host zabbix
    HostName 10.0.5.9
    User claude
    IdentityFile ~/.ssh/id_claude
    IdentitiesOnly yes
    ControlMaster auto
    ControlPath ~/.ssh/cm-%r@%h:%p
    ControlPersist 10m
```

Operating pattern — direct SSH, read-only, no sudo of any kind:

```bash
ssh zabbix 'tail -n 100 /var/log/zabbix/zabbix_server.log'
```

Editing `zabbix_server.conf` or reloading its config cache is `ansible`'s job now, not
`claude`'s — see `playbooks/manage-zabbix-server-conf.yml`, run from cockpit as `ansible`
the same way every other fleet change is made:

```bash
sudo -iu ansible
cd /opt/ansible
ansible-playbook playbooks/manage-zabbix-server-conf.yml --check --diff \
  -e '{"zabbix_server_conf_settings": [{"key": "SomeKey", "value": "SomeValue"}]}'
```

## On LiteLLM (read-only API key; writes go through Ansible)

Not an OS account at all — LiteLLM (litellm.home.lan / 10.2.6.1:4000, `litellm`
namespace) is an HTTP API, not a host Claude needs to log into, so the
zabbix.home.lan shape (SSH + group membership) doesn't apply. Same underlying
policy though: Claude gets read-only, reviewed writes go through Ansible.

| | cockpit (`claude-user.yml`) | LiteLLM |
|---|---|---|
| Access mechanism | SSH key, escalates to `ansible` | Bearer token, direct HTTPS call to the LiteLLM API — no SSH involved |
| Role | N/A (shell account) | LiteLLM `proxy_admin_viewer` — "view all keys, view all spend"; cannot call `/model/new`, `/model/update`, or `/model/delete` |
| Credential storage | `keys/claude_ed25519.pub` (git) + private half on the workstation | `LITELLM_API_TOKEN` / `LITELLM_API_URL` exported in `~/.bashrc` on the workstation — the same place `VAULT_PVE_TOKEN`, `VAULT_OPNSENSE_KEY`/`_SECRET`, and `ZABBIX_API_TOKEN`/`ZABBIX_API_URL` already live. Not committed to git. |
| Writes | Reviewed playbooks via `ansible` | `playbooks/manage-litellm-models.yml`, using a *separate* `ansible-litellm-writer` key (`proxy_admin` role) stored ansible-vault-encrypted in `group_vars/litellm.yml` — never the cluster's `PROXY_MASTER_KEY` secret, and never Claude's own read-only key |

Why two LiteLLM keys instead of one: same reasoning `group_vars/network_appliances.yml`
already gives for OPNsense's dedicated `ansible-writer` API user — one credential
serving two callers means neither can be revoked or re-scoped without breaking the
other, and that repo's own history already has an outage caused by exactly that
shortcut. Claude's key can't write regardless, so even if the two were merged
Claude would still route changes through the playbook — but keeping them separate
means the read-only key can be handed out more freely without it also being a
proxy_admin credential.

Both keys are minted directly on the live LiteLLM proxy (UI or API) and placed by
hand — not by Claude, since Claude has no path to `/etc/ansible-vault-password`
(its cockpit sudo grant covers only the `claude-ansible` wrapper,
not `ansible-vault`) and the read-only key is simplest to just set directly.

Operating pattern:

```bash
# Read — direct, no ansible involved
curl -s -H "Authorization: Bearer $LITELLM_API_TOKEN" "$LITELLM_API_URL/model/info"

# Write — reviewed playbook via cockpit, like every other fleet change
sudo -iu ansible
cd /opt/ansible
ansible-playbook playbooks/manage-litellm-models.yml --check --diff \
  -e '{"litellm_model_deletes": [{"model_id": "<id-from-model/info>"}]}'
```

Model inventory and known issues (retired NIM entries, OpenRouter quota, etc.) are
tracked in the vault at `Kubernetes/Services/litellm-models.md`, not here.

Rotating `ansible-litellm-writer` itself is `playbooks/rotate-litellm-writer-key.yml`
— it regenerates the key on the live proxy and re-encrypts it into
`group_vars/litellm.yml` in one run, with `no_log: true` on every task that ever
holds the plaintext so it never appears in Ansible's own console output. Run it the
same way, from cockpit as `ansible`.

## On Kubernetes (read-only kubeconfig on the desktop)

Added 2026-12-16, after a k8s-worker-2 stall took LiteLLM down and no one but Lester could
see pod placement. The `claude` account on the desktop gets `kubectl` (pinned to the
cluster's own version) and `~/.kube/config` for the `kube-system/claude-readonly`
ServiceAccount: the built-in `view` role plus nodes, PVs, storage classes, metrics,
Longhorn and Argo CD status. No Secrets, no exec, no writes. It talks to the API server at
k8s-master's IP (port 6443), never a `.home.lan` name.

- The RBAC objects and token Secret are GitOps: homelab-gitops
  `argocd/argocd/claude-readonly-rbac.yaml`. Merge and sync that first.
- `playbooks/claude-readonly-kubeconfig.yml` reads the token on k8s-master and writes the
  kubeconfig (dry run, then `--apply`, through the cockpit wrapper). It also writes one on
  k8s-master if a `claude` account ever exists there; today none does.
- Revoke: delete the Secret in the cluster (Argo CD recreates it with a new token) or remove
  the bindings from git and the cluster, since the platform tree does not prune.

## Variables

| Variable | Default | Purpose |
|---|---|---|
| `claude_hosts` | `cockpit.home.lan` | Where the account is created. Widen only with reason. |
| `claude_key_from` | `10.10.5.198` | Source-IP restriction on the key. Set to `""` to allow any source — needed if the workstation's DHCP lease moves. |
| `claude_groups` | `[adm, systemd-journal]` | Exact supplementary groups (log reading). Not `ansible`: that made `/opt/ansible` writable. |
| `claude_ansible_wrapper` | `/usr/local/sbin/claude-ansible` | The one command permitted as the `ansible` user. |

## Related

- `playbooks/users/ansible-user.yml` — the automation identity `claude-user.yml` escalates to
- `playbooks/users/lfoss-user.yml` — the admin identity `claude-user.yml` is modeled on
- `playbooks/users/claude-user-zabbix.yml` — the zabbix.home.lan exception, see above
- `playbooks/manage-litellm-models.yml` / `group_vars/litellm.yml` — the LiteLLM write path, see above
- `playbooks/rotate-litellm-writer-key.yml` — rotates the ansible-litellm-writer key itself, see above
- `docs/ansible-user.md` — original bootstrap notes
