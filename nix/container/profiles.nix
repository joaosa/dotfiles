# Per-profile container settings. Each profile's system directory bakes them
# in, so the agent cannot change them; the launcher reads only runArgs and
# forward. The egress allowlist: once github.com is admitted the
# firewall cannot stop credentialed exfiltration (an attacker-supplied PAT
# pushes anywhere), so its guarantee is "no direct-to-attacker traffic";
# every entry is then a utility-vs-surface call. Fleet carries the agents,
# GitHub plus its read-only release CDNs, and the ecosystems actually in
# use. No sentry.io anywhere: Sentry ingestion is attacker-readable storage
# (any account can receive POSTed events) and the agents' crash telemetry
# fails silently without it. No ghcr.io: there is no docker daemon inside
# the container, so OCI pulls are niche — re-add on first real need.
let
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
  # Where Colima forwards the host's SSH agent inside its VM.
  sshSocket = "/run/host-services/ssh-auth.sock";
in
{
  audit = {
    # Fleet's list plus the host an interactive Claude login goes through;
    # fleet sessions carry a token instead.
    domains = fleetDomains ++ [ "platform.claude.com" ];
    githubMeta = false;
    env = {
      CLAUDE_BYPASS_PERMISSIONS = "0";
      AGENT_DISABLE_GIT_SIGNING = "1";
      UV_NO_CONFIG = "1";
      UV_PYTHON_DOWNLOADS = "never";
    };
    # Read-only files bound over the home: target -> path in this repository.
    files = { };
    # Extra `docker run` arguments; the launcher fills in @WORKSPACE@.
    runArgs = [ "--mount=type=bind,src=@WORKSPACE@/.git,dst=/workspace/.git,readonly" ];
    # Host variables a session receives; never part of the container itself.
    forward = [ ];
  };
  fleet = {
    domains = fleetDomains;
    githubMeta = true;
    env = {
      AGENT_CLAUDE_MODEL = "fable";
      CLAUDE_BYPASS_PERMISSIONS = "1";
      SSH_AUTH_SOCK = sshSocket;
    };
    files = {
      ".ssh/id_ed25519.pub" = "config/git/id_ed25519.pub";
      ".config/git/allowed_signers" = "config/git/allowed_signers";
    };
    runArgs = [ "--mount=type=bind,src=${sshSocket},dst=${sshSocket}" ];
    forward = [
      "AGENT_CLAUDE_PROFILE"
      "CLAUDE_CODE_OAUTH_TOKEN"
      "CODEX_API_KEY"
    ];
  };
}
