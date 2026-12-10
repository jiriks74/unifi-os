{
  stdenv,
  dockerTools,
  runCommand,
  libarchive,
  skopeo,
  version,
  src,
  updateScript,
}:
let
  # Select the binaries for where the image will run, including cross builds.
  # Nix, Docker and Ubiquiti use different names for the same platform.
  platform =
    {
      x86_64-linux = {
        architecture = "amd64";
        firmwarePlatform = "linux-x64";
      };
      aarch64-linux = {
        architecture = "arm64";
        firmwarePlatform = "arm64";
      };
    }
    .${stdenv.hostPlatform.system};
  inherit (platform) architecture;
  # Keep the vendor layers intact, including owners, modes and whiteouts.
  # Only the outer OCI layout is extracted. --no-same-owner ignores ownership
  # of those manifest/blob files, without changing owners inside image layers.
  # --insecure-policy skips container signature policy: fetchurl already checks
  # the pinned installer hash. --tmpdir keeps Skopeo's work in Nix's build area.
  # Compress the cached base archive to save store space; dockerTools unpacks it.
  # gzip -n omits the source filename and timestamp from the compressed archive.
  vendor =
    runCommand "unifi-os-vendor-${version}-${architecture}"
      {
        nativeBuildInputs = [
          libarchive
          skopeo
        ];
      }
      ''
        mkdir -p "$out" oci
        bsdtar -xOf ${src} image.tar | tar --no-same-owner -xf - -C oci
        skopeo --insecure-policy --tmpdir "$TMPDIR" --override-arch ${architecture} copy oci:oci \
          docker-archive:image.tar:unifi-os-vendor:${version}
        gzip -n < image.tar > "$out/image.tar.gz"
      '';

  patches = runCommand "unifi-os-patches-${architecture}" { } ''
    mkdir -p "$out/usr/local/bin"
    install -m 0755 ${./container-start.sh} "$out/usr/local/bin/container-start"
  '';
in
(dockerTools.buildImage {
  name = "unifi-os";
  tag = "${version}-${architecture}";
  fromImage = "${vendor}/image.tar.gz";
  copyToRoot = patches;
  # A build-time clock value would change the image hash on every build.
  created = "2026-12-10T11:00:00Z";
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
      inherit src updateScript;
    };
  })
