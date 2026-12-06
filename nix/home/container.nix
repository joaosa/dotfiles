{
  lib,
  pkgs,
  username,
  ...
}:

# Home config for the Linux agent containers: the shared module alone. A
# profile's system links its generation; nothing activates it.
let
  homeDir = "/home/${username}";
  # No checkout to link into: each config path is copied into the store by
  # content, so a system only changes when one of them does.
  link =
    relativePath:
    builtins.path {
      name = lib.strings.sanitizeDerivationName (baseNameOf relativePath);
      path = ../.. + "/${relativePath}";
    };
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
      # The linker Rust and cgo drive, cmp, diff, tar, the pager and
      # ssh-keygen: macOS has its own.
      pkgs.gcc
      pkgs.diffutils
      pkgs.gnutar
      pkgs.gzip
      pkgs.less
      pkgs.openssh
      pkgs.pre-commit
      # What native crates build against, found through pkg-config.
      pkgs.ast-grep
      pkgs.cmake
      pkgs.gnumake
      pkgs.libde265
      pkgs.sqlite.dev
      pkgs.sqlite.out
      pkgs.x265.dev
    ];

    file = {
      # post_install.py makes this rustup's default: usable with no download.
      ".rustup/toolchains/image".source = pkgs.callPackage ../container/rust-toolchain.nix { };
      # One directory, so init.lua finds lazy-lock.json beside itself.
      ".config/nvim/init.lua".enable = false;
      ".config/nvim/lua".enable = false;
      ".config/nvim".source = link "config/nvim";
      # post_install.py writes the container's own ignore file there.
      ".gitignore_global".enable = false;
    };

    sessionVariables = {
      # The one UTF-8 locale glibc carries without a locale archive.
      LANG = lib.mkForce "C.UTF-8";
      # Where bindgen looks for libclang, and the C headers it has no
      # wrapper to find: clang's own first, then glibc's.
      LIBCLANG_PATH = "${lib.getLib pkgs.libclang}/lib";
      BINDGEN_EXTRA_CLANG_ARGS = lib.concatStringsSep " " [
        "-isystem ${lib.getLib pkgs.libclang}/lib/clang/${lib.versions.major pkgs.libclang.version}/include"
        "-isystem ${pkgs.glibc.dev}/include"
      ];
    };
  };

  _module.args = { inherit homeDir link; };

  programs = {
    # History lives on the container's named volume.
    zsh.history.path = lib.mkForce "/commandhistory/.zsh_history";
    # Nothing here installs the generation's packages into a profile.
    home-manager.enable = lib.mkForce false;
  };

  # ~/.config/gh is a volume holding the container's own login.
  xdg.configFile."gh/config.yml".enable = false;

  # The manual would be built for Linux and never read.
  manual.manpages.enable = false;
}
