# Roadmap and open items

This page tracks unbuilt features, acceptance gaps, and open design decisions.
See [architecture.md](architecture.md) for current behavior.

## Pending decisions in the code

| Component                                | Open decision                                                                                                                                                                |
| ---------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `gvpn-exit-status` (`severity_for`)      | Decide which soft probe failures must `FAIL` instead of `WARN` (currently all `WARN`, including Blokli URL mismatch and address drift)                                       |
| `hoprd.cfg.yaml`, `iptables.rules`       | Decide with the `hoprd` team whether to stay unannounced/outbound-only or open inbound `9091` with UPnP/NAT-PMP                                                              |
| `red.d/10-gvpn-record-rejection.sh`      | Decide whether red boots of an already-blessed image must reject its digest, and add an operator command to list or clear rejections                                         |
| `capacity.sh` (`resolve_capacity`)       | Decide whether an uplink below the contract floor (5 x 10 Mbit/s) or a stale sample must `FAIL` status or drain the device from the fleet                                    |
| `exit.env` (`GVPN_BLOCKLIST_FEEDS`)      | Decide whether to mirror and pin the FireHOL feed per deployment instead of pulling a moving upstream branch ([architecture](architecture.md#traffic-shaping-and-blocklist)) |
| `support-window.sh`, `gvpn-exit-support` | Decide whether signed, revocable support authorization replaces the root-written timestamp ([architecture](architecture.md#what-the-support-window-trusts))                  |

## Release process

- Add QEMU integration and snapshot/restore acceptance to release CI.
- Reject untracked files in release builds (`git describe --dirty` ignores
  them), add `org.opencontainers.image.revision` and `source` labels, and define
  a semantic version tag convention.
- Build installer ISOs directly from published image digests and evaluate
  `bootc install to-disk --enforce-container-sigpolicy`.
- Establish signing-key custody (KMS or HSM) and a dual-key `policy.json`
  rotation procedure ([CI](build.md#ci)).
- Schedule automated PRs running `just update-pins` for `image/versions.env`.
- Enforce a 7-day canary soak before manual promotion to `stable`, plus an
  emergency channel rollback procedure.
- Rehearse a major Fedora rebase (Fedora 44 reaches EOL in mid-2027) through
  canary, including forced rollback.

## Tests not yet built

Build an isolated multi-VM harness with its own registry and bastion (the
`update` phase currently uses a shared registry).

| Acceptance test                   | Required result                                                                                                          |
| --------------------------------- | ------------------------------------------------------------------------------------------------------------------------ |
| Packet isolation, empty blocklist | VPN client reaches internet fixture (`203.0.113.10`) but not LAN (`192.168.77.10`) or device SSH. LAN SSH works.         |
| Packet isolation, hairpin         | Traffic to the device's own public IP drops before `MASQUERADE`                                                          |
| Blocklist                         | Fixture `203.0.113.0/24` drops blocked traffic                                                                           |
| Blocklist poison                  | Feed containing `0.0.0.0/1` drops the poisoned entry while applying valid entries                                        |
| Shaping                           | Client throughput stays within 10% of `GVPN_PEER_CEIL_KBIT`                                                              |
| Capacity                          | Boot sizes peer slots from measured uplink, refuses clients above slot count, and resizes after reboot on a changed link |
| Real-data rollback                | Failing required check rolls back image, restores DB snapshot, moves rejected DB aside, sends red then green heartbeat   |
| Red-boot loop                     | Make sure that GRUB boot counter ends greenboot reboot loops on an Anaconda install without an update                    |
| Rollback trigger                  | Download-only staged update + unprepared reboot leaves `rollbackQueued` false                                            |
| Sandboxed services                | `provisioned`, `address`, and `update` pass with full systemd sandboxing                                                 |
| Server readiness                  | Measure real startup time of `gnosisvpn-server` API and `wggvpn` on offline boot                                         |
| Interrupted update/restore        | Define and test recovery from power loss mid-snapshot or mid-restore                                                     |
| Signatures                        | Unsigned and wrong-key images rejected. Promoted `stable` digest accepted.                                               |
| Maintenance window                | No reboot outside `03:00-05:59`. Applies inside the window.                                                              |
| Rejections                        | Rejected digest skipped. Different digest accepted.                                                                      |
| Support lifecycle                 | Expired window stops tunnel within 5 min. Reconnects after bastion restart. Wrong port rejected.                         |
| NAT report and connectivity       | Read-only UPnP/NAT-PMP probe. Client sessions work behind double NAT and CGNAT.                                          |
| Offline boot                      | Provisioned device passes local checks and boots green without internet                                                  |

## Fleet and onboarding

- Operate a production bastion, device register, and host-key rotation process
  outside this repository.
- Build the fleet backend to check signed heartbeats
  (`ssh-keygen -Y verify -n gvpn-exit-heartbeat`) and alert after 6 hours of
  silence.
- Ship an SSH user CA (`TrustedUserCAKeys`) in the image so operator access
  rotates with signed OS updates.
- Record SSH host-key fingerprints and TPM EK hashes in `provisioning.json`.
- Decide on TPM-loss recovery (re-provisioning vs escrow) and whether to
  automate [switch-identity.md](switch-identity.md) in `gvpn-exit-provision`.
- Build automated [acceptance gate](install.md#acceptance-gate) verification
  tooling in this repository.
- Replace the root-written support window timestamp with signed authorization
  once the fleet backend exists.
- Publish structured release notes covering DB migrations and rollback ticket
  loss.

## Device gaps

- Measure real hardware startup times for `gnosisvpn-server`
  (`20-gvpn-server.sh` and `40-gvpn-shaping.sh` currently wait 60 s).
- Mirror and pin blocklist feeds per release.
- Add confined SELinux domains for custom services and persistent data paths.
- Add pull-credential rotation if private container registries become necessary
  ([deployment inputs](build.md#deployment-inputs)).
- Add authenticated `hoprd` metrics and a WireGuard `go.d` job to `netdata`.
- Evaluate two-server STUN discovery alongside HTTPS and UPnP/NAT-PMP
  observations.
- Test hardware ISO installation, SELinux labels, first-boot tunnel, and disk
  layout on physical hardware.
- Configure explicit persistent `journald` storage with a size cap.

## Upstream questions

- `greenboot`: ignore download-only deployments in `set-rollback-trigger`
  (currently worked around by `rollback-trigger.sh`).
- `hoprd`: support password-from-file to remove `hoprd-run.sh`, and test funded
  announcement and `/healthyz` semantics.
- `gnosis_vpn-server`: test tmpfs WireGuard configuration writes and CLI flags.
- Document exact UEFI firmware menu paths for deployed hardware models.

## Documentation

- Fleet operations runbook (channel recovery, heartbeats, support, rollback
  loss).
- Bench acceptance checklist.
- Full threat model for isolation, credentials, and updates.
- Site quick-start card.

## Housekeeping

- `just test` runs `shellcheck` twice (`lint` recipe and
  `tests/unit/lint.bats`).
- Add a `just` recipe for `tools/vm.sh run-headless` if needed.

## Phase 2

- Secure Boot with custom keys.
- TPM2-bound LUKS root disk encryption.
- Local LAN status page for site staff.
- Optional `netdata` drop-in binding the LAN interface (off by default).
- Minimum-version freeze check once an ordered version tag scheme replaces
  commit hashes.
- Remove the bundled `hoprd` v4 binary and migration helper after the fleet
  completes [hoprd v4 to v5 migration](hoprd-v5-migration.md).
