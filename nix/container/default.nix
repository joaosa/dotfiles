{ inputs }:

# The Linux agent container image: the shared Home Manager config plus the
# little an image needs around it. The Mac only evaluates this; `agent` has a
# Nix container in each VM build the exact derivation pinned here.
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

  # Copied by content, so only a change to these files rebuilds the image;
  # a bare path would drag in the whole flake source and every commit with it.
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
        "post-start.sh"
        "post_install.py"
        "wait-ready.sh"
      ];
  };

  # Root's tools for the entrypoint and firewall, at the paths scripts expect.
  systemEnv = pkgs.buildEnv {
    name = "agent-system";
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

  # A profile's egress allowlist is baked in as root-owned regular files, so
  # the agent cannot supply what the root firewall applier acts on.
  mkImage =
    profile:
    { domains, githubMeta }:
    pkgs.dockerTools.streamLayeredImage {
      name = "agent-${profile}";
      contents = [
        systemEnv
        pkgs.dockerTools.usrBinEnv
        pkgs.dockerTools.caCertificates
        pkgs.tzdata
      ];
      maxLayers = 120;
      # Real files, not store symlinks: the applier rejects symlinked inputs.
      extraCommands = ''
        mkdir -p tmp var/tmp var/empty root run opt workspace commandhistory \
          home/${username} usr/local/bin usr/local/lib etc/agent-devcontainer lib
        chmod 1777 tmp var/tmp
        ln -s ../run var/run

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
        # The Dev Container CLI reads this to identify the distribution.
        printf '%s\n' 'ID=nix' 'NAME="Nix agent image"' > etc/os-release

        for script in entrypoint.sh apply-firewall.sh init-firewall.sh wait-ready.sh; do
          install -m 0555 ${scripts}/$script usr/local/bin/$script
        done
        install -m 0444 ${scripts}/firewall-lockdown.sh usr/local/lib/firewall-lockdown.sh
        install -m 0444 ${scripts}/post_install.py opt/post_install.py
        install -m 0555 ${scripts}/post-start.sh opt/post_start.sh

        printf '%s\n' ${lib.escapeShellArg (lib.concatStringsSep " " domains)} \
          > etc/agent-devcontainer/allowed-domains.in
        printf '%s\n' ${if githubMeta then "1" else "0"} > etc/agent-devcontainer/include-github-meta
        chmod 0444 etc/agent-devcontainer/allowed-domains.in etc/agent-devcontainer/include-github-meta
        # The entrypoint links this generation into the home directory.
        ln -s ${generation} etc/agent-devcontainer/generation

        ln -s ${pkgs.nix-ld}/libexec/nix-ld lib/${loader}
      '';
      config = {
        Entrypoint = [ "/usr/local/bin/entrypoint.sh" ];
        Cmd = [
          "sleep"
          "infinity"
        ];
        # The profiles start the entrypoint as root; anything else gets the user.
        User = username;
        WorkingDir = "/workspace";
        Env = [
          # Root-owned directories only: the root entrypoint resolves its
          # tools here. The user's shell adds the home paths itself.
          "PATH=/usr/local/bin:/bin"
          "DEVCONTAINER=true"
          "SHELL=/bin/zsh"
          "TZDIR=${pkgs.tzdata}/share/zoneinfo"
          "SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
          "NIX_SSL_CERT_FILE=/etc/ssl/certs/ca-bundle.crt"
          "NIX_LD=${pkgs.stdenv.cc.bintools.dynamicLinker}"
          "NIX_LD_LIBRARY_PATH=${ldLibraries}/lib"
        ];
      };
    };

  # What the Mac pins: the tag it expects and the derivation to build for it.
  pin = image: {
    ref = "${image.imageName}:${image.imageTag}";
    drv = builtins.unsafeDiscardOutputDependency image.drvPath;
    inherit userEnv;
  };

  # The user's environment, stated so the profile need not run the user's
  # shell to learn it; the placeholder is the Dev Container CLI's.
  # Plain strings: the paths are in the image, and must not make the Mac's
  # staged profile depend on Linux store paths.
  userEnv =
    lib.mapAttrs (
      _: value: builtins.unsafeDiscardStringContext (toString value)
    ) home.config.home.sessionVariables
    // {
      PATH = lib.concatStringsSep ":" (
        [ "/home/${username}/.nix-profile/bin" ]
        ++ home.config.home.sessionPath
        ++ [ "\${containerEnv:PATH}" ]
      );
    };

  profiles = import ./profiles.nix;
  images = lib.mapAttrs mkImage profiles;
in
{
  inherit home images;
  pins = lib.mapAttrs (_: pin) images;
}
