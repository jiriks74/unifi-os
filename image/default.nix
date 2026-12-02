{
  buildPackages,
  callPackage,
  fetchurl,
  stdenv,
}:
let
  source = (import ./sources.nix { inherit fetchurl; }).${stdenv.hostPlatform.system};
  updater = buildPackages.writeShellApplication {
    name = "update-unifi-os";
    runtimeInputs = with buildPackages; [
      curl
      jq
      nix
      coreutils
    ];
    text = builtins.readFile ./update.sh;
  };
in
{
  server = callPackage ./server {
    inherit (source) version src;
    updateScript = "${updater}/bin/update-unifi-os";
  };
  discovery = callPackage ./discovery { inherit (source) version src; };
}
