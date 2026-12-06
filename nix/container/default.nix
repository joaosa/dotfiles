{ inputs }:

# The Linux agent containers: the shared Home Manager config plus the little a
# container needs around it, as one system directory per profile. The Mac only
# evaluates this; `agent` has a Nix container in each VM build the exact
# derivation pinned here, and containers run from that store, read-only.
let
  system = "aarch64-linux";
  pkgs = import inputs.nixpkgs {
    inherit system;
    config.allowUnfree = true;
  };
  inherit (pkgs) lib;
  username = "vscode";

  home = inputs.home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs = {
      inherit inputs username system;
      hostname = "container";
    };
    modules = [ ../home/container.nix ];
  };
  generation = home.activationPackage;

  # Copied by content, so only a change to these files rebuilds a system;
  # a bare path would drag in the whole flake source and every commit with it.
  byContent =
    relativePath:
    builtins.path {
      name = lib.strings.sanitizeDerivationName (baseNameOf relativePath);
      path = ../.. + "/${relativePath}";
    };
  scripts = builtins.path {
    name = "agent-container-scripts";
    path = ../../config/agent-devcontainer;
    filter =
      path: _:
      lib.elem (baseNameOf path) [
        "apply-firewall.sh"
        "entrypoint.sh"
        "firewall-lockdown.sh"
        "init-firewall.sh"
        "post_install.py"
        "session.sh"
      ];
  };

  # Root's tools for the entrypoint and firewall; the container's /bin.
  systemEnv = pkgs.buildEnv {
    name = "agent-system-bin";
    paths = [
      pkgs.bashInteractive
      pkgs.coreutils
      pkgs.curl
      pkgs.dig
      pkgs.dnsmasq
      pkgs.findutils
      pkgs.gawk
      pkgs.getent
      pkgs.gnugrep
      pkgs.gnused
      pkgs.iproute2
      pkgs.ipset
      pkgs.iptables
      pkgs.jq
      pkgs.procps
      pkgs.python3
      pkgs.util-linux
      pkgs.zsh
    ];
    pathsToLink = [ "/bin" ];
  };

  # Libraries nix-ld offers to binaries that expect a conventional Linux.
  ldLibraries = pkgs.buildEnv {
    name = "agent-ld-libraries";
    paths = map lib.getLib [
      pkgs.stdenv.cc.cc
      pkgs.openssl
      pkgs.zlib
    ];
    pathsToLink = [ "/lib" ];
  };
  loader = baseNameOf pkgs.stdenv.cc.bintools.dynamicLinker;

  exports =
    env:
    lib.concatStrings (
      lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}\n") env
    );

  # What the root entrypoint runs with. Root-owned directories only on PATH.
  rootEnv = {
    PATH = "/usr/local/bin:/bin";
    TZDIR = "${pkgs.tzdata}/share/zoneinfo";
    SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
    NIX_SSL_CERT_FILE = "/etc/ssl/certs/ca-bundle.crt";
  };
  # What every session runs with, stated here so nothing has to run the
  # user's shell to learn it.
  userEnv =
    rootEnv
    // {
      HOME = "/home/${username}";
      USER = username;
      SHELL = "/bin/zsh";
      DEVCONTAINER = "true";
      NIX_LD = pkgs.stdenv.cc.bintools.dynamicLinker;
      NIX_LD_LIBRARY_PATH = "${ldLibraries}/lib";
      AGENT_CODEX_EXTERNAL_SANDBOX = "1";
      CLAUDE_CONFIG_DIR = "/home/${username}/.claude";
      GIT_CONFIG_GLOBAL = "/home/${username}/.gitconfig.local";
      NODE_OPTIONS = "--max-old-space-size=4096";
      NPM_CONFIG_AUDIT = "true";
      NPM_CONFIG_FUND = "false";
      NPM_CONFIG_IGNORE_SCRIPTS = "true";
      NPM_CONFIG_MINIMUM_RELEASE_AGE = "1440";
      NPM_CONFIG_SAVE_EXACT = "true";
      NPM_CONFIG_UPDATE_NOTIFIER = "false";
      PIP_DISABLE_PIP_VERSION_CHECK = "1";
      POWERLEVEL9K_DISABLE_GITSTATUS = "true";
      PYTHONDONTWRITEBYTECODE = "1";
      UV_LINK_MODE = "copy";
    }
    // lib.mapAttrs (_: toString) home.config.home.sessionVariables
    // {
      PATH = lib.concatStringsSep ":" (
        [ "/home/${username}/.nix-profile/bin" ] ++ home.config.home.sessionPath ++ [ rootEnv.PATH ]
      );
    };

  # Read-only files every profile binds over the home, from this repository.
  commonFiles = {
    ".gitconfig" = "config/git/gitconfig";
    ".claude/CLAUDE.md" = "config/agents/CLAUDE.md";
    ".codex/AGENTS.md" = "config/agents/CLAUDE.md";
  };
  # The persistent volumes: name suffix -> mount point.
  volumes = {
    bashhistory = "/commandhistory";
    claude = "/home/${username}/.claude";
    codex = "/home/${username}/.codex";
    gh = "/home/${username}/.config/gh";
  };

  # A profile's system: its two entry points, the files its root filesystem
  # starts from, and what it binds. The base image is empty, so `init` copies
  # rootfs/ into place. The allowlist and scripts are regular root-owned
  # files there: the firewall applier rejects symlinked inputs.
  mkSystem =
    profile: settings:
    pkgs.runCommand "agent-system-${profile}" { } ''
      mkdir -p $out/bin $out/rootfs/{bin,etc/agent-devcontainer,etc/ssl/certs,lib,opt,usr/bin,usr/local/bin,usr/local/lib}
      for entry in entrypoint.sh:init session.sh:session; do
        { echo '#!${pkgs.bashInteractive}/bin/bash'; tail -n +2 ${scripts}/''${entry%:*}; } > $out/bin/''${entry#*:}
      done
      chmod 0555 $out/bin/*
      cp ${
        pkgs.writeText "init-env" (
          exports (rootEnv // lib.filterAttrs (name: _: name == "SSH_AUTH_SOCK") settings.env)
        )
      } $out/init-env
      cp ${pkgs.writeText "session-env" (exports (userEnv // settings.env))} $out/session-env
      ln -s ${generation} $out/home

      cd $out/rootfs
      ln -s ${systemEnv}/bin/* bin/
      ln -s /bin/env usr/bin/env
      ln -s ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt etc/ssl/certs/ca-bundle.crt
      ln -s ${pkgs.nix-ld}/libexec/nix-ld lib/${loader}
      cat > etc/passwd <<'EOF'
      root:x:0:0:root:/root:/bin/bash
      ${username}:x:1000:1000::/home/${username}:/bin/zsh
      agent-dns:x:999:999::/var/empty:/bin/false
      nobody:x:65534:65534::/var/empty:/bin/false
      EOF
      cat > etc/group <<'EOF'
      root:x:0:
      ${username}:x:1000:
      agent-dns:x:999:
      nogroup:x:65534:
      EOF
      printf '%s\n' 'passwd: files' 'group: files' 'hosts: files dns' > etc/nsswitch.conf
      install -m 0555 ${scripts}/apply-firewall.sh ${scripts}/init-firewall.sh usr/local/bin/
      install -m 0444 ${scripts}/firewall-lockdown.sh usr/local/lib/firewall-lockdown.sh
      install -m 0444 ${scripts}/post_install.py opt/post_install.py
      printf '%s\n' ${lib.escapeShellArg (lib.concatStringsSep " " settings.domains)} \
        > etc/agent-devcontainer/allowed-domains.in
      printf '%s\n' ${
        if settings.githubMeta then "1" else "0"
      } > etc/agent-devcontainer/include-github-meta

      ${lib.concatStrings (
        lib.mapAttrsToList (target: source: ''
          install -Dm0444 ${byContent source} $out/files/${target}
        '') (commonFiles // settings.files)
      )}
    '';
  systems = lib.mapAttrs mkSystem profiles;

  # What the Mac pins: the system's store path, the derivation that builds
  # it, how a container of it is run, and an id of all three that a container
  # is labelled with, so a change to any of them replaces it. Plain strings,
  # so the launcher does not depend on Linux store paths. `agent` fills in the
  # @NAME@ placeholders; agent-nix is the VM volume its builder container
  # keeps the store in.
  pin =
    profile: package:
    let
      settings = profiles.${profile};
      out = builtins.unsafeDiscardStringContext package.outPath;
      volume = suffix: "devc-@BASENAME@-${profile}-${suffix}-@ID@";
    in
    rec {
      system = out;
      drv = builtins.unsafeDiscardOutputDependency package.drvPath;
      id = builtins.hashString "sha256" (
        builtins.toJSON [
          system
          run
        ]
      );
      inherit (settings) forward;
      run = [
        "--init"
        "--user=0:0"
        "--cap-drop=ALL"
        "--cap-add=SETUID"
        "--cap-add=SETGID"
        "--cap-add=SETPCAP"
        "--cap-add=CHOWN"
        "--cap-add=FOWNER"
        "--cap-add=DAC_OVERRIDE"
        "--cap-add=NET_ADMIN"
        "--cap-add=NET_RAW"
        "--pids-limit=2048"
        "--security-opt=no-new-privileges"
        # Empty on every start, so only this start's entrypoint can signal.
        "--tmpfs=/run/agent-devcontainer:mode=0755"
        "--workdir=/workspace"
        "--entrypoint=${out}/bin/init"
        "--mount=type=volume,src=agent-nix,dst=/nix/store,volume-subpath=store,readonly"
        "--mount=type=bind,src=@WORKSPACE@,dst=/workspace"
        "--mount=type=bind,src=@HOME@/.claude-shared/skills,dst=/home/${username}/.claude/skills,readonly"
        "--mount=type=bind,src=@HOME@/.claude-shared/skills,dst=/home/${username}/.agents/skills,readonly"
      ]
      ++ lib.mapAttrsToList (
        suffix: target: "--mount=type=volume,src=${volume suffix},dst=${target}"
      ) volumes
      ++ map (
        target:
        "--mount=type=volume,src=agent-nix,dst=/home/${username}/${target},volume-subpath=store/${baseNameOf out}/files/${target},readonly"
      ) (lib.attrNames (commonFiles // settings.files))
      ++ settings.runArgs;
    };

  profiles = import ./profiles.nix;
in
{
  inherit home systems;
  pins = lib.mapAttrs pin systems;
}
