{
  lib,
  username,
  ...
}:

# Home config for the Linux agent containers: the shared module alone. The
# image bakes its generation in; nothing activates it.
let
  homeDir = "/home/${username}";
in
{
  imports = [ ./common.nix ];

  home = {
    inherit username;
    homeDirectory = homeDir;
    stateVersion = "25.11";
  };

  # The container mounts the checkout's config/ at the host's relative path,
  # so the out-of-store links in common.nix resolve unchanged.
  _module.args = {
    inherit homeDir;
    dotfilesPath = "${homeDir}/ghq/github.com/joaosa/dotfiles";
  };

  # History lives on the container's named volume.
  programs.zsh.history.path = lib.mkForce "/commandhistory/.zsh_history";

  # The manual would be built for Linux and never read.
  manual.manpages.enable = false;
}
