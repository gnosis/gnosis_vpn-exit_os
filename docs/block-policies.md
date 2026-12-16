# Block policies

How an operator blocks more traffic from VPN clients: BitTorrent, outbound mail
or extra IP lists. The FireHOL baseline blocklist is always on. A block policy
is a named rule set on top of it. You turn one on or off with one command, and
the choice stays across updates and rollbacks.

You need a `gvpn` login on the device ([local access](local-access.md), or the
support bastion on a managed device). Every command runs with `sudo`.

## The policies

| Policy              | What it blocks                                                                                              | Side effects                                         |
| ------------------- | ----------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- |
| `bittorrent`        | Unencrypted BitTorrent: peer handshakes, DHT and tracker requests                                           | Encrypted peers and HTTPS trackers still pass        |
| `smtp`              | Outbound mail to TCP port 25                                                                                | None for clients that send mail through port 587     |
| `tor-default-exit`  | TCP ports of mail, Usenet, Windows shares and old file sharing, as the Tor default exit policy rejects them | Usenet and mail through port 25 break. On by default |
| `windows-shares`    | Windows RPC, NetBIOS and SMB: TCP 135, 139, 445 and UDP 137, 138                                            | Clients cannot reach file shares across the internet |
| `firehol-webclient` | Malware, botnet control and ransomware hosts from the FireHOL webclient list                                | The list is fetched twice a day                      |
| `reduced-exit`      | Every port outside the Tor reduced exit policy                                                              | Games, VoIP and services on uncommon ports break     |

`tor-default-exit` is on when you install or update the device. Every other
policy is off until you enable it. If your clients need Usenet or mail through
port 25, disable `tor-default-exit`. The device keeps that choice across
updates.

To stop BitTorrent as far as an exit can, enable both `bittorrent` and
`reduced-exit`. `bittorrent` alone cannot see encrypted peers.

The Spamhaus DROP list is not a policy. The FireHOL baseline blocklist already
contains all of it.

## Show the policies

```sh
sudo gvpn-exit-policy list
sudo gvpn-exit-policy show bittorrent
```

`list` shows each policy, whether it is on, and whether the firewall holds it.
`LOADED NO` means that the policy is on but not enforced. `SOURCE missing` means
that the policy is on, but this image has no file for it, for example after a
rollback to an image with an older catalog. The section about problems below
tells what to do.

## Turn a policy on or off

```sh
sudo gvpn-exit-policy enable bittorrent
sudo gvpn-exit-policy disable bittorrent
```

The change applies at once. The device checks only what clients send. An IP list
or a port policy also stops connections that are already open, at the next
packet the client sends. `bittorrent` checks only the first 8 packets of a TCP
connection, so it stops new TCP connections only. Its UDP rules check every
packet. When you enable an IP list, the device fetches it first. If the fetch
fails, the policy loads with an empty list and the refresh timer tries again at
03:00 and 15:00.

## Add your own policy

1. Write a file named `NAME.policy`. The name has at most 20 characters: `a-z`,
   `0-9` and `-`, and does not start with `-`.
2. Copy the file to the device.
3. Install it: `sudo gvpn-exit-policy add NAME.policy`. The command checks the
   file and installs nothing when it is invalid.
4. Turn it on: `sudo gvpn-exit-policy enable NAME`.

A policy with the name of a catalog policy replaces that catalog policy. To
delete a custom policy, run `sudo gvpn-exit-policy remove NAME`.

This example blocks IRC:

```text
format 1
description IRC
default off
block-ports tcp 6660:6669,6697
```

This example blocks the networks on an IP list that you choose:

```text
format 1
description Networks on our own abuse list
default off
feed https://lists.example.org/abuse.netset
min-entries 50
max-entries 20000
max-coverage-pct 1
```

The feed is a text file with one IPv4 address or CIDR per line. Text after `;`
or `#` is a comment. The device ignores IPv6 entries and prefixes shorter than
`/8`. Choose the bounds from the list as it is today. A fetched list with fewer
than `min-entries` or more than `max-entries` entries, or one that covers more
than `max-coverage-pct` percent of IPv4, does not replace the last good list.
Without these lines the bounds are 1 to 65536 entries and 25% of IPv4. When you
enable the policy, the device fetches the list once. After that, the refresh
timer fetches it at 03:00 and 15:00.

The directives:

| Directive                         | Meaning                                                                             |
| --------------------------------- | ----------------------------------------------------------------------------------- |
| `format 1`                        | Required. The file format version                                                   |
| `description TEXT`                | One line that `list` shows                                                          |
| `default on\|off`                 | Whether the policy is on without an operator choice                                 |
| `feed URL`                        | An https URL of an IPv4 list, one address or CIDR per line. Repeatable              |
| `min-entries N`, `max-entries N`  | The size a fetched list must have to replace the last good one; min at most max     |
| `max-coverage-pct N`              | The largest share of IPv4 a list may block                                          |
| `block-ports tcp\|udp PORTS`      | Block these destination ports: `25`, `6881:6889`, comma-separated, no leading zeros |
| `allow-ports-only tcp\|udp PORTS` | Block every other destination port of that protocol                                 |
| `match-hex tcp\|udp "PATTERN"`    | Block a payload pattern at the start of a flow. Text and `\|hex bytes\|`            |

A protocol is either blocked by port or allowed by port in one policy, not both.
Lines that start with `#` are comments.

## Where the choices are stored

The choices are in `/var/lib/gvpn-exit/policies/policies.conf`, custom policies
in `/var/lib/gvpn-exit/policies/custom.d/`. Every deployment reads the same
files, so an update and a rollback keep them. Do not edit the files by hand. Use
the command, which writes them safely and applies the change.

## When a policy is not loaded

The exit keeps serving when a policy cannot load. `gvpn-exit-status` then shows
a FAIL line for it.

1. Read the reason: `journalctl -t gvpn-policy.sh -b`. It holds the result of
   every load: at boot, when the firewall restarts, and after each
   `gvpn-exit-policy` change.
2. If the reason is `invalid`, fix the custom file and install it again with
   `add`.
3. If the reason is `the firewall refused its rules`, the image's kernel does
   not support a match the policy uses. Report it with the output of
   `gvpn-exit-policy list`.
4. Load the policies again: `sudo gvpn-exit-policy apply`.
