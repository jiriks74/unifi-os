# CI and releases

The workflows assume `main` as the default branch. Releases use
`vMAJOR.MINOR.PATCH` tags matching the UniFi OS Server installer version in
[image/sources.nix](../image/sources.nix), with an optional `-N` packaging
revision for repository fixes. For example, `v5.1.42`, `v5.1.42-1`, and
`v5.1.42-2` all bundle UOS 5.1.42. Revisions start at 1 and increase for each
release using the same upstream version.

## Configure the repository

Before the first release:

1. Enable GitHub Actions and **Allow GitHub Actions to create and approve pull
   requests** under Settings > Actions > General.
2. Configure branch protection for `main`. The build checks are
   `Build and smoke test (amd64)` and `Build and smoke test (arm64)`.
3. Restrict who can create or change release tags. The workflow checks that the
   tagged commit belongs to `main`, but repository rules must control who can
   change the workflows and push tags.

CI uses GitHub's generated `GITHUB_TOKEN`; no PAT or registry secret is needed.
Its permissions are scoped by workflow/job:

| Workflow/job      | Write permissions                      | Purpose                                   |
| ----------------- | -------------------------------------- | ----------------------------------------- |
| Installer updater | `contents`, `pull-requests`, `actions` | Push pins, maintain a PR, dispatch checks |
| Image build/test  | None; `contents: read` only            | Build and test the selected commit        |
| Release publisher | `contents`, `packages`                 | Publish GitHub assets and GHCR images     |

Under normal fork settings, GitHub restricts fork PR tokens to read-only access
and withholds repository secrets. Keep write-token and secret access disabled
for untrusted forks. Repository writers can alter workflows and request write
permissions; YAML restrictions alone do not isolate publishing from them.

### GHCR access

The image names are `ghcr.io/jiriks74/unifi-os` and
`ghcr.io/jiriks74/unifi-os-discovery`. First publication using `GITHUB_TOKEN`
links each package to the [workflow repository](https://github.com/jiriks74/unifi-os).

New GHCR packages default to private. Change visibility to **Public** for
anonymous pulls. For an existing package, connect it to this repository and
grant its workflows write access. See
[GHCR publishing and access](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#pushing-container-images).

## Publish a release

Update both default image tags in [docker-compose.yaml](../docker-compose.yaml)
to the intended release, then review and merge the changes into `main`.
The initial default is `v5.1.42`; that tag must be published for both images
before it can be pulled. Deployments can select another release for both
images with `UNIFI_IMAGE_VERSION` in `.env`.

From the commit you want to release, create and push a new tag. For example:

```bash
git tag v5.1.42
git push origin v5.1.42
```

[release.yml](../.github/workflows/release.yml) accepts numeric
`vMAJOR.MINOR.PATCH` and `vMAJOR.MINOR.PATCH-N` tags, where `N` is a positive
integer without leading zeros, and requires the tagged commit to be an ancestor of
`origin/main`. It invokes the shared build workflow, then publishes only after
both architectures pass.

For `v5.1.42`, the outputs are:

- GHCR image `ghcr.io/jiriks74/unifi-os:v5.1.42`, containing amd64 and arm64.
- GHCR image `ghcr.io/jiriks74/unifi-os-discovery:v5.1.42`, containing both architectures.
  Platform images are uploaded as components of the manifest; no
  architecture-specific or `latest` registry tags are created.
- GitHub Release assets `unifi-os-v5.1.42-amd64.tar.gz`,
  `unifi-os-v5.1.42-arm64.tar.gz`,
  `unifi-os-discovery-v5.1.42-amd64.tar.gz`,
  `unifi-os-discovery-v5.1.42-arm64.tar.gz`, and `SHA256SUMS`.

### Release repository fixes for the same UOS version

Keep `image/sources.nix` unchanged when only this repository's patches or
packaging change. Update both Compose image defaults to the new revision and
merge the fixes into `main`, then create a new tag:

```bash
git tag v5.1.42-1
git push origin v5.1.42-1
```

This publishes a separate GitHub Release and two multi-platform images:
`ghcr.io/jiriks74/unifi-os:v5.1.42-1` and
`ghcr.io/jiriks74/unifi-os-discovery:v5.1.42-1`. Archive names include the full
release tag, such as `unifi-os-v5.1.42-1-amd64.tar.gz` and
`unifi-os-discovery-v5.1.42-1-arm64.tar.gz`. Existing releases remain available.

The suffix is this project's packaging revision, even though SemVer syntax
treats `-1` as a prerelease suffix. These are normal releases. When upgrading
UOS, start with the new upstream version's base tag, such as `v5.1.43`.
The installer updater continues to track only upstream versions.

Local Nix-built archive tags and the application's version fields still use
the upstream version. Loading the server archive from `v5.1.42-1` therefore
creates `unifi-os:5.1.42-amd64` or `unifi-os:5.1.42-arm64` locally; the
discovery archive follows the same convention. Published GHCR tags include
the packaging revision.

### Release notes and publication

Release notes use the locked Nixpkgs `git-cliff` with upstream defaults. Use
Conventional Commit messages; non-conventional messages are omitted from the
notes. The maintained `softprops/action-gh-release` action creates or updates
the GitHub Release and uploads the assets.

The publisher uses Podman to add each image's two tested Docker archives to
its own manifest and push it with `--all`. Docker handles loading and runtime tests
in the build jobs. The jobs exchange archives, not an engine's local store.

## Automated update PRs

[update.yml](../.github/workflows/update.yml) runs Fridays at 15:00 UTC and can
also be started manually on `main`. It runs `nix run .#update` and maintains one
PR from `automation/update-unifi-os-server`, changing only `image/sources.nix`.
Unchanged pins produce no new changes.

After creating or updating the PR, it dispatches `build.yml` on that branch.
This starts unattended checks without a PAT or manual approval of bot-triggered
runs. That API dispatch requires `actions: write`; it is separate from the
release workflow's `needs: build` dependency.

Before merging an installer update, review the vendor release notes and test
the relevant migration. A checksum match verifies downloaded bytes, not
application compatibility with existing state.

## Build and smoke jobs

[build.yml](../.github/workflows/build.yml) runs for PRs targeting `main`, manual
runs, and release workflow calls. Builds are native:

| Image | Runner             |
| ----- | ------------------ |
| amd64 | `ubuntu-24.04`     |
| arm64 | `ubuntu-24.04-arm` |

Each job runs the flake checks, builds both target archives, loads them into Docker,
checks their architectures, and runs the server boot and discovery listener tests.
The test uses the dev shell's pinned standalone Compose client. See
[local tests](development.md#run-the-boot-test) for the same procedure.

Nix creates a named output symlink in `RUNNER_TEMP`; `upload-artifact` follows
that link and uploads the archive bytes. There is no separate archive copy.
Tag builds retain these intermediate archives for one day. Smoke diagnostics
are retained for seven days as `smoke-amd64` and `smoke-arm64`.

The release publisher downloads artifacts from the tag's own successful build
jobs. If those intermediate artifacts have expired, rerun the builds before
trying to publish again.

The discovery check compares helper-owned sockets with
[the documented listener list](../image/discovery/ports.json). Unexpected or
missing fixed listeners fail the job. Inspect its log and socket diagnostics
before changing that list; do not generate the expected list from the
same runtime observation being tested. The isolated test does not validate
every physical LAN or VLAN topology.

## Review a UniFi version upgrade

The automated updater uses the firmware API's stable `release` channel and
requires matching Linux amd64 and arm64 installers. Compare versions within
the same channel: candidate releases may appear in community release notes
before they appear in the stable catalog.

Before publishing a new UniFi version:

1. Review the vendor's release notes and migration requirements.
2. Check that the installer still contains the expected OCI payload and that
   its Node and Java patch levels and the wrapper's startup assumptions apply.
3. Test a fresh boot and an upgrade using a copy of existing state.
4. Recreate the container and verify its identity, application configuration,
   database state, and package cache. Test device adoption and the relevant
   in-application upgrade path separately from a basic HTTPS response.

For 5.x to 6.x work, the [6.0.21 release notes](https://community.ui.com/releases/UniFi-OS-Server-6-0-21/93888caf-da53-4444-9648-4a34d7d1375a)
and an [external migration implementation](https://github.com/lemker/unifi-os-server/pull/232)
provide concrete references for Debian, Network data paths, persistent package
state, and PostgreSQL metadata. Those migration steps are not implemented by
this wrapper; verify the vendor's behavior before adopting the new image.

## Recorded verification

On 30 November 2026, native amd64 and cross-packaged arm64 archives were built
and their stages checked with forced rebuilds. Native runtime checks covered
the five services, HTTPS, logs, Node/Java overrides, and state surviving
container recreation. Those archives predate a later creation-timestamp change.

As of 1 December 2026, the current Docker smoke workflow and live GHCR
publication had not been run in this workspace. Local fixture checks verified
Podman's two-platform publication under one tag. Arm64 runtime and a complete
application OTA upgrade were not verified.
