{
  pkgs,
}:

# Host-only tools: container and VM drivers, hardware and account clients.
# The Linux agent containers get packages.nix without these.
let
  nodejs = pkgs.callPackage ./packages/nodejs-bin.nix { };
in
[
  pkgs.colima
  # devcontainer CLI, driven by the pinned `devc` wrapper below.
  (pkgs.devcontainer.override { inherit nodejs; })
  pkgs.dive
  pkgs.docker
  pkgs.docker-buildx
  # Reads a Nintendo Switch's album over USB for `media assets import`.
  pkgs.gphoto2
  pkgs.infisical
  pkgs.k3d
  pkgs.mkcert
  pkgs.tailscale
  pkgs.yubikey-manager
  (pkgs.callPackage ./packages/devc.nix { })
  (pkgs.callPackage ./packages/obsidian-headless { inherit nodejs; })
  (pkgs.callPackage ./packages/qwen-asr-cli.nix { })
]
# Slack publishes no arm64 Linux build of its CLI.
++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
  (pkgs.callPackage ./packages/slack-cli.nix { })
]
