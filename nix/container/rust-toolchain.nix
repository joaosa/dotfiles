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
# and wasm target the agent containers' default toolchain needs. rustup, on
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
      version == "1.99.1"
    ) "rust-toolchain.nix: nixpkgs' prebuilt Rust is now ${version}; update the wasm digest.";
    fetchurl {
      url = "https://static.rust-lang.org/dist/rust-std-${version}-wasm32-unknown-unknown.tar.xz";
      sha256 = "5f628f857dd00a8aa3fcac2e275665d2782066a5795274ed124c5b560f46423c";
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
    description = "Official Rust toolchain for the agent containers";
    homepage = "https://www.rust-lang.org/";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    license = [
      lib.licenses.mit
      lib.licenses.asl20
    ];
    platforms = [ "aarch64-linux" ];
  };
}
