# Run the appliance in an Incus VM

An [Incus](https://linuxcontainers.org/incus/docs/main/installing/) VM is a
supported production target for ExitOS, not only a test harness. It runs the
same image, installer ISO, provisioning, and health checks as dedicated
hardware. Follow [Install a managed device](install-managed.md) or
[Install an unmanaged device](install-unmanaged.md) for the full installation
runbook, and make sure that the VM passes the
[acceptance gate](install.md#acceptance-gate).

## What differs from hardware

| Aspect          | Hardware                         | Incus VM                                                                              |
| --------------- | -------------------------------- | ------------------------------------------------------------------------------------- |
| Install disk    | Single internal disk             | Root disk `/dev/sda` (default virtio-scsi)                                            |
| Installer media | USB stick (`just usb`)           | Attached ISO disk (`just incus-install`)                                              |
| Firmware        | UEFI, Secure Boot off            | UEFI, `security.secureboot=false`                                                     |
| TPM             | Firmware or discrete TPM 2.0     | Incus vTPM device `tpm` (deleted with the VM)                                         |
| Network         | Wired NIC (`lan0`), DHCP LAN     | Virtio NIC (`lan0`), DHCP on an Incus bridge                                          |
| Console         | Keyboard and monitor (`tty1`)    | Serial console (`just incus-console`, enabled only in VMs on console-configured ISOs) |
| Resources       | At least 8 CPU cores, 16 GiB RAM | At least 8 vCPUs, 16 GiB RAM, 64 GiB disk                                             |
| CPU governor    | Firmware Performance mode        | Controlled by host (`gvpn-exit-status` often reports `n/a`)                           |

Run production exit VMs on a dedicated, non-overcommitted host. Deleting a VM
destroys its vTPM and sealed node identity.

## Prerequisites

On a Linux host with KVM:

- Plan for at least 8 CPU cores and 16 GiB RAM for the VM, plus host overhead
  (`tools/incus.sh` defaults to 8 vCPUs, 16 GiB RAM, 64 GiB disk).
- Install [Nix](https://nixos.org/download/) and
  [Incus](https://linuxcontainers.org/incus/docs/main/installing/), initialize
  Incus (`incus admin init`) with a managed bridge (examples use `incusbr0`) and
  storage pool, and add your user to `incus-admin`.
- Make sure that the bridge uses an RFC1918 subnet that does not contain
  `172.30.0.1` (`172.30.0.0/24`) or overlap `10.128.0.0/24`:

```sh
incus network show incusbr0 | grep ipv4.address
```

- Allow DHCP and DNS from the bridge to reach Incus dnsmasq in your host
  firewall. On NixOS, set
  `networking.firewall.trustedInterfaces = [ "incusbr0" ];`.
- Export the installer inputs for your setup
  ([managed](install-managed.md#3-build-the-installer) or
  [unmanaged](install-unmanaged.md#2-get-the-installer)).

## Create the VM

On the Incus host, run one of the three options below.

Pull and install the published ISO (requires `GVPN_ISO_REPO` and
`GVPN_COSIGN_PUB`, replace `<REF>` with `stable`, `canary`, or
`<VERSION>-<CHANNEL>`):

```sh
nix develop -c just incus-install-published <REF>
```

Install an ISO you already built or pulled:

```sh
nix develop -c just incus-install <ISO_PATH>
```

Build a local key-configured ISO (`just iso`) and install it:

```sh
nix develop -c just incus-install
```

Optional environment overrides for `tools/incus.sh`:

| Variable               | Default     | Purpose                                                  |
| ---------------------- | ----------- | -------------------------------------------------------- |
| `GVPN_INCUS_VM`        | `gvpn-exit` | VM instance name                                         |
| `GVPN_INCUS_CPUS`      | `8`         | vCPU count (do not go below `8` in production)           |
| `GVPN_INCUS_MEMORY`    | `16GiB`     | RAM size (do not go below `16GiB` in production)         |
| `GVPN_INCUS_DISK_SIZE` | `64GiB`     | Root disk size                                           |
| `GVPN_INCUS_IP_WAIT`   | `60`        | Seconds `incus-run` waits for a DHCP IP (`0` skips wait) |

The unattended installer runs on the console (`Ctrl-a q` detaches early) and
powers the VM off when finished. Detach the installer disk and boot the
installed VM:

```sh
nix develop -c just incus-run
```

The VM has no Incus agent, so `incus exec` does not work. If `just incus-ssh`
reports no IPv4 address, inspect `incus list gvpn-exit` and your host firewall
rules for `incusbr0`.

To delete the VM, its disk, and its vTPM:

```sh
nix develop -c just incus-destroy
```

## First access

### With a key in the installer

For a key-configured ISO (`just iso`), connect on the Incus host:

```sh
export VM_SSH_KEY='<SSH_PRIV_KEY_PATH>'
nix develop -c just incus-ssh
```

### On the console

For a console-configured ISO (the published ISO or `just iso-console`), attach
to the serial console on the Incus host:

```sh
nix develop -c just incus-console
```

Press Enter to display the login prompt. Then follow
[with a console-configured installer](install-unmanaged.md#with-a-console-configured-installer)
to set a password, copy your SSH key, disable SSH passwords, and lock the `gvpn`
password. Press `Ctrl-a q` to leave the console.

## Provision and check

Provisioning is identical to hardware
([managed](install-managed.md#6-provision-the-node),
[unmanaged](install-unmanaged.md#6-provision-the-node)).

On the Incus host, create the identity:

```sh
nix develop -c just incus-ssh sudo gvpn-exit-provision identity
```

Create and fund the Safe and node module by following
[create and fund the Safe](install.md#create-and-fund-the-safe).

Finalize provisioning and reboot:

```sh
nix develop -c just incus-ssh sudo gvpn-exit-provision finalize \
  --safe-address <SAFE_ADDRESS> \
  --module-address <MODULE_ADDRESS> \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io \
  --location "<LOCATION>"
nix develop -c just incus-ssh sudo systemctl reboot
nix develop -c just incus-run
nix develop -c just incus-ssh sudo gvpn-exit-status
```

To run the integration test suite against the Incus VM (re-export `VM_SSH_HOST`
after a reboot if the DHCP lease changes):

```sh
export VM_SSH_HOST="$(nix develop -c tools/incus.sh ip)"
export VM_SSH_PORT=22
nix develop -c just test-integration unprovisioned
```

## Managed setup in Incus

Build the per-device managed ISO with the four bastion inputs
([build the installer](install-managed.md#3-build-the-installer)), then install
it with `nix develop -c just incus-install output/iso/bootiso/install.iso`. The
bastion must be reachable from the VM.

### Rehearsal with the throwaway bastion

On the Incus host, bind the throwaway bastion to the Incus bridge address:

```sh
BRIDGE_IP="$(incus network get incusbr0 ipv4.address | cut -d/ -f1)"
export BASTION_LISTEN_ADDR="${BRIDGE_IP}"
export BASTION_ADDRESS="${BRIDGE_IP}"
rm -rf output/bastion
nix develop -c tests/integration/bastion.sh start
eval "$(nix develop -c tests/integration/bastion.sh env)"
nix develop -c just incus-install
```

After provisioning, connect through the loopback reverse port on the host:

```sh
ssh -p "${GVPN_SUPPORT_PORT}" gvpn@127.0.0.1
```

Stop the throwaway bastion when done:

```sh
nix develop -c tests/integration/bastion.sh stop
```

## Alternative disk buses

The default `GVPN_INSTALL_DISK=auto` ISO automatically handles `virtio-blk`
(`/dev/vda`) as well as `virtio-scsi` (`/dev/sda`). Only when using a
disk-pinned ISO (`GVPN_INSTALL_DISK=vda`), also set `GVPN_INCUS_INSTALL_DISK` to
match:

```sh
GVPN_INSTALL_DISK=vda nix develop -c just iso
GVPN_INCUS_INSTALL_DISK=vda nix develop -c just incus-install output/iso/bootiso/install.iso
```
