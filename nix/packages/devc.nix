{
  lib,
  stdenvNoCC,
  python3,
}:

# Host helpers for the `agent` launcher, and a guard installed as `devc`: the
# containers grew out of Trail of Bits' claude-code-devcontainer, whose
# self-installing `devc` CLI reads a repo's own .devcontainer and would escape
# the pinned systems `agent` runs.
stdenvNoCC.mkDerivation {
  pname = "agent-devcontainer";
  version = "0-unstable-2026-12-06";

  dontUnpack = true;

  installPhase = ''
    runHook preInstall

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
        "devc-launch-plan"
      ]
    }

    # Guard in place of upstream's `devc` (see header), so stray calls fail loudly.
    install -Dm0755 ${./devc-guard.sh} "$out/bin/devc"

    runHook postInstall
  '';

  meta = {
    description = "Hardened containers for Claude Code and Codex";
    homepage = "https://github.com/trailofbits/claude-code-devcontainer";
    license = lib.licenses.asl20;
    mainProgram = "devc";
  };
}
