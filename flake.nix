{
  description = "Reproducible UniFi OS Server container";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { self, nixpkgs, ... }:
    let
      # These are build-machine platforms, determining which tools Nix uses.
      # Image recipes select binaries from the package's hostPlatform.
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
          imagesFor =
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
              ./image
              { };
          amd64 = imagesFor "x86_64-linux";
          arm64 = imagesFor "aarch64-linux";
        in
        rec {
          image-amd64 = amd64.server;
          image-arm64 = arm64.server;
          discovery-image-amd64 = amd64.discovery;
          discovery-image-arm64 = arm64.discovery;
          discovery-image =
            {
              x86_64-linux = discovery-image-amd64;
              aarch64-linux = discovery-image-arm64;
            }
            .${system};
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
              iproute2
              nix
              nixfmt
              shellcheck
              util-linux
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
          lint =
            pkgs.runCommand "script-lint"
              {
                nativeBuildInputs = [
                  pkgs.shellcheck
                  pkgs.jq
                ];
              }
              ''
                for script in ${./image/server/container-start.sh} ${./image/update.sh} ${./tests/smoke.sh} ${./tests/discovery.sh}; do
                  bash -n "$script"
                  shellcheck "$script"
                done
                jq empty ${./image/discovery/ports.json}
                touch "$out"
              '';
        }
      );
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
