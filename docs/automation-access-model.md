# How Claude and OpenClaw run Ansible: access model, guardrails and remaining risks

State as of 2026-12-07, after homelab-ansible PRs #25–#34. Owner decisions are quoted from Lester.
Related runbooks: [claude-access.md](claude-access.md) (the `claude` identity),
[execution-model.md](execution-model.md) ("OpenClaw nodes read; Ansible writes"),
[scripts/claude-ansible](../scripts/claude-ansible) (the wrapper and its allow list).

> **Policy (Lester, 2026-12-07):** "claude and openclaw should have readonly access to all the
> hosts. If claude or openclaw need to make any edits, they need to go through ansible, and need
> checked in to github." openclaw runs Ansible **dry runs only** ("option 1 for now").

## 1. The picture

```mermaid
flowchart LR
  subgraph GH["GitHub: lfoss0612/homelab-ansible"]
    PR["Pull request<br/>(opened by Claude)"] -->|"Lester reviews<br/>and merges"| MAIN["main"]
  end

  subgraph DESK["desktop (VM 104, 10.10.5.198)"]
    CC["Claude Code<br/>runs as lfoss"]
    KC[("~/.ssh/id_claude<br/>no passphrase")]
    CC --- KC
  end

  subgraph OCVM["openclaw VM (10.0.5.7)"]
    OC["OpenClaw gateway/agent<br/>runs as openclaw"]
    KO[("~openclaw/.ssh/id_ed25519<br/>O9d6n9…, no passphrase")]
    OC --- KO
  end

  subgraph COCKPIT["cockpit: Ansible control node (10.0.5.10)"]
    UC["claude<br/>groups: adm, systemd-journal"]
    UO["openclaw<br/>groups: adm, systemd-journal"]
    W{{"sudo -u ansible<br/>/usr/local/sbin/claude-ansible<br/>(root-owned wrapper)"}}
    CHK["Checks:<br/>• playbook tracked + unmodified in /opt/ansible<br/>• options and -e names allow-listed<br/>• openclaw: --check / probes / inventory only"]
    A["ansible user<br/>ansible-playbook / probe"]
    REPO[("/opt/ansible<br/>= main after sync<br/>claude/openclaw: read only")]
    KA[("~ansible/.ssh/id_ed25519<br/>Sriyli…, no passphrase")]
    VP[("/etc/ansible-vault-password<br/>root:ansible 0640")]
    UC --> W
    UO --> W
    W --> CHK --> A
    A --- REPO
    A --- KA
    A --- VP
  end

  subgraph FLEET["All 14 SSH hosts"]
    HA["ansible@host<br/>key Sriyli…, from=10.0.5.10<br/>→ sudo root (NOPASSWD, not as lfoss/openclaw)"]
    HC["claude@host<br/>read-only: logs, configs<br/>no sudo"]
    HO["openclaw@host<br/>read-only: logs, configs<br/>no sudo"]
  end

  CC -->|"ssh claude@cockpit<br/>from=10.10.5.0/24, no forwarding"| UC
  OC -->|"ssh openclaw@cockpit<br/>from=10.0.5.7, no forwarding"| UO
  CC -.->|"direct read-only login"| HC
  OC -.->|"direct read-only login"| HO
  A ==>|"SSH as ansible, then become root<br/>(the only write path)"| HA
  MAIN -->|"claude-ansible sync<br/>(fast-forward, as ansible)<br/>+ weekly timer"| REPO
  CC -->|"gh: push branch, open PR"| PR
```

### A change, end to end

```mermaid
sequenceDiagram
  autonumber
  participant L as Lester
  participant C as Claude Code (desktop)
  participant G as GitHub
  participant K as cockpit (claude-ansible)
  participant H as hosts
  C->>G: branch + PR (diff, what the run will change)
  L->>G: review and merge to main
  C->>K: claude-ansible sync
  K->>G: fetch main, fast-forward /opt/ansible
  C->>K: claude-ansible playbook X --check --diff
  K->>H: dry run as ansible
  C->>L: dry-run result
  L->>C: "go"
  C->>K: claude-ansible playbook X  (apply)
  K->>H: apply as ansible → root
  Note over C,K: openclaw can do steps 5–7 (dry run) only. It cannot sync or apply.
```

## 2. Who can do what

| Account | Where it logs in from | Key | On the hosts | On cockpit, as `ansible` |
|---|---|---|---|---|
| **claude** | desktop's VLAN (10.10.5.0/24) | `id_claude` (`ylhi5Y…`), on desktop | read-only on all 14: groups `adm`, `systemd-journal` (+`zabbix` on zabbix), no sudo | wrapper: committed playbooks (dry run **and** apply), probes, inventory, `sync` |
| **openclaw** | the openclaw VM (10.0.5.7) | `O9d6n9…`, on the openclaw VM | read-only on all 14: groups `adm`, `systemd-journal`, no sudo | wrapper: committed playbooks with `--check` only, probes, inventory. No apply, no `sync` |
| **ansible** | cockpit only (10.0.5.10) | `Sriyli…`, on cockpit (backup copy on desktop) | passwordless sudo to root, except `become` lfoss/openclaw | runs everything; driven only by its timers and the wrapper |
| **lfoss** (Lester) | anywhere | `id_lfoss` (`uYDoL9…`), passphrase, on cockpit + desktop; password login on | passwordless sudo | — |
| **root** | key only, no password | Proxmox cluster keys only (pve, pve-ai, pve-router) | — | — |

## 3. Guardrails in place

**Identity and keys**
1. One key per account, the same key on every host, `exclusive` in `authorized_keys`. Old keys are
   removed fleet-wide and the old private keys are moved into `retired-*` folders (#26–#33).
2. Every service key is pinned with `from=`: ansible only from cockpit, claude only from desktop's
   VLAN, openclaw only from the openclaw VM. A copied key is useless from anywhere else.
3. claude and openclaw keys carry `no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-user-rc`.
   On cockpit and zabbix an sshd `Match` block also forces publickey-only and no forwarding (#25, #33).
4. Passwords are locked for ansible, claude and openclaw. Root has no password SSH anywhere (#27).
   omv's root login is off in the OMV UI.
5. lfoss's key has a passphrase (#29–#30). The lfoss account can't be reached from claude or
   openclaw: no sudo/su path, home and `.ssh` not writable, keys not readable (probe `lfoss-reach`).

**Read-only on the hosts**
6. claude and openclaw have no sudo on any host. Their only groups are `adm` and `systemd-journal`,
   which can read logs but not change anything. Probe `readonly-check` finds no path either can write
   outside its own home and temp folders on any host. It tests with `runuser … test -w`, not just
   the permission bits.
7. The common role removes any root grant for openclaw on every node (`/etc/sudoers.d/openclaw`,
   inline `/etc/sudoers` lines).

**Changes only through Ansible and git**
8. On cockpit, claude's and openclaw's only sudo rule is `(ansible) NOPASSWD: /usr/local/sbin/claude-ansible` (#34).
   The wrapper is root-owned, so neither can edit it. It:
   - runs only playbooks that are tracked by git and unmodified in `/opt/ansible`, and only under
     `playbooks/`;
   - allows only `--check --diff -v --list-* --syntax-check --limit --tags --skip-tags -e`;
   - refuses `-i`, `--vault-*`, `-u`, `--become-user`, `--private-key`, `--ssh-*-args` and ad-hoc
     modules;
   - accepts `-e` only for allow-listed switch names (targets, `*_go`, `confirm_*`, versions,
     snapshot names). It refuses `ansible_*` (except `ansible_user=ansible`) and any name about
     users, groups, keys, sudo, paths or commands, and values with `/`, spaces, quotes or Jinja;
   - treats openclaw as **dry run only**, identified by `SUDO_USER`, which sudo sets and the caller
     cannot change.

   `scripts/test-claude-ansible.sh` covers 69 allow/deny cases.
9. claude is not in the `ansible` group, so it can read `/opt/ansible` but not write it, and it can't
   read the vault password (`root:ansible 0640`).
10. The ansible account's sudo excludes `lfoss` and `openclaw` as targets. That's a guardrail
    against an accidental `become_user`, not a wall.
11. Sensitive plays have their own gates: `confirm_pve_router=true`, `confirm_protected_vmids`,
    `*_go=true`, and snapshots before changes (`pre-change-snapshot.yml`).
12. The working rule: dry run first, Lester says go, then apply. Claude never merges without
    Lester's OK, and Claude Code's auto-mode classifier blocked an unapproved merge on 2026-12-07.

**Visibility**
13. sshd `LogLevel VERBOSE` on cockpit and zabbix logs the key fingerprint of every login.
    `claude-access-audit.timer` (weekly) sends claude's access state to Zabbix
    (`homelab.claude.access.audit*`).
14. Read-only probes to re-check any of this at any time: `authkeys-options`, `pubkey-locations`,
    `readonly-check`, `lfoss-reach`, `ssh-key-usage`, `claude-privileges`, `sshd-root-login`.

## 4. Risks that remain, and how to reduce them

Ordered by how much they matter.

| # | Risk | Why it exists | Mitigation |
|---|---|---|---|
| R1 | **Claude Code runs as lfoss on desktop.** It has lfoss's passwordless sudo there (root on desktop) and can read and change all of lfoss's files. | The Claude Code session is started from Lester's desktop login. The `ssh-claude-only` hook stops it using other SSH identities, but that's a tool rule, not an OS boundary. | **A.** Run Claude Code under the separate unprivileged `claude` account on desktop. **B.** Require a password for lfoss's sudo (desktop first, ideally fleet-wide via `lfoss-user.yml`). **C.** Never load `id_lfoss` into the desktop ssh-agent while a Claude session runs, or use `ssh-add -c`. |
| R2 | **The backup copy of the ansible key on desktop** (`~lfoss/.ssh/backup/ansible_id_ed25519`, no passphrase) is readable by Claude Code (R1). Copied to cockpit, it would be accepted (`from=10.0.5.10`), so it's root everywhere **without** the wrapper. | Option A put the recovery copy in lfoss's home on desktop. | **Now:** give the copy a passphrase (`ssh-keygen -p -f ~/.ssh/backup/ansible_id_ed25519`) or move it offline (password manager, USB). Fixing R1 (A) removes the read path. |
| R3 | **Claude uses GitHub as Lester.** "Committed" means "reviewed" only because Claude doesn't merge without approval. | `gh` on desktop is authenticated with Lester's account. | Give Claude its own GitHub identity (machine user or fine-grained token: push branches and open PRs, no write to `main`), and a ruleset on `main` that only Lester can bypass. |
| R4 | **A merged playbook runs as root.** A bad or malicious PR, once merged, can change anything, and the weekly timer runs `main` without anyone watching. | Ansible needs root. Review is the control. | Read every PR diff; keep `--check` before apply; snapshot first (`pre-change-snapshot.yml`); add **sudo I/O logging for the ansible account**, sent to Zabbix, so every root command is recorded per host. |
| R5 | **openclaw's `--check` is not purely read-only.** Tasks marked `check_mode: false` run for real in a dry run, and probes run as root. | These are committed, reviewed, read-only by convention (`lint-check-mode.py`). | Keep `lint-check-mode` in the pre-commit hook. Review any `check_mode: false` task as if it were an apply. If needed, give openclaw probes and inventory only (no playbooks). |
| R6 | **Allow-listed `-e` switches still steer committed playbooks**, e.g. `reboot_host=`, `os_update_hosts=`, `confirm_pve_router=true`. claude can pick targets and pass confirmations. | Those switches are how the playbooks are meant to be driven. | The rule is still "Lester says go". If wanted, move the `confirm_*` and `*_go` switches off the allow list so only Lester can pass them (he runs those plays himself as lfoss). |
| R7 | **Service keys have no passphrase** (ansible, claude, openclaw). Anyone who gets into cockpit, desktop or the openclaw VM as that user has the key. | The automation runs unattended. | Already pinned with `from=`. Keep those three machines patched. Watch `ssh-key-usage` and the sshd VERBOSE logs for unexpected sources. Rotate keys if a machine is suspect. |
| R8 | **Read access is broad.** `adm` and `systemd-journal` read every log, and world-readable configs can hold secrets, e.g. a token in a world-readable file. | Read-only access is the job. | Periodically search for world-readable secrets (a probe). Keep secrets in Ansible Vault and files `0600`. Remove `adm` where the journal is enough. |
| R9 | **lfoss password login is on, and lfoss has passwordless sudo everywhere.** A guessed or leaked password is root. | Lester's decision, as a lockout fallback. | B above (sudo with password), fail2ban/sshd rate limiting, a long unique password, or key-only once the passphrase key has proven itself. |
| R10 | **The wrapper is code.** A bug in `claude-ansible` could let something through. | Allow-list parsing in bash. | 69 tests in `test-claude-ansible.sh`; wrapper changes go through PR like anything else; `claude-user.yml` re-tests the live rule after install and rolls back on failure. |
| R11 | **Existing SSH sessions keep old rights.** Group changes apply at the next login; an open session (including an SSH ControlMaster) keeps the old groups. | How Linux sessions work. On 2026-12-07 a ControlMaster opened before #34 still had the `ansible` group until it was closed. | After any access change, close persistent connections (`ssh -O exit claude@cockpit`) and re-check with `readonly-check`. |
| R12 | **Small leftovers.** openclaw is in `_ssh` on omv (harmless, not managed). Retired private keys remain on disk in `retired-*` folders (no host accepts them). | Cleanup was move-don't-delete on purpose. | Remove `_ssh` membership via a playbook. Delete the `retired-*` folders after a grace period (e.g. 30 days). |

## 5. How to verify, any time

```bash
scripts/ansible-on-cockpit.sh probe authkeys-options   # one key per account, with from= and options
scripts/ansible-on-cockpit.sh probe readonly-check     # groups, sudo, writable paths for claude/openclaw
scripts/ansible-on-cockpit.sh probe lfoss-reach        # no path from claude/openclaw to lfoss
scripts/ansible-on-cockpit.sh probe ssh-key-usage      # which keys actually logged in, from where (30 days)
scripts/test-claude-ansible.sh                         # wrapper allow list, run locally
```
