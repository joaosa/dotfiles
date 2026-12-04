# dotfiles

[![ci](https://github.com/joaosa/dotfiles/actions/workflows/ci.yml/badge.svg)](https://github.com/joaosa/dotfiles/actions/workflows/ci.yml)

Declarative macOS development environment using Nix, nix-darwin, Home Manager,
and nix-homebrew. Nix owns the primary package inventory, selected Homebrew
formulae/casks, Home Manager files, fonts, services, and fixed-output assets.

## Security Considerations

This repo installs software and modifies your system. Before running:

1. **Review the code** - Read [`flake.nix`](./flake.nix) and [`nix/`](./nix/) to understand what will be installed
2. **Verify integrity** - Nix uses fixed-output hashes for fetched files, including model data
3. **Preview changes** - Use `make build` before activation

## Installation

### Recommended: Nix

```bash
# Clone and review
git clone https://github.com/joaosa/dotfiles ~/ghq/github.com/joaosa/dotfiles
cd ~/ghq/github.com/joaosa/dotfiles

# Install Nix or Lix first, then review the config and build
$EDITOR nix/packages.nix
make build

# First activation and later changes
make switch
```

This flake is currently configured for:

- host: `Mac`
- user: `joao-sousa-andrade`
- platform: `aarch64-darwin`

The Nix setup manages CLI/dev tools through nixpkgs, user files through Home
Manager, and GUI apps plus macOS-specific formulae through nix-darwin's
Homebrew module.

### Configuration

Add or remove a package by editing the list in
[`nix/packages.nix`](./nix/packages.nix), then `make build` and
`make switch`. Packages are direct references (`pkgs.ripgrep`), so one
dropped or renamed in nixpkgs is a `nix flake check` error rather than a tool
that silently disappears.
That list is shared with the Linux agent containers; tools that only make
sense on the host (Colima, Docker, Tailscale) go in
[`nix/packages-workstation.nix`](./nix/packages-workstation.nix).

Each machine is one `hosts` entry in [`flake.nix`](./flake.nix); host-specific
overrides go in `nix/hosts/<name>.nix`. User files, services, fonts, and
Homebrew casks are configured in [`nix/home`](./nix/home) and
[`nix/darwin`](./nix/darwin).

## Usage

```bash
make switch         # Apply the nix-darwin + Home Manager flake
make build          # Build the system without activating
make check          # nix flake check + formatting check
make update         # nix flake update, restoring flake.lock if the build breaks
make hooks          # install the prek git hooks (run once per clone)
make                # list recipes
```

Recipes target the `Mac` host entry by default; pass `HOST=<name>` to build
another `hosts` entry.

`make switch` builds as your user, then uses sudo to register the system
generation and activate it with the build's pinned `darwin-rebuild`. Run it
without sudo so Git accesses the checkout as its owner.

For development, `nix develop` drops you into a shell with `nixfmt`, `statix`,
`deadnix`, and `prek`. `make hooks` wires the hooks in
[`.pre-commit-config.yaml`](./.pre-commit-config.yaml). CI
([`.github/workflows/ci.yml`](./.github/workflows/ci.yml)) runs the formatting
check and `nix flake check` — which builds every host system and runs the
`statix`/`deadnix` lint checks — on every push and PR. A scheduled workflow
([`.github/workflows/update-flake-lock.yml`](./.github/workflows/update-flake-lock.yml))
opens a weekly PR bumping `flake.lock`.

Run the underlying `nix` commands directly for the rarer operations:
`nix flake check` (validate outputs) and `nix flake update` (update inputs).

### Discuss a document with OpenCode

Start Neovim inside tmux and open a saved document. In normal mode, press
`\oa` (`<localleader>oa`) to open an OpenCode prompt scoped to the cursor
location. In visual mode, select text first and press `\oa` to scope the prompt
to that range.

If no OpenCode server is already running for the working directory, Neovim
opens a detached, 35%-wide pane on the right and starts `opencode --port`
without moving focus away from the document. Later prompts reuse that server.
Type the question in Neovim; the conversation remains visible in the OpenCode
pane. Press `\os` to open the broader OpenCode action selector.

File-backed context is sent as a path and location, so save pending edits before
asking if the agent needs to see them.

### Tool Ownership Exceptions

`node` and `npm` are Nix-managed, while global npm packages install into
`~/.local` through the Home Manager-managed `.npmrc`. `claude` and `codex` are
intentionally installed with npm for now because their upstream CLIs move faster
than nixpkgs; add `pkgs.claude-code` / `pkgs.codex` to `nix/packages.nix` to
install them via Nix instead.

Project-local Rust CLIs are intentionally managed by their own dev symlink flow
rather than Cargo's install registry or this flake. Those symlinks live in
`~/.cargo/bin` and point at the relevant workspace `target` directory.

### Claude Code and Codex devcontainers

The pinned Trail of Bits `devc` CLI is paired with repo-owned templates under
[`config/agent-devcontainer`](./config/agent-devcontainer). The image contains
both Claude Code and Codex, and `agent` is the single entry point:

```bash
agent fleet [<org>]              # trusted org, main Claude account
agent fleet --alt [<org>]        # same org, isolated alt-account container
agent fleet -p <profile> [<org>] # any profile from claudeProfiles
agent fleet [<org>] -- claude    # run a command instead of a shell
agent trust [<org>]              # accept reviewed .git hook/config changes
agent audit [<repo-path-or-url>] # untrusted repo: own VM, isolated logins, strict egress
agent ls                         # list agent containers
agent stop [<org> | --all]       # stop an org's containers, or all of them
agent doctor                     # check the VM, mounts, signing and keychain
agent --help                     # show usage and examples without starting the VM
agent help fleet                 # command-specific help; agent fleet --help also works
```

Inside `~/ghq/github.com/<org>/…` the org can be left out. Fleet starts the
shell or command in the matching repository/subdirectory inside the container,
so `agent fleet -- claude` and `agent fleet -- codex` keep your project context.
Launching from outside the selected org starts at the org root. `agent audit`
takes a repository URL, which it clones into `~/sandbox/audit`; a local target,
including the default current directory, must already be a checkout under
`~/sandbox/audit`. Zsh completes subcommands, orgs and profiles.
Help works without the host container tools installed. Launches check for the
required host tools before starting the VM; a missing tool names the command
to install or add to `PATH`. `agent doctor` also reports these dependencies.
Docker connection failures are errors, including when listing or stopping
containers. `doctor` checks the default Colima profile, and the audit profile
when its VM is running, and reports failed VM probes without treating them as
successful checks. `agent ls` and `agent stop --all` cover both VMs.

Resume work from the same repository and Claude profile:

```bash
agent fleet -- claude --resume       # choose a Claude session
agent fleet --alt -- claude --resume # choose an alt-account session
agent fleet -- codex resume          # choose a Codex session
agent fleet -- codex resume --last   # continue the latest matching session
```

On the host, use `ccm --resume`, `cca --resume`, or `codex resume` from the
repository. Host and container histories are separate; resume in the environment
where you started the session.

For a quick launch without the daily agent update, use `agent fleet --no-update`.
This affects one launch; it keeps authentication and existing update schedules.
To see where startup time goes, run `AGENT_TIMING=1 agent fleet --no-update -- true`.
The launcher prints phase times; the container startup hook also times updates
and Codex authentication. Timings omit command arguments and credentials.

Each container records the template package it was built from. When `make
switch` changes the image or its allowlist, the next launch rebuilds that
container using Docker's layer cache. Named history and login volumes are
preserved; changes made only to the old container filesystem are discarded.
`--rebuild` forces this.

The audit profile runs an image built by Nix from the same Home Manager
config as this Mac ([`nix/container`](./nix/container)): the shared shell,
editor and package list from `nix/home/common.nix` and `nix/packages.nix`,
with Claude Code and Codex taken from nixpkgs so they are read-only inside
the container. There is no base distribution, package manager or sudo in it.
`make switch` only evaluates that image and pins its derivation and tag in
`agent`. The first `agent audit` after a change ships the derivation to a
Nix container inside the audit VM, which builds it there and loads it into
that VM's Docker; a launch that finds the pinned image usable builds nothing. The
builder keeps its store in the `agent-nix` Docker volume, so later builds
only fetch what changed. Each audit launch removes superseded `agent-audit`
tags; Docker keeps one that still backs a container, so it goes on a launch
after that container is replaced. `docker volume rm agent-nix` drops the builder's cache; point it at
the audit VM's socket, `~/.colima/audit/docker.sock`. Fleet still builds
the Dockerfile.

Wrappers stage the trusted Dockerfile and profile in
`~/.cache/agent-devcontainer`, outside the checkout, then pass the config path
explicitly to the Dev Container CLI. They never create or overwrite a
repository's `.devcontainer`, and URL audit destinations are parsed into safe
`host/group/repo` components under `~/sandbox/audit` with symlinks rejected.

The fleet profile is only for trusted organizations. It shares one workspace
across that organization and forwards the host SSH agent for commit signing.
Its checkouts are read-write on the host too, so anything the agent writes into
a `.git` — hooks, exec-capable config such as `core.fsmonitor`, a `commondir`
redirect — runs under host Git as you. Mounts cannot prevent that while the
agent can still commit, so `agent fleet` detects it instead: before launch and
when the container shell exits, it compares each repository's executable Git
state against a baseline and warns until you inspect and run
`agent trust <org>`. Changes you make yourself, such as
`pre-commit install`, need the same acceptance. The container outlives the
shell, so anything still running in it (a backgrounded agent, a second
`agent fleet` shell) can write after the exit check; `agent fleet` warns when
Claude or Codex is still running there, and `agent stop` ends it. Host Git run
meanwhile, including from an IDE or prompt, is not covered.
Its `main` and `alt` Claude profiles use different containers and named volumes,
so credentials, onboarding state, and histories stay isolated. `main` remains
the default and retains the original fleet container identity. The selected
Claude OAuth token and the Codex API key are read from the login keychain only
by this trusted wrapper:

```bash
# Claude main account
ccm setup-token
security add-generic-password -U -a "$USER" -s claude-code-oauth -w

# Claude alt account
cca setup-token
security add-generic-password -U -a "$USER" -s claude-code-oauth-alt -w

# Codex: mint an API key at platform.openai.com (no CLI equivalent exists)
security add-generic-password -U -a "$USER" -s codex-api-key -w
```

Each `setup-token` command prints a token; paste it at the corresponding hidden
`security` password prompt. The wrapper exports the chosen item as
`CLAUDE_CODE_OAUTH_TOKEN` and the Codex item as `CODEX_API_KEY`. Claude reads its
variable directly; Codex's interactive TUI does not, so the post-start hook
exchanges a forwarded `CODEX_API_KEY` for persistent credentials via
`codex login --with-api-key`. In both cases the keychain secret takes precedence
over an earlier interactive login inside the container.

Both secrets are optional; without one, the wrapper unsets its variable and
warns, and that agent falls back to interactive login backed by the selected
profile's persistent volume. Use `/status` in Claude or inspect
`$AGENT_CLAUDE_PROFILE` to confirm the active fleet account.

Shared guidance lives in [`config/agents/CLAUDE.md`](./config/agents/CLAUDE.md).
On activation, Home Manager links `~/.claude-shared/CLAUDE.md` to that source,
backing up the previous real file with its configured `.hm-backup` suffix.
Claude profiles and Codex's `~/.codex/AGENTS.md` keep their shared-tree links.
Fleet mounts the repository file directly, read-only, so Colima can find it
through its existing checkout mount. The audit VM has no checkout mount, so
audit binds the copy `make switch` installed with the templates. Skills remain
externally managed in `~/.claude-shared/skills`, exposed to Codex at
`~/.agents/skills`; a skill that is a symlink into a checkout is a dangling
link inside audit containers.

Shared coding skills use each repository's instructions and verification commands.
`workflow` handles routine changes in one agent; substantial or sensitive changes
receive additional planning and review. `code-docs` maintains software documentation,
while `docs` handles standalone documents. Skill exclusions are listed
in [`config/agents/codex-skill-exclusions.json`](./config/agents/codex-skill-exclusions.json).
The policy excludes duplicate synced skills, `docx`, `morning`, `setup-writing-style`,
`pptx`, `xlsx`, `pdf`, and all skills in the Work Pets, Pages, and Sites plugins.
Patterns cover shared sync bundles and locally cached plugin versions; activation
discovers new matching versions when they are installed.
Activation adds missing exclusions for installed paths to the host Codex config,
preserving other settings, comments and per-path re-enables. It does not remove
skill files, uninstall plugins, or disable the specialized coding/security skills.
Restart Codex after applying the exclusions.

Claude hides the same six synced skills through `skillOverrides` in the shared
settings in [`nix/home/workstation.nix`](./nix/home/workstation.nix), merged into each
profile on activation. Plugin skills have no Claude counterpart to exclude.

The shared guidance also has agents run every change through roborev: submit,
check the findings against the code, fix or answer them, and resubmit until the
review passes or the guidance's stop conditions apply. Reviews through the local daemon and the default agent in
`~/.roborev/config.toml` are exempt from the outbound-data rule.

roborev rewrites that file itself, so activation sets only the chosen keys in
place (default agent, Claude command, `review_min_severity = "medium"` so
low-only findings pass) and leaves everything else, including secrets, local.

Public web requests containing no private or identifying data do not have a blanket
Claude permission prompt. The shared outbound-data rule still requires approval for
each request containing protected data, including web queries. Shell commands and
account connectors retain their existing prompts.

Fleet also refreshes both agents on start, at most once a day, because the image
pins them at build time and a self-update cannot outlive the container. The
audit profile keeps the pinned build. Failed or interrupted refreshes wait
15 minutes before retrying, so repeated launches during an outage do not keep
paying the update timeout.

Fleet applies an outbound domain allowlist, and additionally admits GitHub's
published web/api/git IP ranges so SSH pushes through the forwarded agent do
not depend on a DNS snapshot of `github.com`. Both profiles' lists are defined
once in [`nix/container/profiles.nix`](./nix/container/profiles.nix) — currently
identical, since fleet's Serena launch pulled PyPI into the shared base; audit
is where ecosystems fleet has no use for would go. Audit's list is baked into
its Nix image; fleet's reaches the Dockerfile build through the config that
`make switch` stages. The root entrypoint arms the firewall
before anything else runs, so the agent refresh is confined too. DNS goes
through a local `dnsmasq` that forwards only allowlisted names (and their
subdomains) and refuses the rest, so lookups such as `<secret>.attacker.tld`
cannot tunnel data out; every other uid's port-53 traffic is redirected to it,
and its answers extend the IP allowlist as CDN addresses rotate. The trade-off
is that in-fleet web browsing (Claude's WebFetch/WebSearch) only reaches
allowlisted hosts — extend the allowlist when a task legitimately needs more.
The firewall limits credential exfiltration to attacker infrastructure; it
cannot stop misuse of a forwarded token against an allowlisted service such as
`api.github.com`.

The audit profile does not forward `CLAUDE_CODE_OAUTH_TOKEN`,
`ANTHROPIC_API_KEY`, `CODEX_API_KEY`, `OPENAI_API_KEY`, or the SSH agent. It
uses distinct per-repository Claude, Codex, and `gh` volumes, leaves Claude
permission prompts enabled, mounts the checkout's whole `.git` read-only,
disables inherited commit signing, and applies an outbound domain allowlist. A
writable `.git` would let the container plant hooks, config such as
`core.fsmonitor`, or a `commondir` redirect that host Git then executes, so
audit containers can inspect history but not commit; review and commit their
worktree changes on the host. Authenticate inside it as needed; for Codex on a
headless container, use:

```bash
codex login --device-auth
```

Capabilities are dropped to the few the root entrypoint needs (`NET_ADMIN`/
`NET_RAW` for the firewall, ownership fixes, and the user switch); the agent
runs as a non-root user with no sudo grant under `no-new-privileges`, so it
holds none of them. No profile relaxes Docker's default seccomp or AppArmor
confinement: the container boundary is the sandbox. Codex therefore uses the
devcontainer as its external sandbox in every profile — its nested Bubblewrap
sandbox, which would need `SYS_ADMIN`, `SYS_PTRACE`, and an unconfined seccomp
profile, stays disabled — and audit retains its approval prompts.

Docker runs inside the Colima VM, so a container escape lands in the VM's Linux
rather than on macOS. [`config/colima/colima.yaml`](./config/colima/colima.yaml)
replaces Colima's default read-write home mount with only the devcontainer bind
sources, so `~/.ssh` and shell rc files are never shared with the VM; fleet
binds the signing pubkey from `config/git/id_ed25519.pub`. This applies to all
Docker use: a host path outside those mounts binds as an empty VM directory,
which the wrappers detect and refuse for their workspaces. Mount changes need
`colima stop && colima start`.

Audit containers run in a second VM, the `audit` Colima profile
([`config/colima/audit.yaml`](./config/colima/audit.yaml)), so an untrusted
repository shares no kernel with fleet. That VM mounts only `~/sandbox/audit`
read-write, plus the staged templates and the skills directory read-only: no
`~/ghq`, no forwarded SSH agent, and none of fleet's login volumes. An escape
from an audit container therefore cannot plant Git hooks in trusted checkouts
or sign with the host's keys. `agent audit` starts the VM on demand without
making it the active Docker context, and `agent` addresses each VM by its
socket instead of trusting that context. Audit containers
created before this split stay on the default VM: stop and remove them there
with `docker stop` and `docker rm`. Their named login volumes remain until you
drop them with `docker volume rm`, and the audit VM starts with a fresh login. The separation covers
the filesystem, the SSH agent and the kernel; network egress is still limited
by the in-container firewall only. Stop the VM with
`colima stop --profile audit`.

The firewall is defense in depth, not a substitute for the container boundary
or reviewing requested approvals. Extend the domain lists in
[`nix/container/profiles.nix`](./nix/container/profiles.nix) when a project
legitimately needs another package registry; `make switch` restages the
configs and the next launch rebuilds the image. The list is baked into the
image rather than passed as an environment variable, so the root applier
reads it from a root-owned file the agent cannot rewrite.

The package that stages these templates lives in
[`nix/packages/devc.nix`](./nix/packages/devc.nix). Fleet's pinned `CODEX_VERSION`
lives in the Dockerfile (audit takes Codex and Claude Code from the locked
nixpkgs input); its Node version follows
[`nix/packages/nodejs-bin.nix`](./nix/packages/nodejs-bin.nix) and its Go
version [`nix/packages/go.nix`](./nix/packages/go.nix); the Go release
digests sit in `devc.nix`.
Use `make switch` to install updates. The `agent` wrapper is the only
entry point; a bare `devc` is a guard that refuses to run
so upstream's unsafe `up` / `template` / `self-install` / `update` subcommands
cannot be invoked.

## Structure

```
.
├── flake.nix              # Nix flake entry point (hosts attrset + mkHost)
├── nix/
│   ├── packages.nix       # Package inventory shared with the agent containers
│   ├── packages-workstation.nix  # Host-only packages
│   ├── packages/          # Local package definitions missing from nixpkgs
│   ├── container/         # Nix-built agent image and per-profile allowlists
│   ├── hosts/
│   │   └── Mac.nix        # Per-host overrides (one file per machine)
│   ├── darwin/
│   │   ├── default.nix    # nix-darwin system configuration
│   │   ├── homebrew.nix   # nix-homebrew install + declarative casks
│   │   └── tailscale.nix  # Tailscale launchd daemon
│   └── home/
│       ├── default.nix    # Home Manager composer (platform-aware homeDir)
│       ├── common.nix     # Files, shell and packages shared with the agent containers
│       ├── workstation.nix  # Host-only: agent launcher, Claude profiles, services
│       ├── container.nix  # Home config for the Linux agent containers
│       ├── darwin.nix     # macOS-only files and packages (guarded)
│       └── qwen3-asr.nix  # Fixed-output ASR model fetches
├── Makefile               # Task runner
└── config/                # Dotfile source tree linked by Home Manager
    ├── alacritty/alacritty.toml
    ├── agent-devcontainer/  # Claude/Codex image, profiles, firewall
    ├── git/                  # gitconfig, gitignore_global
    ├── hammerspoon/          # init.lua, config/, lib/, modules/
    ├── karabiner/karabiner.json
    ├── nvim/                 # init.lua, lua/
    ├── ruff/ruff.toml
    ├── starship/starship.toml
    ├── stylua/stylua.toml
    ├── tmux/                 # tmux.conf, lightline.conf
    └── yamllint/yamllint
```

(zsh runcoms are generated by `programs.zsh`, not linked from here.)

## Features

### Security

- Fixed-output hashes for downloaded assets and model data
- Flake-pinned Nix inputs via `flake.lock`
- Homebrew activation upgrades disabled under nix-darwin; casks self-update

### Idempotency

- Nix activations are declarative and safe to re-run
- Home Manager owns user-level symlinks and backs up replaced files with `.hm-backup`

### Modularity

- Per-host (`mkHost` + `nix/hosts/`) and per-platform (`home/{common,darwin}`) splits keep a second host cheap to add
- Local package derivations live under `nix/packages/` when nixpkgs does not provide the exact tool/version needed

## Version Management

- [`flake.nix`](./flake.nix) and [`nix/`](./nix/) - primary Nix, nix-darwin, Home Manager, and Homebrew configuration
- `flake.lock` - generated by `nix flake lock`; update inputs with `make update`

## Prerequisites

### SSH Key Setup

Git operations require SSH authentication:

```bash
ssh-keygen -t ed25519 -C "your_email@example.com"
# Add ~/.ssh/id_ed25519.pub to https://github.com/settings/keys
ssh -T git@github.com
```
