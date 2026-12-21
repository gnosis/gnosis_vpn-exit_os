# Publish an image to canary

This runbook builds, signs, and publishes an OS update to `canary`, promotes
versions to `canary` or `stable`, and publishes installer ISOs. Do not publish
unreviewed code to `canary`. Moving a channel tag updates every device tracking
that channel ([updates](architecture.md#updates)).

Before moving `stable` to hoprd v5, remember that the first v5 update stops
every v4 device's `hoprd` until an operator runs
[hoprd v4 to v5 migration](hoprd-v5-migration.md).

## 1. Prepare the build host

You need:

- A Linux host with [Nix](https://nixos.org/download/) and
  [Docker](https://docs.docker.com/get-docker/) (or root with
  [Podman](https://podman.io/docs/installation)).
- Push access to your OCI registry with sigstore attachment support (for example
  `skopeo login <REGISTRY_HOST>` using
  [skopeo](https://github.com/containers/skopeo/blob/main/install.md)). The
  repository must allow anonymous pulls for devices.
- Your [cosign](https://docs.sigstore.dev/cosign/system_config/installation/)
  image-update key pair whose public half matches
  `/etc/pki/containers/gvpn-exit-os.pub` on target devices
  ([deployment inputs](build.md#deployment-inputs)).
- Clean, committed Git source whose version tag is not already published.

To generate a fleet signing key pair once (never commit the private key or place
it under `keys/`):

```sh
cosign generate-key-pair --output-key-prefix <COSIGN_KEY_PREFIX>
```

Export the publishing environment variables on the build host:

```sh
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_COSIGN_KEY='<COSIGN_KEY_PATH>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_COSIGN_PASSPHRASE_FILE='<COSIGN_PASSPHRASE_FILE>'
```

`GVPN_COSIGN_PASSPHRASE_FILE` is required only in non-interactive shells (point
it at an empty file if the key has no passphrase).

## 2. Test, build and publish

On the build host:

```sh
nix develop -c just test
nix develop -c just channel=canary build publish
```

`tools/publish.sh`:

1. Makes sure that `output/image` matches the builder image and refuses dirty or
   already-published version tags.
2. Pushes `<IMAGE_REPO>:<VERSION>` with a sigstore signature and makes sure that
   it matches `GVPN_COSIGN_PUB`.
3. Moves `:canary` to that digest. `stable` moves only through promotion.

Record the printed version and digest. Never delete or overwrite a published
version tag.

## Publish the installer ISO

Every [promotion](#promotion-to-canary-or-stable) via the GitHub Actions Promote
Image workflow builds and publishes an unmanaged, console-configured installer
ISO to `GVPN_ISO_REPO` under `<VERSION>-<CHANNEL>` and `<CHANNEL>`. Devices
installed from that ISO track `<IMAGE_REPO>:<CHANNEL>` and work on hardware and
Incus VMs.

To publish an ISO manually from your workstation (after `<IMAGE_REPO>:<CHANNEL>`
already serves `<VERSION>` and you built the ISO from
`just pull-image <VERSION>` and `just channel=<CHANNEL> iso-console-only`):

```sh
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_ISO_REPO='<ISO_REPO>'
export GVPN_COSIGN_KEY='<COSIGN_KEY_PATH>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_COSIGN_PASSPHRASE_FILE='<COSIGN_PASSPHRASE_FILE>'
nix develop -c just publish-iso
```

To push only `<VERSION>-<CHANNEL>` without moving the `<CHANNEL>` tag:

```sh
nix develop -c just push-iso
```

To move `<CHANNEL>` in `GVPN_ISO_REPO` to an already-published ISO without
rebuilding:

```sh
nix develop -c just tag-iso <VERSION> <CHANNEL>
```

`tools/publish-iso.sh` uses [oras](https://oras.land/docs/installation) (from
the devshell) to push `install.iso`, its checksum file, sigstore signature, and
`version`/`target` sidecars. It refuses any ISO that is not `disk=auto`,
`enrollment=none`, `access=console`, or whose embedded image does not match
`<IMAGE_REPO>:<CHANNEL>`. Managed ISOs carry private enrollment keys and are
never published.

## Promotion to canary or stable

Merges to `main` push signed `<IMAGE_REPO>:<VERSION>` images without moving
`canary` or `stable`.

Option A (recommended): run the Promote Image workflow in GitHub Actions with
`version` (tag, short hash, or digest) and `channel` (`canary` or `stable`). It
moves the image channel and publishes the matching installer ISO.

Option B (CLI): run on the build host in this exact order so a failed ISO build
leaves both channels unchanged:

```sh
VERSION='<VERSION>'
CHANNEL='<CHANNEL>'
nix develop -c just pull-image "${VERSION}"
nix develop -c just channel="${CHANNEL}" iso-console-only
nix develop -c just promote "${VERSION}" "${CHANNEL}"
nix develop -c just publish-iso
```

## 3. Stage on the device

On a target device, inspect the current deployment and update timers:

```sh
sudo bootc status
sudo gvpn-exit-status
systemctl list-timers 'gvpn-exit-update-*'
timedatectl
```

Staging runs hourly. To stage immediately without rebooting:

```sh
sudo systemctl start gvpn-exit-update-stage.service
sudo bootc status
sudo journalctl -u gvpn-exit-update-stage.service -n 50
```

Make sure that the staged digest matches the published digest.

## 4. Apply

The apply timer reboots devices automatically between `03:00` and `05:59` device
local time (UTC by default). To apply a staged update immediately (snapshots
hoprd, records ownership, and reboots):

```sh
sudo systemctl start gvpn-exit-update-apply-now.service
```

Do not run a plain `bootc upgrade` and reboot. That skips the hoprd snapshot and
leaves hoprd stopped by data-guard.

## 5. Verify after reboot

On the device, make sure that the booted digest matches the published digest and
that greenboot passed:

```sh
sudo bootc status
sudo gvpn-exit-status
sudo journalctl -b -u greenboot-healthcheck
sudo journalctl -b -1 -u gvpn-exit-update-apply-now.service
```

Replace `gvpn-exit-update-apply-now.service` with
`gvpn-exit-update-apply.service` if the maintenance timer applied the update. If
the device rolled back, inspect greenboot's journal before publishing again
(rejected digests are skipped while in the last 10 rejections). See
[acceptance gate](install.md#acceptance-gate) for end-to-end verification.
