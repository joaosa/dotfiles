{
  lib,
  writeShellApplication,
  writeTextDir,
  symlinkJoin,
  coreutils,
  diffutils,
  gawk,
  gnugrep,
  gnused,
  gnutar,
  jq,
  python3,
  devc,
  dotfilesPath,
  # Claude profile name -> keychain service holding its OAuth token.
  profiles,
  defaultProfile,
  # Profile name -> { ref, drv }: the image tag to expect in the VM and the
  # derivation that builds it. Profiles without one build their Dockerfile.
  images ? { },
  # Builds those derivations inside the VM; the digest is the pin.
  nixImage ? "nixos/nix@sha256:746280551ddc1c72177d1a597c05eacac86dfaa18d5d649bf86411278bcd5470",
  # Org checkouts live in ~/<orgsSubdir>/<org>.
  orgsSubdir ? "ghq/github.com",
}:

# `agent`: single entry point for the Claude Code + Codex devcontainers.
# Only pure helpers go in runtimeInputs; host tools come from the caller's PATH.
let
  script = writeShellApplication {
    name = "agent";
    runtimeInputs = [
      coreutils
      diffutils
      gawk
      gnugrep
      gnused
      gnutar
      jq
      python3
    ];
    text = ''
      AGENT_DEVC=${devc}
      AGENT_DOTFILES=${lib.escapeShellArg dotfilesPath}
      AGENT_DEFAULT_PROFILE=${lib.escapeShellArg defaultProfile}
      AGENT_ORGS_SUBDIR=${lib.escapeShellArg orgsSubdir}
      AGENT_PROFILE_NAMES=(${lib.escapeShellArgs (lib.attrNames profiles)})
      AGENT_TEMPLATE_FILES=(${lib.escapeShellArgs devc.templateFiles})
      AGENT_NIX_IMAGE=${lib.escapeShellArg nixImage}
      # 30 GiB: room to load a new image beside the one in use.
      AGENT_IMAGE_FREE_KB=31457280
      declare -A AGENT_IMAGE_REF=(${
        lib.concatStringsSep " " (lib.mapAttrsToList (name: image: "[${name}]=${image.ref}") images)
      })
      declare -A AGENT_IMAGE_DRV=(${
        lib.concatStringsSep " " (lib.mapAttrsToList (name: image: "[${name}]=${image.drv}") images)
      })
      declare -A AGENT_PROFILES=(${
        lib.concatStringsSep " " (
          lib.mapAttrsToList (name: service: "[${name}]=${lib.escapeShellArg service}") profiles
        )
      })
    ''
    + builtins.readFile ./agent.sh;
  };
  completion = writeTextDir "share/zsh/site-functions/_agent" (
    lib.replaceStrings
      [ "@PROFILES@" "@ORGS_SUBDIR@" ]
      [ (lib.concatStringsSep " " (lib.attrNames profiles)) orgsSubdir ]
      (builtins.readFile ./agent-completion.zsh)
  );
in
symlinkJoin {
  name = "agent";
  paths = [
    script
    completion
  ];
  meta.mainProgram = "agent";
}
