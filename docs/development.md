# Development and maintenance

Run commands from the repository root on Linux (`x86_64-linux` or
`aarch64-linux`). Nix needs the `nix-command` and `flakes` features enabled.

## Enter the development shell

```bash
nix develop
```

The shell provides Nix, the standalone `docker-compose` client, ShellCheck,
actionlint, nixfmt, git-cliff, curl, and jq. A local Docker daemon and Docker CLI
are needed for the smoke test; building image archives needs neither Docker
nor KVM.

Use Conventional Commit messages. Release notes use git-cliff's upstream
defaults, which omit non-conventional commits.

## Check changes

```bash
nix flake check
actionlint
nixfmt --check flake.nix image.nix
```

The flake checks run for the build machine's platform:

- `startup` checks the syntax and ShellCheck results of
  [container-start.sh](../container-start.sh). It does not boot an image.
- `updater` lints [update.sh](../update.sh) and runs
  [tests/update.sh](../tests/update.sh), including real Nix checksum verification
  against local fixtures.

To run the updater suite directly:

```bash
nix develop --command bash tests/update.sh
```

## Build images

```bash
nix build .
nix build .#image-amd64 --out-link result-amd64
nix build .#image-arm64 --out-link result-arm64
```

The default output targets the build machine. The named outputs target
`linux/amd64` and `linux/arm64` regardless of which supported Linux platform
builds them. Tools run locally; the installer and Node downloads are selected
through `stdenv.hostPlatform`. Cross-packaging executes no foreign binaries.

Outputs are gzip-compressed Docker archives. `result` and the named output
links point into the Nix store. Transfer the archive contents when moving an
image to another machine.

Local image names use the bundled UniFi version and architecture, such as
`unifi-os-server:5.1.42-arm64`. Print the native tag with:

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
bash tests/smoke.sh "unifi-os-server:$(nix eval --raw .#default.imageTag)"
```

[tests/smoke.sh](../tests/smoke.sh) combines the deployment Compose file with
[tests/compose.yaml](../tests/compose.yaml). Each run gets its own project and
volumes, disables container restarts, and publishes ports 443 and 8443 on
dynamically assigned loopback ports.

Core and Network must answer HTTPS requests, all five checked services must
be active, and the container must remain running without restarts. Readiness
has a shared ten-minute deadline. The script collects logs, service status,
the journal, and container inspection, then removes its containers and volumes
even after a failure.

The script prints the diagnostics directory under `.build/unifi-smoke-*`.
Set `SMOKE_LOG_DIR` to choose another location. This test covers a fresh boot;
device adoption, upgrades, and persistence across recreation need their own
runtime verification.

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
and installer pins in [image.nix](../image.nix) change together. Matching pins
are left untouched; malformed metadata, missing architectures, verification
failures, and downgrades stop the update. Downloads stay in the Nix store until
garbage collection.

Run one updater at a time and leave `image.nix` alone while it runs. The
pre-replacement change check is a safeguard, not an exclusive file lock.

The package also exposes `passthru.updateScript`. If using `nix-update`, provide
`nixpkgs` in `NIX_PATH`, then run
`nix-update --flake --use-update-script default`.

Other inputs are maintained separately:

- Update **Node** in `image.nix`, checking both hashes against the Node release's
  `SHASUMS256.txt`. Preserve compatibility with the vendor's native-addon ABI.
- Update **Nixpkgs** with `nix flake update nixpkgs` and review `flake.lock`.
- Keep the **image creation timestamp** fixed. Changing it changes the image
  and archive hashes even when the application payload is unchanged.

Review vendor migration requirements before building an upgrade. Use the
[release checklist](releases.md#review-a-unifi-version-upgrade) before publishing.

## Image and startup contracts

[image.nix](../image.nix) extracts the installer's embedded OCI image without
executing the installer. It preserves vendor layers, ownership, modes, and
whiteouts, then adds a layer containing the local startup wrapper, the Node
override, and [the Java mitigation drop-in](../unifi-java.conf).

[container-start.sh](../container-start.sh) creates an identity with the
version-5 marker required by Network, sets `system_ip`, forwards native logs,
and executes the unchanged vendor `/root/uos-entrypoint.sh`. The vendor helpers
own service and database initialization.

The Node override keeps the Node 24 native-addon ABI. The Java drop-in applies
`-XX:-UseBASE64Intrinsics` without modifying the vendor service unit. Verify
both assumptions when changing the vendor release.

[docker-compose.yaml](../docker-compose.yaml) is the runtime configuration used
by the boot test. Its separate volumes keep application ownership adjustments
scoped to the appropriate data directory. `/persistent` holds the vendor's
package/application update cache; it is not proof that every application
upgrade survives image replacement.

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
