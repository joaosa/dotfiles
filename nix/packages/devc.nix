{
  lib,
  stdenvNoCC,
  python3,
  callPackage,
  writeText,
  # Profile name -> { ref, drv } for profiles that run a pinned Nix-built
  # image in place of the Dockerfile build.
  images ? { },
}:

# Repo-owned Claude Code + Codex devcontainer templates, adapted from Trail of
# Bits' claude-code-devcontainer. Upstream's self-installing `devc` CLI is not
# shipped: its subcommands read a repo's own .devcontainer and escape the pin,
# and the `agent` wrapper uses the templates directly. This
# derivation only stages the audited templates and helpers into the store and
# installs a guard as `devc`, making `make switch` the only install/update path.
let
  profileSettings = import ../container/profiles.nix;

  # The image runs the same Node and Go as the host.
  nodejs = callPackage ./nodejs-bin.nix { };
  go = (callPackage ./go.nix { }).package;
  # Official linux archive checksums from go.dev/dl, keyed by Go version.
  goSha256 =
    {
      "1.27.3" = {
        amd64 = "65efbc80fdc1fa2cd2631cad5b481777a68e8725f34e89f50fc6ac714e379b40";
        arm64 = "a06e99309dbcbdca1a8ccd2282c3ee146e55930886e26b4f1193269587165f49";
      };
    }
    .${go.version} or (throw "devc.nix: add the linux digests for Go ${go.version} to goSha256.");
  # Each name fills its @NAME@ placeholder in the staged Dockerfile.
  dockerArgs = {
    NODE_VERSION = nodejs.version;
    GO_VERSION = go.version;
    GO_SHA256_amd64 = goSha256.amd64;
    GO_SHA256_arm64 = goSha256.arm64;
  };

  templateDir = ../../config/agent-devcontainer;
  templateFiles = [
    "Dockerfile"
    ".zshrc"
    "post_install.py"
    "init-firewall.sh"
    "apply-firewall.sh"
    "firewall-lockdown.sh"
    "post-start.sh"
    "entrypoint.sh"
  ];

  # A profile is base.devcontainer.json with its own <profile>.devcontainer.json
  # merged over it; a profile's mounts are appended to the shared ones.
  # Baked into the pinned image; see config/agent-devcontainer/wait-ready.sh.
  waitReady = "/usr/local/bin/wait-ready.sh true && ";

  profileJSON =
    profile:
    { domains, githubMeta }:
    let
      base = lib.importJSON (templateDir + "/base.devcontainer.json");
      overrides = lib.importJSON (templateDir + "/${profile}.devcontainer.json");
      merged = lib.recursiveUpdate base overrides // {
        mounts =
          map (lib.replaceStrings [ "@PROFILE@" ] [ profile ]) base.mounts ++ (overrides.mounts or [ ]);
      };
    in
    writeText "${profile}.devcontainer.json" (
      builtins.toJSON (
        if images ? ${profile} then
          # The image carries its tools and allowlist; nothing is built here.
          removeAttrs merged [
            "build"
            "features"
          ]
          // {
            image = images.${profile}.ref;
            # The CLI's environment probe runs the user's shell, whose startup
            # files a restarted container's last session could have rewritten,
            # before the firewall is back up. State the environment instead,
            # and hold the user's commands until the entrypoint signals that
            # the home is linked and the firewall is settled.
            userEnvProbe = "none";
            remoteEnv = (merged.remoteEnv or { }) // images.${profile}.userEnv;
            # The Dockerfile takes the host's timezone as a build argument.
            containerEnv = (merged.containerEnv or { }) // {
              TZ = merged.build.args.TZ;
            };
            # Empty on every start, so only this start's entrypoint can signal.
            runArgs = merged.runArgs ++ [ "--tmpfs=/run/agent-devcontainer:mode=0755" ];
            postCreateCommand = waitReady + merged.postCreateCommand;
            postStartCommand = waitReady + merged.postStartCommand;
          }
        else
          lib.recursiveUpdate merged {
            build.args = {
              AGENT_ALLOWED_DOMAINS = lib.concatStringsSep " " domains;
              AGENT_INCLUDE_GITHUB_META_RANGES = if githubMeta then "1" else "0";
            };
          }
      )
    );
  profiles = profileSettings;
in
stdenvNoCC.mkDerivation {
  pname = "agent-devcontainer";
  version = "0-unstable-2026-07-10";

  dontUnpack = true;

  installPhase = ''
    runHook preInstall

    templates="$out/share/agent-devcontainer"
    ${lib.concatMapStrings (file: ''
      install -Dm0644 ${templateDir + "/${file}"} "$templates/${file}"
    '') templateFiles}
    substituteInPlace "$templates/Dockerfile" ${
      lib.concatStringsSep " " (
        lib.mapAttrsToList (name: value: "--replace-fail '@${name}@' '${value}'") dockerArgs
      )
    }
    # Copies the audit container binds; its VM cannot see the live checkout.
    install -Dm0644 ${../../config/git/gitconfig} "$templates/dotfiles/config/git/gitconfig"
    install -Dm0644 ${../../config/agents/CLAUDE.md} "$templates/dotfiles/config/agents/CLAUDE.md"
    ${lib.concatStrings (
      lib.mapAttrsToList (profile: settings: ''
        ${python3}/bin/python3 -m json.tool ${profileJSON profile settings} "$templates/${profile}.devcontainer.json"
        # What a container of this profile was created from: its config, the
        # packaged Git config and guidance, and the build context too unless
        # a pinned image stands in for it.
        (cd "$templates" && cat ${profile}.devcontainer.json dotfiles/config/git/gitconfig dotfiles/config/agents/CLAUDE.md ${
          lib.optionalString (!(images ? ${profile})) (lib.escapeShellArgs templateFiles)
        } | sha256sum | cut -d' ' -f1) > "$templates/${profile}.fingerprint"
      '') profiles
    )}

    mkdir -p "$out/libexec"
    ${lib.concatMapStrings
      (helper: ''
        substitute ${./. + "/${helper}.py"} "$out/libexec/${helper}" \
          --replace-fail '#!/usr/bin/env python3' '#!${python3}/bin/python3'
        chmod 0755 "$out/libexec/${helper}"
      '')
      [
        "devc-audit-slug"
        "devc-git-guard"
      ]
    }

    # Guard in place of upstream's `devc` (see header), so stray calls fail loudly.
    install -Dm0755 ${./devc-guard.sh} "$out/bin/devc"

    runHook postInstall
  '';

  passthru = { inherit templateFiles; };

  meta = {
    description = "Hardened devcontainers for Claude Code and Codex";
    homepage = "https://github.com/trailofbits/claude-code-devcontainer";
    license = lib.licenses.asl20;
    mainProgram = "devc";
  };
}
