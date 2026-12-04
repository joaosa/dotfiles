{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  bash,
  zlib,
  rust,
}:

# The official Rust release nixpkgs bootstraps from, with the components
# and wasm target the agent image's default toolchain needs. rustup, on
# PATH from the shared packages, runs it as a linked toolchain.
let
  inherit (rust.packages.prebuilt.rustc-unwrapped) src version;
  host = stdenv.hostPlatform.rust.rustcTarget;
  components = lib.concatStringsSep "," [
    "rustc"
    "rust-std-${host}"
    "cargo"
    "rustfmt-preview"
    "clippy-preview"
    "rust-analyzer-preview"
    "llvm-tools-preview"
  ];
  # Digest from the release's .sha256 file; it follows nixpkgs' version.
  wasmStd =
    assert lib.assertMsg (
      version == "1.99.0"
    ) "rust-toolchain.nix: nixpkgs' prebuilt Rust is now ${version}; update the wasm digest.";
    fetchurl {
      url = "https://static.rust-lang.org/dist/rust-std-${version}-wasm32-unknown-unknown.tar.xz";
      sha256 = "b760b0c9b08a6843c05de0098bd6802e23178ff473c4715ae57c1d679125bf22";
    };
in
stdenv.mkDerivation {
  pname = "rust-toolchain";
  inherit version src;

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [
    bash
    stdenv.cc.cc.lib
    zlib
  ];
  strictDeps = true;

  postPatch = ''
    patchShebangs .
  '';

  installPhase = ''
    ./install.sh --prefix=$out --disable-ldconfig --components=${components}
    mkdir wasm
    tar -xf ${wasmStd} -C wasm --strip-components=1
    patchShebangs wasm
    wasm/install.sh --prefix=$out --disable-ldconfig
  '';

  # Stripping breaks the metadata inside the release's rlibs.
  dontStrip = true;

  meta = {
    description = "Official Rust toolchain for the agent container image";
    homepage = "https://www.rust-lang.org/";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    license = [
      lib.licenses.mit
      lib.licenses.asl20
    ];
    platforms = [ "aarch64-linux" ];
  };
}
