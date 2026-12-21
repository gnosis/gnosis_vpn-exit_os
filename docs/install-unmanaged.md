# Install an unmanaged device

An unmanaged device is installed and administered from its LAN over SSH only. It
has no support bastion, no reverse tunnel, and no enrollment secret. If you
administer devices remotely through a bastion, follow
[Install a managed device](install-managed.md) instead.

This guide covers hardware and
[Incus](https://linuxcontainers.org/incus/docs/main/installing/) VMs. Steps
marked Hardware only or VM only apply to that target alone. See
[incus.md](incus.md) for VM-specific details.

Do not boot the installer ISO on a machine with data you need. The installer
wipes its target disk without asking. To change an unmanaged device to a managed
one later, install it again.

## Before you start

- A laptop or workstation on the device's LAN with OpenSSH (`ssh`, `ssh-keygen`,
  `ssh-copy-id`). The device accepts SSH only from private (RFC1918) LAN
  addresses ([local access](local-access.md)).
- An SSH key pair on that workstation. If you build a key-configured ISO
  locally, create the pair before step 2.
- A Blokli URL, a Safe owner wallet with xDai and wxHOPR on Gnosis Chain, and
  [hopli](https://github.com/hoprnet/hopli/releases) (or
  [HOPR Hub](https://hub.hoprnet.org/)) on a separate operator workstation
  ([what you need](install.md#what-you-need-from-the-hopr--gnosisvpn-side)).
- Hardware only: a machine meeting the
  [hardware requirements](install.md#hardware-requirements), a USB stick, and a
  keyboard and monitor for a console-configured ISO.
- VM only: a Linux host meeting the [VM prerequisites](incus.md#prerequisites).

## 1. Prepare the device

Hardware only: configure UEFI as listed in
[firmware setup](install.md#firmware-setup). VM only: skip this step.

## 2. Get the installer

Choose one installer source:

| Property           | Published ISO                                                                                             | Local build                                                                                                                                                       |
| ------------------ | --------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Tools needed       | `curl`, [jq](https://jqlang.org/download/), `openssl`, `sha256sum`, or [Nix](https://nixos.org/download/) | Linux host with [Nix](https://nixos.org/download/) and [Docker](https://docs.docker.com/get-docker/) (or root with [Podman](https://podman.io/docs/installation)) |
| Update signing key | Publisher's key (GnosisVPN by default)                                                                    | Your own [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) key pair                                                                          |
| First access       | Console only (expired password `exit4gvpn`)                                                               | Your SSH key (`just iso`) or console (`just iso-console`)                                                                                                         |
| Install disk       | Auto-detected single internal disk                                                                        | Auto-detected, or pinned with `GVPN_INSTALL_DISK`                                                                                                                 |

A device accepts updates signed only by the key baked into its installer. Use
the published ISO to follow GnosisVPN releases. Build locally only if you
publish your own images or must pin `GVPN_INSTALL_DISK`.

### Pull the published ISO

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

Run this on a Linux build workstation with [Nix](https://nixos.org/download/)
and [Docker](https://docs.docker.com/get-docker/) (or root with
[Podman](https://podman.io/docs/installation)). You need your own
[cosign](https://docs.sigstore.dev/cosign/system_config/installation/) update
key pair ([deployment inputs](build.md#deployment-inputs)). Leave the four
`GVPN_BASTION*` / `GVPN_SUPPORT_PORT` / `GVPN_ENROLL_KEY` variables unset.

Export the build inputs and run the unit tests:

```sh
nix develop -c just test
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_OPERATOR_SSH_KEY='<SSH_PUB_KEY_PATH>'
```

Build a key-configured ISO (tracks `canary`, pass `channel=stable` for
`stable`):

```sh
nix develop -c just iso
```

To build a console-configured ISO with no SSH key instead:

```sh
nix develop -c just iso-console
```

If the target machine has more than one internal disk, pin its kernel name (for
example `nvme0n1`, `sda`, or `vda`):

```sh
GVPN_INSTALL_DISK='<DISK_NAME>' nix develop -c just iso
```

Every `just iso` or `just iso-console` overwrites
`output/iso/bootiso/install.iso`.

## 3. Put the installer on the device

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

VM only: run one of these on the Incus host
([create the VM](incus.md#create-the-vm)).

Pull and install the published ISO in one step (with `GVPN_ISO_REPO` and
`GVPN_COSIGN_PUB` exported):

```sh
nix develop -c just incus-install-published stable
```

Install an ISO you already built or pulled:

```sh
nix develop -c just incus-install <ISO_PATH>
```

Build a local key-configured ISO and install it:

```sh
nix develop -c just incus-install
```

## 4. Install

Hardware only:

1. Connect the wired Ethernet port to a DHCP LAN.
2. Boot from the USB stick through the UEFI boot menu. If the stick does not
   appear, plug it directly into a rear port without a hub.
3. Wait for the unattended installer to finish and power the device off.
4. Remove the USB stick and power the device on.

VM only:

1. Wait for the unattended installer on the console to finish and power the VM
   off.
2. Detach the installer and boot the installed disk:

```sh
nix develop -c just incus-run
```

If the installer stops because it found zero or multiple internal disks, build
an ISO locally with `GVPN_INSTALL_DISK` pinned
([build it locally](#build-it-locally)).

## 5. First login

Follow the subsection that matches your installer. In the commands below,
workstation means the machine on the device's LAN (or the Incus host for a VM).

### With a console-configured installer

You temporarily allow SSH passwords to copy your key, then turn passwords off
and lock the `gvpn` password. Do not leave password login enabled. While
password login is on, anyone on the LAN with the `gvpn` password has root
access. Choose a strong password and finish all seven steps in one sitting.

1. On the device console (keyboard and monitor on hardware, or
   `nix develop -c just incus-console` in a VM, then press Enter), log in as
   `gvpn` with password `exit4gvpn`. Change the expired password when prompted.

2. On the device console, read the LAN IP (`<DEVICE_IP>`, before the `/`) and
   the SSH host key fingerprint:

```sh
ip -4 -br addr show lan0
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

3. On the device console, temporarily enable SSH password authentication:

```sh
echo 'PasswordAuthentication yes' | sudo tee /etc/ssh/sshd_config.d/30-gvpn-first-access.conf
sudo systemctl reload sshd
sudo sshd -T | grep -i '^passwordauthentication'
```

Make sure that the last command prints `passwordauthentication yes`.

4. On your workstation, create an SSH key pair if you do not have one:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/gvpn-exit -C "<USER_COMMENT>"
```

5. On your workstation, log in once with the password and compare the host key
   fingerprint against step 2:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP>
```

Answer `yes` only if the fingerprint matches, then type `exit`.

6. On your workstation, copy your public key to the device:

```sh
ssh-copy-id -i ~/.ssh/gvpn-exit.pub gvpn@<DEVICE_IP>
```

If `ssh-copy-id` is not installed, run this instead:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP> \
  'install -d -m 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys' \
  < ~/.ssh/gvpn-exit.pub
```

Log in with the key and keep that session open:

```sh
ssh -i ~/.ssh/gvpn-exit -o PasswordAuthentication=no gvpn@<DEVICE_IP>
```

If SSH asks for the device password, stop and make sure that
`~/.ssh/authorized_keys` is owned by `gvpn` with mode `0600`.

7. On the device, inside the key session, disable SSH passwords and lock the
   `gvpn` password:

```sh
sudo rm /etc/ssh/sshd_config.d/30-gvpn-first-access.conf
sudo systemctl reload sshd
sudo sshd -T | grep -i '^passwordauthentication'
sudo passwd -l gvpn
```

Make sure that `sshd -T` prints `passwordauthentication no`. Locking the
password also closes console login.

On your workstation, in a second terminal, make sure that password login fails
with `Permission denied (publickey)`:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP>
```

### With a key-configured installer

Find `<DEVICE_IP>` in your router's DHCP lease table under `gvpn-exit`. For an
Incus VM, run `nix develop -c just incus-ssh` instead, or read the IP with
`incus list gvpn-exit`. If you must scan a LAN subnet, install
[nmap](https://nmap.org/download.html) and run:

```sh
nmap -p 22 --open <LAN_CIDR>
```

On your workstation, log in on a trusted LAN right after installation:

```sh
ssh -i <SSH_PRIV_KEY_PATH> gvpn@<DEVICE_IP>
```

Record the host key fingerprint for future logins
([first login](local-access.md#first-login)).

### Check before provisioning

On the device:

```sh
sudo gvpn-exit-status
```

Expect `state: unprovisioned`, firewall and netdata `ok`, Blokli, hoprd, and
WireGuard `skipped (unprovisioned)`, and `summary: 0 FAIL`.

## 6. Provision the node

1. On the device, create the sealed node identity:

```sh
sudo gvpn-exit-provision identity
```

Record the printed node address (`<NODE_ADDRESS>`) and peer id. On an unmanaged
device, ignore the printed support public key.

2. In your secure operator environment, create and fund the Safe and node module
   by following [create and fund the Safe](install.md#create-and-fund-the-safe).

3. On the device, finalize provisioning with the Safe and module addresses from
   step 2:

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

Do not pass `--support-days` on an unmanaged device. `finalize` runs once per
device.

4. After `finalize` succeeds, reboot the device:

```sh
sudo systemctl reboot
```

After the reboot, log in over LAN SSH and save the printed provisioning record.

## 7. Check the device

Run `sudo gvpn-exit-status` on the device and follow
[check the device](install.md#check-the-device). Then make sure that the device
passes the [acceptance gate](install.md#acceptance-gate).

## 8. Register the exit

Once `sudo gvpn-exit-status` reports hoprd health `ok`, follow
[register the exit](install.md#register-the-exit).

## 9. Keep the public address current

The first provisioned boot discovers and announces the public IPv4 address once
([reachability](architecture.md#reachability)). If the device moves or its
public IP changes, refresh it on the device:

```sh
sudo gvpn-exit-hoprd-address refresh
```

Announcement does not open inbound port `9091`. See
[local access](local-access.md) to manage SSH keys, and
[recovery stick](recovery.md) if you lose access.
