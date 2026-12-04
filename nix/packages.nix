{
  pkgs,
}:

# The installed inventory. These are direct references, so a package renamed
# or dropped in nixpkgs is a hard eval error (surfaced by `nix flake check`)
# rather than a tool that silently disappears from the environment. Packages
# whose nixpkgs attribute name varies by version are pinned to the preferred
# alias (e.g. go_1_27 in packages/go.nix); if that alias is dropped the error
# tells us to bump it, instead of silently falling back to a different one.
let
  # One Node for PATH and the Node-based tools.
  nodejs = pkgs.callPackage ./packages/nodejs-bin.nix { };
  # One Go for PATH and the Go tools built against it.
  go = pkgs.callPackage ./packages/go.nix { };
in
[
  pkgs.actionlint
  pkgs.age
  pkgs.ansible
  pkgs.asciinema
  pkgs.asciinema-agg
  (import ./packages/azure-cli.nix { inherit pkgs; })
  pkgs.bacon
  pkgs.bash
  pkgs.bat
  pkgs.bottom
  pkgs.cargo-audit
  pkgs.cargo-bloat
  pkgs.cargo-cyclonedx
  pkgs.cargo-deny
  pkgs.cargo-expand
  pkgs.cargo-geiger
  pkgs.cargo-insta
  (pkgs.callPackage ./packages/cargo-llvm-cov.nix { })
  pkgs.cargo-machete
  pkgs.cargo-mutants
  pkgs.cargo-nextest
  pkgs.cargo-outdated
  pkgs.cargo-vet
  pkgs.chafa
  # claude-code and codex are installed via npm for faster upstream cadence;
  # add them here (pkgs.claude-code, pkgs.codex) to install them via Nix instead.
  pkgs.colima
  pkgs.coreutils
  # g-prefixed coreutils (gls, gdate, ...) for scripts that expect the
  # Homebrew-style names; the unprefixed GNU tools above already come first
  # on PATH. The remaining GNU tools without a prefixed nixpkgs variant get
  # wrappers below.
  pkgs.coreutils-prefixed
  pkgs.crane
  # Shadows Apple's curl, whose LibreSSL ignores the bundle's distrust markers;
  # this one reads NIX_SSL_CERT_FILE. pkgs.openssl below does the same for openssl.
  pkgs.curl
  pkgs.delta
  pkgs.delve
  # Runtime for Slack-hosted apps, driven by the `slack` CLI below.
  pkgs.deno
  # devcontainer CLI, driven by the pinned `devc` wrapper below.
  (pkgs.devcontainer.override { inherit nodejs; })
  pkgs.dive
  pkgs.docker
  pkgs.docker-buildx
  pkgs.dust
  pkgs.fd
  pkgs.findutils
  pkgs.fluxcd
  pkgs.fswatch
  pkgs.fzf
  pkgs.gawk
  pkgs.gettext
  pkgs.ghq
  pkgs.git
  pkgs.git-extras
  pkgs.git-filter-repo
  pkgs.gitmux
  pkgs.gitleaks
  pkgs.gnugrep
  pkgs.gnused
  go.package
  pkgs.golangci-lint
  pkgs.gopls
  # Only deadcode: the full set puts some 45 commands on PATH, a `bundle` among them.
  ((pkgs.gotools.override { inherit (go) buildGoModule; }).overrideAttrs {
    subPackages = [ "cmd/deadcode" ];
    # The stock fixup wraps goimports, which this build does not produce.
    postFixup = "";
  })
  pkgs.govulncheck
  pkgs.gore
  # Reads a Nintendo Switch's album over USB for `media assets import`.
  pkgs.gphoto2
  pkgs.htop
  pkgs.hyperfine
  pkgs.imagemagick
  pkgs.inetutils
  pkgs.infisical
  pkgs.jless
  pkgs.jq
  pkgs.just
  pkgs.k3d
  pkgs.k9s
  pkgs.kubectl
  pkgs.kubectx
  pkgs.kubernetes-helm
  pkgs.kubeseal
  pkgs.libheif
  pkgs.lua
  pkgs.miller
  pkgs.mkcert
  pkgs.mtr
  pkgs.neovim
  # Nix LSP and formatter, used by the neovim config (mason only manages
  # tools it can download itself; these come from nixpkgs).
  pkgs.nil
  pkgs.nixfmt
  nodejs
  pkgs.opencode
  pkgs.openssl
  pkgs.oras
  pkgs.parallel
  pkgs.pkg-config
  pkgs.pngquant
  pkgs.poppler-utils
  pkgs.prek
  pkgs.procs
  pkgs.pv
  pkgs.pwgen
  pkgs.qrencode
  pkgs.ripgrep
  (pkgs.callPackage ./packages/roborev.nix { })
  # Formats Obsidian vault notes from neovim (config/rumdl).
  pkgs.rumdl
  pkgs.rustup
  pkgs.scc
  pkgs.sccache
  pkgs.sesh
  pkgs.shellcheck
  pkgs.sops
  pkgs.sox
  pkgs.starship
  pkgs.tailscale
  pkgs.tmux
  pkgs.tree
  pkgs.tree-sitter
  pkgs.units
  pkgs.uv
  pkgs.vegeta
  pkgs.watch
  pkgs.wasm-pack
  pkgs.yq-go
  pkgs.yubikey-manager
  pkgs.zoxide
  pkgs.zsh

  # Headers needed by tools that build against libheif.
  pkgs.libheif.dev

  # Local derivations for tools missing from nixpkgs at the version we want.
  (pkgs.callPackage ./packages/context7-mcp.nix { inherit nodejs; })
  (pkgs.callPackage ./packages/devc.nix { })
  (pkgs.callPackage ./packages/obsidian-headless { inherit nodejs; })
  (pkgs.callPackage ./packages/qpdf.nix { })
  (pkgs.callPackage ./packages/qwen-asr-cli.nix { })
  (pkgs.callPackage ./packages/serena.nix { })

  (pkgs.google-cloud-sdk.withExtraComponents [
    pkgs.google-cloud-sdk.components.gke-gcloud-auth-plugin
  ])

  (pkgs.python313.withPackages (pythonPackages: [
    pythonPackages.pip
  ]))

  # Only the luajit binary; the full package also ships a `lua` clashing with pkgs.lua.
  (pkgs.writeShellScriptBin "luajit" ''exec ${pkgs.luajit}/bin/luajit "$@"'')

  (pkgs.runCommand "gnu-prefixed-tools" { } ''
    mkdir -p "$out/bin"
    for tool in ${pkgs.findutils}/bin/* ${pkgs.gnugrep}/bin/* ${pkgs.gnused}/bin/*; do
      ln -s "$tool" "$out/bin/g$(basename "$tool")"
    done
  '')
]
# Slack publishes no arm64 Linux build of its CLI.
++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
  (pkgs.callPackage ./packages/slack-cli.nix { })
]
