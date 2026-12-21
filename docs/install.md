# Install a device

Installing a device turns an x86_64 machine or an
[Incus](https://linuxcontainers.org/incus/docs/main/installing/) VM into a
GnosisVPN exit node. Pick the guide that fits your setup:

- [Install a managed device](install-managed.md)
- [Install an unmanaged device](install-unmanaged.md)

## Choose your setup

Two independent choices describe a device. Every combination runs the same
image, provisioning, and health checks.

Management sets how you reach the device after installation. The installer fixes
this choice at build time. To change management mode later, install the device
again.

| Property             | Managed                                                     | Unmanaged                                                        |
| -------------------- | ----------------------------------------------------------- | ---------------------------------------------------------------- |
| Use case             | Prepare on a bench, ship to a site, administer remotely     | Install and administer on site                                   |
| Remote access        | Reverse SSH tunnel to your support bastion, plus LAN SSH    | LAN SSH only                                                     |
| Bastion required     | Yes ([bastion.md](bastion.md))                              | No                                                               |
| Installer contents   | Your SSH public key and a per-device enrollment private key | Your SSH public key, or no key                                   |
| Installer ISO source | Local build per device (`just iso`), never published        | Published ISO, or local build (`just iso` or `just iso-console`) |
| Guide                | [install-managed.md](install-managed.md)                    | [install-unmanaged.md](install-unmanaged.md)                     |

Target sets where the installer runs. The same ISO works on both targets.

| Property         | Hardware                                                                  | Incus VM                                                             |
| ---------------- | ------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Machine          | x86_64 machine that meets [hardware requirements](#hardware-requirements) | Linux host with KVM: at least 8 vCPUs, 16 GiB RAM, and a 64 GiB disk |
| Firmware and TPM | UEFI configured manually, firmware or discrete TPM 2.0                    | UEFI and vTPM provided by Incus ([incus.md](incus.md))               |
| Installer media  | USB stick (`just usb`)                                                    | Attached ISO disk (`just incus-install`)                             |
| Console          | Keyboard and monitor (`tty1`)                                             | Serial console (`just incus-console`)                                |

First access sets how you log in right after installation:

- Key-configured (`just iso`): your SSH public key (`GVPN_OPERATOR_SSH_KEY`)
  logs in as `gvpn`, and the `gvpn` password is locked. A managed installer is
  always key-configured.
- Console-configured (`just iso-console` and the published ISO): no SSH key is
  installed. The `gvpn` account has the expired temporary password `exit4gvpn`
  for console login
  ([first access on the console](local-access.md#first-access-on-the-console)).

## Hardware requirements

A physical machine or VM needs:

- An x86_64 CPU with at least 8 cores and at least 16 GiB RAM.
- UEFI boot with Secure Boot off.
- A TPM 2.0 (firmware or discrete) to seal node credentials.
- Exactly one internal disk (64 GiB default for an Incus VM). If a machine has
  more than one internal disk, build the ISO locally and pin the disk with
  `GVPN_INSTALL_DISK`.
- Exactly one wired Ethernet NIC, ideally 1 Gbit/s or faster, on an IPv4 DHCP
  LAN. Wi-Fi is not supported.

See [supported environment](architecture.md#supported-environment) for uplink
speed, outbound ports, and conflicting LAN ranges.

## Firmware setup

Physical hardware requires these UEFI settings before installation. An Incus VM
needs no firmware setup.

1. Set power restore after AC loss to power on (often called Always On).
2. If the firmware offers a performance mode, set it to Performance.
3. Enable TPM 2.0 (often called fTPM or PTT).
4. Turn Secure Boot off.
5. Boot from the USB stick once, then boot from the internal disk afterwards.

Boot menu and firmware setup keys differ by vendor (often `F7`, `F11`, `F12`,
`Esc`, or `Del`).

## What you need from the HOPR / GnosisVPN side

Every exit node needs three external inputs:

1. A Blokli URL for the network the node joins. Provisioning requires
   `--blokli-url` because no URL is baked into the image. The default endpoint
   is `https://blokli.piz-palu.gnosisvpn.io`.
2. A funded Safe and node module. Create them from a separate operator machine
   with [hopli](https://github.com/hoprnet/hopli/releases) (pinned
   `HOPLI_VERSION` in [`image/versions.env`](../image/versions.env), release
   assets signed by [`keys/hoprnet-release.asc`](../keys/hoprnet-release.asc))
   or at [HOPR Hub](https://hub.hoprnet.org/). Never put an owner private key on
   the device.
3. An entry in the HOPR service registry and the GnosisVPN client destination
   list. Send the node address to `support@gnosisvpn.com` (listed on
   [vpn.gnosis.eth.limo](https://vpn.gnosis.eth.limo/), which also links the
   [Gnosis Discord](https://discord.gg/gnosis)).

## Create and fund the Safe

Run this step in a secure operator environment separate from the device. Install
the pinned release of [hopli](https://github.com/hoprnet/hopli/releases)
(`HOPLI_VERSION` in [`image/versions.env`](../image/versions.env)) on a Linux
machine (`x86_64` or `aarch64`), or use [HOPR Hub](https://hub.hoprnet.org/).

The wallet behind `PRIVATE_KEY` becomes the Safe owner and pays for deployment
and funding. Include enough wxHOPR for channels, PIX deposits, key binding, and
the exit registration fee (1000 wxHOPR in November 2026).

On the operator workstation (paste the Safe owner private key after `read`, then
press Enter):

```sh
read -rs PRIVATE_KEY && export PRIVATE_KEY
```

Then create and fund the Safe and node module:

```sh
hopli safe-module create \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --node-address <NODE_ADDRESS> \
  --allowance 1000000 \
  --hopr-amount <WXHOPR_AMOUNT> \
  --native-amount <XDAI_AMOUNT>
```

Placeholders:

- `<NODE_ADDRESS>`: node address printed by `gvpn-exit-provision identity`.
- `<WXHOPR_AMOUNT>`: wxHOPR moved from the owner wallet into the Safe.
- `<XDAI_AMOUNT>`: xDai sent to the node address to pay for node transactions.

Any Gnosis Chain RPC URL works for `--provider-url`. `--allowance 1000000`
allows the HOPR channels contract to spend up to 1,000,000 wxHOPR from the Safe.
Record the printed `safe 0x...` and `node_module 0x...` addresses for
`gvpn-exit-provision finalize`.

## Check the device

On the device, run the diagnostic command:

```sh
sudo gvpn-exit-status
```

Expect exit code `0` and these results:

- `state: provisioned at ...` with the provisioning record.
- Blokli `configured` and `used` show the same URL and `reachable: ok`.
- Every systemd unit shows `ok`.
- FORWARD and INPUT isolation, client tunnel ping, and IPv6 policies show `ok`.
- Blocklist holds at least 1000 entries.
- hoprd health shows `ok` once the Safe is funded. An unfunded node keeps its
  API closed (`WARN`).
- `wggvpn: ok (listening on 51820)` and shaping `ok` on `wggvpn` and `ifb-gvpn`.
- Capacity shows `ok` with the measured uplink, contract floor, peer slots, and
  aggregate rate. A `WARN` means the speed probe failed, hit a rate limit, never
  ran, or measured a link below the contract floor of five 10 Mbit/s clients.
  Read `journalctl -u gvpn-exit-capacity.service` for the cause.
- Announced address matches the observed public IP, or is empty if discovery
  failed.
- CPU governor shows `performance` and energy preference shows `performance`. A
  VM often has no cpufreq policy and reports `n/a`.

If a check reports `FAIL` or `WARN`, run the relevant probe on the device:

```sh
systemctl status hoprd gnosisvpn-server
journalctl -u hoprd -f
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:3001/healthyz
sudo wg show wggvpn
sudo iptables -S FORWARD
journalctl -b -u greenboot-healthcheck
journalctl -u gvpn-exit-hoprd-address.service
sudo systemctl start gvpn-exit-netprobe.service
cat /var/lib/gvpn-exit/state/reachability.json
```

To inspect netdata, forward port `19999` from your workstation and open
`http://127.0.0.1:19999`:

```sh
ssh -L 19999:127.0.0.1:19999 gvpn@<DEVICE_IP>
```

## Register the exit

GnosisVPN clients discover exits in the HOPR service registry under `gvpn:exit`.
Wait until `sudo gvpn-exit-status` reports hoprd health `ok`, because hoprd
binds the node to its Safe on its first provisioned start. If you register
earlier, [hopli](https://github.com/hoprnet/hopli/releases) fails with
`node ... is not bound to a safe in the node-safe registry`.

Registration burns the service fee in wxHOPR from the Safe (1000 wxHOPR in
November 2026). An update burns 100 wxHOPR.

On the operator workstation, create the exit metadata file:

```sh
cat > gvpn-exit.json <<'EOF'
{"version":1,"gnosis_vpn_server":"172.30.0.1:8000","wireguard_server":"172.30.0.1:51820","meta":{"name":"<EXIT_NAME>","location":"<EXIT_CITY>","flag":"<COUNTRY_CODE>"}}
EOF
```

Keep `version`, `gnosis_vpn_server`, and `wireguard_server` unchanged. Replace
`<EXIT_NAME>` (for example `GVPN-DE-1`), `<EXIT_CITY>` (for example `Berlin`),
and `<COUNTRY_CODE>` (two-letter ISO code, for example `DE`).

Export the Safe owner private key if it is not already set:

```sh
read -rs PRIVATE_KEY && export PRIVATE_KEY
```

Register the exit and read the entry back:

```sh
NODE_ADDRESS="<NODE_ADDRESS>"
hopli service register \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address "${NODE_ADDRESS}" \
  --metadata-file gvpn-exit.json
hopli service get \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address "${NODE_ADDRESS}"
```

`hopli service get` must print `Service entry` with the metadata in hex. To
update labels later, run `hopli service update` with the same flags. Before you
retire a device, run `hopli service deregister` (free).

Also email `<NODE_ADDRESS>` to `support@gnosisvpn.com` so it is added to the
client destination list for clients that do not query the registry.

## Acceptance gate

A clean `gvpn-exit-status` does not prove that clients can use the exit. A
device is ready for production only when:

- It is provisioned and funded on the production network and endpoints.
- Its node address is registered in the service registry and on the GnosisVPN
  client destination list (`support@gnosisvpn.com`).
- A GnosisVPN client session succeeds through it from outside the staging
  network.

Tooling for this gate is [open work](roadmap.md#fleet-and-onboarding).

## After the installation

| Task                                         | Read                                                                  |
| -------------------------------------------- | --------------------------------------------------------------------- |
| Log in from the LAN, add or replace SSH keys | [Local access](local-access.md)                                       |
| Reach a managed device through the bastion   | [Bastion](bastion.md#reaching-a-device)                               |
| Get back into a device that lost its keys    | [Recovery stick](recovery.md)                                         |
| Update devices                               | [Publish and promote](publish-image.md)                               |
| Move a device to the production repository   | [Switch registry](switch-registry.md)                                 |
| Move a device between canary and stable      | [Switch channel](switch-registry.md#switch-between-canary-and-stable) |
| Move a device from hoprd v4 to v5            | [hoprd v4 to v5](hoprd-v5-migration.md)                               |
| Give a device a new identity and Safe        | [Switch identity](switch-identity.md)                                 |
| Rehearse an installation in QEMU             | [Build system](build.md#qemu-install-rehearsal)                       |
