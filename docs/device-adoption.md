# Adopt UniFi devices

Give your APs, switches, and other supported Network devices the controller's
inform address using one of the methods below. All four methods let a device
contact Network directly over TCP 8080, without a controller-initiated LAN
scan. They follow Ubiquiti's [Layer 3 adoption guide][adoption].

> [!IMPORTANT]
> The server image does not start a LAN discovery helper. You can enable the
> [optional discovery image](../README.md#optional-lan-discovery), or use a direct
> inform method below. Direct inform works independently of the helper,
> including when devices share the host's LAN.

## Use an address devices can reach

Finish the console setup at `https://<controller-ip>:11443`, then open Network.
Set `UOS_SYSTEM_IP` in the Compose `.env` file to the Docker host's address
reachable from the devices, as described in the [README](../README.md).

Devices need access to **TCP 8080** on that host. The supplied Compose file
publishes it as `8080:8080`. If devices are on another VLAN, allow the traffic
through the router and firewall. The other mappings serve STUN and optional
features; see the [port audit](port-audit.md#ports-published-by-this-compose-file).

> [!NOTE]
> The inform URL is `http://<controller-ip>:8080/inform`. The browser's HTTPS
> port 11443 and the container's private bridge address are not the device
> inform endpoint. `UOS_SYSTEM_IP` sets Network's `system_ip`; it does not
> directly change an inform URL already saved on a device.

## Set the inform URL over SSH

Use this for one device or when DNS and DHCP changes are inconvenient.
Use credentials valid for the device; an already adopted device may have
credentials assigned by its previous controller.

1. Connect to the device:

   ```bash
   ssh <device-user>@<device-ip>
   ```

2. In the device's shell, replace `<controller-ip>` with the reachable Docker
   host address and run:

   ```text
   set-inform http://<controller-ip>:8080/inform
   ```

3. Open Network, find the device, and select **Adopt**. If it remains pending,
   repeat `set-inform` after starting adoption.
4. Confirm that the device becomes **Connected** and remains reachable after
   provisioning. On APs, the `info` command also shows the current inform URL
   and connection status.

For a device moved from another controller, also check the migration note below.

## Resolve `unifi` through DNS

Configure the DNS server used by the devices so that their `unifi` lookup
resolves to the reachable controller host. Devices using that default inform
name can then contact `http://unifi:8080/inform` and appear for adoption.

Account for the DNS search domain supplied to the device: it may look up a
name such as `unifi.example.net`. Ensure the name it actually queries resolves
correctly. A record only in your laptop's hosts file or the container's
`extra_hosts` does not configure device DNS.

This helps devices using the default name. A device with an existing inform
URL containing another IP address may need `set-inform` instead.

## Supply the controller through DHCP option 43

Configure DHCP option 43 on the DHCP server serving the devices' management
network. Ubiquiti's [adoption guide][adoption] documents the IPv4 encoding as
`01 04` followed by the four controller address bytes in hexadecimal.

For example, controller `192.168.3.10` becomes:

```text
01 04 c0 a8 03 0a
```

If the DHCP server expects a raw hexadecimal string, enter `0104c0a8030a`.
Some servers provide a UniFi-specific controller-address field instead;
follow that server's format rather than entering the raw value twice.

The device must receive the updated DHCP option, so allow a lease renewal or
renew it during a suitable maintenance window. It still needs TCP 8080 access
to the supplied controller address. DNS or DHCP discovery of the controller
does not bypass an inter-VLAN firewall.

## Keep an existing inform address

An adopted device retains its controller's inform URL. If the hostname or IP
still reaches this controller on TCP 8080, the device can reconnect without a
LAN scan. Verify its connected status in Network after moving the controller.

When changing the controller address, update the device with `set-inform`, or
update DNS if its saved URL uses a hostname you control. Restoring a Network
backup restores controller-side records; it does not by itself rewrite an
old inform address stored on an AP.

> [!IMPORTANT]
> When migrating, check Network's **Inform Host / Override Inform Host**
> setting. If enabled, set it to the controller address devices can reach;
> do not leave it empty or pointing to the old host. In the reported migration
> for this image, `UOS_SYSTEM_IP` and `system_ip` were correct, but an AP
> returned to `http://unifi:8080/inform` while the override was enabled and empty.
> Correcting the override and repeating `set-inform` restored communication.

For the discovery helper, networking boundary, and evidence limits, see the
[networking audit](port-audit.md#discovery-10001-10003-and-11002).

[adoption]: https://help.ui.com/hc/en-us/articles/204909754-Remote-Adoption-Layer-3
