# Build system

This page documents how ExitOS builds OS images, installer ISOs, QEMU test VMs,
and [Incus](https://linuxcontainers.org/incus/docs/main/installing/) VMs. See
[architecture.md](architecture.md) for runtime behavior and
[publish-image.md](publish-image.md) for releasing.

Run every command from the repository root inside the
[Nix](https://nixos.org/download/) devshell (`nix develop -c ...`). Linux hosts
provide [Docker](https://docs.docker.com/get-docker/) (or root with
[Podman](https://podman.io/docs/installation)) for container builds, KVM for
QEMU, and host [Incus](https://linuxcontainers.org/incus/docs/main/installing/)
for Incus VMs. macOS (Darwin) runs unit tests (except `cpu.bats`), linting, pin
checks, promotion, and `recovery-image`.

## Sources of truth

| Path                                                                                         | Owns                                                                                   |
| -------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| [`justfile`](../justfile)                                                                    | Build recipes, image tag, default channel, default SSH key path                        |
| [`flake.nix`](../flake.nix), [`flake.lock`](../flake.lock)                                   | Devshell tools and formatting (`nix fmt`)                                              |
| [`image/versions.env`](../image/versions.env)                                                | Base image digest, application versions and sha256 hashes (bump by PR only)            |
| [`image/Containerfile`](../image/Containerfile), [`image/build/`](../image/build/)           | Release verification, Fedora upgrades, `node_exporter` rebuild, blocklist, lint checks |
| [`.trivyignore.yaml`](../.trivyignore.yaml)                                                  | Accepted findings from `just scan`, each with path and justification                   |
| [`image/rootfs/`](../image/rootfs/)                                                          | Files copied into the OS image                                                         |
| [`keys/`](../keys/)                                                                          | Public release and repo keys only (never store private keys here)                      |
| [`image/bib/`](../image/bib/), [`tools/render-bib-config.sh`](../tools/render-bib-config.sh) | Installer and qcow2 templates, input validation                                        |
| [`tools/`](../tools/)                                                                        | Podman builder, disk builds, publishing, QEMU and Incus helpers                        |
| [`tests/unit/`](../tests/unit/), [`tests/integration/`](../tests/integration/)               | `bats` unit suites and SSH integration tests                                           |

## Commands

| `nix develop -c just ...`                                     | Result                                                                                               |
| ------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------- |
| `test`                                                        | Runs `shellcheck` and all `bats` unit suites (no image build or VM)                                  |
| `lint`                                                        | Runs `shellcheck` on all shipped and build scripts                                                   |
| `check-pins`                                                  | Makes sure that pinned base, `hoprd`, builder, and `bootc-image-builder` references resolve          |
| `update-pins`                                                 | Updates base, builder, and `bootc-image-builder` pins to newest digests, then runs `check-pins`      |
| `bump-hoprd <VERSION>`                                        | Updates `hoprd` version, image digest, and binary hashes in `image/versions.env`                     |
| `build`                                                       | Builds and [rechunks](#rechunking) `localhost/gvpn-exit-os:dev` and OCI layout `output/image`        |
| `scan`                                                        | Runs [Trivy](https://trivy.dev/) against the built image ([vulnerability scan](#vulnerability-scan)) |
| `iso`                                                         | Runs `build`, then builds key-configured `output/iso/bootiso/install.iso`                            |
| `iso-console`                                                 | Runs `build`, then builds console-configured `output/iso/bootiso/install.iso` (no SSH key)           |
| `iso-console-only`                                            | Builds console-configured ISO from the image already in builder storage                              |
| `qcow2`                                                       | Runs `build`, then creates a qcow2 disk under `output/qcow2/` (not used by `tools/vm.sh`)            |
| `vm-install`                                                  | Installs `output/iso/bootiso/install.iso` into a fresh QEMU VM (deletes `output/vm/`)                |
| `vm-run`                                                      | Boots the QEMU VM on the terminal (`Ctrl-a x` quits)                                                 |
| `vm-ssh [COMMAND]`                                            | Connects over SSH as `gvpn` to `127.0.0.1:2222`                                                      |
| `test-integration <PHASE>`                                    | Runs SSH integration checks against the running VM ([tests](#tests))                                 |
| `incus-install [ISO]`                                         | Installs an ISO into a new Incus VM (runs `just iso` if omitted) ([incus.md](incus.md))              |
| `incus-install-published <REF>`                               | Pulls, checks signatures, and installs a published ISO into a new Incus VM                           |
| `incus-run` / `incus-ssh` / `incus-console` / `incus-destroy` | Boots, connects to, attaches console (`Ctrl-a q`), or deletes the Incus VM                           |
| `usb <DEVICE> [ISO]`                                          | Writes an ISO to a whole USB disk after confirmation (destroys disk)                                 |
| `publish` / `push`                                            | Signs and pushes the built image (`publish` moves `:canary`, `push` moves no channel)                |
| `promote <VERSION> <CHANNEL>`                                 | Checks signature and moves `canary` or `stable` to `<VERSION>`                                       |
| `pull-image <VERSION>`                                        | Checks signature and pulls a published image into builder storage                                    |
| `publish-iso` / `push-iso` / `tag-iso` / `pull-iso`           | Signs, pushes, retags, or pulls published ISOs ([publish-image.md](publish-image.md))                |
| `recovery-build` / `recovery-image` / `recovery-usb`          | Builds, packs, or flashes the recovery stick ([recovery.md](recovery.md))                            |

Disk images track `canary` by default. Pass `channel=stable` (for example
`nix develop -c just channel=stable iso`) to track `stable`.

`tools/builder.sh` runs rootful Podman directly when invoked as root with Podman
installed. Otherwise, it runs Podman inside a privileged Docker container using
the persistent volume `gvpn-exit-os-storage`, mounting the repo read-only and
`output/` writable.

## Deployment inputs

Every image build requires `GVPN_IMAGE_REPO` and `GVPN_COSIGN_PUB`:

```sh
export GVPN_IMAGE_REPO='<IMAGE_REPO>'
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
```

- `GVPN_IMAGE_REPO`: lowercase `registry[:port]/path` without scheme, tag, or
  digest. It scopes `/etc/containers/policy.json` and the tracked
  `<IMAGE_REPO>:<CHANNEL>` reference. The registry must allow anonymous pulls
  from devices.
- `GVPN_COSIGN_PUB`: public half of your
  [cosign](https://docs.sigstore.dev/cosign/system_config/installation/) update
  key pair (`cosign generate-key-pair`). It becomes
  `/etc/pki/containers/gvpn-exit-os.pub` inside the image. Keep the private key
  safe. Losing it requires reinstalling devices.

Blokli URL is not baked into the image. Supply it per device with
`gvpn-exit-provision finalize --blokli-url <BLOKLI_URL>` (default
`https://blokli.piz-palu.gnosisvpn.io`).

Additional installer environment variables:

| Variable              | Purpose                                                                                                                                 |
| --------------------- | --------------------------------------------------------------------------------------------------------------------------------------- |
| `GVPN_INSTALL_DISK`   | Target disk wiped by kickstart (`auto` default picks the single internal disk, or set a kernel name like `nvme0n1` or `sda` to pin one) |
| `GVPN_CONSOLE_ACCESS` | Set to `1` (via `just iso-console`) to omit SSH keys and configure the expired `exit4gvpn` console password                             |
| `GVPN_ISO`            | Override ISO path for `publish-iso`, `push-iso`, and `usb` (default `output/iso/bootiso/install.iso`)                                   |
| `GVPN_ISO_DIR`        | Download directory for `pull-iso` (default `output/published-iso`)                                                                      |
| `GVPN_ISO_VERIFY_DIR` | Temporary verification directory for `publish-iso` and `tag-iso` (default `output`)                                                     |

## CI

GitHub Actions workflows in `.github/workflows/`:

- `pr.yml`: runs `just lint`, `just test`, `just check-pins`, `just build`,
  `just iso-console-only`, and `just scan`.
- `merge.yml`: builds and signs on merge to `main`, pushing
  `<IMAGE_REPO>:<VERSION>` without moving channels.
- `promote.yml`: manual `workflow_dispatch` taking `version` and `channel`
  (`canary` or `stable`). It runs `just pull-image`, builds the console ISO for
  `<CHANNEL>`, checks the signing key, moves the image channel, and publishes
  the ISO to `GVPN_ISO_REPO`.

Release jobs authenticate to Google Artifact Registry via Workload Identity
Federation
(`gvpn-exit-os-release@gnosisvpn-production.iam.gserviceaccount.com`), bound
strictly to this repository's `release` GitHub environment. No registry
credentials are stored in GitHub.

Required repository configuration:

| Kind     | Name                     | Scope                 | Purpose                                                              |
| -------- | ------------------------ | --------------------- | -------------------------------------------------------------------- |
| Variable | `GVPN_IMAGE_REPO`        | Repository            | Target OS image repository                                           |
| Variable | `GVPN_ISO_REPO`          | Repository            | Target installer ISO repository (must differ from `GVPN_IMAGE_REPO`) |
| Variable | `GVPN_COSIGN_PUB`        | Repository            | Public signing key (`BEGIN PUBLIC KEY` block)                        |
| Secret   | `GVPN_COSIGN_KEY`        | `release` environment | Private signing key                                                  |
| Secret   | `GVPN_COSIGN_PASSPHRASE` | `release` environment | Key passphrase (if set)                                              |

Create the `release` environment before adding secrets, restrict its deployment
branches to `main`, and require reviewers. Never store `GVPN_COSIGN_KEY` as a
repository-level secret.

## Vulnerability scan

`just scan` scans both the built image and the pinned `FEDORA_IOT_IMAGE` base
with [Trivy](https://trivy.dev/). Trivy detects Go modules and toolchains.
Fedora RPM security updates come from `dnf -y upgrade` during build.

Findings are split into:

- Inherited: identical vulnerability and module version already present in
  `FEDORA_IOT_IMAGE` (reported for visibility).
- Added: introduced by this build (for example `netdata` plugins or
  `node_exporter`). Any Critical or High added finding fails `just scan`.

The scan maps ostree object paths back to installed filesystem paths using
`ostree ls`. To accept a non-applicable added finding, add it to
`.trivyignore.yaml` with `statement` and installed `paths`.

## Rechunking

`tools/build-image.sh` runs `rpm-ostree compose build-chunked-oci` after
building `image/Containerfile`. This removes deleted or replaced base files
(such as removed CNI plugins and older kernels) and splits layers by package so
device updates download only changed packages.

The build preserves the layer plan of `<IMAGE_REPO>:canary` via
`--previous-build`. Override it with `GVPN_PREVIOUS_BUILD` (for example
`docker://<IMAGE_REPO>:stable`), or set `GVPN_PREVIOUS_BUILD=''` when building
offline or against a nonexistent registry. Because copying out of container
storage strips `ostree.components` layer annotations, the rechunked image is
written to `output/image` first and `just publish` / `just push` push directly
from `output/image`.

## Trust and reproducibility

- Base image and `bootc-image-builder` are digest-pinned. The Podman builder
  uses a `vX.Y.Z-immutable` tag. Run `just check-pins` to test pins and
  `just update-pins` to refresh expired Quay digests.
- `hoprd` v5 and `hoprd-cfg` come from the digest-pinned PIX-enabled OCI image
  (with Curvy proving artifacts) and have their binary sha256 hashes checked
  during build. Bump them with `just bump-hoprd <VERSION>`.
- `hoprd` v4, `hopli`, and `gnosis_vpn-server` are sha256-pinned and checked
  with `gpgv` against [`keys/`](../keys/). Foundry's `cast` is sha256-pinned.
  `netdata` is version-pinned with GPG checks.
- `node_exporter` is rebuilt from Fedora's sha256-pinned source RPM using
  Fedora's current Go toolchain.
- Because `dnf -y upgrade` and blocklist snapshots pull live sources, builds are
  not byte-reproducible.

## Disk images

`tools/render-bib-config.sh` renders the `bootc-image-builder` kickstart
configuration on the host into a temporary `0600` file under `output/`. For
managed devices, pass all four bastion variables (`GVPN_BASTION`,
`GVPN_SUPPORT_PORT`, `GVPN_ENROLL_KEY`, `GVPN_BASTION_KNOWN_HOSTS`) together
([bastion.md](bastion.md)). Omitting them produces an unmanaged ISO.

Do not publish or share an ISO built with bastion inputs. It embeds the
unencrypted enrollment private key. `tools/build-disk.sh` deletes
`manifest-*.json` (which embeds the kickstart) and sets `0600` permissions on
managed ISOs.

After `bootc-image-builder` creates the ISO, `tools/brand-iso.sh` strips the
Fedora version number from the GRUB boot menus using `xorriso`, `mtools`, and
`isomd5sum`, re-embeds the media checksum, and updates `install.iso.target`.

Every ISO build writes `install.iso.version` and `install.iso.target` (`disk=`,
`enrollment=`, `access=`, `channel=`, `image=`, `sha256=`) beside `install.iso`.
`publish-iso` and `pull-iso` (using [oras](https://oras.land/docs/installation))
make sure that signatures, checksums, and sidecars match so only unmanaged,
console-configured, `disk=auto` ISOs matching the image channel can be published
or pulled.

## QEMU harness

`tools/vm.sh` runs a q35/KVM VM with OVMF, `swtpm` TPM 2.0, 4 vCPUs, 4 GiB RAM,
a 64 GiB NVMe disk, and SSH forwarded on `127.0.0.1:2222` (`VM_SSH_PORT`). State
is stored under `output/vm/`. `tools/vm.sh run-headless` logs the serial console
to `output/vm/console.log`.

## Incus harness

`just incus-install`, `incus-run`, `incus-ssh`, `incus-console`, and
`incus-destroy` manage a production-sized Incus VM (8 vCPUs, 16 GiB RAM, 64 GiB
disk by default). See [incus.md](incus.md) for prerequisites, published ISO
installs, and running integration tests against an Incus VM.

### QEMU install rehearsal

This rehearsal tests a managed installation locally using the throwaway bastion
(`10.0.2.2` from the guest). Do not flash this rehearsal ISO onto real hardware.
Rebuild with production inputs before writing a USB stick.

Terminal 1 (build, install, and boot QEMU):

```sh
export GVPN_IMAGE_REPO='registry.example.org/fleet/gvpn-exit-os'
export GVPN_PREVIOUS_BUILD=''
export GVPN_COSIGN_PUB='<COSIGN_PUB_PATH>'
export GVPN_OPERATOR_SSH_KEY='<SSH_PUB_KEY_PATH>'
nix develop -c just test
nix develop -c tests/integration/bastion.sh start
eval "$(nix develop -c tests/integration/bastion.sh env)"
nix develop -c just iso vm-install
nix develop -c just vm-run
```

Terminal 2 (run integration phases while QEMU stays running):

```sh
export VM_SSH_KEY='<SSH_PRIV_KEY_PATH>'
export VM_BLOKLI_URL='https://blokli.piz-palu.gnosisvpn.io'
eval "$(nix develop -c tests/integration/bastion.sh env)"
nix develop -c just test-integration unprovisioned
nix develop -c just test-integration enroll
nix develop -c just test-integration provision
nix develop -c just test-integration provisioned
nix develop -c just test-integration address
```

When done, quit QEMU (`Ctrl-a x`) and stop the throwaway bastion:

```sh
nix develop -c tests/integration/bastion.sh stop
```

The `update` integration phase is not local: it requires a real registry
(`GVPN_IMAGE_REPO`) with a newer signed image on the VM's channel and writes an
`unsigned-probe` tag. Never run `update` against a production channel.

## Tests

Unit tests in `tests/unit/` run scripts in isolated sandboxes with mocked
commands (`tests/unit/helpers.bash`). Run `nix develop -c just test` on Linux
before pushing (`cpu.bats` skips on Darwin).

Integration phases run over SSH against a live VM (real systemd, TPM, and
SELinux):

| Phase           | Scope                                                                                                    |
| --------------- | -------------------------------------------------------------------------------------------------------- |
| `unprovisioned` | Provisioning gate, common host checks, and enrollment files/tunnel presence (or absence without bastion) |
| `enroll`        | SSH reachability through the bastion                                                                     |
| `provision`     | Dummy-Safe provisioning and reboot                                                                       |
| `provisioned`   | Services, TPM credentials, WireGuard, shaping, capacity, address init, netprobe, support tunnel          |
| `address`       | `gvpn-exit-hoprd-address refresh` and failure preservation                                               |
| `update`        | Signature rejection, download-only staging, rollback-trigger guard, apply-now, snapshot, ownership       |

These phases do not prove funded announcement, NAT/CGNAT traversal, live client
sessions, packet isolation, or forced-rollback DB restore
([roadmap](roadmap.md#tests-not-yet-built)). All build and test outputs live
under the git-ignored `output/` directory.
