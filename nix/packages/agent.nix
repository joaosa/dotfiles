{
  lib,
  writeShellApplication,
  writeText,
  writeTextDir,
  symlinkJoin,
  coreutils,
  flock,
  gawk,
  gnugrep,
  gnused,
  gnutar,
  jq,
  devc,
  # Claude profile name -> keychain service holding its OAuth token.
  profiles,
  defaultProfile,
  # Profile name -> { system, drv, run, forward }: the pinned system each
  # profile's containers run, from nix/container.
  systems,
  # Builds those derivations inside the VM; the digest is the pin.
  nixImage ? "nixos/nix@sha256:746280551ddc1c72177d1a597c05eacac86dfaa18d5d649bf86411278bcd5470",
  # Org checkouts live in ~/<orgsSubdir>/<org>.
  orgsSubdir ? "ghq/github.com",
}:

# `agent`: single entry point for the Claude Code + Codex containers.
# Only pure helpers go in runtimeInputs; host tools come from the caller's PATH.
let
  script = writeShellApplication {
    name = "agent";
    runtimeInputs = [
      coreutils
      flock
      gawk
      gnugrep
      gnused
      gnutar
      jq
    ];
    text = ''
      AGENT_DEVC=${devc}
      AGENT_DEFAULT_PROFILE=${lib.escapeShellArg defaultProfile}
      AGENT_ORGS_SUBDIR=${lib.escapeShellArg orgsSubdir}
      AGENT_PROFILE_NAMES=(${lib.escapeShellArgs (lib.attrNames profiles)})
      AGENT_NIX_IMAGE=${lib.escapeShellArg nixImage}
      AGENT_BUILDER=${./agent-build.sh}
      AGENT_SPEC=${writeText "agent-systems.json" (builtins.toJSON systems)}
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
