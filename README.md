# UniFi OS Server

Run UniFi OS Server in Docker on a Linux host, using a release image or one
you build yourself with Nix. The image supports `amd64` and `arm64`.

The container runs the MongoDB, PostgreSQL, and systemd services bundled by
Ubiquiti. External MongoDB isn't supported.

## Run with Docker Compose

You need Docker with the Compose plugin on Linux and a copy of
[docker-compose.yaml](docker-compose.yaml).

1. Next to `docker-compose.yaml`, create a `.env` file. Replace `<host-ip>`
   with the host address your UniFi devices can reach, usually its LAN IP:

   ```dotenv
   UOS_SYSTEM_IP=<host-ip>
   ```

   Compose uses the version-pinned `ghcr.io/jiriks74/unify-os` image in
   [docker-compose.yaml](docker-compose.yaml) by default. There are no
   `latest` or per-architecture tags.

   To select another version from [Releases](https://github.com/jiriks74/unify-os/releases),
   add an optional image override, replacing `<release>` with its version:

   ```dotenv
   UNIFI_IMAGE=ghcr.io/jiriks74/unify-os:v<release>
   ```

2. Pull the image and start the server:

   ```bash
   docker compose pull
   docker compose up -d
   ```

3. Open `https://<host-ip>:11443`, or `https://localhost:11443` on the host
   itself. The first start takes a few minutes, so the page may not respond
   right away.

Release tags follow the bundled UniFi OS Server installer version as closely
as possible, starting with `v5.1.42` for UniFi OS Server 5.1.42.

## Logs

```bash
docker compose logs -f unifi-os-server
```

The output combines the systemd journal with these log files:

- `/data/unifi-core/logs/uos.log`
- `/data/unifi/logs/server.log`
- `/var/log/postgresql/postgresql-14-main.log`

File logs are replayed from the beginning on every container start, so lines
you've already seen can appear again. Other vendor logs stay inside the
container.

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

1. Set `UNIFI_IMAGE` in `.env` to the full new image reference:
   `ghcr.io/jiriks74/unify-os:v<release>`.
2. Pull the image and recreate the container:

   ```bash
   docker compose pull
   docker compose up -d
   ```

## Building the image yourself

Instead of pulling a release, you can build an image for your host's
architecture. You need Nix on Linux with the `nix-command` and `flakes`
features enabled, and several GiB of free disk space. From the repository
root:

```bash
nix build .
docker load < result
```

This loads a tag such as `unifi-os-server:5.1.42-amd64`. Set `UNIFI_IMAGE` in
`.env` to the tag `docker load` printed, then run `docker compose up -d`.
Skip `docker compose pull` for local images.

You can also load the archive for your architecture from a
[GitHub Release](https://github.com/jiriks74/unify-os/releases).
Check its hash against `SHA256SUMS` from the same release before loading it
with `docker load --input <archive>`. Use the local image tag printed by
`docker load` in `.env`, then start Compose without pulling.

## More documentation

- [Development and maintenance](docs/development.md): building other architectures,
  testing, and working on the source.
- [CI and releases](docs/releases.md): how maintainers publish releases.
