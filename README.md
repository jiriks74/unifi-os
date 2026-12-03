# UniFi OS Server

Run UniFi OS Server in Docker on a Linux host, using a release image or one
you build yourself with Nix. The image supports `amd64` and `arm64`.

The container runs the MongoDB, PostgreSQL, and systemd services bundled by
Ubiquiti. External MongoDB isn't supported.

## Run with Docker Compose

You need Docker with the Compose plugin on Linux and copies of
[docker-compose.yaml](docker-compose.yaml) and [.env.example](.env.example).

1. Next to `docker-compose.yaml`, copy the example to `.env`:

   ```bash
   cp .env.example .env
   ```

   Change `UOS_SYSTEM_IP` to the host's LAN IPv4 address, assigned to one of
   its interfaces and reachable by your UniFi devices:

   ```dotenv
   UOS_SYSTEM_IP=<host-ip>
   ```

   Compose uses the version-pinned `ghcr.io/jiriks74/unifi-os` image in
   [docker-compose.yaml](docker-compose.yaml) by default. There are no
   `latest` or per-architecture tags.

   To select another version from [Releases](https://github.com/jiriks74/unifi-os/releases),
   set `UNIFI_IMAGE_VERSION` to its full release tag, including the `v` prefix
   and any packaging revision:

   ```dotenv
   UNIFI_IMAGE_VERSION=v5.1.42-1
   ```

   This selects the same release for the server and discovery images. The
   setting is optional; omitting it uses the defaults in Compose.

2. Pull the image and start the server:

   ```bash
   docker compose pull
   docker compose up -d
   ```

3. Open `https://<host-ip>:11443`, or `https://localhost:11443` on the host
   itself. The first start takes a few minutes, so the page may not respond
   right away.

Release tags identify the bundled UniFi OS Server version. Packaging revisions
such as `v5.1.42-1` and `v5.1.42-2` include repository fixes while still bundling
UOS 5.1.42. Use the full release tag when selecting either image; see
[publishing releases](docs/releases.md#release-repository-fixes-for-the-same-uos-version).

## Adopt devices

Open Network in the console, then give your devices the controller's inform
address: `http://<host-ip>:8080/inform`. Use `set-inform` over SSH, DNS `unifi`,
DHCP option 43, or an existing saved inform address that still reaches this
host. Devices need TCP 8080 access, including across VLAN firewalls.

> [!IMPORTANT]
> Automatic LAN discovery uses the optional helper below. Without it, use
> a direct inform method in the [device adoption guide](docs/device-adoption.md).
> Publishing UDP 10001 from the server container does not provide the helper's
> interface enumeration and active LAN scanning.

The guide includes commands, DNS and DHCP configuration, and the Inform Host
override to check when migrating from another controller.

## Optional LAN discovery

The separate `ghcr.io/jiriks74/unifi-os-discovery` image contains the vendor
discovery helper and its runtime libraries. It runs directly, without the
server's systemd or databases. Enable it with the `discovery` profile:

```bash
docker compose --profile discovery pull
docker compose --profile discovery up -d
```

The service `unifi-os-discovery` shares the host network. It allocates TCP
11002 for Core's helper API and uses UDP 10001 during discovery scans.
The UDP socket need not exist before a scan is requested. Its
passive forwarding targets host loopback UDP 10003, already published by
`unifi-os`. Scans also use dynamically allocated UDP sockets. The documented
[listener list](image/discovery/ports.json) is checked by CI.

Compose uses `UOS_SYSTEM_IP` for both the helper's API bind address and Core's
`host.docker.internal` hostname. Enabling the profile needs no Docker gateway
address or additional discovery setting. The IP must belong to this host;
a public NAT address or loopback address cannot provide this connection.

> [!IMPORTANT]
> The helper API on TCP 11002 has no authentication and is reachable on the
> selected LAN address, subject to the host firewall. Keep it off untrusted
> networks. It allows callers to list interfaces and request discovery scans.

The host must have an interface on each LAN/VLAN to scan. Host firewall rules
also apply to discovery and its UDP replies; enabling the profile does not
relay broadcasts across routed VLANs. Mobile direct-connect to a known
console is a separate DNS/HTTPS path; see the [networking audit](docs/port-audit.md).

`UNIFI_IMAGE_VERSION` selects the same release for both images. Users leaving
the profile disabled need only the server image.

Compose derives `DISCOVERY_CLIENT_SERVER_HOST` from `UOS_SYSTEM_IP`. The other
vendor settings can be overridden in `.env`:

| Variable                             | Default        | Purpose                                                            |
| ------------------------------------ | -------------- | ------------------------------------------------------------------ |
| `DISCOVERY_CLIENT_LOG_PATH`          | `/tmp`         | Log directory; the default log file routes to container stdout.     |
| `DISCOVERY_CLIENT_WSL_MACHINE_IP`    | `127.0.0.1`    | Forwarding destination IP; destination UDP port stays 10003.       |
| `DISCOVERY_CLIENT_DISABLE_DISCOVERY` | Unset          | Vendor discovery-disable switch; leave unset for normal operation. |
| `RUST_LOG`                           | Vendor default | Rust log filter, for example `debug`.                              |
| `RUST_BACKTRACE`                     | Vendor default | Rust panic backtraces, for example `1`.                            |

Compose passes the optional switches only when set. Use the profile to choose
whether the helper runs. When using the helper image without Compose, its API
bind defaults to the vendor's loopback address. Set
`DISCOVERY_CLIENT_SERVER_HOST` explicitly for standalone use.
Only the log directory and default forwarding host are set by the image.

The server's optional SNMP mapping is commented out in Compose. Enable it only
for intentional polling of a configured server SNMP agent. TCP 9443 belongs to
the ULP backend and stays unpublished, as in the native installer. See the
[live port audit](docs/port-audit.md#live-server-listeners-and-compose-mappings)
for the other internal and public listeners.

## Logs

```bash
docker compose logs -f unifi-os
```

The output combines the systemd journal with these log files:

- `/data/unifi-core/logs/uos.log`
- `/data/unifi/logs/server.log`
- `/var/log/postgresql/postgresql-14-main.log`

File logs are replayed from the beginning on every container start, so lines
you've already seen can appear again. Other vendor logs stay inside the
container.

Discovery logs, including startup failures, go to container stdout by default:

```bash
docker compose logs -f unifi-os-discovery
```

The image links `/tmp/uos-discovery-client.log` to `/dev/stdout`, so the
vendor logger writes directly to stdout while the helper remains PID 1.
Docker's logging driver handles retention and rotation.

To use file logging instead, set `DISCOVERY_CLIENT_LOG_PATH` to another
directory and mount writable storage there. That custom file is not forwarded
to Docker logs. Mounting over `/tmp` also replaces the image's stdout link.

## Persistent state

The deployment keeps persistent data in five named volumes:

| Volume         | Path                | Contents                                    |
| -------------- | ------------------- | ------------------------------------------- |
| `data`         | `/data`             | Configuration, identity, application data   |
| `persistent`   | `/persistent`       | Vendor application and package update cache |
| `unifi`        | `/var/lib/unifi`    | UniFi Network data                          |
| `mongodb`      | `/var/lib/mongodb`  | MongoDB database                            |
| `rabbitmq-ssl` | `/etc/rabbitmq/ssl` | RabbitMQ certificates                       |

On first use, a named volume gets the image's initial files and ownership. If
you replace one with a bind mount, seed it with the same contents and owners
first.

`docker compose down -v` deletes these volumes and with them your whole setup.
Plain `docker compose down` keeps them.

## Backups

- Export a backup from the UniFi web interface regularly and before updates.
- To copy the volumes themselves, stop the container first with
  `docker compose stop`. Copying live database files will result in a broken
  backup. After copying, resume the container with `docker compose start`.
- Back up and restore all five volumes together to avoid issues.

## Updating

There are two kinds of update:

- **UniFi applications**, such as Network, update from the web interface
  inside the running container. They can change its writable layer, which is
  discarded on recreation. The update cache is kept in `/persistent`; verify
  the application version after replacing the image.
- **UniFi OS Server itself** updates by replacing the image. The vendor's
  host-side updater isn't included, so OS updates offered in the web interface
  don't apply here.

Before an image update, make a backup as described above and read the vendor
release notes. Newer images can migrate the stored data, so going back to an
older image afterwards may not work without restoring a backup.

To move to a newer release:

1. Set `UNIFI_IMAGE_VERSION` in `.env` to the new release tag, such as
   `v5.1.42-1`. This updates the selection for both images.
2. Pull the image and recreate the container:

   ```bash
   docker compose pull
    docker compose up -d
   ```

   For discovery deployments, add `--profile discovery` to both commands.

## Building the image yourself

Instead of pulling a release, you can build an image for your host's
architecture. You need Nix on Linux with the `nix-command` and `flakes`
features enabled, and several GiB of free disk space. From the repository
root:

```bash
nix build .
docker load < result
```

This loads a tag such as `unifi-os:5.1.42-amd64`. The deployment's
`UNIFI_IMAGE_VERSION` setting selects GHCR tags. To use local images, create
`docker-compose.override.yaml` next to `docker-compose.yaml`:

```yaml
services:
  unifi-os:
    image: unifi-os:5.1.42-amd64
    pull_policy: never
  unifi-os-discovery:
    image: unifi-os-discovery:5.1.42-amd64
    pull_policy: never
```

Replace the example image tags with those printed by `docker load` for your
version and architecture. Compose automatically reads this override file.
Start the server with `docker compose up -d`; skip `docker compose pull`
for local images.

To build and load the native discovery image separately:

```bash
nix build .#discovery-image --out-link result-discovery
docker load --input result-discovery
```

Set the discovery image in the override file to the printed local tag, then
enable the profile with `docker compose --profile discovery up -d`.

You can also load the archive for your architecture from a
[GitHub Release](https://github.com/jiriks74/unifi-os/releases).
Check its hash against `SHA256SUMS` from the same release before loading it
with `docker load --input <archive>`. Use the local image tag printed by
`docker load` in the override file, then start Compose without pulling.

## More documentation

- [Device adoption](docs/device-adoption.md): inform URLs, DNS, DHCP, and migration.
- [Networking audit](docs/port-audit.md): port purposes and discovery limitations.
- [Development and maintenance](docs/development.md): building other architectures,
  testing, and working on the source.
- [CI and releases](docs/releases.md): how maintainers publish releases.
