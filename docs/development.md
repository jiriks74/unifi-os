# Development and maintenance

Run commands from the repository root on Linux (`x86_64-linux` or
`aarch64-linux`). Nix needs the `nix-command` and `flakes` features enabled.

## Enter the development shell

```bash
nix develop
```

The shell provides Nix, the standalone `docker-compose` client, ShellCheck,
actionlint, nixfmt, git-cliff, curl, jq, iproute2, and util-linux. A local Docker
daemon and Docker CLI are needed for runtime tests; building archives needs neither Docker
nor KVM.

Use Conventional Commit messages. Release notes use git-cliff's upstream
defaults, which omit non-conventional commits.

## Check changes

```bash
nix flake check
actionlint
nixfmt --check flake.nix image/default.nix image/sources.nix image/server/default.nix image/discovery/default.nix
```

The `lint` flake check runs Bash syntax checks and ShellCheck on the startup,
updater, and integration scripts, and checks the port list's JSON syntax.
The real container tests run separately in CI; there are no mocked updater
or socket-parser suites.

## Build images

```bash
nix build .
nix build .#image-amd64 --out-link result-amd64
nix build .#image-arm64 --out-link result-arm64
nix build .#discovery-image --out-link result-discovery
nix build .#discovery-image-amd64 --out-link result-discovery-amd64
nix build .#discovery-image-arm64 --out-link result-discovery-arm64
```

The default output targets the build machine. The named outputs target
`linux/amd64` and `linux/arm64` regardless of which supported Linux platform
builds them. Tools run locally; the installer and Node downloads are selected
through `stdenv.hostPlatform`. Cross-packaging executes no foreign binaries.
The discovery targets extract only the helper, not the vendor OCI payload,
and do not build the server image.

Outputs are gzip-compressed Docker archives. `result` and the named output
links point into the Nix store. Transfer the archive contents when moving an
image to another machine.

Local image names use the bundled UniFi version and architecture, such as
`unifi-os:5.1.42-arm64`. Print the native tag with:

```bash
nix eval --raw .#default.imageTag
```

## Run the boot test

Use a local Linux Docker daemon accessible to your user. The dev shell's
pinned `docker-compose` client supports the `!override` tag used by the test
configuration.

```bash
nix develop
nix build .
docker load --input result
bash tests/smoke.sh "unifi-os:$(nix eval --raw .#default.imageTag)"
```

[tests/smoke.sh](../tests/smoke.sh) combines the deployment Compose file with
[tests/compose.yaml](../tests/compose.yaml). Each run gets its own project and
volumes, selects the locally built image through the test-only `UNIFI_IMAGE`
override, disables container restarts, and publishes port 443 on a
dynamically assigned loopback port.

The deployment healthcheck checks the five required services and the vendor's
HTTP `/api/ping` endpoint every 30 seconds, with a ten-second timeout, five-minute
startup grace period, and three consecutive failures before marking the container
unhealthy. The restart policy acts on container exits; unhealthy status alone
does not restart it.

The test override inherits the same probe, checks every two seconds with no
startup grace period, and allows 300 consecutive failures.
`docker-compose up --wait` allows ten minutes for the container to become healthy.
The script then checks published HTTPS and
Network's loopback HTTP `/status` endpoint on port 8080, requiring
`meta.server_running` to be true and a running container with no restarts.
Network restricts its HTTPS routes on port 8443, where `/` returns 404.
Logs, the journal, and container inspection are saved before cleanup, including
on failure.

The diagnostics include `tcp-listeners.log` and `udp-sockets.log` from `ss`,
with numeric ports and available process owners. These inventories provide a
baseline for the server image without imposing a fixed list on optional
services. Socket listings remain useful when container permissions prevent
process-owner details from being shown.

The script prints the diagnostics directory under `.build/unifi-smoke-*`.
Set `SMOKE_LOG_DIR` to choose another location. This test covers a fresh boot;
device adoption, upgrades, and persistence across recreation need their own
runtime verification.

## Check discovery listeners

```bash
nix develop
nix build .#discovery-image --out-link result-discovery
docker load --input result-discovery
bash tests/discovery.sh "unifi-os-discovery:$(nix eval --raw .#discovery-image.imageTag)"
```

This needs a local Linux Docker daemon and passwordless `sudo` for `nsenter`.
Test tools run on the host so the image contains only the helper and its
runtime libraries.

The check starts the helper on an isolated network, queries `/interfaces`,
and sends a bounded `/scan` request. It collects fixed listeners with `ss`
throughout the scan and compares protocol/port pairs with
[image/discovery/ports.json](../image/discovery/ports.json) using `diff`.
Kernel-assigned ports and Docker's embedded DNS are excluded. API responses,
the socket listing, and expected/actual port lists are saved in diagnostics.

The check also requires startup messages in the helper's dated log file. A
second helper shares the first helper's network namespace to force a TCP bind
failure and must exit with status 1 and report the bind error. Both containers'
file logs and container output are captured before cleanup.

In a local 6.0.24 reproduction, the failed helper exited with status 1 without
logging the TCP bind error. The check still requires that diagnostic; capturing
dated files does not resolve this vendor logging failure.

CI runs the check on both native architectures. It does not test discovery
across a physical LAN or routed VLANs; see the [networking audit](port-audit.md).

## Update pinned inputs

```bash
nix run .#update
```

The updater reads [Ubiquiti's firmware metadata](https://fw-update.ubnt.com/api/firmware-latest?filter=eq%7E%7Eproduct%7E%7Eunifi-os-server)
and selects the highest numeric stable version in the `release` channel. It
requires both Linux architectures at that version and published SHA-256
checksums for their installer URLs. Candidates and unrelated platforms are
excluded.

Both downloads must pass Nix's expected-hash verification before the version
and installer pins in [image/sources.nix](../image/sources.nix) change together. Matching pins
are left untouched; malformed metadata, missing architectures, verification
failures, and downgrades stop the update. Downloads stay in the Nix store until
garbage collection.

The manifest is generated in full; the updater evaluates its current values
as Nix rather than matching lines in an image recipe. Both image recipes
consume that manifest, keeping their vendor versions aligned.

Run one updater at a time and leave `image/sources.nix` alone while it runs. The
pre-replacement change check is a safeguard, not an exclusive file lock.

The package also exposes `passthru.updateScript`. If using `nix-update`, provide
`nixpkgs` in `NIX_PATH`, then run
`nix-update --flake --use-update-script default`.

Other inputs are maintained separately:

- Update **Nixpkgs** with `nix flake update nixpkgs` and review `flake.lock`.
- Keep the **image creation timestamp** fixed. Changing it changes the image
  and archive hashes even when the application payload is unchanged.

Review vendor migration requirements before building an upgrade. Use the
[release checklist](releases.md#review-a-unifi-version-upgrade) before publishing.

## Image and startup contracts

[image/server/default.nix](../image/server/default.nix) extracts the installer's embedded OCI image without
executing the installer. It preserves vendor layers, ownership, modes, and
whiteouts, then adds a layer containing the local startup wrapper.

[container-start.sh](../image/server/container-start.sh) creates an identity with the
version-5 marker required by Network, sets `system_ip`, forwards native logs,
and executes the unchanged vendor `/root/uos-entrypoint.sh`. The vendor helpers
own service and database initialization.

The image uses the vendor's Node and Java runtimes. Verify their security patch
levels and application compatibility when changing the vendor release.

Both 6.0.24 architectures bundle Node 24.22.1 and Temurin 25.0.5.1. These include
the fixes for [Node2Shell](https://nodejs.org/en/blog/vulnerability/october-2026-security-releases)
and [the Java Base64 intrinsic vulnerability](https://security-tracker.debian.org/tracker/CVE-2026-114938),
so the earlier Node replacement and `-XX:-UseBASE64Intrinsics` drop-in are no
longer needed for those vulnerabilities.

[image/default.nix](../image/default.nix) selects the shared installer for the
target platform and composes both images. [image/discovery/default.nix](../image/discovery/default.nix)
extracts and patches the helper's ELF loader against its target runtime
libraries. It has its own entrypoint and uses the normal container termination
signal. The server and helper share neither a writable filesystem nor an
entrypoint wrapper.

[docker-compose.yaml](../docker-compose.yaml) is the runtime configuration used
by the boot test. Its separate volumes keep application ownership adjustments
scoped to the appropriate data directory. `/persistent` holds the vendor's
package/application update cache; it is not proof that every application
upgrade survives image replacement.

## Published ports

Compose follows the public `UOS` and `NETWORK` profiles in the extracted
installer's `portmap.json`, with the project's management UI mapping
`11443:443`. The port comments identify the feature using each mapping;
hotspot portals, UXG flow logging, syslog, and speed tests are feature-dependent.

[UniFi OS Server 5.1.15 release notes](https://community.ui.com/releases/r/uosserver/5.1.15)
removed the unused external 8443 port, restricted 11084 to loopback, and
specified that devices need access to 28082 for support-file downloads. The
[self-hosting guide](https://help.ui.com/hc/en-us/articles/34210126298775-Self-Hosting-UniFi)
uses 8444 for the secure portal instead of the legacy Network Server's 8843.

The installer's `IDENTITY_HUB` mapping, TCP 9543, is an opt-in Compose entry.
The loopback-only `UCORE` port 11084 and database ports stay unpublished.
UDP 10001, 10101, and 1900 from the generic Network reference are absent from
the installer's public UOS/Network profiles and are not added by default.

Review these profiles when changing the installer. Port mappings alone do not
provide broadcast forwarding across Docker bridges or VLANs; automatic
discovery also depends on the network path and the optional host-networked
discovery service. Device inform traffic on TCP 8080 works independently of discovery.

## Check reproducibility

For example, to force a second build of the final amd64 derivation:

```bash
nix build .#image-amd64 --out-link result-amd64
nix build .#image-amd64 --out-link result-amd64 --rebuild
nix hash file --sri result-amd64
```

Use the corresponding arm64 output to check that target. `--rebuild` checks the
selected derivation; a full pipeline check needs an independent builder or
store without the project's intermediate outputs cached.

Compare the same source, lock file, target, build platform, and native/cross
configuration. Archive hashes, image manifest digests, and registry index
digests identify different objects.
