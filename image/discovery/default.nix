{
  autoPatchelfHook,
  dockerTools,
  glibc,
  libarchive,
  stdenv,
  stdenvNoCC,
  version,
  src,
}:
let
  architecture =
    {
      x86_64-linux = "amd64";
      aarch64-linux = "arm64";
    }
    .${stdenv.hostPlatform.system};
  helper = stdenvNoCC.mkDerivation {
    pname = "uos-discovery";
    inherit version src;
    dontUnpack = true;
    dontConfigure = true;
    dontBuild = true;
    nativeBuildInputs = [
      autoPatchelfHook
      libarchive
    ];
    buildInputs = [
      glibc
      stdenv.cc.cc.lib
    ];
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin"
      bsdtar -xOf "$src" discovery > "$out/bin/uos-discovery"
      chmod 0755 "$out/bin/uos-discovery"
      runHook postInstall
    '';
  };
in
(dockerTools.buildImage {
  name = "unify-os-discovery";
  tag = "${version}-${architecture}";
  inherit architecture;
  copyToRoot = helper;
  extraCommands = ''
    mkdir -m 1777 tmp
    ln -s /dev/stdout tmp/uos-discovery-client.log
  '';
  created = "2026-11-30T19:00:00Z";
  config = {
    Entrypoint = [ "/bin/uos-discovery" ];
    Env = [
      "DISCOVERY_CLIENT_LOG_PATH=/tmp"
      "DISCOVERY_CLIENT_WSL_MACHINE_IP=127.0.0.1"
    ];
  };
}).overrideAttrs
  (previous: {
    passthru = (previous.passthru or { }) // {
      inherit version src helper;
    };
  })
