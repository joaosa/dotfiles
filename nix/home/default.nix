{
  config,
  pkgs,
  username,
  ...
}:

let
  homeDir = if pkgs.stdenv.hostPlatform.isDarwin then "/Users/${username}" else "/home/${username}";
  # Where this repo is checked out. Override per host if cloned elsewhere.
  dotfilesPath = "${homeDir}/ghq/github.com/joaosa/dotfiles";
in
{
  imports = [
    ./common.nix
    ./workstation.nix
    ./darwin.nix
  ];

  home = {
    inherit username;
    homeDirectory = homeDir;
    stateVersion = "25.11";
  };

  # Shared facts the split modules read via `config`.
  _module.args = {
    inherit homeDir dotfilesPath;
    link = relativePath: config.lib.file.mkOutOfStoreSymlink "${dotfilesPath}/${relativePath}";
  };
}
