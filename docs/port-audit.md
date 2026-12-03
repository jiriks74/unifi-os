# UniFi OS Server networking audit

Checked on 2026-12-02 against the pinned Linux UniFi OS Server **5.1.42**
installer, the current [Compose configuration](../docker-compose.yaml), and the
sources below. The release bundles **Network 10.5.67** and **Identity Sync
Service 1.8.4**. Later application updates need a separate check. [S1]

## What the current container provides

Compose publishes the installer's public `UOS` and `NETWORK` profiles, plus
this project's **host TCP 11443 to container TCP 443** management UI mapping.
That is 12 individual host ports after expanding `8880-8882`. Identity Hub
9543 is a commented opt-in; the native loopback-only 11084 mapping is omitted.
These are publication settings, not proof that every optional feature has a
listener before setup. [L1, L2]

**LAN discovery uses a separate, optional image.** The server preserves the
vendor payload; `unify-os-discovery` packages the installer helper and its
runtime libraries. The Compose `discovery` profile places it on the host
network and points its API at the private address reachable by Core.
Publishing UDP 10003 alone does not provide scanning or the helper API.
Ubiquiti explicitly says the native product needs host services for discovery,
adoption, and automatic system updates. Local end-to-end discovery remains
unverified; the CI listener contract is separate from LAN integration. [L3, L8, S2]

Direct device communication is a separate path. Devices can reach Network at
`http://<reachable-host>:8080/inform` using a saved inform URL, `set-inform`,
DNS `unifi`, or DHCP option 43. This does not require the controller to scan
the LAN first. The project's `UOS_SYSTEM_IP` configures Network's `system_ip`.
In a user-reported AP migration during this investigation, that property was
correct but **Inform Host override** was enabled and empty. The user reported
that setting the override to the new reachable controller IP and repeating
`set-inform` restored communication. Provisioning packets and persistence
across another reboot were not captured. [L3, L7, S3]

For setup instructions, see [Adopt UniFi devices](device-adoption.md).

## Native host and container boundary

The extracted installer includes `uosserver`, `uosserver-service`, `discovery`,
`updater-service`, and `pasta`, alongside the OCI payload, `portmap.json`, and
`mounts.json`. The host executables and the services inside the OCI payload
serve different roles. [L1, L4]

| Location    | Component                         | Responsibility and evidence                                                                                                                                                                                                                               |
| ----------- | --------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Native host | `uosserver` / `uosserver-service` | Management and container supervision. The service ELF contains Podman command arguments and networking configurations; its actual executed command line was not captured.                                                                                 |
| Native host | Installer `discovery` ELF         | Discovery helper. Embedded identifiers identify a Rust UniFi OS discovery client and scan handlers. Community UOS reports show a process named `discovery` listening on host loopback TCP 11002. [L4, S7]                                                 |
| Native host | `pasta`                           | Userspace networking between host and container namespaces; the official Linux requirements specify Podman with pasta. [L4, S2]                                                                                                                           |
| Native host | `updater-service`                 | Separate native update integration; this Docker image does not start it. Full native update behavior is outside this audit. [L3, L4]                                                                                                                      |
| Container   | UniFi Core and nginx              | OS console, application integration, and HTTPS entry point. The Core unit starts Node 24 and depends on nginx and PostgreSQL services. [L5]                                                                                                               |
| Container   | UniFi Network                     | Device management, inform, STUN, portal, and optional Network features. The installer assigns their public mappings to `NETWORK`. [L1, S4]                                                                                                                |
| Container   | `uos-discovery-client.service`    | The payload includes a real client. The reported running package 5.1.1 binds loopback TCP 11002 and UDP 10001. Core's vendor override points at the external host endpoint, so this local listener is not the configured Core API endpoint. [L5, L9, L10] |
| Container   | PostgreSQL, MongoDB, RabbitMQ     | Application infrastructure. Database access stays within the container; RabbitMQ is also relevant to the externally documented UXG flow feature on 5671. The exact listener process for each optional feature was not observed. [L5, S4]                  |
| Container   | Identity-related services         | The release bundles Identity Sync, and the installer has a separate `IDENTITY_HUB` mapping. The precise process owning 9543 was not observed. [L1, S1]                                                                                                    |

The [server image build](../image/server/default.nix) preserves the vendor OCI layers.
Its added [startup wrapper](../image/server/container-start.sh) sets identity and Network
address properties, forwards logs, and executes the vendor entry point. It
contains no host supervisor. Discovery runs from its own image and entrypoint,
without starting the server's wrapper or systemd. [L3, L8]

### Why native pasta differs from Docker bridge networking

Static strings in the pinned `uosserver-service` contain this network option:

```text
pasta:--ns-ifname,eth0,--map-host-loopback,203.0.113.113,--dns-forward,203.0.113.113
```

Adjacent strings assign both `host.docker.internal` and
`host.containers.internal` to `203.0.113.113`, and specify that address for DNS.
The same ELF also contains a separate `slirp4netns:allow_host_loopback=true`
configuration with aliases to `10.0.2.2`. These establish embedded networking
configurations, **not which branch runs on a particular host**. The bundled
pasta help confirms support for `--map-host-loopback`, `--dns-forward`, and
`--ns-ifname`. [L4]

The pasta option maps a chosen address inside the namespace to the host,
including access to host loopback services. This explains how the native
design can accommodate a discovery API bound only to host `127.0.0.1`; the
actual 5.1.42 runtime path remains untraced. [S9]

This repository maps `host.docker.internal` to the already-required
`UOS_SYSTEM_IP` and binds the host helper's API to that same LAN address.
This avoids assuming a Docker bridge subnet or requiring gateway discovery.
`host.containers.internal` retains Docker's `host-gateway` mapping. Neither
mapping makes a service bound only to host `127.0.0.1` reachable from the
container or reproduces pasta's loopback translation. [L2, S10]

`UOS_SYSTEM_IP` must be assigned to a host interface. The helper's
unauthenticated TCP 11002 API is reachable on that address, subject to the
host firewall; it permits interface enumeration and discovery scans. [L2, L4]

Putting the server on Docker host networking would discard its current port
translations, including `11443:443`. Only the optional discovery service uses
host networking; the server keeps its bridge. [L2, S11]

### Network placement for the helper

The separate image supplies the executable and its runtime closure. Its
network placement and service integration remain important:

1. **LAN access:** inside the current Docker bridge, the helper sees the
   container's virtual network. Publishing UDP 10001 does not attach it to the
   host's physical LAN or relay LAN broadcasts and multicast into that network.
2. **Core-to-helper API:** Core needs the helper's actual control endpoint.
   A helper inside the same container would need a working local endpoint and
   matching Core configuration; a helper outside it needs a private transport
   across the namespace boundary. The current host aliases alone do not
   provide the native loopback mapping.
3. **Discovery delivery:** the chosen placement must preserve scan replies
   and the passive path to UDP 10003. The exact pinned-version behavior needs
   runtime validation before claiming parity. [L2, L3, S8, S10]

The optional companion uses the host network and retains the main container's
bridge and port translations. Its API bind address and forward target are
native environment options, documented in the [README](../README.md#optional-lan-discovery).
The isolated CI check validates listeners, not all host LAN and VLAN paths.

## Discovery: 10001, 10003, and 11002

### Pinned helper dependencies and port baseline

The 5.1.42 x86-64 helper is dynamically linked, requiring glibc (maximum
required symbol version `GLIBC_2.30`) and `libgcc_s.so.1`. Its other dynamic
dependencies, pthread, libm and libdl, are provided by glibc. The image patches
the ELF loader/RPATH and includes that runtime closure; it does not need the
server's Node, Java, databases, or systemd. [L4, L8]

A bounded static trace establishes TCP 11002 as the API listener and an
ephemeral UDP bind to `0.0.0.0:0`. UDP 10001 appears in discovery/scan-related
metadata but is not established as a fixed startup listener in this binary.
The [listener list](../image/discovery/ports.json) covers TCP 11002 and scan-time
UDP 10001. Core's bundle establishes `POST /scan` with JSON fields `address`,
`port`, and `duration` in milliseconds; the helper metadata documents random
and 10001 source ports when `port` is omitted. The CI test now requests a
bounded scan and inspects sockets during it, rather than only testing startup.
It excludes kernel-allocated UDP sockets without allowing a whole high-port
range. The earlier startup-only job observed only TCP 11002; that did not
exercise discovery. The updated scan check still requires a CI run. [L4, L8, L10]

The forwarding host is read from `DISCOVERY_CLIENT_WSL_MACHINE_IP`, defaulting
to `127.0.0.1`; the destination UDP port 10003 is compiled in. The API host is
read from `DISCOVERY_CLIENT_SERVER_HOST`, also defaulting to loopback. The image
sets a writable log directory through `DISCOVERY_CLIENT_LOG_PATH=/tmp`.
These are native binary options, not a wrapper configuration format. [L4, L8]

### What the helper discovers

Community integration documentation identifies three jobs for this helper:

- **Find UniFi hardware:** Core requests a scan through the helper's `/scan`
  API. The helper sends UniFi discovery broadcasts and multicast on the host's
  interfaces and returns replies. The documented targets are other UniFi
  consoles and unadopted UniFi devices. This supplies automatic discovery of
  hardware; it does not replace the subsequent adoption and inform exchange.
- **Report host interfaces:** the `/interfaces` API supplies Core with the
  host's network interfaces for controller address selection. This is a
  separate use of the helper, not a scan of nearby devices.
- **Forward passive discovery:** the community model has a host UDP 10001
  listener forwarding incoming discovery traffic to container UDP 10003.
  The complete response path was not captured in this audit. [S7, S8]

For example, the community integration reports discovery of a CloudKey Gen2
Plus from a host VLAN interface on 6.0.19 EA. The current documentation also
names direct-connect DNS records for other consoles and console stacking as
discovery consumers. Those examples do not establish that this image supports
each feature or that their behavior is identical on 5.1.42. [S8]

> [!NOTE]
> A phone connecting to this controller is a separate direction of discovery.
> A community iOS packet trace describes mobile direct-connect to a known
> console using `<console-id>.id.ui.direct` DNS and HTTPS on TCP 443, with a
> cloud-relay fallback. Adding this helper does not establish that path for our
> `11443:443` deployment. That trace concerns direct-connect to a known console,
> not every mobile setup or discovery flow. [S15]

### Endpoints and evidence

There are three distinct endpoints in the evidence:

| Endpoint            | Component and role                                                                          | Strength of evidence                                                                                                                                                                           |
| ------------------- | ------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| LAN UDP 10001       | Device discovery probes and responses; used by devices and the host discovery helper.       | Official generic discovery port; the pinned helper embeds a scan description mentioning both a random port and 10001. [S4, L4]                                                                 |
| Host TCP 11002      | HTTP control interface for Core to request scans and interface information from the helper. | Fixed listener port established by bounded static inspection of the pinned 5.1.42 ELF; host configurable through the native environment option. Runtime inventory remains unverified. [L4, L8] |
| Container UDP 10003 | Receiver published by the installer's `UOS` profile; the helper's forwarding destination.   | Publication is verified in 5.1.42 JSON, and the helper's compiled target port/default loopback host are statically established. Delivery was not captured at runtime. [L1, L4, L8]             |

The community-described architecture is:

```text
UniFi Core in container
    -> host.docker.internal:11002 HTTP API -> host discovery helper
                                                <-> LAN UDP 10001
host helper passive discovery -> host 127.0.0.1:10003
    -> published UDP 10003 -> UOS container
```

This is a useful integration model, with the evidence limits above. It is not
a verified packet-by-packet trace of this project. In particular, **10003 is
not evidence that 10001 has been retired**, and these numbers do not describe
a generic fixed-port NAT rule from 10001 to 10003.

Version scope matters here: the clearest `discoveryClientUrl` and stub findings
in the mcurcio investigation belong to its **5.1.15** probe. Its separate
5.1.42 probe does not repeat those observations. The Ozark documentation
describing passive forwarding was read at a revision whose current image is
**6.0.24 EA**; its `5.1.42` tag documents UDP 10003 but does not document that
forwarding path. These sources support an architectural lead, not a claim
that the full model was directly verified on the pinned version. [S8]

Field firewall logs show AP packets with **source UDP 10001** arriving at
changing high destination ports on a UOS host. That is consistent with replies
to a scanner's ephemeral socket. It does not show the initiating packet or
the helper's subsequent forwarding path. Opening destination 10001 alone does
not explain those reply packets; neither does it justify opening every high
UDP port. [S12]

Published ports forward traffic addressed to the host. They do not put a
Docker bridge interface on each device VLAN or implement a LAN discovery
relay. Across routed VLANs, the documented DNS/DHCP/inform adoption path is
available independently of broadcast discovery. [S3, S10]

## Ports published by this Compose file

Direction describes the initiating traffic relative to the controller.
Replies are implicit. `Both` includes controller-originated traffic; it does
not mean every deployment needs a WAN port-forward. Feature purposes come
from the official port reference unless a more specific source is given.
[S4]

| Host -> container | Protocol | Component                           | Purpose and direction                                                         | Applicability                                                                                                                     |
| ----------------- | -------- | ----------------------------------- | ----------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------- |
| 11443 -> 443      | TCP      | Core / nginx                        | Browser or API client -> controller HTTPS UI.                                 | Active project UI mapping. This is separate from the documented native UI port 11143. [L2, S2]                                    |
| 8080 -> 8080      | TCP      | Network                             | Devices -> controller inform and management communication.                    | Active; needed for AP/device communication. [S3]                                                                                  |
| 3478 -> 3478      | UDP      | Network / remote access             | STUN for adoption and communication; both directions.                         | Active; also appears in the remote-management reference.                                                                          |
| 10003 -> 10003    | UDP      | UOS discovery path                  | Host/helper -> container discovery endpoint.                                  | Active native-profile mapping; used by the optional discovery companion. LAN delivery still requires runtime validation. [L1, L8] |
| 5514 -> 5514      | UDP      | Network                             | Devices -> controller remote syslog collection.                               | Active; useful when remote syslog is configured.                                                                                  |
| 5671 -> 5671      | TCP      | Network flow ingestion              | Adopted UXG -> controller Traffic Flow logging, over L2 or L3.                | Active; requires a supported UniFi gateway and feature. APs plus a MikroTik router do not supply UXG flow data.                   |
| 6789 -> 6789      | TCP      | Network                             | UniFi mobile app -> controller speed test.                                    | Active; used by the mobile speed-test feature.                                                                                    |
| 8444 -> 8444      | TCP      | Network portal / OS TLS integration | Guest client -> secure hotspot portal.                                        | Active; UOS uses this instead of legacy Network Server 8843. [S2]                                                                 |
| 8880-8882 -> same | TCP      | Network portal                      | Guest client -> HTTP hotspot portal redirection.                              | Three active mappings; relevant when hotspot portals are enabled.                                                                 |
| 28082 -> 28082    | TCP      | Network                             | Devices -> controller endpoint for packet capture and support-file transfers. | Active; devices specifically need access for support downloads. [S5]                                                              |

These mappings do not specify a host bind address. Under Docker defaults,
published ports are available on host interfaces, subject to daemon settings
and network filtering. Feature-dependent mappings should be reachable only
from the networks that use them. A published port does not indicate that its
feature is enabled. [S10]

### Native UI port 11143 versus project port 11443

The current official self-hosting guide and port reference say **11143** for
the native UOS Server UI. This repository explicitly publishes **11443 to
container 443**, so its local URL uses 11443. The earlier official 4.3.6 port
list also included 11443; that historical list does not settle the current
native default. The extracted `portmap.json` contains application profiles,
not the base UI mapping. Use the actual publish configuration when identifying
a deployment's UI endpoint. [L1, L2, S2, S4, S6]

## Live server listeners and Compose mappings

The reported deployment has Network `10.6.109-36013-1`, Core
`5.1.132-uosserver.1`, and discovery-client package `5.1.1`. Its `ss` output
provides a complete socket list even where process names are unavailable.
The required device-facing listeners were already mapped. [L9]

| Observed listeners                                                                                         | Compose decision               | Reason                                                                                                                          |
| ---------------------------------------------------------------------------------------------------------- | ------------------------------ | ------------------------------------------------------------------------------------------------------------------------------- |
| TCP 443                                                                                                    | Publish as host 11443          | OS management frontend.                                                                                                         |
| TCP 8080, 5671, 6789, 8444, 8880, 28082                                                                    | Already published              | Device inform, UXG flows, mobile speed test, portals, and support transfers.                                                    |
| UDP 3478, 5514, 10003                                                                                      | Already published              | STUN, syslog, and discovery forwarded from the host helper.                                                                     |
| UDP 161                                                                                                    | Commented opt-in               | SNMP polling of a configured server agent. Verify its bind address and access controls before enabling.                         |
| TCP 9443                                                                                                   | Keep private                   | ULP backend HTTPS: `usr/lib/ulp-go/config.props` sets `port.https = 9443`. The native public profiles do not publish it.        |
| TCP 80, 8443, 8843                                                                                         | Keep private                   | Internal HTTP and application/portal backends; the public OS/portal frontends are 443 and 8444.                                 |
| TCP 11084                                                                                                  | Keep private                   | Native host-supervisor access is loopback-only; this packaging does not run that supervisor.                                    |
| UDP 10001 in the server container                                                                          | Do not publish from the server | The optional host-network helper handles LAN scanning. Reserving host 10001 for the server would conflict with its scan socket. |
| Loopback 4369, 5432, 5672, 25672, 27017, 27117, 8081, 9080, 9081, 11002, 11010, 11011, 11051, 11081, 13080 | Keep private                   | Database, broker, shutdown, agent, and application-control endpoints.                                                           |
| Docker DNS and high UDP source ports                                                                       | No mappings                    | Container DNS and dynamically allocated sockets are not stable service ingress.                                                 |

The `8881-8882` mappings remain available for portal configurations in the
native profile even though this deployment did not have those listeners open.
An optional feature need not listen before it is configured. Conversely, a
wildcard bind alone does not establish a need for public access.

## Conditional, internal, and legacy ports

An absent entry in `portmap.json` means it is absent from those publication
profiles. It does not establish that no host process or internal service uses
the port.

| Port      | Protocol                 | Component and purpose                                                                                              | Direction and Docker applicability                                                                                                                                                                 |
| --------- | ------------------------ | ------------------------------------------------------------------------------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 9543      | TCP                      | Installer `IDENTITY_HUB` profile; Identity-related access. Exact listener ownership and activation are unverified. | Ingress if enabled. Commented opt-in in Compose; bundling Identity Sync alone does not prove a working Identity Hub listener. [L1, S1]                                                             |
| 11084     | TCP                      | Installer `UCORE` endpoint. Exact service/API semantics unverified.                                                | Native host `127.0.0.1:11084` -> container 11084. Unpublished here. If a host-side consumer is later implemented, retain private access rather than adding a public mapping. [L1, S5]              |
| 11002     | TCP                      | Discovery helper HTTP API.                                                                                         | Server -> host-network companion's configured private address. It is not published from the server container. [L2, L8]                                                                             |
| 10001     | UDP                      | UniFi LAN discovery protocol.                                                                                      | No main-container mapping. Not established as a fixed startup listener in the pinned helper; scan/reply sockets include dynamic binds. [L4, L8, S4, S12]                                           |
| 10101     | UDP                      | Network client fingerprinting information.                                                                         | Generic ingress reference; no 5.1.42 public installer profile entry or locally verified feature path. Unpublished. [S4]                                                                            |
| 1900      | UDP                      | Network L2 application discovery, the "Make application discoverable on L2 network" feature.                       | Generic ingress reference; separate from device UDP 10001 scanning. No 5.1.42 public profile entry or verified bridge discovery behavior. Unpublished. [S4]                                        |
| 8443      | TCP                      | Network application HTTPS GUI/API.                                                                                 | Internal HTTPS is used by this project's smoke test. UOS 5.1.15 removed the unused external mapping; use the OS UI for normal access. [L6, S5]                                                     |
| 8843      | TCP                      | Legacy Network Server HTTPS hotspot portal.                                                                        | No default mapping; UOS uses 8444. [S2]                                                                                                                                                            |
| 27117     | TCP                      | Network local MongoDB communication.                                                                               | Internal database traffic. Unpublished; the generic reference's "Ingress" label does not make it a device-facing port. [S4]                                                                        |
| 5432      | TCP                      | PostgreSQL, used by Core's database service.                                                                       | Internal database traffic. Unpublished; exact current binds were not collected. [L5]                                                                                                               |
| 80 / 8081 | TCP                      | Internal HTTP / Network shutdown endpoints.                                                                        | The native supervisor embeds an HTTP port-80 health check; the generic reference identifies 8081 as Network's shutdown port. Neither belongs in the device publish list. [L4, S4]                  |
| 5005      | TCP in third-party lists | Unresolved historical endpoint.                                                                                    | Listed without protocol or purpose in official UOS 4.3.6 notes; absent from the pinned public profiles. Neither a Java debugger nor an RTP service was established. No mapping justified. [L1, S6] |
| 22        | TCP / UDP                | Manual management, generally of devices or the native host.                                                        | The vendor reference lists both protocols; SSH itself uses TCP. No SSH mapping is established for this image. [S4]                                                                                 |

RabbitMQ's service unit is present, but its complete private listener
configuration was not collected. The externally documented 5671 feature
does not justify exposing its management interface or other broker ports.
[L5, S4]

## Cloud, infrastructure, and gateway traffic

The official reference covers multiple products and both sides of a network
connection. Its remote-management and gateway entries are not an additional
container ingress list. A default Docker bridge permits outbound traffic;
restrictive firewalls still need rules for the features in use. [S4, S10]

| Port        | Protocol  | Component and purpose                                                | Direction and applicability                                                                                                                                                                                           |
| ----------- | --------- | -------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 53          | TCP / UDP | DNS for updates, remote access, and portal redirection.              | The vendor says both directions across its products. This controller needs access to a resolver; it is not shown to provide LAN DNS, so no publish rule follows.                                                      |
| 123         | UDP       | NTP/time synchronization for secure connections.                     | Vendor egress requirement. Keep the host/container clock correct; no container ingress mapping.                                                                                                                       |
| 443         | TCP       | Remote access, HTTPS APIs, update/download services, and browser UI. | Vendor says both. Outbound HTTPS is distinct from this project's incoming host11443 -> container443 UI mapping. Full cloud functionality was not tested.                                                              |
| 8883        | TCP       | Remote Access service.                                               | Vendor egress requirement; do not add an incoming 8883 mapping on that basis.                                                                                                                                         |
| 5349        | TCP       | Remote access support.                                               | Vendor generic ingress entry. No pinned installer profile or observed UOS listener establishes a main-container mapping; this remains a remote-access validation gap.                                                 |
| 3478        | UDP       | STUN for remote access as well as Network.                           | Both directions; already published for Network, but cloud reachability is a separate check.                                                                                                                           |
| 20100-22100 | UDP       | Site Magic SD-WAN tunnels.                                           | Gateway tunnel traffic, both directions, with the reference documenting possible ports outside this range. UOS manages the feature; publishing the range on its controller does not create a gateway dataplane. [S13] |
| 389 / 636   | TCP       | LDAP / LDAPS connectivity for an Identity provider integration.      | Conditional outbound connection from the designated Identity Sync console to the directory service. The cited documentation does not establish this container as that endpoint. No container ingress mapping. [S14]   |

Site Magic connects supported UniFi gateways. An AP-only site with a MikroTik
router cannot gain Site Magic tunnels or UXG Traffic Flows by opening ports
on the controller. Identity support likewise needs the configured feature and
provider connectivity, not just a 9543 mapping. [S4, S13, S14]

The Fabrics guide places Identity Sync on a designated **Master Site** and
lists eligible consoles for IdP binding without listing UOS Server. The
bundled Identity Sync package does not resolve that eligibility gap. This
audit therefore does not establish this container as a supported Fabric
Identity Sync master or the source of LDAP connections. [S1, S14]

Protect, Access, Talk, and Connect have their own port requirements. The
self-hosting guide says these applications require compatible UniFi consoles;
their port tables do not apply to this UOS Server image. [S2]

## Applicability and remaining validation

The current mappings cover the pinned native public Network/UOS profile.
Direct inform-based communication worked in the user-reported AP migration
after the inform override was corrected and `set-inform` was repeated. [L7]
That result does not validate automatic LAN discovery, every optional feature,
or native host update integration.

Full discovery parity needs three working paths: the helper must access the
device LAN, Core must reach its private control API, and passive forwarding
must reach the container endpoint. An implementation would need to verify
the actual API configuration, interface selection, UDP replies, and loopback
forwarding on its target Docker host. The optional helper supplies that
component, but the isolated listener test does not prove complete LAN parity.

Evidence collected for this audit:

- The 5.1.42 `portmap.json` and current Compose entries were inspected directly.
  The existing mapping check expanded the ranges and matched the public
  profiles plus the project's UI mapping exactly.
- Container startup and representative vendor service units were read. Service
  definitions establish startup intent, not the live socket inventory.
- The original host ELF files were inspected read-only. Static option strings
  establish available embedded configurations, not executed control flow.
- Bounded `--help` probes used loader-adapted copies in the Nix sandbox.
  `discovery` exited before networking because log-directory creation returned
  `PermissionDenied`; that execution track stopped. `uosserver-service` exited
  because the native `uosserver` user was absent. `pasta --help` succeeded.
  No installer or updater was executed, and no LAN probe was performed.
- There was no Docker CLI or matching runnable local image for a fresh UOS
  listener audit. No native 5.1.42 packet capture, pre-setup socket inventory,
  passive-forwarding trace, or full remote-access/Identity feature test was
  obtained. These behaviors remain unverified.

## Evidence sources

Local evidence is identified separately because extracted installer artifacts
are ignored research inputs, not repository files distributed with the image.

- **L1:** Extracted 5.1.42 `.inspection/installer/portmap.json`.
  `UOS`: UDP 10003; `NETWORK`: UDP 3478/5514 and TCP
  5671/6789/8080/8444/8880/8881/8882/28082; `IDENTITY_HUB`: TCP 9543;
  `UCORE`: host `127.0.0.1:11084` to container TCP 11084. Bare target port
  strings use the default TCP protocol.
- **L2:** [docker-compose.yaml](../docker-compose.yaml), including the explicit
  UI mapping, feature comments, `extra_hosts`, and commented Identity mapping.
- **L3:** [Server image recipe](../image/server/default.nix) and
  [container-start.sh](../image/server/container-start.sh).
- **L4:** Extracted 5.1.42 installer host binaries; read-only `strings`
  inspection and saved sandbox probe output. The discovery ELF contains
  `Starting UniFi OS discovery client v0.1.7`,
  `DISCOVERY_CLIENT_SERVER_HOST`, and a scan payload description:
  "If not provided, will scan on both random port and port 10001".
  The supervisor contains the pasta/slirp options quoted above and a health
  check of `http://127.0.0.1/api/ping`.
- **L5:** Extracted vendor units for `unifi-core`, `unifi`, `nginx`,
  `postgresql@`, `mongodb`, `rabbitmq-server`, Identity-related services, and
  `uos-discovery-client`; representative startup scripts.
- **L6:** [tests/smoke.sh](../tests/smoke.sh) and
  [tests/compose.yaml](../tests/compose.yaml), which probe container 443 and
  8443 via temporary loopback mappings.
- **L7:** User-reported deployment observation, 2026-12-02: after restoring a
  backup, an AC-LR AP reverted to `http://unifi:8080/inform` despite correct
  `UOS_SYSTEM_IP` and `system_ip`. The user confirmed an enabled but empty
  Inform Host override and reported recovery after setting it and repeating
  `set-inform`. No provisioning trace or subsequent reboot check was supplied.
- **L8:** [Discovery image recipe](../image/discovery/default.nix),
  [listener list](../image/discovery/ports.json), and
  [listener check](../tests/discovery.sh). Bounded disassembly of the unchanged
  pinned helper identifies API port bytes `fa 2a` at rodata `0x3631a`, reaching
  bind/listen at `0xa0cb1`/`0xa0cc4`; UDP `0.0.0.0:0` reaches bind at `0xaa128`;
  target port 10003 is written at `0xaa3bc`/`0xaa3cb` after loading the native
  forwarding-host environment option. These are static observations, not a
  completed runtime listener or packet-flow test.
- **L9:** User-provided live `ss -lntp` / `ss -anup` inventory and package
  versions from the deployment. The inventory includes UDP 10003; missing
  process names do not indicate missing socket owners. The optional SNMP
  mapping and ULP decision also use the pinned vendor configuration:
  `/etc/snmp/snmpd.conf` has loopback `agentaddress`, and
  `/usr/lib/ulp-go/config.props` declares HTTPS 9443 and HTTP 9080. These files
  do not justify opening either service unconditionally.
- **L10:** Selective reads of the pinned Core bundle and configuration.
  `/etc/default/unifi-core_advanced` sets
  `discovery.discoveryClientUrl` to `http://host.docker.internal:11002` through
  `NODE_CONFIG`, loaded by Core's systemd unit. `service.js` sends
  `POST /scan` with `{port: this.port, address: this.address, duration: t}` and
  validates the response as an array. This establishes the request used by the
  updated [CI test](../tests/discovery.sh).
- **S1:** [Official UOS Server 5.1.42 release notes](https://community.ui.com/releases/r/uosserver/5.1.42):
  bundled application versions.
- **S2:** [Self-Hosting UniFi](https://help.ui.com/hc/en-us/articles/34210126298775-Self-Hosting-UniFi):
  host services, Podman/pasta requirements, UI 11143, portal 8444, supported apps.
- **S3:** [Remote Adoption (Layer 3)](https://help.ui.com/hc/en-us/articles/204909754-Remote-Adoption-Layer-3):
  inform, TCP 8080, DNS, DHCP option 43, and routed VLAN adoption.
- **S4:** [Required Ports Reference](https://help.ui.com/hc/en-us/articles/218506997-Required-Ports-Reference):
  cross-product port purposes and directions.
- **S5:** [Official UOS Server 5.1.15 release notes](https://community.ui.com/releases/r/uosserver/5.1.15):
  external 8443 removal, loopback-only 11084, and device access to 28082.
- **S6:** [Official UOS Server 4.3.6 release notes](https://community.ui.com/releases/UniFi-OS-Server-4-3-6/6203a43a-d19b-43ee-9cf9-835522f19eae):
  historical port list, including 5005 and 11443; not a current listener audit.
- **S7:** [lemker discovery issue 32](https://github.com/lemker/unifi-os-server/issues/32)
  and [issue 35](https://github.com/lemker/unifi-os-server/issues/35): community
  UOS host listener output and discovery-helper forwarding reports.
- **S8:** [Ozark-Connect discovery documentation at 4237d011](https://github.com/Ozark-Connect/unifi-os-server/blob/4237d0111b05c72f5fe21a6eefce8fd0d1166991/README.md#discovery),
  its [5.1.42 README](https://github.com/Ozark-Connect/unifi-os-server/blob/5.1.42/README.md),
  [host-helper integration PR 5](https://github.com/Ozark-Connect/unifi-os-server/pull/5),
  and [mcurcio UOS investigation at 64c700ce](https://github.com/mcurcio/pulumi-unifi/blob/64c700ce5f2ab1e81ab2493c49cdcae7f2a8c911/docs/research/private-api-model-source.md):
  community host-helper integration and payload configuration findings, with
  version limits explained in the discovery section.
- **S9:** [pasta manual](https://man.archlinux.org/man/pasta.1.en)
  and [Podman 4.9.3 networking reference](https://docs.podman.io/en/v4.9.3/markdown/podman-run.1.html#network-mode-net):
  networking option semantics. Availability was checked against the bundled
  binary's help; actual native arguments were not traced.
- **S10:** [Docker Compose networking](https://docs.docker.com/compose/how-tos/networking/),
  [daemon host-gateway address](https://docs.docker.com/reference/cli/dockerd/#configure-host-gateway-ip),
  and [port publishing](https://docs.docker.com/engine/network/port-publishing/):
  bridge addressing and published-port scope.
- **S11:** [Docker host network driver](https://docs.docker.com/engine/network/drivers/host/):
  shared namespace and ignored published-port mappings.
- **S12:** [UOS discovery firewall discussion](https://forums.lawrencesystems.com/t/self-hosted-unifi-os-help-with-ufw-firewall-config-seeing-lots-of-blocked-traffic-from-source-port-10001-from-aps-and-web-gui-to-random-ports-on-unifi-os-server/27055):
  community AP source-10001 to ephemeral-destination observations.
- **S13:** [UniFi SD-WAN](https://help.ui.com/hc/en-us/articles/16750417515159-UniFi-Gateway-Setting-Up-SD-WAN-with-UniFi-Site-Manager-and-Fabrics):
  supported gateway ownership of tunnels.
- **S14:** [UniFi Fabrics](https://help.ui.com/hc/en-us/articles/30979808349463-Getting-Started-with-UniFi-Fabrics)
  and [AD/LDAP integration](https://help.ui.com/hc/en-us/articles/26181128828055-Integrating-Active-Directory-AD-and-LDAP-with-UniFi-Fabrics):
  Identity integration context and directory ports.
- **S15:** [Community mobile direct-connect investigation at 87d8111](https://github.com/Ozark-Connect/uos-server-mobile-direct/blob/87d811142ed05a61b3a43051afdf77482b72b740/README.md):
  iOS DNS/HTTPS packet-trace findings and relay fallback. Android parity is an
  expectation in that source, not a reported Android capture.

SHA-256 fingerprints of the inspected inputs:

```text
portmap.json       9e2221c31a75505bf8751e1947634b6ea6ca9e63957cd891420385e00b48fb20
discovery          409635f00f82645c54a1fdcfc237e4f6ba2b782e127dbe80a60ccf81b239242d
uosserver-service  aa78890df315425ccb092b982a805bb25865d4b012f476d161ef27a7f58cf4e1
```
