# Recovery stick

Use the recovery stick when an appliance accepts no SSH key and its `gvpn`
console password is locked ([first login](install-unmanaged.md#5-first-login)).

The stick contains a single Unified Kernel Image (~60 MB, budget 72 MiB in
`image/recovery/versions.env`) on a FAT32 EFI System Partition. When booted on
an appliance, it adds your public keys to `gvpn` with a 7-day expiry, opens a
7-day support window, and writes a report to the stick. Every refusal leaves the
appliance disk untouched.

## What it touches

The stick inspects the appliance's ostree root partition and requires exactly
one stateroot with a `gvpn-exit` identity.

| Path (as the booted device sees it)         | Change                                                                                                                                                                                    |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/var/home/gvpn/.ssh/authorized_keys`       | Adds missing keys with 7-day `expiry-time=` and comment `gvpn-recovery-<date>`. Removes expired or removed `gvpn-recovery-` lines (uses `/var/home/devops` on older pre-rename installs). |
| `/var/lib/gvpn-exit/state/support-until`    | Best-effort 7-day deadline from the device RTC                                                                                                                                            |
| `/var/lib/gvpn-exit/state/recovery-request` | Day count (`7`). `support-window.sh` rewrites both deadlines from NTP once the clock syncs.                                                                                               |
| Stick `gvpn-recovery/report.txt`            | Serial, bastion, support port and public key, host key, added key count, and warnings (also saved as `report-<serial>-<time>.txt`)                                                        |

Nothing else is modified. Because a powered-off device's RTC can be wrong,
`state/recovery-request` lets the booted device rewrite both `support-until` and
the key `expiry-time` once NTP syncs.

## Building the image

Building the UKI requires a Linux container host with
[Nix](https://nixos.org/download/) and
[Docker](https://docs.docker.com/get-docker/) (or root with
[Podman](https://podman.io/docs/installation)). Packing the finished UKI into a
flashable disk image (`just recovery-image`) also works on macOS.

On the build host:

```sh
nix develop -c just recovery-build
```

This produces `output/recovery/BOOTX64.EFI`, `SHA256SUMS`, and `build.txt`. If a
build fails with `manifest unknown`, run `nix develop -c just update-pins` to
refresh the base image digest in `image/versions.env`.

## Writing a stick

One stick works on any GnosisVPN appliance. Put plain OpenSSH public key lines
(one per operator, no leading options) into `output/recovery/authorized_keys`:

```sh
cat <OPERATOR_PUB_KEY_1> <OPERATOR_PUB_KEY_2> > output/recovery/authorized_keys
```

Write the stick on Linux. Replace `<USB_DEVICE>` with the whole removable USB
disk, such as `/dev/sdX`. All data on it is erased:

```sh
nix develop -c just recovery-usb <USB_DEVICE>
```

`tools/recovery-usb.sh` refuses non-USB disks or mounted partitions, creates a
FAT32 ESP labeled `GVPNRECOV`, and copies `\EFI\BOOT\BOOTX64.EFI` and
`gvpn-recovery\authorized_keys`.

## Sending a stick image to someone on site

Pack the UKI and keys into a single compressed disk image (Linux or macOS):

```sh
nix develop -c just recovery-image <KEYS_FILE>
```

Omit `<KEYS_FILE>` to use `output/recovery/authorized_keys`. Send both
`output/recovery/gvpn-recovery-<VERSION>.img.xz` and
`output/recovery/gvpn-recovery-<VERSION>.img.xz.sha256` over an
access-controlled channel (do not post publicly).

The person on site needs a USB stick of at least 1 GiB. Do not use a stick with
data you want to keep. Flashing erases the entire stick.

### Verify the download

On Linux:

```sh
sha256sum -c gvpn-recovery-<VERSION>.img.xz.sha256
```

On macOS:

```sh
shasum -a 256 -c gvpn-recovery-<VERSION>.img.xz.sha256
```

On Windows (PowerShell, compare the hash against the `.sha256` file):

```powershell
Get-FileHash gvpn-recovery-<VERSION>.img.xz
```

### Flash with a GUI tool (macOS, Windows, Linux)

- [balenaEtcher](https://etcher.balena.io/) (macOS, Windows, Linux, pick the
  Apple Silicon build on M1+ Macs): select Flash from file, pick
  `gvpn-recovery-<VERSION>.img.xz`, select the USB stick, and click Flash. When
  done, eject `GVPNRECOV` (if macOS reports the disk is unreadable, click
  Eject).
- [Rufus](https://rufus.ie/) (Windows): select the USB stick, click SELECT for
  `gvpn-recovery-<VERSION>.img.xz`, and click START.

### Flash from the terminal

On Linux (replace `<USB_DEVICE>` with the whole stick, such as `/dev/sdX`):

```sh
xz -dc gvpn-recovery-<VERSION>.img.xz | sudo dd of=<USB_DEVICE> bs=4M conv=fsync
```

On macOS (install `xz` first with [Homebrew](https://brew.sh/):
`brew install xz`):

List external disks to find `<DISK_ID>` (for example `disk4`):

```sh
diskutil list external
```

Unmount, flash, and eject:

```sh
DISK_ID="<DISK_ID>"
diskutil unmountDisk "/dev/${DISK_ID}"
xz -dc ~/Downloads/gvpn-recovery-<VERSION>.img.xz | sudo dd of="/dev/r${DISK_ID}" bs=4m
diskutil eject "/dev/${DISK_ID}"
```

## Running it on the device

1. Unplug the appliance's power.
2. Plug the recovery stick into a rear USB port.
3. Power on and press the UEFI boot menu key (often `F7`, `F11`, `F12`, or
   `Esc`), then select `UEFI:` followed by the stick's name.
4. Wait up to 2 minutes for the verdict screen (`SUCCESS` or `ALREADY APPLIED`).
5. Photograph the screen for the support team, unplug the stick, and hold the
   power button to turn the device off (the screen stays up for 10 minutes
   before auto-poweroff).

If the stick refuses to modify the device, it prints one cause and leaves the
disk unchanged:

| Screen                                     | Cause                                                  |
| ------------------------------------------ | ------------------------------------------------------ |
| `This USB stick was not recognised`        | Partition or `GVPNRECOV` label is damaged              |
| `This USB stick could not be read`         | Stick filesystem failed to mount. Flash it again.      |
| `This USB stick is incomplete`             | `authorized_keys` is missing                           |
| `This USB stick carries no usable key`     | `authorized_keys` contains no valid public key         |
| `No GnosisVPN device found`                | No appliance disk attached or readable                 |
| `More than one disk looks like a device`   | Multiple installs found. Operator inspection required. |
| `This is not a GnosisVPN device`           | Disk has no `gvpn-exit` identity                       |
| `The device's SSH key file is not secured` | Wrong owner or permissions for `sshd` `StrictModes`    |
| `The device's disk could not be read`      | Filesystem requires repair                             |

If writing fails after opening the disk, the screen prints
`GnosisVPN recovery: FAILED` and `The device may be partly changed.`.

## Reading the report

On an unmanaged device, the bastion and port lines are empty. Log in from the
LAN ([local access](local-access.md)) and install permanent keys within 7 days.

On a managed device, read `gvpn-recovery/report.txt` on the stick. If the
bastion lost the device entry, restore it in the bastion's `authorized_keys`
([bastion.md](bastion.md)):

```text
restrict,port-forwarding,permitopen="localhost:1",permitlisten="localhost:<SUPPORT_PORT>",command="false" <SUPPORT_PUB_KEY>
```

Then connect to the device, add permanent operator SSH keys
([adding and replacing keys](local-access.md#adding-and-replacing-keys)), and
close the support window when finished:

```sh
sudo gvpn-exit-support close
```

## Security

The stick contains only public keys, but it is an authorization token because it
writes root-owned files and `gvpn` has passwordless `sudo`. The image is
unsigned and Secure Boot is off (Phase 2). Protect physical custody of the stick
and rewrite or wipe it after use. Key expiry is housekeeping, not a security
boundary.

## Rehearsal

Unit tests cover the recovery script, support-window marker, USB writer, and
image packer (`tests/unit/gvpn-recovery.bats`, `support-window.bats`,
`recovery-usb.bats`, `recovery-image.bats`). End-to-end UEFI boot testing
requires QEMU (`tools/vm.sh`) or physical hardware.
