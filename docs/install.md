# Install a device

Installing a device turns an x86_64 machine or an
[Incus](https://linuxcontainers.org/incus/docs/main/installing/) VM into a
GnosisVPN exit node.

Do not boot the installer ISO on a machine with data you need. The installer
wipes its target disk without asking. To change a managed device to an unmanaged
one later, or the reverse, install the device again.

Steps marked Managed only, Unmanaged only, Hardware only, or VM only apply to
that choice alone. See [incus.md](incus.md) for VM-specific details.

## Choose your setup

Two independent choices describe a device. Every combination runs the same
image, provisioning, and health checks.

Management sets how you reach the device after installation. The installer fixes
this choice at build time.

| Property             | Managed                                                     | Unmanaged                                                        |
| -------------------- | ----------------------------------------------------------- | ---------------------------------------------------------------- |
| Use case             | Prepare on a bench, ship to a site, administer remotely     | Install and administer on site                                   |
| Remote access        | Reverse SSH tunnel to your support bastion, plus LAN SSH    | LAN SSH only                                                     |
| Bastion required     | Yes ([bastion.md](bastion.md))                              | No                                                               |
| Installer contents   | Your SSH public key and a per-device enrollment private key | Your SSH public key, or no key                                   |
| Installer ISO source | Local build per device (`just iso`), never published        | Published ISO, or local build (`just iso` or `just iso-console`) |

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

## Before you start

Every exit node needs these external inputs:

1. A Blokli URL for the network the node joins. Provisioning requires
   `--blokli-url` because no URL is baked into the image. The default endpoint
   is `https://blokli.piz-palu.gnosisvpn.io`.
2. A funded Safe and node module. Create them on a separate operator workstation
   with [hopli](https://github.com/hoprnet/hopli/releases) (pinned
   `HOPLI_VERSION` in [`image/versions.env`](../image/versions.env), release
   assets signed by [`keys/hoprnet-release.asc`](../keys/hoprnet-release.asc))
   or at [HOPR Hub](https://hub.hoprnet.org/). Never place an owner private key
   on the device.
3. An entry in the HOPR service registry and the GnosisVPN client destination
   list. Email the node address to `support@gnosisvpn.com` (listed on
   [vpn.gnosis.eth.limo](https://vpn.gnosis.eth.limo/), which also links the
   [Gnosis Discord](https://discord.gg/gnosis)).

Setup-specific prerequisites:

- Managed only: a support bastion reachable from the device site and your
  workstation ([bastion.md](bastion.md)).
- Managed only, or local ISO builds: a Linux build workstation with
  [Nix](https://nixos.org/download/) and
  [Docker](https://docs.docker.com/get-docker/) (or root with
  [Podman](https://podman.io/docs/installation)), plus your
  [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) update
  key pair ([deployment inputs](build.md#deployment-inputs)).
- Unmanaged only: a workstation on the device LAN with OpenSSH (`ssh`,
  `ssh-keygen`, `ssh-copy-id`). The device accepts LAN SSH only from private
  (RFC1918) addresses ([local access](local-access.md)).
- Key-configured builds: an SSH key pair whose public half logs in as `gvpn`
  ([the key in the installer](local-access.md#the-key-in-the-installer)).
- Hardware only: a machine meeting the
  [hardware requirements](#hardware-requirements), a USB stick, a wired DHCP
  LAN, and a keyboard and monitor for a console-configured ISO.
- VM only: a Linux host meeting the [VM prerequisites](incus.md#prerequisites).

## Prepare the device and bastion

### Firmware setup

Hardware only. An Incus VM needs no firmware setup.

Configure these UEFI settings before installation:

1. Set power restore after AC loss to power on (often called Always On).
2. If the firmware offers a performance mode, set it to Performance.
3. Enable TPM 2.0 (often called fTPM or PTT).
4. Turn Secure Boot off.
5. Boot from the USB stick once, then boot from the internal disk afterwards.

Boot menu and firmware setup keys differ by vendor (often `F7`, `F11`, `F12`,
`Esc`, or `Del`).

### Bastion setup

Managed only. Unmanaged devices skip this step.

On the bastion, prepare one device entry as detailed in
[onboarding one device](bastion.md#onboarding-one-device):

1. Pick a free loopback reverse port (`1024-65535`) for `GVPN_SUPPORT_PORT`.
2. Generate a per-device enrollment key pair and admit its public key restricted
   to `permitlisten="localhost:<SUPPORT_PORT>"`.
3. Admit the operator SSH keys that will connect to that port.
4. Export the bastion host key in `known_hosts` format for
   `GVPN_BASTION_KNOWN_HOSTS`.

## Get the installer

Choose one installer source. Managed devices always use a local build.

| Property           | Published ISO (unmanaged only)                                                                            | Local build (managed or unmanaged)                                                                                                                                |
| ------------------ | --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Tools needed       | `curl`, [jq](https://jqlang.org/download/), `openssl`, `sha256sum`, or [Nix](https://nixos.org/download/) | Linux host with [Nix](https://nixos.org/download/) and [Docker](https://docs.docker.com/get-docker/) (or root with [Podman](https://podman.io/docs/installation)) |
| Update signing key | Publisher key (GnosisVPN by default)                                                                      | Your own [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) key pair                                                                          |
| First access       | Console only (expired password `exit4gvpn`)                                                               | Your SSH key (`just iso`) or console (`just iso-console`, unmanaged only)                                                                                         |
| Install disk       | Auto-detected single internal disk                                                                        | Auto-detected, or pinned with `GVPN_INSTALL_DISK`                                                                                                                 |

A device accepts updates signed only by the key baked into its installer. Use
the published ISO to follow GnosisVPN releases on an unmanaged device. Build
locally for a managed device, when you publish your own images, or when you must
pin `GVPN_INSTALL_DISK`.

### Pull the published ISO

Unmanaged only.

GnosisVPN publishes signed installer ISOs in
`europe-west3-docker.pkg.dev/gnosisvpn-production/iso-images/gnosis-vpn-exit-os`.
Use the `stable` tag for production devices, or `canary` for early updates. A
device installed from `stable` tracks the `stable` OS update channel. A device
installed from `canary` tracks `canary`. See
[publish the installer ISO](publish-image.md#publish-the-installer-iso) for
artifact and version details.

On your workstation, save the GnosisVPN image-update public key:

```sh
cat > gnosisvpn-cosign.pub <<'EOF'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEmD2CqOQvacCaaSxQZskffjsZgQ3P
QoheEHjrWfYVi+BdGYobwq1jbKshqGkLzLskmMk9FJyvI71Xoprskp2P1g==
-----END PUBLIC KEY-----
EOF
```

Option A: pull the ISO with this repository and
[Nix](https://nixos.org/download/) (uses
[oras](https://oras.land/docs/installation) from the devshell):

```sh
export GVPN_ISO_REPO='europe-west3-docker.pkg.dev/gnosisvpn-production/iso-images/gnosis-vpn-exit-os'
export GVPN_COSIGN_PUB="$PWD/gnosisvpn-cosign.pub"
nix develop -c just pull-iso stable
```

Replace `stable` with `canary` or `<VERSION>-<CHANNEL>` if needed.
`just pull-iso` makes sure that the signature, checksums, target, and channel
match, then prints the path under `output/published-iso/install.iso`.

Option B: pull the ISO without Nix using `curl`,
[jq](https://jqlang.org/download/), `openssl`, and `sha256sum`:

```sh
REPO='europe-west3-docker.pkg.dev/gnosisvpn-production/iso-images/gnosis-vpn-exit-os'
TAG='stable'
H="https://${REPO%%/*}"
N="${REPO#*/}"

curl -fsS -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
  "${H}/v2/${N}/manifests/${TAG}" > manifest.json

for f in install.iso install.iso.sha256 install.iso.sha256.sigstore.json \
         install.iso.version install.iso.target; do
  digest="$(jq -er --arg f "${f}" \
    '.layers[] | select(.annotations["org.opencontainers.image.title"] == $f) | .digest' manifest.json)"
  curl -fsSL -o "${f}" "${H}/v2/${N}/blobs/${digest}"
done

jq -r .messageSignature.signature install.iso.sha256.sigstore.json | base64 -d > install.iso.sha256.sig
openssl dgst -sha256 -verify gnosisvpn-cosign.pub -signature install.iso.sha256.sig install.iso.sha256
awk '{ print $2 }' install.iso.sha256 | sort | paste -sd' '
sha256sum -c --strict install.iso.sha256
cat install.iso.version install.iso.target
```

Make sure that:

1. `openssl` prints `Verified OK`.
2. `awk` prints exactly `install.iso install.iso.target install.iso.version`.
3. `sha256sum` reports `OK` for all three files.
4. `install.iso.target` shows `disk=auto`, `enrollment=none`, `access=console`,
   and the `channel=` matching `TAG`.

If any check fails, stop and do not use the ISO.

### Build it locally

Run these commands on a Linux build workstation. Every `just iso` or
`just iso-console` overwrites `output/iso/bootiso/install.iso`.

Run the unit tests and export the base build inputs:

```sh
nix develop -c just test
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_OPERATOR_SSH_KEY='<SSH_PUB_KEY_PATH>'
```

Managed only: build one ISO per device right before installing. Do not publish
or share a managed ISO or its USB stick. Both contain the enrollment private
key. Export all four bastion variables together. If any variable is missing, the
build fails. For port `22`, `GVPN_BASTION` can be
`<BASTION_USER>@<BASTION_HOST>`:

```sh
export GVPN_BASTION='ssh://<BASTION_USER>@<BASTION_HOST>:<BASTION_PORT>'
export GVPN_SUPPORT_PORT='<SUPPORT_PORT>'
export GVPN_ENROLL_KEY='<ENROLL_KEY_PATH>'
export GVPN_BASTION_KNOWN_HOSTS='<BASTION_KNOWN_HOSTS_PATH>'
```

Unmanaged only: leave those four bastion variables unset.

Build a key-configured ISO. It tracks `canary` by default. Pass `channel=stable`
to track `stable`:

```sh
nix develop -c just iso
```

Unmanaged only: to build a console-configured ISO with no SSH key instead:

```sh
nix develop -c just iso-console
```

If the target machine has more than one internal disk, pin its kernel name (for
example `nvme0n1`, `sda`, or `vda`):

```sh
GVPN_INSTALL_DISK='<DISK_NAME>' nix develop -c just iso
```

## Put the installer on the device

Hardware only: write the ISO to a whole USB disk (not a partition). Do not pick
your host disk. `just usb` destroys all data on `<USB_DEVICE>` after
confirmation.

For a locally built ISO:

```sh
nix develop -c just usb <USB_DEVICE>
```

For a pulled published ISO:

```sh
nix develop -c just usb <USB_DEVICE> output/published-iso/install.iso
```

VM only: on the Incus host, install the ISO into a new VM
([create the VM](incus.md#create-the-vm)). For example, for an ISO you already
built or pulled:

```sh
nix develop -c just incus-install <ISO_PATH>
```

## Install and log in

Hardware only:

1. Connect the wired Ethernet port to a DHCP LAN.
2. Boot from the USB stick through the UEFI boot menu. If the stick does not
   appear, plug it directly into a rear port without a hub.
3. Wait for the unattended installer to finish and power the device off.
4. Remove the USB stick and power the device on.

VM only:

1. Wait for the unattended installer on the console to finish and power the VM
   off.
2. On the Incus host, detach the installer and boot the installed disk:

```sh
nix develop -c just incus-run
```

If the installer stops because it found zero or multiple internal disks, build
an ISO locally with `GVPN_INSTALL_DISK` pinned
([build it locally](#build-it-locally)).

Log in to the device:

- Managed: at first boot, the device opens the enrollment tunnel. On your
  workstation, connect through the bastion
  ([reaching a device](bastion.md#reaching-a-device)):

```sh
ssh -J <BASTION_USER>@<BASTION_HOST>:<BASTION_PORT> -p <SUPPORT_PORT> gvpn@127.0.0.1
```

You can also connect over the device LAN
([first login](local-access.md#first-login)).

- Unmanaged, console-configured ISO: follow
  [first access on the console](local-access.md#first-access-on-the-console) to
  install your SSH key, disable SSH passwords, and lock the `gvpn` password.
- Unmanaged, key-configured ISO: follow
  [first login](local-access.md#first-login) over LAN SSH (or `just incus-ssh`
  for a VM).

On the device, inspect its status before provisioning:

```sh
sudo gvpn-exit-status
```

Expect `state: unprovisioned`, firewall and netdata `ok`, Blokli, hoprd, and
WireGuard `skipped (unprovisioned)`, and `summary: 0 FAIL`.

## Provision the node

1. On the device, create the sealed node identity and support key:

```sh
sudo gvpn-exit-provision identity
```

Record the printed node address (`<NODE_ADDRESS>`) and peer id.

2. Managed only: record the printed support public key. On the bastion, admit it
   with the same `permitlisten` restriction and port as the enrollment key
   ([onboarding one device](bastion.md#onboarding-one-device)). On an unmanaged
   device, ignore the printed support public key.

3. Create and fund the Safe and node module by following the next subsection.

### Create and fund the Safe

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

### Finalize and reboot

1. Managed only: on the device, make sure that the clock is NTP-synchronized.
   `finalize` fails without NTP sync because it opens a support window:

```sh
timedatectl
```

2. On the device, finalize provisioning:

```sh
sudo gvpn-exit-provision finalize \
  --safe-address <SAFE_ADDRESS> \
  --module-address <MODULE_ADDRESS> \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io \
  --location "<LOCATION>"
```

Optional flags for `finalize`:

- `--peer-rate-kbit <N>`, `--aggregate-kbit <N>`, `--peer-max-octet <N>`:
  override shaping rates (positive integers without leading zeros).
- `--fleet-url <URL>`: heartbeat endpoint (not implemented yet).
- Managed only: `--support-days <N>` sets the support window length (`1-90`,
  default `90`). Do not pass `--support-days` on an unmanaged device.
- Managed only: `--support-port <N>` and `--bastion <USER@HOST>` override the
  installer bastion values.

`finalize` runs once per device. On a managed device, it deletes the enrollment
key, and your active SSH session stays open until reboot.

3. After `finalize` succeeds, reboot the device:

```sh
sudo systemctl reboot
```

4. After the reboot, reconnect to the device (through the bastion on a managed
   device, where the sealed support key now carries the tunnel, or over LAN SSH)
   and store the printed provisioning record. A fleet inventory is not
   implemented yet ([roadmap](roadmap.md#fleet-and-onboarding)).

5. Managed only: revoke the enrollment key on the bastion.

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

## Site operation

### Support window

Managed only. Manage the support window on the device:

Show the remaining window:

```sh
sudo gvpn-exit-support status
```

Extend the window (requires NTP sync, `1-90` days):

```sh
sudo gvpn-exit-support extend <DAYS>
```

Close the tunnel early (LAN SSH keeps working):

```sh
sudo gvpn-exit-support close
```

### Ship a managed device

Managed hardware only. Before shipping:

1. Make sure that the device passes the [acceptance gate](#acceptance-gate).
2. Make sure that the support window covers shipping and early site operation
   (`sudo gvpn-exit-support status`). If the window expires, you need LAN access
   or a [recovery stick](recovery.md).
3. Make sure that the support key and operator keys are admitted on the bastion.

The person on site connects power and wired Ethernet to a DHCP LAN. They need no
login. To grant someone on site LAN SSH access, add their public key
([adding and replacing keys](local-access.md#adding-and-replacing-keys)).

### Keep the public address current

The first provisioned boot discovers and announces the public IPv4 address once
([reachability](architecture.md#reachability)). If a device moves to a new site
or its public IP changes, refresh the address on the device:

```sh
sudo gvpn-exit-hoprd-address refresh
```

Announcement does not open inbound port `9091`. Run `sudo gvpn-exit-status`
afterward. If the site location changed, update the recorded location on the
device:

```sh
sudo gvpn-exit-provision location "<LOCATION>"
```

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
