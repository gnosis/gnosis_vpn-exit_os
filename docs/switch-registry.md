# Move a device to another image repository or channel

Devices installed before the production repository existed track the HOPR
Association repository. Steps 1 to 5 move one such device to the GnosisVPN
production repository over SSH. To switch an already-migrated device between
`canary` and `stable`, jump to
[switch between canary and stable](#switch-between-canary-and-stable).

| Item                | Value                                                                               |
| ------------------- | ----------------------------------------------------------------------------------- |
| Old (`$OLD`)        | `europe-west3-docker.pkg.dev/hoprassociation/docker-images/gnosis-vpn-exit-os`      |
| Production (`$NEW`) | `europe-west3-docker.pkg.dev/gnosisvpn-production/docker-images/gnosis-vpn-exit-os` |
| Channel (`$CH`)     | `canary` (the old repository has no `stable` tag)                                   |
| Signing key hash    | DER sha256 `0423195eca30b269171bf88515ea93659841e3b45b940e2a407ff921c70dcda1`       |

Who needs this runbook:

- Devices tracking `$OLD:canary`: run steps 1 to 5.
- Devices installed from the published ISO: already on `$NEW`, nothing to do.
- Locally built devices with another update key: cannot be moved with this
  runbook. Reinstall from the
  [published ISO](install-unmanaged.md#pull-the-published-iso).

Switching repositories also applies whatever image `$NEW:canary` currently
serves in one reboot. A hoprd v4 device comes back with hoprd stopped until you
run [hoprd v4 to v5 migration](hoprd-v5-migration.md), and a `devops` account is
renamed to `gvpn`.

## Before you start

- SSH access to the device (`devops` on old installs, `gvpn` on newer installs).
- A reboot window (applying interrupts VPN service and SSH).
- On your workstation:
  [cosign](https://docs.sigstore.dev/cosign/system_config/installation/),
  [skopeo](https://github.com/containers/skopeo/blob/main/install.md),
  [jq](https://jqlang.org/download/) (all included in `nix develop`), and the
  GnosisVPN public key saved as `gnosisvpn-cosign.pub`
  ([get the key](install-unmanaged.md#pull-the-published-iso)).

On your workstation, make sure that the production `canary` signature matches
and record its digest:

```sh
NEW=europe-west3-docker.pkg.dev/gnosisvpn-production/docker-images/gnosis-vpn-exit-os
CH=canary
cosign verify --key gnosisvpn-cosign.pub --insecure-ignore-tlog=true "$NEW:$CH" \
  | jq -r '.[].critical.identity["docker-reference"]'
skopeo inspect --no-tags "docker://$NEW:$CH" \
  | jq -r '.Digest, .Labels["org.opencontainers.image.version"]'
```

Every `docker-reference` printed by `cosign` must start with `$NEW:`.

## 1. Read the device's state

On the device, inspect the tracked image, trusted key hash, and signature
policy:

```sh
OLD=europe-west3-docker.pkg.dev/hoprassociation/docker-images/gnosis-vpn-exit-os
NEW=europe-west3-docker.pkg.dev/gnosisvpn-production/docker-images/gnosis-vpn-exit-os
CH=canary
sudo bootc status --format=json \
  | jq -r '.spec.image.image, .status.booted.image.version, .status.staged.image.image.image // "none staged"'
sudo openssl pkey -pubin -in /etc/pki/containers/gvpn-exit-os.pub -outform DER | sha256sum
sudo jq '.transports.docker | keys' /etc/containers/policy.json
```

Make sure that:

1. The first line is `$OLD:canary`.
2. The key sha256 matches
   `0423195eca30b269171bf88515ea93659841e3b45b940e2a407ff921c70dcda1`. If it
   does not, stop.
3. `policy.json` lists `$OLD`.

Then inspect registry reachability, `bootc` version, the apply unit, signature
attachment configuration, and hoprd version on the device:

```sh
skopeo inspect --no-tags "docker://$NEW:$CH" | jq -r '.Digest'
bootc --version
systemctl cat gvpn-exit-update-apply-now.service >/dev/null && echo "apply-now ok"
cat /etc/containers/registries.d/*.yaml
sudo gvpn-exit-status | grep -i hoprd
```

If `gvpn-exit-update-apply-now.service` is missing, stop. Note whether
`bootc --version` is `1.16.10` or later, and whether `use-sigstore-attachments`
appears under `default-docker` or only under `$OLD`.

## 2. Trust the production repository

On the device, copy the `$OLD` signature policy entry to `$NEW` (keeping `$OLD`
for rollback):

```sh
jq --arg old "$OLD" --arg new "$NEW" '.transports.docker[$new] = .transports.docker[$old]' \
  /etc/containers/policy.json > /tmp/policy.json \
  && jq -e --arg new "$NEW" '.transports.docker[$new][0].keyPath' /tmp/policy.json \
  && sudo tee /etc/containers/policy.json < /tmp/policy.json > /dev/null
```

The second `jq` command must print `/etc/pki/containers/gvpn-exit-os.pub`.

Only if step 1 showed `use-sigstore-attachments` configured for `$OLD` alone
(not under `default-docker`), also add a lookup entry for `$NEW`:

```sh
printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "$NEW" \
  | sudo tee /etc/containers/registries.d/50-gvpn-switch.yaml > /dev/null
```

## 3. Stage the production image without applying it

On `bootc` `1.16.10` or later:

```sh
sudo flock /run/gvpn-exit/update.lock bootc switch --download-only "$NEW:$CH"
```

On `bootc` `1.12` to `1.16.9`:

```sh
sudo flock /run/gvpn-exit/update.lock sh -c "bootc switch '$NEW:$CH' && bootc upgrade --download-only"
```

Inspect the staged deployment on the device:

```sh
sudo bootc status --format=json \
  | jq '.status.staged | {image: .image.image.image, digest: .image.imageDigest, downloadOnly}'
```

Make sure that `image` is `$NEW:canary`, `digest` matches the workstation check,
and `downloadOnly` is `true`. If `downloadOnly` is `false`, do not reboot. Rerun
`sudo flock /run/gvpn-exit/update.lock bootc upgrade --download-only` first.

## 4. Apply

On the device, trigger the normal update apply path (takes the hoprd snapshot,
records data ownership, and reboots):

```sh
sudo systemctl start gvpn-exit-update-apply-now.service
```

Do not run `bootc switch --apply` or reboot after a plain `bootc switch`. Those
skip the hoprd snapshot and leave hoprd stopped by data-guard.

## 5. Verify and reset the policy

After the reboot, log in as `gvpn` (even if the device previously used `devops`)
and inspect status:

```sh
sudo bootc status
sudo gvpn-exit-status
sudo journalctl -b -u greenboot-healthcheck
```

Reset `policy.json` to the production image's default so future image updates
manage it ([configuration](architecture.md#configuration)):

```sh
sudo cp /usr/etc/containers/policy.json /etc/containers/policy.json
sudo jq '.transports.docker | keys' /etc/containers/policy.json
sudo rm -f /etc/containers/registries.d/50-gvpn-switch.yaml
sudo ostree admin config-diff | grep 'containers/'
```

`policy.json` must list `$NEW` only, and `config-diff` must print nothing. If
the device previously ran hoprd v4, follow
[hoprd v4 to v5 migration](hoprd-v5-migration.md).

## If the device rolls back

If greenboot rejects the production image, the device boots `$OLD:canary` again,
restores the pre-update snapshot, and records the rejected digest. To retry
later, publish a fixed image to `$NEW:canary` and repeat steps 3 to 5.

## Switch between canary and stable

Both `canary` and `stable` live in the same repository and use the same signing
key, so switching needs no policy change. There is no minimum-version floor
([updates](architecture.md#updates)). Move only to a channel serving the same or
a newer version, because a downgrade runs an older `hoprd` against a newer
database.

On the device, inspect what the device tracks and what both channels serve:

```sh
sudo gvpn-exit-channel status
```

Switch to `<CHANNEL>` (`stable` or `canary`):

```sh
sudo gvpn-exit-channel switch <CHANNEL>
```

`gvpn-exit-channel` displays both versions, asks you to type `<CHANNEL>` to
continue, stages the image download-only under the update lock, and runs
`gvpn-exit-update-apply-now.service` to snapshot hoprd and reboot.

Optional flags:

- `--yes`: skip the confirmation prompt.
- `--no-apply`: stage the channel now and apply during the next maintenance
  window (`03:00-05:59` device local time).

If `gvpn-exit-channel` stops because the staged deployment is not download-only,
do not reboot. Run these recovery commands on the device:

```sh
sudo flock /run/gvpn-exit/update.lock bootc upgrade --download-only
sudo gvpn-exit-channel status
sudo systemctl start gvpn-exit-update-apply-now.service
```

After reboot, make sure that `sudo gvpn-exit-channel status` shows `<CHANNEL>`
in `follows`. If greenboot rejects the boot, the device rolls back to its
previous channel ([if the device rolls back](#if-the-device-rolls-back)).
