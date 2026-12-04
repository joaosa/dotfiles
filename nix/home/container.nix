{
  lib,
  pkgs,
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

    # Pinned and read-only here, where the host takes them from npm: nothing
    # in the container can replace the agent binaries.
    packages = [
      pkgs.claude-code
      pkgs.codex
    ];

    # The one UTF-8 locale glibc carries without a locale archive.
    sessionVariables.LANG = lib.mkForce "C.UTF-8";
  };

  # No checkout to link into: each config path is copied into the store by
  # content, so the image only changes when one of them does.
  _module.args = {
    inherit homeDir;
    link =
      relativePath:
      builtins.path {
        name = lib.strings.sanitizeDerivationName (baseNameOf relativePath);
        path = ../.. + "/${relativePath}";
      };
  };

  programs = {
    # History lives on the container's named volume.
    zsh.history.path = lib.mkForce "/commandhistory/.zsh_history";
    # Nothing here installs the generation's packages into a profile.
    home-manager.enable = lib.mkForce false;
  };

  # ~/.config/gh is a volume holding the container's own login.
  xdg.configFile."gh/config.yml".enable = false;
  # post_install.py writes the container's own ignore file there.
  home.file.".gitignore_global".enable = false;

  # The manual would be built for Linux and never read.
  manual.manpages.enable = false;
}
