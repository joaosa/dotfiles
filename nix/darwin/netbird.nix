_:

{
  # NetBird reaches the networks Tailscale does not carry. nix-darwin's module
  # installs the CLI and runs `netbird service run` as a launchd daemon with
  # its state in /var/lib/netbird; joining a network is a one-time
  # `netbird up` (with --management-url for a self-hosted server).
  services.netbird.enable = true;
}
