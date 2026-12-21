# Architecture

ExitOS is Fedora IoT in `bootc` image mode running `hoprd`, `gnosis_vpn-server`,
and the appliance services in this repository on x86_64 hardware or an Incus VM
([hardware requirements](install.md#hardware-requirements)). Component versions
are pinned in [`image/versions.env`](../image/versions.env). See
[build.md](build.md) for build tooling and [roadmap.md](roadmap.md) for open
work.

`os-release` sets `NAME` and `PRETTY_NAME` to `GnosisVPN ExitOS` while keeping
Fedora's `ID` and `VERSION_ID` for `dnf` and `bootc-image-builder`.

## Supported environment

- Wired IPv4 DHCP LAN on a single Ethernet NIC (`lan0`), with outbound HTTPS
  (container registry, Blokli, blocklist feed, public-IP services, Cloudflare
  speed test, optional fleet endpoint), NTS time sync (UDP `123`, TCP `4460`),
  outbound SSH to the bastion (managed devices only), and HOPR p2p connectivity.
- At least 30 Mbit/s symmetric uplink, ideally 200 Mbit/s or faster (carries the
  contract floor of five 10 Mbit/s clients within the 25% VPN share).
- Not supported: Wi-Fi, static-only LANs, captive portals, IPv6-only uplinks,
  multiple wired NICs, or a LAN using `172.30.0.1` or overlapping
  `10.128.0.0/24`.
- No inbound router ports are required, and unsolicited inbound UDP/TCP `9091`
  is dropped. Client sessions behind NAT or CGNAT remain unverified. A green
  boot does not prove client reachability.

An Incus VM (at least 8 vCPUs, 16 GiB RAM, 64 GiB disk) is a supported
production host ([incus.md](incus.md)). `gvpn-exit-cpu.conf` selects the
`performance` cpufreq governor and energy-performance preference on bare metal.

## Overview

```text
GnosisVPN client -> HOPR session -> hoprd
                                    | session allow-list only
                                    +-> 172.30.0.1:8000   gnosis_vpn-server API
                                    +-> 172.30.0.1:51820  WireGuard (wggvpn)
                                                          |
                                         isolation, blocklist, shaping
                                                          |
                                                MASQUERADE -> lan0

Operator -> bastion loopback port -> reverse SSH tunnel -> device sshd -> gvpn (sudo)
Operator on the LAN (RFC1918 source) -------------------> device sshd -> gvpn (sudo)
```

- `gvpn-exit-loopback-alias.service` assigns `172.30.0.1` to `lo` for GnosisVPN
  client session targets.
- `hoprd` v5 runs with PIX/Curvy enabled (`/usr/share/gvpn-exit/curvy-zk`), API
  on `127.0.0.1:3001`, p2p on port `9091`, and 100 MB free pre-deposit allowance
  (`max_predeposit_packets`). `hoprd-run.sh` renders `/run/hoprd/hoprd.cfg.yaml`
  on each start with the provisioned Blokli URL in both top-level and PIX-pool
  fields.
- `gnosis_vpn-server` brings `wggvpn` up via `wg-quick`, whose hooks
  (`wg-hooks.sh`) manage dynamic firewall, blocklist, NAT, and shaping rules.
  `ExecStopPost` tears `wggvpn` down after a crash.

Sandboxing and ordering:

- Every listening or forwarding unit requires `gvpn-exit-firewall.service`.
  `hoprd` also requires `gvpn-exit-data-guard.service`.
- `gvpn-exit-capacity.service` runs before `gnosisvpn-server.service` as a
  `Wants=` dependency (best effort).
- `gnosisvpn-server.service` (`root`, bounded to `NET_ADMIN` and `NET_RAW`) and
  `hoprd.service` (user `hoprd`) run with `ProtectSystem=strict`,
  `ProtectHome=yes`, `PrivateTmp=yes`, `NoNewPrivileges=yes`, and
  `SystemCallFilter=@system-service`.
- `enroll-tunnel.service` and `support-tunnel.service` run with
  `DynamicUser=yes` and no capabilities, receiving SSH keys via systemd
  credentials.

## Configuration

Image-owned files live under `/usr`. `/etc` holds device-specific files and
package configuration. `bootc` three-way merges `/etc` across updates,
preserving local edits.

| Path                                                | Content                                                                                   |
| --------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `/usr/share/gvpn-exit/exit.env`                     | Default network, WireGuard pool, shaping, capacity, and blocklist parameters              |
| `/etc/gvpn-exit/exit.env`                           | Optional device overrides evaluated by `load_exit_env`                                    |
| `/usr/share/gvpn-exit/{iptables,ip6tables}.rules`   | Static firewall rules                                                                     |
| `/usr/share/gvpn-exit/hoprd.cfg.yaml`, `hoprd.env`  | hoprd v5 template (schema placeholder Blokli URL replaced at runtime)                     |
| `/run/hoprd/hoprd.cfg.yaml` (0644)                  | Rendered runtime hoprd v5 configuration with provisioned Blokli URL                       |
| `/etc/hoprd-v5/hoprd.env.d/10-provisioned.env`      | Provisioned Safe, module, and Blokli URL for hoprd v5                                     |
| `/etc/hoprd/hoprd.env.d/10-provisioned.env`         | Legacy v4 provisioning file read only by `gvpn-exit-hoprd-migrate`                        |
| `/usr/share/gvpn-exit/wggvpn.conf.in`               | WireGuard template rendered into `/run/gnosisvpn-server/`                                 |
| `/etc/gvpn-exit/support.env`, `bastion_known_hosts` | Bastion endpoint, reverse port, and pinned host key (managed devices only)                |
| `/etc/gvpn-exit/enroll.key`                         | Installer enrollment key (`root 0600`, managed devices only, removed by `finalize`)       |
| `/var/home/gvpn/.ssh/authorized_keys`               | Operator SSH public keys ([local access](local-access.md))                                |
| `/etc/gvpn-exit/fleet.env`                          | Optional `GVPN_FLEET_URL` heartbeat endpoint ([roadmap](roadmap.md#fleet-and-onboarding)) |
| `/etc/chrony.conf`                                  | NTS time servers (Cloudflare, Netnod, PTB) plus DHCP NTP sources                          |
| `/etc/greenboot/greenboot.conf`                     | Boot attempt count, watchdog grace, disabled stock checks                                 |
| `/etc/containers/policy.json`, `registries.d/`      | Sigstore verification policy rendered at image build time                                 |

## Persistent state

Kickstart partitions the disk as `/boot/efi` (600 MiB FAT), `/boot` (2 GiB XFS),
and `/` (remaining disk, XFS with reflinks for `cp --reflink=always` DB
snapshots), plus zram swap. All `bootc` deployments share `/var`, so OS rollback
alone does not revert application data
([rollback of application data](#rollback-of-application-data)).

| Path                                       | Content                                                                                                                                                                          |
| ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `/var/lib/gvpn-exit/identity/` (root 0700) | `provisioned` marker, `serial`, `node.json`, `provisioning.json`                                                                                                                 |
| `/var/lib/gvpn-exit/creds/` (root 0700)    | TPM2-sealed credentials                                                                                                                                                          |
| `/var/lib/gvpn-exit/state/`                | `data-owner`, `data-owner-previous`, `rejected-digests` (last 10), `support-until`, `reachability.json`, `hoprd-host.env`, `capacity.env`, `hoprd-v5-migrated`, watchdog counter |
| `/var/lib/hoprd-v5/` (hoprd 0700)          | Live hoprd v5 database                                                                                                                                                           |
| `/run/hoprd/hopr-v5.id` (hoprd 0600)       | Per-start copy of sealed identity so v5 never mutates the sealed v4 source                                                                                                       |
| `/var/lib/hoprd-v5.snapshots/<digest>/`    | Pre-update reflink snapshot of v5 DB (`root 0700` parent)                                                                                                                        |
| `/var/lib/hoprd-v5.rejected-<epoch>/`      | Rolled-back v5 DB set aside for 7 days before pruning                                                                                                                            |
| `/var/lib/hoprd/`, `hoprd.snapshots/`      | Legacy v4 DB and pre-update snapshot for migration and v4 rollback                                                                                                               |
| `/var/lib/gnosisvpn-server/`               | Server state (WireGuard peers are ephemeral)                                                                                                                                     |
| `/var/lib/gvpn-blocklist/blocklist.cidr`   | Cached blocklist feed seeded at image build time                                                                                                                                 |
| `/var/lib/node_exporter/textfile/`         | Blocklist and hoprd restart Prometheus metrics                                                                                                                                   |
| `/var/lib/netdata`, `/var/cache/netdata`   | Netdata metrics storage                                                                                                                                                          |

## Provisioning

`sudo gvpn-exit-provision` manages device identity and lifecycle
([managed](install-managed.md#6-provision-the-node),
[unmanaged](install-unmanaged.md#6-provision-the-node)):

1. `identity` requires TPM 2.0, refuses to overwrite an existing identity,
   generates and seals `hopr.id`, `hoprd.password`, `hoprd.api-token`, `wg.key`,
   and `support.key`, and prints EIP-55 checksummed addresses.
2. `finalize` writes `/etc/hoprd-v5/hoprd.env.d/10-provisioned.env`, opens a
   support window if a bastion is configured (90 days default, requires NTP
   sync), records data ownership and `provisioning.json`, creates the
   `provisioned` marker, and deletes `enroll.key`. It runs once per device.
3. `location "<LOCATION>"` updates `exit.location` in `provisioning.json` (the
   on-chain service registry metadata is separate and updated with
   `hopli service update`).
4. To replace an identity and Safe without reinstalling, follow
   [switch-identity.md](switch-identity.md).

### Updating a v4 device to hoprd v5

`hoprd.service` requires `/etc/hoprd-v5/hoprd.env.d/10-provisioned.env`. When a
v4 device updates to v5, `hoprd.service` stays stopped and greenboot treats the
missing file as a pending migration so the device boots green and stays
reachable until an operator runs
[hoprd v4 to v5 migration](hoprd-v5-migration.md).

### Provisioning gate

Every service and timer gated on provisioning declares
`ConditionPathExists=/var/lib/gvpn-exit/identity/provisioned` directly
(`tests/unit/units.bats` enforces this because systemd does not propagate
conditions across `Requires=`). Before provisioning, only the firewall, loopback
alias, cached blocklist load, `sshd`, `chronyd`, `node_exporter`, `netdata`, and
`enroll-tunnel.service` (on managed devices) run.

## Credentials

Credentials are sealed with
`systemd-creds encrypt --with-key=tpm2 --tpm2-pcrs=`. Only the local TPM can
decrypt them, while empty PCR binding avoids lockout across firmware or OS
updates. Root on the device can read decrypted credentials. Secure Boot and
TPM-bound LUKS are [Phase 2](roadmap.md#phase-2).

| Credential                          | Consumer via `LoadCredentialEncrypted=`                                      |
| ----------------------------------- | ---------------------------------------------------------------------------- |
| `hopr.id`                           | `hoprd-run.sh` (copied to `/run/hoprd/hopr-v5.id`)                           |
| `hoprd.password`, `hoprd.api-token` | `hoprd-run.sh` (exported to `hoprd` environment)                             |
| `wg.key`                            | `render-wg-conf.sh` (writes `/run/gnosisvpn-server/wggvpn.conf` mode `0600`) |
| `support.key`                       | `support-tunnel.service` (`autossh`) and heartbeat signing                   |

## Network and firewall

- `10-gvpn-exit-lan0.link` renames the wired Ethernet NIC to `lan0` and enables
  receive packet steering across all CPUs.
- NetworkManager runs DHCP on `lan0` and ignores `wggvpn`, `ifb-gvpn`, and
  Wi-Fi. Intel Wi-Fi and USB Bluetooth drivers are blacklisted.
- Hostname defaults to `gvpn-exit` (sent via DHCP, change with
  `sudo hostnamectl hostname <NAME>`).
- IPv4 forwarding is enabled. Host IPv6 is disabled and `ip6tables` drops all
  non-loopback IPv6 traffic.
- `net.core.{r,w}mem_{default,max}` are set to 4 MiB so `hoprd` QUIC sockets
  inherit larger buffers.

Static IPv4 firewall (`gvpn-exit-firewall.service`):

- Default policies: `INPUT DROP`, `FORWARD DROP`, `OUTPUT ACCEPT`.
- `INPUT` allows loopback, established/related traffic, RFC1918 SSH on `lan0`,
  DHCP, ICMP echo on `lan0`, temporary gateway UDP source port `1900` during
  `netprobe.sh` SSDP probes, and client tunnel verification pings (`10.128.0.1`)
  on `wggvpn`.
- `FORWARD` from `wggvpn` jumps first to `GVPN_PRIVATE`, which drops `10/8`,
  `172.16/12`, `192.168/16`, `100.64/10`, `169.254/16`, `127/8`, `0/8`, `224/3`,
  and the `gvpn-self` ipset (the device's own observed/announced public IPv4
  addresses, managed by `self-ipset.sh`).
- Required greenboot firewall checks inspect the live `iptables` chains to
  reject permissive `ACCEPT`, wildcard interface, or unverified jump rules ahead
  of the isolation guard.

Dynamic WireGuard rules (`wg-hooks.sh`):

- `up` installs guards first: `wggvpn` verification ping on `INPUT`,
  bidirectional `gvpn-blocklist` drops and a leading `GVPN_PRIVATE` jump on
  `FORWARD`, TCP MSS clamping (`WIREGUARD_MTU - 40` on `SYN,RST SYN` in mangle
  `FORWARD`), traffic shaping, `MASQUERADE`, and uplink `ACCEPT`.
- `down` removes dynamic rules in reverse order without removing static
  isolation.

SSH and account lifecycle:

- `sshd` accepts only `gvpn` with public-key authentication. A NetworkManager
  dispatcher script binds `sshd` to `lan0`'s current IP and loopback on lease
  changes with matching SELinux labels.
- `gvpn-exit-account-migrate.service` renames legacy `devops` accounts to `gvpn`
  on first boot of newer images, keeping UID, keys, password, and a
  `/var/home/devops` symlink for rollback compatibility.

## Traffic shaping and blocklist

On every provisioned boot, `gvpn-exit-capacity.service` measures uplink
bandwidth against Cloudflare's speed test (`GVPN_CAPACITY_URL`) using four
parallel 50 MB `curl` streams per direction (3 s warmup, 8 s measurement),
unless the aggregate rate is pinned in `/etc/gvpn-exit/exit.env`. Results are
cached in `state/capacity.env` and converted by `lib.sh`:

- Contract floor: `GVPN_PEER_MIN_SLOTS * GVPN_PEER_MIN_SHARE_KBIT` (default 5
  clients x 10 Mbit/s = 50 Mbit/s).
- Aggregate: `max(floor, floor(min(down, up) / 4))` (25% of the slower
  direction, never below the floor).
- Peer slots: `floor(aggregate / GVPN_PEER_MIN_SHARE_KBIT)`, bounded by
  `GVPN_PEER_MIN_SLOTS` and usable `/24` addresses.
- Per-peer ceiling: `min(GVPN_PEER_RATE_KBIT, aggregate)`.
- Per-peer HTB guarantee: `min(ceiling, aggregate / slots)`.

Capacity measurement is best effort and never blocks `gnosisvpn-server.service`.
On unreachable endpoints, HTTP 429 rate limits (recorded as `rate-limited`), or
rates under `GVPN_CAPACITY_MIN_KBIT` (1 Mbit/s), the device keeps the last good
sample or falls back to the 50 Mbit/s contract floor. Manual re-measurement
(`systemctl restart gvpn-exit-capacity.service && systemctl restart gnosisvpn-server.service`)
drops active VPN clients.

Default shaping and blocklist parameters (`exit.env`):

- WireGuard pool `10.128.0.0/24` (server `.1`, peers `.2+`, UDP `51820`, MTU
  `1420`).
- HTB with `fq_codel` leaves: download shaped on `wggvpn` egress, upload
  redirected via `ifb-gvpn`. `lan0` is not shaped.
- FireHOL `level1` in ipset `gvpn-blocklist` (`hash:net`, max 131,072 entries),
  refreshed at `03:00` and `15:00` (+ up to 1 h).
- Blocklist updates fail open: an atomic `ipset swap` runs only if all feeds
  download and yield 1,000 to 131,072 entries after dropping prefixes shorter
  than `/8` outside `224/3`. Private-range isolation never depends on the feed.

## Reachability

On provisioned boot, if `state/hoprd-host.env` does not exist,
`gvpn-exit-hoprd-address.service` queries `checkip.amazonaws.com`,
`api.ipify.org`, and Cloudflare trace to save `HOPRD_HOST=<IP>:9091` and
`HOPRD_ANNOUNCE=1`. The saved IP does not auto-update. Run
`sudo gvpn-exit-hoprd-address refresh` after moving a device or changing its
public IP. Announcement does not open inbound port `9091`
([open decision](roadmap.md#pending-decisions-in-the-code)).

`netprobe.sh` runs every 15 minutes and writes `state/reachability.json` with
the HTTPS-observed IPv4, read-only UPnP-IGD/NAT-PMP external IP, and heuristic
NAT class (`ok`, `cgnat`, `double_nat`, or `unknown`). `gvpn-exit-status` and
heartbeats flag drift between announced and observed IPs.

## Boot health

`greenboot` allows 3 boot attempts with a 24-hour watchdog grace. Stock DNS and
update-platform checks are disabled so offline boots stay green. Appliance
checks skip on unprovisioned devices.

| Class                         | Checks                                                                                                                                                                                   | On failure               |
| ----------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------ |
| Required                      | Firewall, data-guard, blocklist load, VPN server (no restarts), `node_exporter`, `netdata`, `sshd` within 180 s, server API ping, `wggvpn` port/mode, firewall/IPv6 rules, and HTB roots | Red boot (can roll back) |
| Required while Blokli answers | `hoprd` active within 180 s and stable for 60 s                                                                                                                                          | Red boot (can roll back) |
| Wanted                        | Default route, DNS (`hub.hoprnet.org` or `GVPN_DNS_PROBE_HOST`), Blokli, hoprd `/healthyz`, blocklist size, `netdata`, `node_exporter`                                                   | Logged only              |

Green hooks send a green heartbeat and prune obsolete snapshots. Red hooks
record the booted digest in `rejected-digests` (last 10 kept) and send a red
heartbeat. `rollback-trigger.sh` overrides greenboot's shutdown hook so a
waiting download-only update does not arm a false rollback on ordinary reboots.

## Updates

- Devices track `<GVPN_IMAGE_REPO>:<CHANNEL>` (`canary` or `stable`) and require
  a sigstore signature from `/etc/pki/containers/gvpn-exit-os.pub`. There is no
  minimum-version floor ([Phase 2](roadmap.md#phase-2)).
- Stock `bootc-fetch-apply-updates`, `rpm-ostree-countme`, and `fwupd-refresh`
  timers are masked.
- Staging timer runs hourly (+ up to 1 h): skips rejected digests, otherwise
  runs `bootc upgrade --download-only`.
- Apply timer runs at `03:00` (+ up to 2 h) and reboots only between `03:00` and
  `05:59` local time when a non-rejected update is staged and `hoprd` is not
  transitioning.
- `sudo systemctl start gvpn-exit-update-apply-now.service` applies a staged
  update immediately.
- `sudo gvpn-exit-channel switch canary|stable` switches channel safely
  ([switch channel](switch-registry.md#switch-between-canary-and-stable)).
- Staging, apply, channel switch, and `gvpn-exit-hoprd-migrate` serialize on
  `/run/gvpn-exit/update.lock`.

Never run a plain `bootc upgrade` followed by a reboot. It skips the snapshot
and ownership record, so data-guard keeps `hoprd` stopped.

## Rollback of application data

Because `/var` is shared across deployments, `update-apply.sh` snapshots
application data before reboot:

1. Stops `hoprd` and reflink-copies `/var/lib/hoprd-v5/` to
   `hoprd-v5.snapshots/<CURRENT_DIGEST>`.
2. Releases the staged deployment (`bootc upgrade --from-downloaded`).
3. Writes `data-owner-previous=<CURRENT_DIGEST>`, writes
   `data-owner=<STAGED_DIGEST>`, syncs, and reboots.

On boot, `data-guard.sh` checks the booted digest against `data-owner`:

- Matches `data-owner`: passes.
- Matches `data-owner-previous`: rollback detected. Moves the live DB to
  `hoprd-v5.rejected-<EPOCH>`, restores the snapshot, and updates `data-owner`.
- Any other mismatch or missing snapshot: fails and keeps `hoprd` stopped.

Accepted rollback loss: unredeemed tickets and `curvy-pix.redb` state written
after the pre-update snapshot are lost (channel state resyncs from Blokli). The
rejected DB is kept for 7 days but not replayed.

## Support tunnel

Support tunnels exist only on managed devices with `/etc/gvpn-exit/support.env`.
`support-tunnel.sh` runs `autossh` with a reverse forward
(`-R <SUPPORT_PORT>:127.0.0.1:22`) and strict host key pinning against
`/etc/gvpn-exit/bastion_known_hosts`.

- `enroll-tunnel.service`: uses plaintext `enroll.key` on unprovisioned devices
  with no time limit.
- `support-tunnel.service`: uses TPM-sealed `support.key` only while
  `state/support-until` is in the future and NTP is synchronized. A timer
  reconciles every 5 minutes.
- `sudo gvpn-exit-support extend <1-90> | close | status` manages the window
  (locked against concurrent timer reconciliation).

### What the support window trusts

- Privilege granted: while open, anyone with bastion access for that port
  reaches `sshd` as `gvpn` (passwordless `sudo`).
- Who can open it: local root (`finalize`, `gvpn-exit-support extend`) or
  physical access with a [recovery stick](recovery.md)
  (`state/recovery-request`).
- Limitations: the window is a root-written timestamp, not a cryptographic
  authorization. It does not protect against a compromised bastion, compromised
  operator key, or compromised local root.
- Bounds: 90-day maximum, 5-minute expiry reconciliation, NTP requirement,
  per-port bastion `permitlisten` isolation ([bastion.md](bastion.md)), and
  heartbeat visibility. LAN SSH remains separate and under local control.

## Observability and operator access

- `node_exporter` on `127.0.0.1:9100` exports systemd metrics plus textfile
  metrics (`gvpn_blocklist_*`, `hoprd_service_restarts_systemd`,
  `hoprd_watchdog_restarts_total`).
- `netdata` on `127.0.0.1:19999` (cloud and telemetry disabled, access via SSH
  port forwarding).
- `hoprd-health.sh` runs every minute: after a 15-minute startup grace and at
  least one healthy response, 3 consecutive `/healthyz` failures trigger
  `systemctl try-restart hoprd`. `hoprd-preventive-restart.timer` restarts
  `hoprd` daily at `05:00` (+ up to 1 h).
- Heartbeat (only with `fleet.env`): posts device status every 15 minutes and on
  greenboot hooks, signed with `support.key`
  (`ssh-keygen -Y verify -n gvpn-exit-heartbeat`). The fleet backend is not
  implemented yet ([roadmap](roadmap.md#fleet-and-onboarding)).
- Operator CLI tools on the device: `gvpn-exit-status`, `gvpn-exit-provision`,
  `gvpn-exit-support`, `gvpn-exit-channel`, `gvpn-exit-hoprd-address`, and
  `gvpn-exit-hoprd-migrate`. Diagnostic tools installed: `top`, `htop`, `atop`,
  `ethtool`.
