# Switch a device to a new identity and Safe

This runbook gives a provisioned device a new hoprd identity and a new Safe and
module. It also replaces the exit entry of the device in the HOPR service
registry. The device keeps its image, its update channel, its operator SSH keys
and its LAN and bastion setup. You do not install the device again, and the disk
keeps its data.

No single command does the switch. The runbook uses the provisioning tool
(`gvpn-exit-provision`), the hoprd API on the device and `hopli` in the operator
environment. Before you start, read the whole runbook once.

`gvpn-exit-provision identity` creates more than the hoprd identity. It also
creates a new identity password, API token, WireGuard key and support SSH key.
After the switch, the device has these values:

| Value                          | After the switch                                                       |
| ------------------------------ | ---------------------------------------------------------------------- |
| Node address and peer id       | New                                                                    |
| Safe and module                | New. The old Safe stays with its owner.                                |
| Registry entry (`gvpn:exit`)   | New entry for the new node address. Step 1 removes the old entry.      |
| hoprd database and PIX state   | New and empty. Step 5 keeps the old ones in a retired directory.       |
| WireGuard key                  | New. Clients get it from the server in each session.                   |
| Support SSH key                | New. A managed device needs it on the bastion before the reboot.       |
| Support port, bastion, fleet   | Kept (`/etc/gvpn-exit/support.env`, `/etc/gvpn-exit/fleet.env`)        |
| Shaping overrides              | Kept (`/etc/gvpn-exit/exit.env`)                                       |
| Location                       | You give it to `finalize` again                                        |
| Public address, uplink sample  | Kept (`hoprd-host.env`, `capacity.env` in `/var/lib/gvpn-exit/state`)  |
| Rollback to earlier deployment | Not possible until the next update ([why](#rollback-after-the-switch)) |

The steps in order:

1. Remove the old exit from the registry.
2. Redeem the tickets of the old node.
3. Empty the old Safe.
4. Close the outgoing channels of the old node.
5. Move the old state aside on the device.
6. Create the new identity.
7. Create and fund the new Safe.
8. Finalize and reboot.
9. Make sure that the device is healthy.
10. Register the new exit.
11. Clean up.

Steps 1 to 4 need the old node and the old Safe. Do them in this order. The
registry accepts a change to an entry only from the Safe that the node is bound
to. Channels close only through the node that opened them.

## Before you start

You need:

- SSH access to the device as `gvpn`, on the LAN or through the support tunnel.
  On a managed device, also keep LAN access or a [recovery stick](recovery.md)
  ready. Step 6 replaces the key of the support tunnel.
- The old provisioning record, from `sudo gvpn-exit-provision status`. Keep a
  copy. Step 1 uses its `node_address`, and step 8 uses its `blokli_url`.
- The owner key of the old Safe and the owner key of the new Safe, in the
  operator environment. They can be the same key. Never put an owner key on the
  device. The `hopli` commands sign for a Safe with one owner and threshold 1,
  as `hopli safe-module create` makes it.
- `hopli` in the release that `image/versions.env` pins (`HOPLI_VERSION`), in
  the operator environment, and a Gnosis Chain RPC URL.
- A way to sign a transaction from the old Safe with its owner key, for example
  the Safe web interface (app.safe.global, Gnosis Chain). Step 3 uses it.
- wxHOPR and xDai for the new Safe and the new node. The new Safe needs wxHOPR
  for the channels and PIX deposits of the node. On its first start, the node
  also pays its key-binding fee in wxHOPR from the Safe. Step 10 burns the
  registration fee from the Safe (1000 wxHOPR in November 2026). The new node
  needs xDai for its own transactions.
- On a managed device, access to the bastion to admit a new support key.
- About one hour in which the exit can be offline. The exit is offline from step
  4 until the end of step 9.

Make sure that the old node runs. On the device, `sudo gvpn-exit-status` must
report hoprd health `ok`. If the old node does not start anymore, read
[if the old node does not run](#if-the-old-node-does-not-run) first.

Do not start between 03:00 and 05:59 device local time. A staged update applies
in that window, and it reboots the device during steps 2 to 4.

## 1. Remove the old exit from the registry

In the operator environment, with the owner key of the old Safe:

```sh
read -rs PRIVATE_KEY && export PRIVATE_KEY   # owner key of the old Safe; hopli reads PRIVATE_KEY
hopli service deregister \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address 0xOLDNODE
hopli service get \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address 0xOLDNODE
```

`0xOLDNODE` is the `node_address` of the old record. `hopli service get` must
not log the old entry anymore. Deregistration is free. The registry does not
return the registration fee, because it burned the fee at registration.

Do this step first. Only the Safe that the node is bound to can remove the
entry. If the old Safe releases the node first, nobody can remove the entry, and
clients still find an exit that does not answer.

Then ask the Gnosis VPN project, through support@gnosisvpn.com, to remove the
old node address from the client destination list.

## 2. Redeem the tickets of the old node

The steps on the device use the hoprd API on `127.0.0.1:3001`. On the device,
write the API token of the old node into a header file that only root can read.
Then define a short helper for the session. The helper fails when `curl` fails:

```sh
sudo sh -c 'umask 077; printf "X-Auth-Token: %s\n" \
  "$(systemd-creds decrypt --name=hoprd.api-token /var/lib/gvpn-exit/creds/hoprd.api-token.cred -)" \
  > /root/hoprd-api.header'
api() { sudo curl -fsS --max-time 60 -H @/root/hoprd-api.header "$@" && echo; }
H=http://127.0.0.1:3001/api/v4
api "$H/account/balances"
```

The last command prints the balances of the node (`native`) and of the old Safe
(`safeHopr`, `safeNative`). If it fails with `401`, the header file is wrong.

A redeemed ticket pays into the old Safe. Request the redemption of all tickets.
Then run the second command again until it prints `0 wxHOPR`:

```sh
api -X POST -H 'Content-Type: application/json' -d '{}' "$H/tickets/redeem"
api "$H/tickets/statistics" | jq -r .unredeemedValue
```

The node redeems in the background. Each redemption is one transaction, so it
can take some minutes. If value stays unredeemed after 15 minutes, continue.
That value is lost with the old node.

## 3. Empty the old Safe

While the old Safe holds wxHOPR, the strategies of the old node use it. They
open and top up channels and they pay PIX deposits. An empty Safe stops them, so
the channels that step 4 closes stay closed.

With the owner key of the old Safe, transfer all its wxHOPR (`safeHopr`) to that
owner. If `safeNative` is not zero, transfer that xDai too. Use the Safe web
interface or another tool that signs a Safe transaction. The new Safe does not
exist yet. The funds go into the new Safe in step 7. Then, on the device, make
sure that the Safe is empty:

```sh
api "$H/account/balances" | jq -r .safeHopr   # 0 wxHOPR, after the transaction is mined
```

## 4. Close the outgoing channels of the old node

An outgoing channel holds the stake of the old Safe. When the channel closes,
its stake returns to the old Safe. An incoming channel holds the stake of its
counterparty. Leave incoming channels open.

A channel closes in two transactions: one that starts the closure and one that
finalizes it after the closure grace period. The node reports the grace period
in seconds as `channelClosurePeriod`. hoprd stays stopped during the grace
period, so its strategies cannot open a new channel.

On the device, run this block. It prints the grace period and the outgoing
channels, starts the closure of each open channel, and stops hoprd:

```sh
api "$H/node/info" | jq -r .channelClosurePeriod
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status) \(.balance)"'
for peer in $(api "$H/channels" | jq -r '.outgoing[] | select(.status == "Open") | .peerAddress'); do
  api -X DELETE "$H/channels/$peer?direction=outgoing"
done
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status)"'   # every one PendingToClose
sudo systemctl stop hoprd
```

Each `DELETE` prints a transaction receipt. If a channel still shows `Open`, run
the loop again before you stop hoprd. The exit is offline from here on.

Wait one minute longer than the grace period. Then run the next block. It starts
hoprd and waits until the chain connector of the node reports `Ready`. Then it
finalizes the closures and stops hoprd:

```sh
sudo systemctl start hoprd
until [ "$(api "$H/node/status" 2>/dev/null | jq -r .components.chain.status)" = Ready ]; do sleep 5; done
sleep 30   # the node loads its channels after the chain connector is ready
for peer in $(api "$H/channels" | jq -r '.outgoing[] | select(.status == "PendingToClose") | .peerAddress'); do
  api -X DELETE "$H/channels/$peer?direction=outgoing"
done
api "$H/channels" | jq -r '.outgoing[] | "\(.peerAddress) \(.status)"'
sudo systemctl stop hoprd
```

The node also finalizes closures on its own after it starts, so a `DELETE` can
fail with `404` or `422`. The last listing decides. It must print nothing,
because the listing omits closed channels. Blokli can show a finalized channel
as `PendingToClose` for a block or two. If a channel shows `PendingToClose`,
wait one minute, then run the block again. If a channel shows `Open`, the
strategy opened it with stake that returned to the Safe. Do step 3 and this step
again for that channel.

The returned stake is in the old Safe. Transfer it to the owner, as in step 3.
hoprd stays stopped until step 8.

## 5. Move the old state aside on the device

`gvpn-exit-provision identity` refuses to replace an identity, and `finalize`
runs only once. This step moves the old identity, the provisioning record and
the hoprd data into one retired directory, so that both commands run again.

The retired directory keeps the old state, because you can still need it:

- The sealed credentials of the old node. Only the TPM of this device can
  decrypt them.
- The old hoprd database, with the PIX state of the old node (`curvy-pix.redb`).
  That state is sealed with the old identity password. It is the only copy of
  PIX value that the old node did not sweep into its Safe yet.
- The snapshots of the old database, and the copies of it that a rollback set
  aside (`/var/lib/hoprd-v5.rejected-*`). A rollback must never restore them
  under the new identity.

On the device, with hoprd stopped, run the block below. Every move in it skips a
path that does not exist. If the block stops halfway, run it again. It then
moves what is left into a second retired directory.

```sh
sudo systemctl is-active hoprd   # must print inactive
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
# Only on a device that was migrated from hoprd v4: its v4 files name the old identity too.
[ ! -e /etc/hoprd/hoprd.env.d/10-provisioned.env ] || mv /etc/hoprd/hoprd.env.d/10-provisioned.env "$retired/hoprd-v4.env"
[ ! -d /var/lib/hoprd ] || mv /var/lib/hoprd "$retired/hoprd-v4"
[ ! -d /var/lib/hoprd.snapshots ] || mv /var/lib/hoprd.snapshots "$retired/hoprd-v4.snapshots"
echo "retired: $retired"
EOF
sudo gvpn-exit-provision status   # unprovisioned
```

Record the retired path that the block prints.

The device is unprovisioned. Active services continue with the credentials that
they loaded at their start. The support tunnel keeps its session with the old
key. hoprd, the VPN server and updates do not start until step 8 writes the
`provisioned` marker again.

If the support tunnel stops before step 8, systemd does not start it again. A
managed device then has no support tunnel. The same is true if the device
reboots before step 8. In both cases, connect to the device from the LAN or with
the recovery stick.

## 6. Create the new identity

On the device:

```sh
sudo gvpn-exit-provision identity
```

The command prints the new node address, peer id and support public key. Keep
them with the old record.

On a managed device, admit the new support key on the bastion
([onboarding one device](bastion.md#onboarding-one-device)). Use the same
restriction and the same port as for the old key. Keep the old key admitted
until step 9. The support tunnel uses the new key from its next start on. That
is the reboot in step 8, or an earlier restart of the tunnel.

## 7. Create and fund the new Safe

In the operator environment, with the owner key of the new Safe, create the Safe
and module for the new node address. This is the same command as in a new
installation ([unmanaged step 6](install-unmanaged.md#6-provision-the-node)):

```sh
read -rs PRIVATE_KEY && export PRIVATE_KEY   # owner key of the new Safe
hopli safe-module create \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --node-address 0xNEWNODE \
  --allowance 1000000 \
  --hopr-amount WXHOPR --native-amount XDAI
```

`0xNEWNODE` is the node address that step 6 printed. `--allowance` sets how much
wxHOPR the HOPR channels contract can take from the new Safe for the channels of
the node: 1,000,000 wxHOPR, given in whole tokens. `--hopr-amount` moves wxHOPR
from the owner key into the new Safe. It can include the funds that steps 3 and
4 moved out of the old Safe. Include the registration fee for step 10.
`--native-amount` sends xDai to the new node. The command prints `safe 0x...`
and `node_module 0x...`.

## 8. Finalize and reboot

On a managed device, make sure that the clock is NTP-synchronized
(`timedatectl`). `finalize` opens a support window and fails without a
synchronized clock. Then, on the device:

```sh
sudo gvpn-exit-provision finalize \
  --safe-address 0xNEWSAFE --module-address 0xNEWMODULE \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io \
  --location "Berlin, DE"
sudo systemctl reboot   # only after finalize succeeded
```

Give the same location as before, or the new one. Do not give the shaping flags
(`--peer-rate-kbit`, `--aggregate-kbit`, `--peer-max-octet`) or `--fleet-url`
again. `finalize` appends shaping flags to `/etc/gvpn-exit/exit.env`, which
still holds the earlier ones, and it keeps `fleet.env`. On a managed device,
`finalize` takes the support port and the bastion from `support.env` and opens a
support window of 90 days (`--support-days N` changes it).

On its first start, hoprd binds the new node to the new Safe and announces the
node on chain.

## 9. Make sure that the device is healthy

On a managed device, connect through the bastion as before. The support tunnel
uses the new key. Then remove the old support key from the bastion.

On the device:

```sh
sudo gvpn-exit-status
```

The provisioning record must show the new node address, Safe and module.
Everything else is as in a new installation
([managed step 7](install-managed.md#7-check-the-device),
[unmanaged step 7](install-unmanaged.md#7-check-the-device)). hoprd health can
show WARN for some minutes while the new node binds and announces itself.

## 10. Register the new exit

When `gvpn-exit-status` reports hoprd health `ok`, register the new node. Before
that, `hopli` stops with
`node ... is not bound to a safe in the node-safe registry`.

In the operator environment, with the owner key of the new Safe:

```sh
cat > gvpn-exit.json <<'EOF'
{"version":1,"gnosis_vpn_server":"172.30.0.1:8000","wireguard_server":"172.30.0.1:51820","meta":{"name":"GVPN-DE-1","location":"Berlin","flag":"DE"}}
EOF
read -rs PRIVATE_KEY && export PRIVATE_KEY   # owner key of the new Safe, unless still set
hopli service register \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address 0xNEWNODE \
  --metadata-file gvpn-exit.json
hopli service get \
  --network piz-palu-prod \
  --provider-url https://rpc.gnosischain.com \
  --service-type gvpn:exit \
  --node-address 0xNEWNODE      # logs "Service entry" with the metadata in hex
```

Keep `version`, `gnosis_vpn_server` and `wireguard_server` exactly as shown. A
client skips an entry without them or with another `version`. `meta` holds the
labels that clients show: a name for the exit, its location and the two-letter
country code. Use the labels of the old entry, or new ones. Registration burns
the registration fee from the new Safe.

## 11. Clean up

1. On the device, delete the API header file of the old node:
   `sudo rm -f /root/hoprd-api.header`.
2. If tickets of the old node redeem late, the value arrives in the old Safe.
   Transfer it with the owner key of the old Safe.
3. Keep the retired directory until nothing more is due to the old Safe. Then
   delete it: `sudo rm -rf /var/lib/gvpn-exit-retired/<timestamp>`.

The old Safe and its module stay deployed, and the old node stays bound to the
old Safe. They cost nothing. The xDai on the old node address stays there,
because only the old node key can move it. The retired directory holds that key,
sealed to the TPM. This runbook does not recover PIX value that the old node did
not sweep.

## Rollback after the switch

Do not run `bootc rollback` after the switch. The previous deployment has no
database snapshot of the new node, so the data guard keeps hoprd stopped and the
required boot check fails.

Step 5 moved the snapshots of the old database aside and removed the record of
the previous deployment (`data-owner-previous`). This is intentional: the new
identity must never start on the database of the old one. The next update takes
a snapshot of the new database before it reboots. From then on, a rollback works
as usual ([updates](architecture.md#updates)).

## If the old node does not run

Steps 2 to 4 need the old node. Step 1 does not need it: the owner of the old
Safe can remove the entry while the old node is bound to the old Safe. If the
old node does not start anymore:

1. Do step 1.
2. Transfer the balance of the old Safe to its owner, as in step 3.
3. Stop hoprd (`sudo systemctl stop hoprd`) and continue with step 5.

The stake in the outgoing channels of the old node stays locked. Unredeemed
tickets are lost. The retired directory keeps the old identity, sealed to the
TPM of this device.
