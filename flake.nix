{
  description = "Joao's dotfiles";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    nix-darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-homebrew.url = "github:zhaofengli/nix-homebrew";
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      nix-darwin,
      home-manager,
      nix-homebrew,
      ...
    }:
    let
      inherit (nixpkgs) lib;

      # One entry per machine. Adding a host is adding an attrset here.
      hosts = {
        Mac = {
          username = "joao-sousa-andrade";
          system = "aarch64-darwin";
        };
      };

      # Build a nix-darwin system from a host entry.
      mkDarwinHost =
        hostname:
        { username, system }:
        nix-darwin.lib.darwinSystem {
          specialArgs = {
            inherit
              inputs
              username
              hostname
              system
              ;
          };
          modules = [
            ./nix/hosts/${hostname}.nix
            ./nix/darwin
            nix-homebrew.darwinModules.nix-homebrew
            home-manager.darwinModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                backupFileExtension = "hm-backup";
                extraSpecialArgs = {
                  inherit
                    inputs
                    username
                    hostname
                    system
                    ;
                };
                users.${username} = import ./nix/home;
              };
            }
          ];
        };

      # Systems we produce per-system outputs (checks, devShells, packages,
      # formatter) for. Derived from the hosts above so a new platform is free.
      systems = lib.unique (map (h: h.system) (builtins.attrValues hosts));
      forAllSystems =
        f:
        lib.genAttrs systems (
          system:
          f {
            inherit system;
            pkgs = import nixpkgs {
              inherit system;
              config.allowUnfree = true;
            };
          }
        );
      # Just the .nix files, so the lint checks below only rebuild when one of
      # them changes, not on every commit.
      # The Linux agent container: its home config and the images built from it.
      container = import ./nix/container { inherit inputs; };
      nixSrc = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ./.;
      };
    in
    {
      darwinConfigurations = lib.mapAttrs mkDarwinHost hosts;

      # The same Home Manager config for the Linux agent containers. Evaluated
      # by the container-eval check; building it needs a Linux builder.
      homeConfigurations.container = container.home;

      checks = forAllSystems (
        { system, pkgs }:
        # `nix flake check` evaluates and builds every host system for this
        # platform, catching eval breakage and missing/renamed packages before
        # activation. Derived from `hosts`, so a new host is checked for free.
        lib.concatMapAttrs (
          hostname: host:
          lib.optionalAttrs (host.system == system) {
            "darwin-build-${hostname}" = self.darwinConfigurations.${hostname}.system;
          }
        ) hosts
        // {
          # Same linters as the dev shell and git hooks, so CI and `make check`
          # enforce them too.
          statix = pkgs.runCommand "statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
            statix check ${nixSrc}
            touch $out
          '';
          deadnix = pkgs.runCommand "deadnix" { nativeBuildInputs = [ pkgs.deadnix ]; } ''
            deadnix --fail ${nixSrc}
            touch $out
          '';
          # colima treats a config without runtime as empty and boots defaults,
          # and reuses missing numerics as 0 for an existing VM.
          colima-config = pkgs.runCommand "colima-config" { } ''
            for file in ${./config/colima/colima.yaml} ${./config/colima/audit.yaml}; do
              for key in cpu memory disk runtime; do
                grep -q "^$key:" "$file" \
                  || { echo "$file must set $key" >&2; exit 1; }
              done
            done
            # The audit VM must never share trusted checkouts or the SSH agent,
            # nor take over the active Docker context.
            audit=${./config/colima/audit.yaml}
            mounts=$(sed -n 's/^[[:space:]]*-[[:space:]]*location:[[:space:]]*//p' "$audit" | LC_ALL=C sort | tr '\n' ' ')
            if [ "$mounts" != "~/.claude-shared/skills ~/sandbox/audit " ]; then
              echo "config/colima/audit.yaml mounts changed; review them: $mounts" >&2; exit 1
            fi
            for line in 'forwardAgent: false' 'autoActivate: false'; do
              grep -qx "$line" "$audit" \
                || { echo "config/colima/audit.yaml must set $line" >&2; exit 1; }
            done
            touch $out
          '';
          # Evaluates the Linux home config from this platform without building
          # it, so a package with no Linux variant fails here.
          container-eval = pkgs.writeText "container-eval" (
            builtins.unsafeDiscardStringContext self.homeConfigurations.container.activationPackage.drvPath
          );
          agent-settings =
            pkgs.runCommand "agent-settings"
              {
                nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.tomlkit ])) ];
              }
              ''
                python ${./nix/packages/codex-skills-test.py} ${./config/agents/merge-codex-skills.py}
                touch $out
              '';
          agent-alert =
            pkgs.runCommand "agent-alert-test"
              {
                nativeBuildInputs = [
                  pkgs.jq
                  pkgs.shellcheck
                ];
              }
              ''
                shellcheck ${./nix/packages/agent-alert.sh} ${./nix/packages/agent-alert-test.sh}
                bash ${./nix/packages/agent-alert-test.sh} ${./nix/packages/agent-alert.sh}
                touch $out
              '';
          # Runs `agent` against stub host tools; ShellCheck covers the script itself.
          agent =
            let
              agent = pkgs.callPackage ./nix/packages/agent.nix {
                systems = container.pins;
                devc = pkgs.callPackage ./nix/packages/devc.nix { };
                profiles = {
                  main = "svc-main";
                  alt = "svc-alt";
                };
                defaultProfile = "main";
              };
            in
            pkgs.runCommand "agent-test"
              {
                nativeBuildInputs = [
                  pkgs.git
                  pkgs.jq
                  pkgs.python3
                  pkgs.shellcheck
                  pkgs.util-linux
                  pkgs.zsh
                ];
              }
              ''
                shellcheck ${./nix/packages/agent-test.sh} ${./nix/packages/agent-scripts-test.sh} \
                  ${./nix/packages/agent-build.sh} ${./config/agent-devcontainer/session.sh}
                zsh -n ${agent}/share/zsh/site-functions/_agent
                bash ${./nix/packages/agent-test.sh} ${lib.getExe agent}
                bash ${./nix/packages/agent-scripts-test.sh} ${./nix/packages/agent-build.sh} \
                  ${./config/agent-devcontainer/session.sh}
                touch $out
              '';
        }
      );

      devShells = forAllSystems (
        { pkgs, ... }:
        {
          default = pkgs.mkShell {
            packages = [
              pkgs.nixfmt
              pkgs.statix
              pkgs.deadnix
              pkgs.prek
            ];
          };
        }
      );

      packages =
        forAllSystems (
          { system, ... }:
          {
            darwin-rebuild = nix-darwin.packages.${system}.darwin-rebuild;
            home-manager = home-manager.packages.${system}.home-manager;
          }
        )
        // {
          # Built in their VMs by `agent`; a Linux CI runner can build them too.
          aarch64-linux = lib.mapAttrs' (
            profile: lib.nameValuePair "agent-system-${profile}"
          ) container.systems;
        };

      formatter = forAllSystems ({ pkgs, ... }: pkgs.nixfmt-tree);
    };
}
