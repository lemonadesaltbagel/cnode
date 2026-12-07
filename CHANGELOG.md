# Changelog

## Unreleased

Fleet: add a compute or control node once, every machine has it.

- `cnode fleet`: one SSH CA (ed25519, on the admin only, passphrase by default) signs a user
  certificate per control node (principal `cnode`, 52 weeks, no agent/X11 forwarding), a host
  certificate per compute node, and the node registry (`ssh-keygen -Y sign`, serial only goes up)
- the registry lives in a private GitHub repository through `gh` (created if missing; public
  ones refused unless `--allow-public`) or a shared directory; the store is not trusted: readers
  verify against the CA pinned at join time and refuse older serials
- control nodes sync every minute (launchd, `systemd --user` timer, else cron; `rx nodes`
  syncs when the last one is over 5 minutes old), regenerate `ssh_config` (fleet nodes: CA
  known_hosts, `RevokedHostKeys`, `CertificateFile`), docker contexts and the default node, and
  deliver the signed registry to every compute node's inbox
- commands: `init`, `join`, `approve`, `add-node`, `remove-node`, `revoke`, `renew`, `sync`,
  `status`, `info`, `leave`; fleet nodes are marked `(fleet)` in `cnode list` and replace manual
  entries of the same name; malformed registry entries (anything that could inject into
  `ssh_config`) are skipped
- compute nodes: `--fleet-ca KEY` (kept on re-runs, `--no-fleet` removes it) sets
  `TrustedUserCAKeys`, `AuthorizedPrincipalsFile` (node user only), `RevokedKeys` and later
  `HostCertificate` in `05-cnode-fleet.conf`; `cn-fleet-apply` (root; systemd path unit + timer,
  or a loop without systemd) reads the inbox as the node user, accepts only CA-signed registries
  with a higher serial and host certificates for its own key, and ends the node user's SSH
  sessions when new revocations arrive; the join line prints the `cnode fleet add-node` command
- installers: `control --fleet-init STORE` / `--fleet STORE --fleet-ca FP [--fleet-name N]`;
  `--no-docker` is remembered for the background sync
- `cn-status --json` / `rx nodes --json`: `fleet` (CA, serial, revoked count, host certificate)
- agent rules: never run fleet admin commands, tell the user instead
- agent rules: `control --agent-rules-scope DIR` limits the rules to DIR (Claude Code:
  `DIR/CLAUDE.md`; Codex: `~/.codex/AGENTS.md` with a line naming DIR, since Codex stops at the
  git root); `--agent-rules-only FILE` writes the block only to FILE; both take it out of
  `~/.claude/CLAUDE.md` and are remembered for re-runs (`--agent-rules-default` goes back); the
  pre-0.1 `wsl-compute` markers are only replaced in the two default files
- agent rules: `control --agent-rules-hook` (with a scope, needs python3) gives Codex the rules
  through a SessionStart hook, `cnode agent-rules-hook`, that prints them only when the session's
  cwd is inside the scope; installs it in `~/.codex/hooks.json` and its `trusted_hash` in
  `~/.codex/config.toml` (Codex skips untrusted user hooks silently); `--no-agent-rules-hook`
  removes both. Checked end to end with Codex 0.167.2
- tests: `fleetlocal` (gh emulated on a directory) and `fleet` (3 nodes, 2 control users, real
  certificates)

Also:

- `cn-status` / `rx nodes`: Windows admin steps done by hand after the install (the elevated
  `windows-admin.ps1`) drop out of `pending` without a re-install: while `autostart`, `firewall` or
  `power` is pending, the commit query also checks the boot task, the firewall rule and the AC
  timeouts (same criteria as the install; only then, as the firewall module costs about 2 s).
  `autostart`, `never_sleep_on_ac` and the install-time commit-limit warning follow the live state.
- sshd: passwords are accepted again only from private, link-local, loopback and Tailscale
  addresses (`Match Address`, as in the original setup); keys work from anywhere. The one-time
  password login of `cnode add` keeps working on a LAN or tailnet. `--password-anywhere` restores
  passwords from public addresses; `--key-only` is unchanged.
- `rx` finds nvm's `node`/`npm`: `/etc/profile.d/cnode-user-tools.sh` loads `~/.nvm/nvm.sh` in
  non-interactive bash login shells, where `~/.bashrc` returns before nvm's lines.
- WSL nodes: the elevated Windows step also sets "never sleep / hibernate on AC power" (as the
  original setup did) when the active power plan would sleep; otherwise a `power` pending step.
  `windows.json` reports `never_sleep_on_ac`.
- `cn-authorize`: its header no longer claims sshd is key-only.
- `rx`, `wsync` and `cnode add` explain when a node's sshd drops this machine before the SSH
  handshake (OpenSSH 9.8+ `PerSourcePenalties` after failed logins): one unauthenticated
  `ssh-keyscan` after an ssh failure, since `rx`'s `ssh -q` prints nothing then. `rx nodes`
  appends the same note to the node's `error`. The agent rules say what it means and not to retry
  in a loop.
- Tests: the multinode run passes on Debian 13. Its nodes turn off OpenSSH 9.8+'s
  `PerSourcePenalties`, which blocked the one control container after the test's deliberate
  failed logins, and `cnode add n2` is no longer cut short by `| grep -q` (the key install kept
  running inside the container and raced the next check). Troubleshooting entry for the
  penalty's `Connection reset by peer`.

## 0.3.0 - 2026-11-07

Windows host care for WSL nodes, still started from inside WSL.

- WSL nodes prepare Windows through interop (full path to Windows PowerShell): merge
  `.wslconfig` (backup first, other keys and an explicit `memory=` kept) with `memory=M`,
  `swap=ceil(M/4)`, `vmIdleTimeout=-1`, `networkingMode=mirrored`, `autoMemoryReclaim=gradual`;
  never run `wsl --shutdown` or reboot.
- Autostart as in the original setup: scheduled task `WSL Compute Node` at startup without logon,
  plus the Hyper-V firewall rule, run with one UAC prompt (`Start-Process -Verb RunAs`).
- Pagefile sizing against commit-limit crashes: M = floor(RAM - max(6, 0.2 RAM)), pagefile
  P = round(RAM) + M on the drive with the most free space (capped at free - 20 GB, with a loud
  warning), set in the same elevated step; reboot left to the user.
- Steps that could not be done are recorded in `/etc/cnode/pending.json` with the exact command,
  printed at the end of the install and reported by `rx nodes --json` (`hardware.windows`,
  `load.windows_commit_free_gb`, `load.windows_warnings`).
- No second tailnet node inside WSL when Windows already runs Tailscale.
- `--agent-sudo` (NOPASSWD for the node user, off by default); the agent rules now forbid sudo on
  nodes, cover pending Windows steps and the Windows commit headroom.
- New options: `--no-windows`, `--no-elevate`, `--agent-sudo`.
- Tests: formula and `.wslconfig` merge unit tests, parse-only checks of the generated
  PowerShell, the Windows side with mocked interop; Docker tests need 7000 MB free and run in
  memory-limited containers.

## 0.2.0 - 2026-11-07

Simpler deployment: one command inside WSL (or on a Linux box), one on the laptop.

- Removed the Windows PowerShell installer (`install.ps1`) and every Windows-side change
  (enabling WSL, distro registration, `.wslconfig`, firewall rule, power settings, boot task).
  The compute node is set up entirely from inside the WSL2 distro or Linux machine; what still
  needs Windows is documented in "What still needs Windows".
- Tailscale is installed and started inside the distro by default (systemd service, or started
  directly without systemd, userspace networking without a TUN device); `tailscale up` prints the
  login URL, `--authkey` logs in unattended, `--ts-hostname` names the machine, `--no-tailscale`
  keeps LAN-only.
- No restart step on WSL: systemd is enabled for the next start while services are started
  directly now (the old exit code 10 is gone).
- sshd accepts passwords by default (keys keep working; `--key-only` hardens it, replacing
  `--allow-lan-password`). `cnode add` logs in once with the password (prompt, or `CN_PASSWORD`)
  and installs the control node's key, so later `rx`/`wsync` calls never prompt. `cn-authorize`
  stays as a manual alternative.
- Host keys are trusted on first use by default and pinned afterwards; a changed key is refused.
  `--fingerprint` remains for pinning up front; `--accept-new` and `--copy-id` are now no-ops.
- Fixed: the piped install (`curl | bash`) refused the real download URL after it was filled in;
  `tools/set-raw-url.sh` is removed.
- Tests: password login and automatic key install, Tailscale package with stubbed daemon and
  login, `--no-tailscale`, the piped install; the PowerShell tests are removed.

## 0.1.0 - unreleased

First public release, generalised from a private three-script setup (WSL root setup, Windows
admin script, Mac setup).

- One command per role: `install.ps1` (Windows: enables WSL2, installs a distro, then runs the
  node setup inside it), `install.sh node` (plain Linux or WSL), `install.sh control` (macOS/Linux).
  All steps detect what is already there and are safe to re-run.
- Many control nodes x many compute nodes: node registry (`cnode add/list/remove/default`),
  one SSH alias `cn-<name>` per node, `rx -n <node>`, `wsync -n <node>` (one Mutagen session per
  folder x node), `rx nodes [--json]` status of all nodes in parallel, with static `hardware`
  (CPU model, cores/threads, cgroup-effective CPUs, RAM, GPU name/memory/driver/CUDA, OS, WSL)
  kept separate from live `load`. No scheduling.
- Joining: the node prints a join line with its host-key fingerprint; `cnode add --fingerprint`
  pins the host key (`StrictHostKeyChecking yes`, dedicated known_hosts); `cn-authorize` on the
  node admits a control node's key.
- sshd is key-only by default (`--allow-lan-password` restores password logins from private and
  Tailscale ranges, the previous behaviour).
- `.wslconfig` is merged instead of overwritten; the NVIDIA Container Toolkit is installed only
  when a GPU is present; Ubuntu's socket-activated sshd is handled; works without systemd
  (containers).
- Linux control nodes (Mutagen release binary, no keychain options).
- Agent rules block for coding agents, written by default to `~/.claude/CLAUDE.md` (and
  `~/.codex/AGENTS.md` if present) between markers; `--agent-rules FILE`, `--lang zh-CN`,
  `--no-agent-rules`. Covers node selection by hardware and free resources, memory headroom,
  tmux for long jobs.
- Compatible with the private setup: node `wsl` keeps the `wsl` SSH alias and the
  `wsl-<hash>` session names; its `# BEGIN wsl-compute` SSH block is migrated automatically.
- Tests: shellcheck, control install in a throwaway HOME, node install in Debian/Ubuntu
  containers, a multi-node end-to-end run, and a PowerShell parse check.
