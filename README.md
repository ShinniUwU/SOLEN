# **SOLEN (ServerUtils) 🛠️**

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./solen_logo_white.png" />
    <img src="./solen_logo_dark.png" alt="SOLEN Logo" width="420" />
  </picture>
</p>

SOLEN is a modular sysadmin toolkit: a curated collection of shell utilities that automate and standardize maintenance on **Debian-based systems** (Proxmox hosts and LXCs, VPSs, bare metal), with best-effort support for Fedora, Arch and openSUSE.
Every script follows the same contract (dry-run by default, `--yes` to apply, `--json` output, unified logging), and everything is driven through the **`serverutils`** runner.

> ⚙️ **Note:** The project is transitioning from “ServerUtils” to **SOLEN**.
> The runner binary remains `serverutils` until v1.0 (with a `solen` alias coming soon).

---

## 🚀 **Quick Start**

Install with one command:

```bash
bash <(curl -sL https://solen.shinni.dev/run.sh)
```

With no flags it starts a **guided setup**: a few yes/no questions (just you or the whole machine, login summary, Nerd Font icons, Starship prompt, timers, firewall), then the full plan, and nothing changes until you confirm it.
The firewall step shows the exact rules it will load before asking.
Run it again any time with `serverutils setup --guided`.

Unattended (scripts, CI, cloud-init), pass flags instead and no questions are asked:

```bash
bash <(curl -sL https://solen.shinni.dev/run.sh) --user --with-motd --yes
```

What the flag install does
- Downloads a verified release, installs a persistent copy under `~/.local/share/solen/latest`, and puts `serverutils` on your PATH (`~/.local/bin`).
- Adds a guarded MOTD snippet for your shell (bash/zsh/fish). You’ll see a colored system summary on new shells.
- Launches a TUI once (skip with `--no-tui`).

System‑wide install (admins):

```bash
bash <(curl -sL https://solen.shinni.dev/run.sh) --global --with-motd --yes
```

This also installs an `/etc/update-motd.d/90-solen` hook on Debian/Ubuntu/Proxmox so SSH logins show the full MOTD.

Open the runner any time:

```bash
serverutils           # TUI
serverutils list      # scripts with summaries
```

Verify the install:

```bash
serverutils status                 # installed vs latest version
serverutils doctor                 # timers, last backup, firewall and SSH posture
serverutils run health/check -- --json   # quick JSON health snapshot
```

Developers, clone instead of curl:

```bash
git clone https://github.com/ShinniUwU/SOLEN.git
cd SOLEN
./serverutils list
```

---

## 🧠 **About the Runner**

The `serverutils` CLI discovers and executes any SOLEN script in the `Scripts/` tree.

| Example                                             | Description                                         |
| :-------------------------------------------------- | :-------------------------------------------------- |
| `serverutils list --long`                           | Lists all scripts with one-line summaries           |
| `serverutils run <name>`                            | Runs a script by key or name                        |
| `serverutils run security/baseline-check -- --json` | Passes flags to the script (everything after `--`)  |
| `serverutils search health`                         | Searches scripts by keyword                         |
| `serverutils validate`                              | Checks every script's metadata and JSON output      |

Name resolution: an exact `category/name` key or an exact script name always wins (`serverutils run apply` runs `update/apply`).
If a partial name matches several scripts, the runner asks which one you meant. Without a terminal it refuses and asks for the full key instead.

**Audit logs** are written to `~/.serverutils/audit.log`.
Override with `SOLEN_AUDIT_LOG` or `SOLEN_AUDIT_DIR`.

### Updates you can trust (quiet, atomic, rollback)

- Check quietly (reads the channel manifest; caches the result under `~/.local/state/solen`):

```bash
serverutils update             # same as: update --check
serverutils status             # one‑liner update status
```

- Apply an update (verifies checksum and optional signature, swaps atomically, keeps rollback):

```bash
serverutils update --apply            # dry-run: shows what would be installed
serverutils update --apply --yes      # apply it
serverutils update --rollback --yes   # instant rollback to the previous install
```

- Channels: `stable` (default), `rc`, `nightly`. Set via `SOLEN_CHANNEL` or `--channel`.
- Only newer releases count as updates: an older build of the same version is never offered.

- Background timers (user scope):

```bash
serverutils install-units --user
systemctl --user daemon-reload
systemctl --user enable --now solen-update-check.timer
```

> After an update that changes unit files, re-run `serverutils install-units --user --force` (or `--global` with sudo) and `daemon-reload`, because installed units are copies and keep the old contents.

Security:
- Manifests include sha256 and can be signed in CI. To enforce verification, set `SOLEN_SIGN_PUBKEY_PEM` (PEM public key)
  and optional `SOLEN_REQUIRE_SIGNATURE=1` on hosts.
- Updates stage to a temp dir, copy into a sibling folder, then swap it in with a rename, so an interrupted update never leaves a half-written install. The previous version is kept in `latest-prev` for rollback.
- Tarballs with absolute paths or `..` entries are rejected before extraction.
- The bootstrap also supports channels and signature verification:
  - `bash <(curl -sL https://solen.shinni.dev/run.sh) --channel stable --user --with-motd --yes`
  - When `SOLEN_SIGN_PUBKEY_PEM` is set, the manifest signature is verified before applying.

---

## 🧰 **Common Tasks**

### 💾 Backups (Kopia)

```bash
serverutils run backups/install-kopia -- --yes                 # install the kopia CLI
serverutils run backups/run -- run --profile etc               # dry-run: show the plan
serverutils run backups/run -- run --profile etc --yes         # back up
serverutils run backups/run -- verify --all                    # check every profile has snapshots
serverutils run backups/maintenance -- --yes                   # quick repo maintenance (--full for full)
```

- Profiles, sources, excludes and retention live in `config/solen-backups.yaml` (override with `SOLEN_BACKUPS_CONFIG`).
- The repository password is read from `~/.serverutils/kopia-password` (override with `KOPIA_PASSWORD_FILE`); it is created on first use.
- Nightly timers: `solen-backups@<profile>.timer` and `solen-kopia-maintenance.timer` (system variants: `solen-backups-system@` / `solen-kopia-maintenance-system`).
- With `--yes`, the policy file must allow `backup-profile:<name>` and `backup-path:<dest>`, otherwise the run is refused (exit 4).

### 🔐 Security

```bash
serverutils run security/baseline-check                        # read-only posture report
serverutils run security/ssh-audit                             # effective sshd settings (via sshd -T)
serverutils run security/ssh-harden -- --dry-run               # preview the managed sshd block
serverutils run security/firewall-apply -- --service web --trust-iface tailscale0   # preview rules
serverutils run security/firewall-apply -- --service web --persist --yes            # apply and persist
```

- `ssh-harden` writes one managed block at the top of `sshd_config` so it wins over drop-ins and `Match` blocks. It only changes `Port` when you pass `--port`, and it refuses to apply (exit 11) if the effective config would not match.
- `firewall-apply` picks the backend automatically: **firewalld** when it is running (RHEL, Rocky, Alma, Fedora), then ufw, nftables, iptables. Force one with `--mode`.
  - firewalld: ports go to the default zone as permanent rules and `--trust-iface` moves the interface to the `trusted` zone. If firewalld is stopped it is configured offline first and then started, so SSH is already open when it starts filtering.
  - nftables: rules live in a dedicated `inet solen` table, so Docker, Tailscale and other rulesets are left alone. `--persist` installs `/etc/solen/solen.nft` and enables `nftables.service`.
  - A failed step rolls the firewall back to how it was.
- Always keep a second SSH session open while changing SSH or firewall settings.

### 🛟 Recovery

```bash
serverutils run recover -- ssh                # dry-run: show the plan
serverutils run recover -- ssh --yes          # roll back the last ssh-harden change
serverutils run recover -- firewall --yes     # drop SOLEN's firewall rules and reopen inbound traffic (stops firewalld until reboot)
serverutils run recover -- motd --yes         # remove the SOLEN MOTD hooks
```

---

## 📐 **SOLEN Standards (v0.1)**

Each script implements consistent arguments, exit codes, and JSON output.

**Flags & Environment**

```
--dry-run, --json, --yes
SOLEN_NOOP=1, SOLEN_JSON=1, SOLEN_ASSUME_YES=1
```

**Exit Codes**

```
0 = ok
1 = usage error
2 = missing dependency or environment
3 = partial success
4 = refused (policy)
>=10 = script-specific
```

**JSON Contract**
Every output line follows this schema:

```json
{
  "status": "ok|warn|error",
  "summary": "short text",
  "host": "hostname",
  "ts": "timestamp",
  "details": {},
  "metrics": {},
  "op": "category" // optional
}
```

Multi-record outputs use **NDJSON**. In `--json` mode stdout carries only JSON; tool chatter (for example kopia progress) goes to stderr.
Schema reference: [`docs/json-schema/solen.script.schema.json`](./docs/json-schema/solen.script.schema.json)

---

## 🔒 **Privilege Model**

* Scripts declare if they need root (`root: true` in metadata).
* Most only request elevation for specific actions (e.g., apt, systemctl, nft).
* Designed around **least privilege**: everything runs safely as non-root unless required.
* Changes are gated by an optional policy file (see `config/solen-policy.example.yaml`).
* For minimal terminals, set `SOLEN_PLAIN=1` to disable emojis and colors.

---

## 🧩 **Categories**

Scripts live in [`Scripts/`](./Scripts/), organized by domain:

| Category                                               | Description                                   |
| :----------------------------------------------------- | :-------------------------------------------- |
| [`backups/`](./Scripts/backups/)                       | Kopia backups, verify, prune, maintenance 💾  |
| [`docker/`](./Scripts/docker/)                         | Manage containers, images and compose apps 🐳 |
| [`health/`](./Scripts/health/)                         | Health checks with thresholds 🩺              |
| [`inventory/`](./Scripts/inventory/)                   | Read-only host snapshot 📋                    |
| [`log-management/`](./Scripts/log-management/)         | Clean and rotate logs 🪵                      |
| [`motd/`](./Scripts/motd/)                             | Login system summary 🪄                       |
| [`network/`](./Scripts/network/)                       | Show IPs, ports, connectivity 🌐              |
| [`pkg/`](./Scripts/pkg/)                               | Cross-distro package management 📦           |
| [`security/`](./Scripts/security/)                     | Baseline, SSH hardening, firewall 🔐          |
| [`services/`](./Scripts/services/)                     | Ensure systemd services are up ⚙️             |
| [`system-maintenance/`](./Scripts/system-maintenance/) | Updates, cleanup, apt tasks 🔧                |
| [`update/`](./Scripts/update/)                         | SOLEN self-update and rollback 🔄             |
| [`doctor.sh`](./Scripts/doctor.sh), [`recover.sh`](./Scripts/recover.sh) | Quick health overview and recovery 🛟 |

List everything:

```bash
serverutils list --long
```

---

## 🧾 **Capabilities Overview**

| Key                                  | Verbs           | Root | Tags                | `--json` | Dry-run default |
| :----------------------------------- | :-------------- | :--- | :------------------ | :------- | :-------------- |
| backups/run                          | backup          | no   | backup, retention   | ✅        | ✅               |
| backups/maintenance                  | prune, maintain | no*  | backup, kopia       | ✅        | ✅               |
| backups/install-kopia                | install         | no*  | backup, kopia       | ✅        | ✅               |
| docker/list-docker-info              | info            | no   | docker, inventory   | ✅        | read-only       |
| docker/update-docker-compose-app     | ensure, fix     | no   | docker, deploy      | ✅        | ✅               |
| health/check                         | check           | no   | health, monitoring  | ✅        | read-only       |
| inventory/host-info                  | info            | no   | inventory           | ✅        | read-only       |
| network/network-info                 | info, check     | no   | network, inventory  | ✅        | read-only       |
| security/baseline-check              | check, info     | no   | security            | ✅        | read-only       |
| security/ssh-audit                   | audit, info     | no   | security, ssh       | ✅        | read-only       |
| security/ssh-harden                  | audit, apply    | no*  | security, ssh       | ✅        | ✅               |
| security/firewall-status             | info, check     | no   | security, firewall  | ✅        | read-only       |
| security/firewall-apply              | apply, ensure   | no*  | security, firewall  | ✅        | ✅               |
| install/guided                       | install         | no*  | install, setup      | —        | asks first      |
| services/ensure                      | status, ensure  | no   | services, systemd   | ✅        | ✅               |
| log-management/clear-logs            | fix             | yes  | logs, cleanup       | ✅        | ✅               |
| system-maintenance/update-and-report | update, upgrade | no*  | apt, update         | ✅        | ✅               |
| update/apply                         | install         | no   | update, rollback    | —        | ✅               |
| doctor                               | check, info     | no   | health              | ✅        | read-only       |
| recover                              | recover         | no*  | recover, rollback   | ✅        | ✅               |

`no*` = runs as your user and calls `sudo` only for the steps that need it.

---

## 🪄 **Show MOTD on Login (Optional)**

The installer writes guarded blocks to bash/zsh/fish rc files so new shells show a colored system summary.
System‑wide installs also add `/etc/update-motd.d/90-solen` for SSH logins.

**Bash / Zsh**

```bash
[[ $- == *i* ]] && serverutils run motd/solen-motd -- --full
```

**Fish**

```fish
if status is-interactive
    serverutils run motd/solen-motd -- --full
end
```

Or let the runner print a tailored snippet:

```bash
serverutils setup-motd
```

**Look**

The summary starts with your hostname in big block letters (built in, no figlet needed). Settings live in `~/.config/solen/motd.conf` (or `/etc/solen/motd.conf` for everyone):

```ini
icons=nerd          # Nerd Font icons next to each line (default: none)
hostname_banner=0   # hide the big hostname (default: 1)
```

The same can be set per shell with `SOLEN_ICONS=nerd` and `SOLEN_MOTD_HOSTNAME=0`.
Icons need a Nerd Font in your terminal; without one they show up as empty boxes, which is why they are off by default.

Tips
- Hooks run the runner with `SOLEN_RUN_QUIET=1` to hide extra chatter.
- Prefer monochrome? replace `--full` with `--plain`.
- The MOTD shows a one-line reminder (at most once a day) when a newer release is cached.
- See [`docs/MOTD.md`](./docs/MOTD.md) for details and system-wide setup.

---

## 📚 **Docs**

| File                                                                                       | Purpose                           |
| :----------------------------------------------------------------------------------------- | :-------------------------------- |
| [`docs/INSTALL.md`](./docs/INSTALL.md)                                                     | Install options                   |
| [`docs/FIRST5.md`](./docs/FIRST5.md)                                                       | First 5 minutes demo flow         |
| [`docs/BACKUPS.md`](./docs/BACKUPS.md)                                                     | Backup profiles and CLI           |
| [`docs/LOGGING.md`](./docs/LOGGING.md)                                                     | Log paths and rotation            |
| [`docs/PLAYBOOKS.md`](./docs/PLAYBOOKS.md)                                                 | Security posture & automation     |
| [`docs/MOTD.md`](./docs/MOTD.md)                                                           | Auto-MOTD setup & SSH integration |
| [`docs/SHELL.md`](./docs/SHELL.md)                                                         | Optional zsh + starship polish    |
| [`docs/SOLEN_SPEC.md`](./docs/SOLEN_SPEC.md)                                               | Script contract and conventions   |
| [`docs/ROADMAP.md`](./docs/ROADMAP.md)                                                     | What's planned                    |
| [`docs/json-schema/solen.script.schema.json`](./docs/json-schema/solen.script.schema.json) | JSON contract                     |

---

## 💡 **Tips**

* `SOLEN_JSON=1` forces JSON mode (useful for CI).
* `SOLEN_NOOP=1` forces dry-run behavior globally.
* `SOLEN_ASSUME_YES=1` is the same as passing `--yes`.
* `SOLEN_LOG_DIR=/path` overrides the default log base (`/var/log/solen` or `~/.local/share/solen`).
* Supported distros: Debian/Ubuntu/Proxmox first-class; Fedora/Arch/openSUSE best-effort via the package abstraction.

---

## ♻️ Uninstall

```bash
serverutils uninstall              # show what would be removed
serverutils uninstall --yes        # remove the runner and the login summary hooks
serverutils uninstall --all --yes  # also timers, config, state and the installed copy
```

Add `--global` for a system-wide install.
`--all` never deletes `~/.serverutils`, because it holds the Kopia repository password you need to restore backups.

---

## 🤝 **Contributing**

Found a bug or want to extend the toolkit?

* 🧠 Ideas & Bugs → [Open an Issue](https://github.com/ShinniUwU/SOLEN/issues)
* 💻 Code → see [CONTRIBUTING.md](./CONTRIBUTING.md)
* 🌈 Conduct → follow [CODE_OF_CONDUCT.md](./CODE_OF_CONDUCT.md)

CI runs ShellCheck (warnings fail the build), shfmt, bats and a JSON contract check on every push.

---

> **SOLEN 0.1.0 — “Aegir”**
> Built for admins who want speed, structure, and safety.
