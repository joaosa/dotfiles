# Per-profile egress allowlists, baked into each image so the agent cannot
# change them. Once github.com is admitted the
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
in
{
  # Currently the same list; separate entries so the profiles can diverge.
  audit = {
    domains = fleetDomains;
    githubMeta = false;
  };
  fleet = {
    domains = fleetDomains;
    githubMeta = true;
  };
}
