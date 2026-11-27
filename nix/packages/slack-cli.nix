{
  lib,
  stdenvNoCC,
  fetchurl,
}:

let
  version = "4.14.0";
in
# Slack's own CLI (`slack deploy`, `slack trigger`); nixpkgs' slack-cli is an
# unrelated project.
stdenvNoCC.mkDerivation {
  pname = "slack-cli";
  inherit version;

  src = fetchurl {
    url = "https://downloads.slack-edge.com/slack-cli/slack_cli_${version}_macOS_arm64.tar.gz";
    sha256 = "b93806166c66cefa8cb3c8142cf1fa97888f47fce439f83676a8a8091bd4fedc";
  };

  sourceRoot = ".";

  installPhase = ''
    install -Dm755 bin/slack $out/bin/slack
  '';

  # Stripping or patching would break the release's code signature.
  dontFixup = true;

  meta = {
    description = "Official Slack command-line interface";
    homepage = "https://docs.slack.dev/tools/slack-cli/";
    license = lib.licenses.asl20;
    platforms = [ "aarch64-darwin" ];
    mainProgram = "slack";
  };
}
