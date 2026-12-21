# Migrate a device from hoprd v4 to v5

The image runs `hoprd` 5.0.8 on every device. A device updated from hoprd v4
boots green, but `hoprd.service` stays stopped until
`/etc/hoprd-v5/hoprd.env.d/10-provisioned.env` exists. This prevents v5
strategies from using the old Safe before you close v4 channels and move funds.

## Before you start

Make sure that you have:

- SSH access to the updated device (LAN SSH or support tunnel).
- The old node address from `sudo gvpn-exit-provision status`.
- A new Safe and node module on `piz-palu-prod` created for that node address
  with [hopli](https://github.com/hoprnet/hopli/releases) `safe-module create`
  ([create and fund the Safe](install.md#create-and-fund-the-safe)). The helper
  makes sure on chain that the module is enabled on the new Safe and includes
  this node.
- The new Safe address in EIP-55 checksum form (mixed case). The helper refuses
  all-lowercase or invalid checksums. To format an address on the device (or
  with [Foundry](https://getfoundry.sh/) `cast`), run
  `cast to-check-sum-address <ADDRESS>`.
- xDai on the node address to pay for v4 ticket redemption and channel closure.
- The old Safe owner private key with xDai for gas, stored in a root-only
  keystore on the device
  ([prepare key and RPC files](#put-the-owner-key-and-the-rpc-url-on-the-device)).
  The helper supports threshold-1 Safes only. For multi-owner Safes, see
  [if the old Safe has more than one owner](#if-the-old-safe-has-more-than-one-owner).
- A Gnosis Chain HTTPS RPC URL in a root-only file
  ([prepare key and RPC files](#put-the-owner-key-and-the-rpc-url-on-the-device)).
- The v5 Blokli URL: `https://blokli.piz-palu.gnosisvpn.io`.

Do not reuse the old Safe and module unless you deliberately accept running v5
on the v4 module. If `--safe-address` equals the old Safe, the helper closes
channels, skips the transfer, and requires neither the keystore nor the RPC URL.

## What the helper does

Before changing anything, `gvpn-exit-hoprd-migrate` acquires the OS update lock
and makes sure that the Blokli URL, owner key, RPC endpoint, and Safe/module
pair are valid. Then it:

1. Stops `hoprd.service` and decrypts the sealed v4 credentials into a private
   `/run` directory.
2. Starts the bundled `/usr/libexec/gvpn-exit/hoprd-v4` on `/var/lib/hoprd` (API
   on `127.0.0.1:3101`, p2p on `127.0.0.1:9191`).
3. Waits for v4 startup (up to 90 s), waits 30 s to load channels, waits for the
   chain connector `Ready` state (up to 120 s), redeems all v4 tickets (up to
   300 s), closes outgoing channels, waits the closure grace period (default 330
   s), finalizes closures, and stops `hoprd-v4`.
4. Transfers the full wxHOPR balance of the old Safe (and xDai with `--native`)
   to the new Safe via one owner-signed Safe transaction, then makes sure that
   the old Safe balance is zero.
5. Writes `/etc/hoprd-v5/hoprd.env.d/10-provisioned.env`, updates
   `provisioning.json`, and writes `state/hoprd-v5-migrated`.
6. Starts `hoprd.service` on v5 and watches it for 60 s.

Only outgoing channels hold this node's stake. Incoming channels are left alone.
The old sealed credentials (`creds/hopr.id.cred`) and
`/etc/hoprd/hoprd.env.d/10-provisioned.env` are never modified. Every step is
idempotent and safe to repeat if interrupted.

## Put the owner key and the RPC URL on the device

The helper uses a `cast` keystore and a file for the RPC URL so neither secret
appears in command arguments (`cast` is preinstalled on the device and in the
devshell via [Foundry](https://getfoundry.sh/)).

On the device, import the old Safe owner key (enter the private key and a new
keystore password when prompted):

```sh
sudo cast wallet import old-safe-owner --interactive --keystore-dir /root/keystores
```

Write the keystore password (type the password, press Enter, then `Ctrl-D`):

```sh
sudo sh -c 'umask 077; cat > /root/old-safe-owner.password'
```

Write the Gnosis Chain RPC URL (paste the URL, press Enter, then `Ctrl-D`):

```sh
sudo sh -c 'umask 077; cat > /root/gnosis-rpc.url'
```

If your RPC endpoint contains no API key, you can pass
`--provider-url <RPC_URL>` directly instead. Delete all three files after the
migration succeeds.

## Run it

The migration takes at least 7 minutes and takes the exit offline during the
run. It holds the OS update lock so maintenance reboots wait for it.

On the device, inspect current migration status:

```sh
sudo gvpn-exit-hoprd-migrate status
```

Run the migration as a transient systemd unit so a dropped SSH session does not
interrupt it:

```sh
sudo systemd-run --unit=gvpn-hoprd-migrate --collect \
  gvpn-exit-hoprd-migrate migrate \
  --safe-address <NEW_SAFE_ADDRESS> \
  --module-address <NEW_MODULE_ADDRESS> \
  --provider-url-file /root/gnosis-rpc.url \
  --safe-owner-keystore /root/keystores/old-safe-owner \
  --safe-owner-password-file /root/old-safe-owner.password \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io
```

Follow the logs until it prints `Migration complete` (or `ERROR`):

```sh
sudo journalctl -fu gvpn-hoprd-migrate
```

Optional flags for `migrate`:

| Flag                           | Purpose                                                                                    |
| ------------------------------ | ------------------------------------------------------------------------------------------ |
| `--native`                     | Also transfer xDai from the old Safe to the new Safe                                       |
| `--forfeit-tickets`            | Continue closing channels even if ticket value stays unredeemed                            |
| `--wait <SECONDS>`             | Override the channel closure wait (`330` default, `0` skips wait)                          |
| `--v4-start-timeout <SECONDS>` | Override the v4 startup timeout (`90` default)                                             |
| `--v4-blokli-url <URL>`        | Use another Blokli endpoint for the v4 cleanup node only                                   |
| `--hopr-token <ADDRESS>`       | Override the wxHOPR token address on non-production chains                                 |
| `--skip-v4-cleanup`            | Skip starting `hoprd-v4` ([if the v4 node does not start](#if-the-v4-node-does-not-start)) |

Notes:

- `--blokli-url` is required until
  `/etc/hoprd-v5/hoprd.env.d/10-provisioned.env` exists. The v4 Blokli URL is
  never reused for v5.
- If the moved wxHOPR is lower than expected, run `close-v4-channels`,
  `move-v4-safe-funds`, and `configure-v5`
  ([separate steps](#if-you-want-separate-steps)).
- If ticket value stays unredeemed after the wait, rerun the same command to
  keep redeeming, or pass `--forfeit-tickets`.

## If a run fails or is interrupted

Run the same `migrate` command again. Any failed or interrupted run stops
`hoprd-v4` and wipes decrypted credentials. When `hoprd-v4` ran, its log stays
at `/var/lib/gvpn-exit/state/hoprd-v4-migrate.log` (root only) until a run
succeeds.

If the run ends with `hoprd.service did not stay up`, funds already moved and
the v5 file was written. Inspect `journalctl -u hoprd` and fix the configuration
with `configure-v5`.

## If the v4 node does not start

If the helper reports `v4 hoprd did not start` or `did not become ready`:

1. Read `/var/lib/gvpn-exit/state/hoprd-v4-migrate.log`.
2. Make sure that the node address holds xDai for closing transactions.
3. Retry with `--v4-start-timeout <SECONDS>` or `--v4-blokli-url <URL>` if the
   old Blokli endpoint stopped responding.

If `hoprd-v4` still cannot start, bring v5 online by adding `--skip-v4-cleanup`
to the `migrate` command above. Stake in open v4 channels and unredeemed v4
tickets stay behind until you later run `close-v4-channels`,
`move-v4-safe-funds`, and `configure-v5`.

## If the old Safe has more than one owner

Run the migration in three separate steps:

1. On the device, close v4 channels (needs neither keystore nor RPC URL):

```sh
sudo gvpn-exit-hoprd-migrate close-v4-channels
```

2. Move the old Safe's wxHOPR to `<NEW_SAFE_ADDRESS>` with the Safe owners in
   [Safe](https://app.safe.global/).
3. On the device, write the v5 configuration and start hoprd:

```sh
sudo gvpn-exit-hoprd-migrate configure-v5 \
  --safe-address <NEW_SAFE_ADDRESS> \
  --module-address <NEW_MODULE_ADDRESS> \
  --provider-url-file /root/gnosis-rpc.url \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io
```

## If you want separate steps

Each command stops `hoprd.service`. `close-v4-channels` and `move-v4-safe-funds`
leave `hoprd` stopped. `configure-v5` starts it again.

Close v4 channels on the device:

```sh
sudo gvpn-exit-hoprd-migrate close-v4-channels
```

Move funds from the old Safe on the device (add `--native` to include xDai):

```sh
sudo gvpn-exit-hoprd-migrate move-v4-safe-funds \
  --to <NEW_SAFE_ADDRESS> \
  --provider-url-file /root/gnosis-rpc.url \
  --safe-owner-keystore /root/keystores/old-safe-owner \
  --safe-owner-password-file /root/old-safe-owner.password
```

Write the v5 configuration and start hoprd on the device (`--provider-url-file`
is optional, but enables on-chain Safe/module verification):

```sh
sudo gvpn-exit-hoprd-migrate configure-v5 \
  --safe-address <NEW_SAFE_ADDRESS> \
  --module-address <NEW_MODULE_ADDRESS> \
  --provider-url-file /root/gnosis-rpc.url \
  --blokli-url https://blokli.piz-palu.gnosisvpn.io
```

## Check the result

On the device, inspect service health and delete the temporary secret files:

```sh
sudo gvpn-exit-status
sudo systemctl status hoprd
sudo rm -f /root/gnosis-rpc.url /root/old-safe-owner.password /root/keystores/old-safe-owner
```

On the device or operator workstation, inspect the Safe on chain with
[hopli](https://github.com/hoprnet/hopli/releases) (use a public RPC URL without
an API key, because CLI arguments are visible to local processes):

```sh
sudo hopli safe-module check-safe \
  --provider-url https://rpc.gnosischain.com \
  --safe-address <NEW_SAFE_ADDRESS>
```

The node address does not change, so it stays on the GnosisVPN client
destination list.

## Rollback

Rolling back to the last v4 OS deployment restores the v4 database snapshot and
starts `hoprd` v4. Because the old Safe is now empty and its channels are
closed, a rolled-back device does not earn until migrated forward again. The v5
data and snapshot stay on disk.
