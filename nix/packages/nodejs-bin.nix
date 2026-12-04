{
  lib,
  stdenv,
  stdenvNoCC,
  fetchurl,
  patchelf,
  nodejs_24,
}:

let
  version = "24.22.3";
  inherit (stdenvNoCC.hostPlatform) isDarwin system;
  # Digests from the release's SHASUMS256.txt.
  sources = {
    aarch64-darwin = {
      name = "darwin-arm64";
      sha256 = "1d64136c8a43d648d1b3bad10797a4c995b1ca032d2bde8799de43b37f058fe5";
    };
    aarch64-linux = {
      name = "linux-arm64";
      sha256 = "6e51a2ada00f0011cc266f65d98922b403d7ad88f809ca2aa615a5fe1ce6e86c";
    };
  };
  source = sources.${system} or (throw "nodejs-bin.nix: no release pinned for ${system}");
in
# The one Node pin: an official security release ahead of nixpkgs.
assert lib.assertMsg (lib.versionOlder nodejs_24.version version)
  "nixpkgs now has Node ${nodejs_24.version}: replace this file's body with nodejs_24.";

# Linux needs the C toolchain's loader and libstdc++ patched in.
(if isDarwin then stdenvNoCC else stdenv).mkDerivation (
  {
    pname = "nodejs";
    inherit version;

    src = fetchurl {
      url = "https://nodejs.org/dist/v${version}/node-v${version}-${source.name}.tar.xz";
      inherit (source) sha256;
    };

    # --no-sort: the release binary segfaults at startup once patchelf has
    # reordered its headers, which setting both the loader and a path triggers.
    installPhase = ''
      mkdir -p $out
      cp -R bin include lib share $out/
    ''
    + lib.optionalString (!isDarwin) ''
      patchelf --no-sort \
        --set-interpreter "$(cat $NIX_CC/nix-support/dynamic-linker)" \
        --set-rpath ${lib.makeLibraryPath [ stdenv.cc.cc.lib ]} \
        $out/bin/node
    '';

    # Stripping or patching would break the macOS release's code signature.
    dontFixup = isDarwin;

    meta = {
      description = "Official Node.js release binary";
      homepage = "https://nodejs.org";
      license = lib.licenses.mit;
      platforms = lib.attrNames sources;
      mainProgram = "node";
    };
  }
  // lib.optionalAttrs (!isDarwin) {
    nativeBuildInputs = [ patchelf ];
    # Stripping or shrinking the path would rewrite the binary a second time.
    dontStrip = true;
    dontPatchELF = true;
  }
)
