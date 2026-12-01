{
  buildPackages,
  stdenv,
  fetchurl,
  dockerTools,
  runCommand,
  libarchive,
  skopeo,
  xz,
}:
let
  version = "5.1.42";
  # Keep Node 24's native-addon ABI while applying the Node2Shell security fix.
  nodeVersion = "24.22.1";
  # Select the binaries for where the image will run, including cross builds.
  # Nix, Docker, Node and Ubiquiti use different names for the same platform.
  platform =
    {
      x86_64-linux = {
        architecture = "amd64";
        firmwarePlatform = "linux-x64";
        installer = "5172-linux-x64-5.1.42-12e9e3cf-8f8b-4e54-928c-76b80a10c8a4.42-x64";
        installerHash = "sha256-9hEek5akLHQBb13emwH770hqb+ae/hN5Nebji3wi+U0=";
        nodeArch = "x64";
        nodeHash = "sha256-bBcqmrZxj3uAH7WnvUhq8u5eMnWAhqBLhPzOKqdwleY=";
      };
      aarch64-linux = {
        architecture = "arm64";
        firmwarePlatform = "arm64";
        installer = "f730-linux-arm64-5.1.42-d2bca8bd-d6fc-4d20-99e5-b78235843c2f.42-arm64";
        installerHash = "sha256-jim9UM3o94Gs5LhVmSVu9iwCcjvcdRBE1NuQoIf7Ugc=";
        nodeArch = "arm64";
        nodeHash = "sha256-26v3ocv5R+YFn/rSwnuABB25feoeVTtir97n8T/KM24=";
      };
    }
    .${stdenv.hostPlatform.system};
  inherit (platform) architecture;
  # The installer contains the complete vendor image; we extract, never run it.
  installer = fetchurl {
    url = "https://fw-download.ubnt.com/data/unifi-os-server/${platform.installer}";
    hash = platform.installerHash;
  };
  # Replace the vendor application's /usr/bin/node24 without changing its ABI.
  node = fetchurl {
    url = "https://nodejs.org/dist/v${nodeVersion}/node-v${nodeVersion}-linux-${platform.nodeArch}.tar.xz";
    hash = platform.nodeHash;
  };

  updater = buildPackages.writeShellApplication {
    name = "update-unifi-os-server";
    runtimeInputs = with buildPackages; [
      curl
      jq
      nix
      coreutils
      gnused
      gnugrep
    ];
    text = builtins.readFile ./update.sh;
  };

  # Keep the vendor layers intact, including owners, modes and whiteouts.
  # Only the outer OCI layout is extracted. --no-same-owner ignores ownership
  # of those manifest/blob files, without changing owners inside image layers.
  # --insecure-policy skips container signature policy: fetchurl already checks
  # the pinned installer hash. --tmpdir keeps Skopeo's work in Nix's build area.
  # Compress the cached base archive to save store space; dockerTools unpacks it.
  # gzip -n omits the source filename and timestamp from the compressed archive.
  vendor =
    runCommand "unifi-os-server-vendor-${version}-${architecture}"
      {
        nativeBuildInputs = [
          libarchive
          skopeo
        ];
      }
      ''
        mkdir -p "$out" oci
        bsdtar -xOf ${installer} image.tar | tar --no-same-owner -xf - -C oci
        skopeo --insecure-policy --tmpdir "$TMPDIR" --override-arch ${architecture} copy oci:oci \
          docker-archive:image.tar:unifi-os-server-vendor:${version}
        gzip -n < image.tar > "$out/image.tar.gz"
      '';

  # These files belong to root; vendor application files stay in the base layers.
  # Keep the official Node binary's vendor-compatible loader and library paths;
  # patching it against the build machine's Nix libraries would change the runtime.
  patches =
    runCommand "unifi-os-server-patches-${architecture}"
      {
        nativeBuildInputs = [ xz ];
      }
      ''
        mkdir -p "$out/usr/bin" "$out/usr/share/doc/node24" "$out/usr/local/bin" \
          "$out/etc/systemd/system/unifi.service.d" node
        tar -xf ${node} -C node --strip-components=1
        install -m 0755 node/bin/node "$out/usr/bin/node24"
        install -m 0644 node/LICENSE "$out/usr/share/doc/node24/LICENSE"
        install -m 0755 ${./container-start.sh} "$out/usr/local/bin/container-start"
        install -m 0644 ${./unifi-java.conf} "$out/etc/systemd/system/unifi.service.d/java.conf"
      '';
in
(dockerTools.buildImage {
  name = "unifi-os-server";
  tag = "${version}-${architecture}";
  fromImage = "${vendor}/image.tar.gz";
  copyToRoot = patches;
  # A build-time clock value would change the image hash on every build.
  created = "2026-11-30T19:00:00Z";
  config = {
    # The wrapper prepares container settings, then invokes the vendor entrypoint.
    Entrypoint = [ "/usr/local/bin/container-start" ];
    # Ask systemd PID 1 to shut down its services when the container is stopped.
    StopSignal = "SIGRTMIN+3";
    # Tell systemd to use container boot/shutdown behavior even under Docker.
    Env = [
      "container=docker"
      "UOS_SERVER_VERSION=${version}"
      "APP_VERSION=${version}"
      "APP_MODEL=UOSSERVER"
      "PRODUCT_NAME=UniFi OS Server"
      "FIRMWARE_PLATFORM=${platform.firmwarePlatform}"
    ];
  };
}).overrideAttrs
  (previous: {
    passthru = (previous.passthru or { }) // {
      inherit version;
      src = installer;
      updateScript = "${updater}/bin/update-unifi-os-server";
    };
  })
