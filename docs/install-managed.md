# Install a managed device

A managed device is prepared on a bench and administered remotely through a
reverse SSH tunnel to your support bastion. The site needs no inbound router
port and no public IP. If you administer devices from their LAN only, follow
[Install an unmanaged device](install-unmanaged.md) instead.

This guide covers hardware and
[Incus](https://linuxcontainers.org/incus/docs/main/installing/) VMs. Steps
marked Hardware only or VM only apply to that target alone. See
[incus.md](incus.md) for VM-specific details.

Do not boot the installer ISO on a machine with data you need. The installer
wipes its target disk without asking. To change a managed device to an unmanaged
one later, install it again.

## Before you start

- A support bastion reachable from the device's site and from your workstation
  ([bastion.md](bastion.md)).
- A Linux build workstation with [Nix](https://nixos.org/download/) and
  [Docker](https://docs.docker.com/get-docker/) (or root with
  [Podman](https://podman.io/docs/installation)), plus your
  [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) update
  key pair ([deployment inputs](build.md#deployment-inputs)).
- An SSH key pair whose public half logs in as `gvpn`
  ([the key in the installer](local-access.md#the-key-in-the-installer)).
- A Blokli URL, a Safe owner wallet with xDai and wxHOPR on Gnosis Chain, and
  [hopli](https://github.com/hoprnet/hopli/releases) (or
  [HOPR Hub](https://hub.hoprnet.org/)) on a separate operator workstation
  ([what you need](install.md#what-you-need-from-the-hopr--gnosisvpn-side)).
- Hardware only: a machine meeting the
  [hardware requirements](install.md#hardware-requirements), a USB stick, and a
  DHCP LAN on the bench.
- VM only: a Linux host meeting the [VM prerequisites](incus.md#prerequisites).

## 1. Prepare the bastion

On the bastion, prepare one device entry as detailed in
[onboarding one device](bastion.md#onboarding-one-device):

1. Pick a free loopback reverse port (`1024-65535`) for `GVPN_SUPPORT_PORT`.
2. Generate a per-device enrollment key pair and admit its public key restricted
   to `permitlisten="localhost:<SUPPORT_PORT>"`.
3. Admit the operator SSH keys that will connect to that port.
4. Export the bastion's host key in `known_hosts` format for
   `GVPN_BASTION_KNOWN_HOSTS`.

## 2. Prepare the device

Hardware only: configure UEFI as listed in
[firmware setup](install.md#firmware-setup). VM only: skip this step.

## 3. Build the installer

Build one ISO per device right before installing. Do not publish or share a
managed ISO or its USB stick. Both contain the enrollment private key.

On the Linux build workstation:

```sh
nix develop -c just test
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_OPERATOR_SSH_KEY='<SSH_PUB_KEY_PATH>'
export GVPN_BASTION='ssh://<BASTION_USER>@<BASTION_HOST>:<BASTION_PORT>'
export GVPN_SUPPORT_PORT='<SUPPORT_PORT>'
export GVPN_ENROLL_KEY='<ENROLL_KEY_PATH>'
export GVPN_BASTION_KNOWN_HOSTS='<BASTION_KNOWN_HOSTS_PATH>'
nix develop -c just iso
```

Notes:

- All four bastion variables must be set together. If any is missing, the build
  fails. If none are set, it builds an unmanaged ISO.
- For port `22`, `GVPN_BASTION` can be `<BASTION_USER>@<BASTION_HOST>`.
- To track `stable` instead of `canary`, run
  `nix develop -c just channel=stable iso`.
- If the target machine has more than one internal disk, pin its kernel name
  (for example `nvme0n1`, `sda`, or `vda`):

```sh
GVPN_INSTALL_DISK='<DISK_NAME>' nix develop -c just iso
```

## 4. Put the installer on the device

Hardware only: write the ISO to a whole USB disk (not a partition). Do not pick
your host disk. `just usb` destroys all data on `<USB_DEVICE>` after
confirmation.

```sh
nix develop -c just usb <USB_DEVICE>
```

VM only: on the Incus host, install the ISO you just built
([create the VM](incus.md#create-the-vm)):

```sh
nix develop -c just incus-install output/iso/bootiso/install.iso
```

## 5. Install and connect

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

At first boot, the device opens the enrollment tunnel. Connect through the
bastion from your workstation
([reaching a device](bastion.md#reaching-a-device)):

```sh
ssh -J <BASTION_USER>@<BASTION_HOST>:<BASTION_PORT> -p <SUPPORT_PORT> gvpn@127.0.0.1
```

You can also connect directly from the device's LAN (find `<DEVICE_IP>` in the
router DHCP leases under `gvpn-exit`, or use `nix develop -c just incus-ssh` for
a VM):

```sh
ssh -i <SSH_PRIV_KEY_PATH> gvpn@<DEVICE_IP>
```

Make sure that the device's host key matches on a trusted network
([first login](local-access.md#first-login)).

On the device, run:

```sh
sudo gvpn-exit-status
```

Expect `state: unprovisioned`, firewall and netdata `ok`, Blokli, hoprd, and
WireGuard `skipped (unprovisioned)`, and `summary: 0 FAIL`.

## 6. Provision the node

1. On the device, create the sealed node identity and support key:

```sh
sudo gvpn-exit-provision identity
```

Record the printed node address (`<NODE_ADDRESS>`), peer id, and support public
key.

2. On the bastion, admit the support public key with the same `permitlisten`
   restriction and port as the enrollment key
   ([onboarding one device](bastion.md#onboarding-one-device)).

3. In your secure operator environment, create and fund the Safe and node module
   by following [create and fund the Safe](install.md#create-and-fund-the-safe).

4. On the device, make sure that the clock is NTP-synchronized (`finalize` fails
   without NTP sync because it opens a support window):

```sh
timedatectl
```

5. On the device, finalize provisioning:

```sh
sudo gvpn-exit-provision finalize \
  --safe-address <SAFE_ADDRESS> \
  --module-address <MODULE_ADDRESS> \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io \
  --location "<LOCATION>"
```

Optional flags for `finalize`:

- `--support-days <N>`: support window length (`1-90`, default `90`).
- `--support-port <N>` and `--bastion <USER@HOST>`: override the installer's
  bastion values.
- `--peer-rate-kbit <N>`, `--aggregate-kbit <N>`, `--peer-max-octet <N>`:
  override shaping rates (positive integers without leading zeros).
- `--fleet-url <URL>`: heartbeat endpoint (not implemented yet).

`finalize` runs once per device and deletes the enrollment key. Your active SSH
session stays open until reboot.

6. After `finalize` succeeds, reboot the device:

```sh
sudo systemctl reboot
```

After the reboot:

1. Reconnect through the bastion as in step 5. The sealed support key now
   carries the tunnel.
2. Revoke the enrollment key on the bastion.
3. Store the printed provisioning record. A fleet inventory is not implemented
   yet ([roadmap](roadmap.md#fleet-and-onboarding)).

## 7. Check the device

Run `sudo gvpn-exit-status` on the device and follow
[check the device](install.md#check-the-device). Once hoprd health reports `ok`,
register the exit by following
[register the exit](install.md#register-the-exit).

Manage the support window on the device:

Check the remaining window:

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

## 8. Ship the device to its site

Hardware only. For a VM, step 7 ends the installation.

Before shipping:

1. Make sure that the device passes the
   [acceptance gate](install.md#acceptance-gate).
2. Make sure that the support window covers shipping and early site operation
   (`sudo gvpn-exit-support status`). If the window expires, you need LAN access
   or a [recovery stick](recovery.md).
3. Make sure that the support key and operator keys are admitted on the bastion.

The person on site connects power and wired Ethernet to a DHCP LAN. They need no
login.

Once the device is online at the site, connect through the bastion and refresh
its announced public IP:

```sh
sudo gvpn-exit-hoprd-address refresh
```

Run `sudo gvpn-exit-hoprd-address refresh` again whenever the site's public IP
changes, then repeat step 7. If the site location changed, update the recorded
location on the device:

```sh
sudo gvpn-exit-provision location "<LOCATION>"
```

To grant someone on site LAN SSH access, add their public key
([adding and replacing keys](local-access.md#adding-and-replacing-keys)).
