{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  autoPatchelfHook,
}:

let
  inherit (stdenvNoCC.hostPlatform) isDarwin system;
  # Release archives; bump every hash with the version.
  sources = {
    aarch64-darwin = {
      name = "darwin_arm64";
      hash = "sha256-9AIajoMw+mvbWWM8MiWBNeBFUfI20J/9twRNAPJUL7U=";
    };
    aarch64-linux = {
      name = "linux_arm64";
      hash = "sha256-W/L8VfpBUP0mkNuflWiLwTdk9Ttem0ThqZh64hs5uyM=";
    };
  };
  source = sources.${system} or (throw "roborev.nix: no release pinned for ${system}");
in
# Upstream dropped its flake and a source build needs Bun for the embedded
# browser app, so this pins the official release binary. The Linux one is
# linked against glibc, so it needs the loader patched in.
(if isDarwin then stdenvNoCC else stdenv).mkDerivation (finalAttrs: {
  pname = "roborev-bin";
  version = "0.76.0";

  src = fetchurl {
    url = "https://github.com/kenn-io/roborev/releases/download/v${finalAttrs.version}/roborev_${finalAttrs.version}_${source.name}.tar.gz";
    inherit (source) hash;
  };

  sourceRoot = ".";

  nativeBuildInputs = [ makeWrapper ] ++ lib.optionals (!isDarwin) [ autoPatchelfHook ];

  # Telemetry is opt-out; the wrapper covers git hooks run outside a login shell.
  installPhase = ''
    runHook preInstall
    install -Dm0755 roborev "$out/libexec/roborev"
    makeWrapper "$out/libexec/roborev" "$out/bin/roborev" \
      --set ROBOREV_TELEMETRY_ENABLED 0
    runHook postInstall
  '';

  # Keep the notarized upstream bytes on macOS.
  dontFixup = isDarwin;

  meta = {
    description = "Local daemon that reviews each commit with an installed coding agent";
    homepage = "https://www.roborev.io";
    changelog = "https://github.com/kenn-io/roborev/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = lib.attrNames sources;
    mainProgram = "roborev";
  };
})
