{
  lib,
  stdenvNoCC,
  python3,
  callPackage,
  writeText,
}:

# Repo-owned Claude Code + Codex devcontainer templates, adapted from Trail of
# Bits' claude-code-devcontainer. Upstream's self-installing `devc` CLI is not
# shipped: its subcommands read a repo's own .devcontainer and escape the pin,
# and the `agent` wrapper uses the templates directly. This
# derivation only stages the audited templates and helpers into the store and
# installs a guard as `devc`, making `make switch` the only install/update path.
let
  # Egress allowlists, set on the generated profile JSONs so the shared
  # base cannot drift between profiles. Once github.com is admitted the
  # firewall cannot stop credentialed exfiltration (an attacker-supplied PAT
  # pushes anywhere), so its guarantee is "no direct-to-attacker traffic";
  # every entry is then a utility-vs-surface call. Fleet carries the agents,
  # GitHub plus its read-only release CDNs, and the ecosystems actually in
  # use. No sentry.io anywhere: Sentry ingestion is attacker-readable storage
  # (any account can receive POSTed events) and the agents' crash telemetry
  # fails silently without it. No ghcr.io: there is no docker daemon inside
  # the container, so OCI pulls are niche — re-add on first real need.
  fleetDomains = [
    "api.openai.com"
    "auth.openai.com"
    "chatgpt.com"
    "api.anthropic.com"
    "claude.ai"
    "downloads.claude.ai"
    "github.com"
    "api.github.com"
    "codeload.github.com"
    "raw.githubusercontent.com"
    "objects.githubusercontent.com"
    "release-assets.githubusercontent.com"
    "registry.npmjs.org"
    "crates.io"
    "index.crates.io"
    "static.crates.io"
    "static.rust-lang.org"
    "proxy.golang.org"
    "sum.golang.org"
    # Serena (MCP) resolves its Python deps through uv at launch.
    "pypi.org"
    "files.pythonhosted.org"
    # Scryfall MTG API; bulk data and card images live on scryfall.io.
    "api.scryfall.com"
    "data.scryfall.io"
    "cards.scryfall.io"
  ];
  # Currently identical to fleet; a distinct name so the profiles can diverge
  # again without touching the substitutions below.
  auditDomains = fleetDomains;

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
  profileJSON =
    profile: domains:
    let
      base = lib.importJSON (templateDir + "/base.devcontainer.json");
      overrides = lib.importJSON (templateDir + "/${profile}.devcontainer.json");
    in
    writeText "${profile}.devcontainer.json" (
      builtins.toJSON (
        lib.recursiveUpdate (lib.recursiveUpdate base overrides) {
          build.args.AGENT_ALLOWED_DOMAINS = lib.concatStringsSep " " domains;
          mounts =
            map (lib.replaceStrings [ "@PROFILE@" ] [ profile ]) base.mounts ++ (overrides.mounts or [ ]);
        }
      )
    );
  profiles = {
    audit = auditDomains;
    fleet = fleetDomains;
  };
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
      lib.mapAttrsToList (profile: domains: ''
        ${python3}/bin/python3 -m json.tool ${profileJSON profile domains} "$templates/${profile}.devcontainer.json"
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
