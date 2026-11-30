{
  description = "Reproducible UniFi OS Server container";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";

  outputs =
    { nixpkgs, ... }:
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
        }
      );
      formatter = forAllSystems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
