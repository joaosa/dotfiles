# azure-cli from this nixpkgs, with the fix nixpkgs has since taken for
# python's fabric: the pinned revision marks fabric broken while invoke is 3
# or newer (https://github.com/fabric/fabric/issues/2376), and azure-cli
# depends on it, so it does not evaluate there. The patch and the relaxed
# dependency are nixpkgs' own, applied to this package's Python set alone,
# and only while nixpkgs still marks fabric broken: on a lock that has the
# fix this is plain pkgs.azure-cli, and the file can go.
{ pkgs }:
(pkgs.extend (
  _: prev: {
    pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
      (_: pythonPrev: {
        fabric =
          if pythonPrev.fabric.meta.broken or false then
            pythonPrev.fabric.overridePythonAttrs (old: {
              patches = (old.patches or [ ]) ++ [
                (prev.fetchpatch {
                  name = "invoke-3-support.patch";
                  url = "https://github.com/fabric/fabric/commit/7fa309db9dd5dac69079c1fb83b6f579555f7d53.patch";
                  hash = "sha256-HxdV1XbsytBYOHV8WqcpKMpqGRkbXD/UlmAFSrmsFTg=";
                })
              ];
              pythonRelaxDeps = (old.pythonRelaxDeps or [ ]) ++ [ "invoke" ];
              meta = old.meta // {
                broken = false;
              };
            })
          else
            pythonPrev.fabric;
      })
    ];
  }
)).azure-cli
