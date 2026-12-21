# Support bastion

A support bastion is required only for
[managed devices](install.md#choose-your-setup). Unmanaged devices need no
bastion ([local access](local-access.md)).

Each managed device opens an outbound reverse SSH tunnel
(`-R <SUPPORT_PORT>:127.0.0.1:22`) to your bastion, so the site needs no inbound
port. Any host running OpenSSH `sshd` that both devices and operators can reach
works as a bastion. `tests/integration/bastion.sh` provides a throwaway bastion
for local testing.

## What the device needs from you

Provide these four inputs when building a managed installer
([prepare the bastion](install-managed.md#1-prepare-the-bastion)):

| Input                      | Description                                                                              |
| -------------------------- | ---------------------------------------------------------------------------------------- |
| `GVPN_BASTION`             | `<BASTION_USER>@<BASTION_HOST>`, or `ssh://<BASTION_USER>@<BASTION_HOST>:<BASTION_PORT>` |
| `GVPN_SUPPORT_PORT`        | Unique loopback port on the bastion for this device (`1024-65535`)                       |
| `GVPN_ENROLL_KEY`          | Path to the per-device enrollment private key (embedded into the ISO)                    |
| `GVPN_BASTION_KNOWN_HOSTS` | Path to a `known_hosts` file containing the bastion's pinned SSH host key                |

## A minimal bastion

Create one unprivileged account (`gvpn-bastion`, no shell or `sudo`) and run a
dedicated `sshd` instance so it does not change the host's main SSH policy.

On the bastion, write `/etc/ssh/sshd_gvpn_bastion_config`:

```text
Port <BASTION_PORT>
ListenAddress 0.0.0.0
HostKey /etc/ssh/ssh_host_ed25519_key
PidFile /run/sshd-gvpn-bastion.pid
AuthorizedKeysFile /etc/ssh/gvpn-bastion/%u/authorized_keys
AllowUsers gvpn-bastion
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
AllowAgentForwarding no
AllowTcpForwarding yes
GatewayPorts no
X11Forwarding no
PermitTTY no
ClientAliveInterval 30
ClientAliveCountMax 3
```

Key directives:

- `ClientAliveInterval 30` and `ClientAliveCountMax 3`: drop dead tunnels within
  about 90 seconds so a rebooted device can rebind its port. Wait more than 30
  seconds between retries to a dead port, because active traffic resets the idle
  check.
- `GatewayPorts no`: keep all reverse forwards bound to `127.0.0.1` only.
- `AllowTcpForwarding yes`: allow forwarding at the server level. Per-key
  restrictions narrow each key below.

Restrict every device key in
`/etc/ssh/gvpn-bastion/gvpn-bastion/authorized_keys` to its own reverse port:

```text
restrict,port-forwarding,permitopen="localhost:1",permitlisten="localhost:<SUPPORT_PORT>",command="false" <DEVICE_PUB_KEY>
```

- `permitlisten` must use `localhost` (not `127.0.0.1`), matching what `ssh -R`
  requests.
- `permitopen="localhost:1"` blocks local (`-L`) forwarding because OpenSSH has
  no keyword for remote forwarding alone.
- A syntax typo causes `sshd` to ignore the key (`bad key options` in logs).

Test the configuration and start `sshd` (or manage it with systemd):

```sh
sudo sshd -t -f /etc/ssh/sshd_gvpn_bastion_config
sudo sshd -f /etc/ssh/sshd_gvpn_bastion_config
```

Export the bastion's `known_hosts` file for `GVPN_BASTION_KNOWN_HOSTS`:

```sh
printf '[<BASTION_HOST>]:<BASTION_PORT> %s\n' \
  "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" > bastion_known_hosts
```

## Onboarding one device

1. Pick the next free `<SUPPORT_PORT>` and record it in your device register.
2. On the bastion or build workstation, generate a per-device enrollment key
   pair:

```sh
ssh-keygen -q -t ed25519 -N '' -C "gvpn-exit-enroll-<SERIAL>" -f "<SERIAL>.enroll"
```

3. Add the `<SERIAL>.enroll.pub` key to
   `/etc/ssh/gvpn-bastion/gvpn-bastion/authorized_keys` with the device
   restriction above.
4. Add each operator's key for `<SUPPORT_PORT>`
   ([operators' keys](#operators-keys)).
5. Build the device ISO with `<SERIAL>.enroll`, `<SUPPORT_PORT>`,
   `GVPN_BASTION`, and `bastion_known_hosts`
   ([build the installer](install-managed.md#3-build-the-installer)).
6. After `gvpn-exit-provision identity` prints the TPM-sealed support public
   key, admit it with the same restriction and `<SUPPORT_PORT>`. After reboot,
   revoke the enrollment key.

## Reaching a device

On your workstation:

```sh
ssh -J gvpn-bastion@<BASTION_HOST>:<BASTION_PORT> -p <SUPPORT_PORT> gvpn@127.0.0.1
```

If `-J` does not resolve `127.0.0.1` on your jump host, forward the port in two
commands instead:

```sh
ssh -N -L <SUPPORT_PORT>:127.0.0.1:<SUPPORT_PORT> gvpn-bastion@<BASTION_HOST> -p <BASTION_PORT> &
ssh -p <SUPPORT_PORT> gvpn@127.0.0.1
```

A provisioned device is reachable through the bastion only while its support
window is open (`sudo gvpn-exit-support status` on the device).

## When a device loses its keys

Boot the [recovery stick](recovery.md) on the device. Its
`gvpn-recovery/report.txt` lists the serial, bastion, `<SUPPORT_PORT>`, and
`<SUPPORT_PUB_KEY>`. Restore the device line in the bastion's `authorized_keys`:

```text
restrict,port-forwarding,permitopen="localhost:1",permitlisten="localhost:<SUPPORT_PORT>",command="false" <SUPPORT_PUB_KEY>
```

Connect as shown above, install permanent operator keys, and run
`sudo gvpn-exit-support close` when finished.

## Operators' keys

Add one line per operator and per `<SUPPORT_PORT>` in the bastion's
`authorized_keys`:

```text
restrict,port-forwarding,permitopen="localhost:<SUPPORT_PORT>",permitlisten="localhost:1" <OPERATOR_PUB_KEY>
```

- `permitopen="localhost:<SUPPORT_PORT>"` limits the operator to forwarding only
  to that single device port.
- `permitlisten="localhost:1"` blocks reverse forwarding (`-R`) so an operator
  cannot hijack another device's port.

## Rehearsing

`tests/integration/bastion.sh start` starts a throwaway loopback `sshd` on port
`2200` with the same per-key restrictions, and `bastion.sh env` prints the four
`GVPN_*` exports. See [QEMU install rehearsal](build.md#qemu-install-rehearsal).
