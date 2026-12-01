{
  description = "Reproducible UniFi OS Server container";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs, ... }:
    let
      # These are build-machine platforms, determining which tools Nix uses.
      # image.nix selects its binaries from the package's hostPlatform.
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          imageFor =
            target:
            (
              if target == system then
                pkgs
              else
                import nixpkgs {
                  localSystem = system;
                  crossSystem = target;
                }
            ).callPackage
              ./image.nix
              { };
        in
        rec {
          image-amd64 = imageFor "x86_64-linux";
          image-arm64 = imageFor "aarch64-linux";
          default =
            {
              x86_64-linux = image-amd64;
              aarch64-linux = image-arm64;
            }
            .${system};
        }
      );
      apps = forAllSystems (system: {
        update = {
          type = "app";
          program = self.packages.${system}.default.updateScript;
          meta.description = "Update both UniFi OS Server installer pins";
        };
      });
      devShells = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShellNoCC {
            packages = with pkgs; [
              actionlint
              curl
              docker-compose
              git-cliff
              jq
              nix
              nixfmt
              shellcheck
            ];
          };
        }
      );
      checks = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          startup =
            pkgs.runCommand "container-start-check"
              {
                nativeBuildInputs = [ pkgs.shellcheck ];
              }
              ''
                bash -n ${./container-start.sh}
                shellcheck ${./container-start.sh}
                touch "$out"
              '';
          updater =
            pkgs.runCommand "installer-update-check"
              {
                NIX_CONFIG = "extra-experimental-features = nix-command";
                nativeBuildInputs = [
                  pkgs.jq
                  pkgs.nix
                  pkgs.shellcheck
                ];
              }
              ''
                cp ${./update.sh} update.sh
                mkdir tests
                cp ${./tests/update.sh} tests/update.sh
                bash -n update.sh tests/update.sh
                shellcheck update.sh tests/update.sh
                bash tests/update.sh
                touch "$out"
              '';
        }
      );
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
