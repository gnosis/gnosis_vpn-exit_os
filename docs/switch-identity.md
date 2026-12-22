# Switch a device to a new identity and Safe

This runbook gives a provisioned device a new `hoprd` identity, Safe, node
module, and HOPR service registry entry without reinstalling the OS. The device
keeps its OS image, update channel, SSH keys, and LAN or bastion setup.

Read the full runbook before starting. Steps 1 to 4 require the old node and old
Safe and must run in order.

| Value                          | After the switch                                                         |
| ------------------------------ | ------------------------------------------------------------------------ |
| Node address and peer id       | New                                                                      |
| Safe and module                | New (the old Safe stays with its owner)                                  |
| Registry entry (`gvpn:exit`)   | New entry for the new node (step 1 removes the old entry)                |
| hoprd database and PIX state   | New and empty (step 5 keeps old data in a retired directory)             |
| WireGuard key                  | New                                                                      |
| Support SSH key                | New (admit on the bastion before reboot on managed devices)              |
| Support port, bastion, fleet   | Kept (`/etc/gvpn-exit/support.env`, `/etc/gvpn-exit/fleet.env`)          |
| Shaping overrides              | Kept (`/etc/gvpn-exit/exit.env`)                                         |
| Location                       | Supplied to `finalize` again                                             |
| Public address, uplink sample  | Kept (`hoprd-host.env`, `capacity.env`)                                  |
| Rollback to earlier deployment | Unavailable until the next OS update ([why](#rollback-after-the-switch)) |

## Before you start

You need:

- SSH access to the device as `gvpn`. On a managed device, also keep LAN access
  or a [recovery stick](recovery.md) ready because step 6 replaces the support
  key.
- A copy of the current provisioning record (`sudo gvpn-exit-provision status`
  on the device) for `<OLD_NODE_ADDRESS>` and the Blokli URL.
- The old and new Safe owner private keys (can be the same key) in a separate
  operator environment. Never place an owner key on the device. The `hopli`
  commands require a threshold-1 Safe.
- [hopli](https://github.com/hoprnet/hopli/releases) (pinned `HOPLI_VERSION` in
  [`image/versions.env`](../image/versions.env)) on the operator workstation,
  plus a Gnosis Chain RPC URL.
- Access to [Safe](https://app.safe.global/) (Gnosis Chain) to transfer funds
  out of the old Safe in step 3.
- wxHOPR and xDai for the new Safe (channels, PIX deposits, key binding, and the
  1000 wxHOPR exit registration fee in November 2026) and xDai for the new node.
- Bastion access on managed devices to admit the new support key.
- About 1 hour of planned downtime (offline from step 4 through step 9).

On the device, make sure that `sudo gvpn-exit-status` reports hoprd health `ok`.
If the old node does not start, read
[if the old node does not run](#if-the-old-node-does-not-run) first.

Do not start between 03:00 and 05:59 device local time. A staged OS update
applies in that window and reboots the device during steps 2 to 4.

## 1. Remove the old exit from the registry

Run this step first while the old node is still bound to the old Safe.
Deregistration is free (the original registration fee was burned).

On the operator workstation (paste the old Safe owner private key, then press
Enter):

```sh
read -rs PRIVATE_KEY && export PRIVATE_KEY
```

Deregister the old node and make sure that `hopli service get` returns no entry:

```sh
OLD_NODE_ADDRESS="<OLD_NODE_ADDRESS>"
hopli service deregister \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address "${OLD_NODE_ADDRESS}"
hopli service get \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address "${OLD_NODE_ADDRESS}"
```

Email `support@gnosisvpn.com` to remove `<OLD_NODE_ADDRESS>` from the client
destination list.

## 2. Redeem the tickets of the old node

On the device, write the old API token to a root-only header file and define a
session helper:

```sh
sudo sh -c 'umask 077; printf "X-Auth-Token: %s\n" \
  "$(systemd-creds decrypt --name=hoprd.api-token /var/lib/gvpn-exit/creds/hoprd.api-token.cred -)" \
  > /root/hoprd-api.header'
api() { sudo curl -fsS --max-time 60 -H @/root/hoprd-api.header "$@" && echo; }
H=http://127.0.0.1:3001/api/v4
api "$H/account/balances"
```

Request ticket redemption:

```sh
api -X POST -H 'Content-Type: application/json' -d '{}' "$H/tickets/redeem"
```

Poll until unredeemed value prints `0 wxHOPR` (if value remains after 15
minutes, continue and accept the loss):

```sh
api "$H/tickets/statistics" | jq -r .unredeemedValue
```

## 3. Empty the old Safe

An empty Safe stops the old node's strategies from reopening channels in step 4.
In [Safe](https://app.safe.global/) (or another Safe tool), transfer all wxHOPR
(`safeHopr`) and any xDai (`safeNative`) from the old Safe to the owner wallet.

On the device, wait until the balance prints `0 wxHOPR`:

```sh
api "$H/account/balances" | jq -r .safeHopr
```

## 4. Close the outgoing channels of the old node

Leave incoming channels open. On the device, read the closure grace period in
seconds, initiate closure on all open outgoing channels, and stop `hoprd`:

```sh
api "$H/node/info" | jq -r .channelClosurePeriod
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status) \(.balance)"'
for peer in $(api "$H/channels" | jq -r '.outgoing[] | select(.status == "Open") | .peerAddress'); do
  api -X DELETE "$H/channels/$peer?direction=outgoing"
done
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status)"'
sudo systemctl stop hoprd
```

Every outgoing channel must show `PendingToClose`. If any channel still shows
`Open`, run the loop again before stopping `hoprd`.

Wait 1 minute longer than `channelClosurePeriod`, then finalize closures and
stop `hoprd` again:

```sh
sudo systemctl start hoprd
until [ "$(api "$H/node/status" 2>/dev/null | jq -r .components.chain.status)" = Ready ]; do sleep 5; done
sleep 30
for peer in $(api "$H/channels" | jq -r '.outgoing[] | select(.status == "PendingToClose") | .peerAddress'); do
  api -X DELETE "$H/channels/$peer?direction=outgoing"
done
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status)"'
sudo systemctl stop hoprd
```

`DELETE` can return `404` or `422` if `hoprd` finalized the channel
automatically on startup. The last listing must print nothing. If a channel
stays `PendingToClose`, wait 1 minute and rerun the block. If a channel reopened
(`Open`), repeat step 3 and this step.

Transfer the returned stake out of the old Safe to the owner wallet as in
step 3. Keep `hoprd` stopped until step 8.

## 5. Move the old state aside on the device

This step moves old credentials, provisioning data, `hoprd` databases (including
sealed PIX state `curvy-pix.redb`), and rollback snapshots into a timestamped
retired directory.

On the device, make sure that `hoprd` prints `inactive`:

```sh
sudo systemctl is-active hoprd
```

Move the old state aside and record the printed `retired:` path:

```sh
sudo bash -euo pipefail <<'EOF'
umask 077
retired=/var/lib/gvpn-exit-retired/$(date -u +%Y%m%dT%H%M%SZ)
mkdir -p "$retired"/{creds,identity,state,hoprd-v5.snapshots}
find /var/lib/gvpn-exit/creds -mindepth 1 -maxdepth 1 -name '*.cred' -exec mv -t "$retired/creds/" {} +
find /var/lib/gvpn-exit/identity -mindepth 1 -maxdepth 1 -exec mv -t "$retired/identity/" {} +
[ ! -e /etc/hoprd-v5/hoprd.env.d/10-provisioned.env ] || mv /etc/hoprd-v5/hoprd.env.d/10-provisioned.env "$retired/hoprd-v5.env"
for f in data-owner data-owner-previous hoprd-v5-migrated hoprd-watchdog-restarts hoprd-v4-migrate.log; do
  [ ! -e "/var/lib/gvpn-exit/state/$f" ] || mv "/var/lib/gvpn-exit/state/$f" "$retired/state/"
done
[ ! -d /var/lib/hoprd-v5 ] || mv /var/lib/hoprd-v5 "$retired/hoprd-v5"
[ ! -d /var/lib/hoprd-v5.snapshots ] || find /var/lib/hoprd-v5.snapshots -mindepth 1 -maxdepth 1 -exec mv -t "$retired/hoprd-v5.snapshots/" {} +
find /var/lib -maxdepth 1 -name 'hoprd-v5.rejected-*' -exec mv -t "$retired/" {} +
[ ! -e /etc/hoprd/hoprd.env.d/10-provisioned.env ] || mv /etc/hoprd/hoprd.env.d/10-provisioned.env "$retired/hoprd-v4.env"
[ ! -d /var/lib/hoprd ] || mv /var/lib/hoprd "$retired/hoprd-v4"
[ ! -d /var/lib/hoprd.snapshots ] || mv /var/lib/hoprd.snapshots "$retired/hoprd-v4.snapshots"
echo "retired: $retired"
EOF
sudo gvpn-exit-provision status
```

`gvpn-exit-provision status` must report `unprovisioned`. If the support tunnel
drops or the device reboots before step 8, systemd will not restart the tunnel.
Connect over LAN SSH or with the recovery stick instead.

## 6. Create the new identity

On the device:

```sh
sudo gvpn-exit-provision identity
```

Record the new `<NEW_NODE_ADDRESS>`, peer id, and support public key.

On a managed device, admit the new support key on the bastion with the same
restriction and port as the old key
([onboarding one device](bastion.md#onboarding-one-device)). Keep the old key
admitted until step 9.

## 7. Create and fund the new Safe

In the operator environment, create and fund the new Safe and module for
`<NEW_NODE_ADDRESS>` by following
[create and fund the Safe](install.md#create-and-fund-the-safe). You can reuse
the funds moved out of the old Safe in steps 3 and 4.

## 8. Finalize and reboot

On a managed device, make sure that `timedatectl` shows NTP synchronized before
finalizing.

On the device, finalize provisioning:

```sh
sudo gvpn-exit-provision finalize \
  --safe-address <NEW_SAFE_ADDRESS> \
  --module-address <NEW_MODULE_ADDRESS> \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io \
  --location "<LOCATION>"
```

Do not pass `--peer-rate-kbit`, `--aggregate-kbit`, `--peer-max-octet`, or
`--fleet-url` again, because `/etc/gvpn-exit/exit.env` and `fleet.env` keep your
existing overrides.

After `finalize` succeeds, reboot:

```sh
sudo systemctl reboot
```

## 9. Make sure that the device is healthy

On a managed device, reconnect through the bastion (now using the new support
key) and remove the old support key from the bastion.

On the device, run `sudo gvpn-exit-status` and follow
[check the device](install.md#check-the-device). Expect `hoprd` health to show
`WARN` for a few minutes while the new node binds and announces itself.

## 10. Register the new exit

Once `sudo gvpn-exit-status` reports hoprd health `ok`, follow
[register the exit](install.md#register-the-exit) using `<NEW_NODE_ADDRESS>`.

## 11. Clean up

1. On the device, remove the temporary API header file:

```sh
sudo rm -f /root/hoprd-api.header
```

2. If late tickets redeem into the old Safe, transfer them out with the old Safe
   owner key.
3. Once no funds remain due to the old Safe, delete the retired directory on the
   device:

```sh
sudo rm -rf /var/lib/gvpn-exit-retired/<TIMESTAMP>
```

The old Safe and module stay deployed at no cost. Unspent xDai on the old node
address stays there because only the old sealed key can spend it. Unswept PIX
value from the old node is not recovered by this runbook.

## Rollback after the switch

Do not run `bootc rollback` until after the next OS update. Step 5 removed the
old snapshots and `data-owner-previous` so the new identity never boots on the
old database. After the next OS update takes a fresh snapshot, rollbacks work
normally ([updates](architecture.md#updates)).

## If the old node does not run

Steps 2 to 4 need the old node, but step 1 does not. If the old node cannot
start:

1. Complete step 1 to deregister the old exit.
2. Empty the old Safe as in step 3.
3. Run `sudo systemctl stop hoprd` on the device and continue from step 5.

Stake in open outgoing channels stays locked and unredeemed tickets are lost.
