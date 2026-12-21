# Local access over SSH

This page explains how to log in to a device from its LAN and manage SSH keys.
LAN SSH is the only access method on an
[unmanaged device](install.md#choose-your-setup), and it also works on managed
devices.

## What the device accepts

| Setting           | Value                                                                                                            |
| ----------------- | ---------------------------------------------------------------------------------------------------------------- |
| User              | `gvpn` only (`root` cannot log in)                                                                               |
| Authentication    | SSH public key only (console-configured devices also allow a `gvpn` password on the console until locked)        |
| Privilege         | Passwordless `sudo` for `gvpn`                                                                                   |
| Allowed source    | TCP port `22` on `lan0` from RFC1918 addresses (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`)                 |
| Other LAN traffic | ICMP echo (ping), DHCP replies (UDP `67` to `68`), and gateway SSDP replies (UDP source `1900`) during netprobes |

Forwarding port `22` on your router does not expose SSH to the internet, because
forwarded packets keep a public source IP. To administer the device from outside
its LAN, connect to the LAN through your own VPN or jump host, or use a
[support bastion](bastion.md).

## The key in the installer

For a local key-configured build
([build it locally](install-unmanaged.md#build-it-locally)),
`GVPN_OPERATOR_SSH_KEY` sets the public key installed for `gvpn`. If unset, the
build reads `ssh_id.pub` in the repository root.

On your workstation, create a key pair if you do not have one:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/gvpn-exit -C "<USER_COMMENT>"
export GVPN_OPERATOR_SSH_KEY="$HOME/.ssh/gvpn-exit.pub"
```

Accepted key types: `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`,
`sk-ssh-ed25519@openssh.com`, and `sk-ecdsa-sha2-nistp256@openssh.com`. Only the
first line of the file is used, and its comment is dropped.

If you lose this private key before adding another key, use the
[recovery stick](#when-no-key-works-any-more).

## First access on the console

A console-configured ISO (the published ISO or `just iso-console`) installs no
SSH key. Instead, `gvpn` starts with the expired temporary password `exit4gvpn`
on the console (`tty1` on hardware, or `just incus-console` in an
[Incus VM](incus.md#on-the-console)).

To copy your key over SSH from a laptop, follow
[with a console-configured installer](install-unmanaged.md#with-a-console-configured-installer).

To keep SSH key-only without enabling temporary SSH passwords, type your public
key directly on the console after changing the expired password:

```sh
install -d -m 700 ~/.ssh
cat >> ~/.ssh/authorized_keys <<'EOF'
<SSH_PUB_KEY>
EOF
chmod 600 ~/.ssh/authorized_keys
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Once your SSH key works, lock the `gvpn` password on the device to close console
access:

```sh
sudo passwd -l gvpn
```

## First login

Find `<DEVICE_IP>` in your router's DHCP lease table under `gvpn-exit`. Give the
device a fixed DHCP lease in the router so `<DEVICE_IP>` stays constant.

On your workstation:

```sh
ssh -i ~/.ssh/gvpn-exit gvpn@<DEVICE_IP>
```

On a console-configured device, compare the prompt's fingerprint against the
fingerprint you read on the console. On a key-configured device, connect on your
trusted LAN right after installation and record the fingerprint on the device:

```sh
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

Reinstalling the device creates new host keys.

Add a shortcut to `~/.ssh/config` on your workstation:

```text
Host gvpn-exit
    HostName <DEVICE_IP>
    User gvpn
    IdentityFile ~/.ssh/gvpn-exit
    IdentitiesOnly yes
```

## Adding and replacing keys

Keys live in `/var/home/gvpn/.ssh/authorized_keys` (`~/.ssh/authorized_keys`),
one public key per line. Image updates and rollbacks preserve this file. Every
listed key has passwordless `sudo` on the device.

Devices installed from an older ISO used the account `devops`. The first boot on
a newer image renames `devops` to `gvpn` and keeps its password and keys
([architecture](architecture.md#network-and-firewall)). Update `User devops` to
`User gvpn` in `~/.ssh/config`.

On the device, add a new key:

```sh
printf '%s\n' '<SSH_PUB_KEY>' >> ~/.ssh/authorized_keys
```

To replace a key without locking yourself out:

1. Add the new key.
2. Keep your current SSH session open and log in with the new key in a second
   terminal.
3. Remove the old line with `vi ~/.ssh/authorized_keys`.

Keep `~/.ssh/authorized_keys` owned by `gvpn` with mode `0600`. `sshd` rejects
files writable by group or others.

## Day-to-day

Run the full diagnostic on the device:

```sh
sudo gvpn-exit-status
```

Forward netdata from your workstation, then open `http://127.0.0.1:19999`:

```sh
ssh -L 19999:127.0.0.1:19999 gvpn-exit
```

On an unmanaged device, `gvpn-exit-support` has no effect on LAN SSH.

## When no key works any more

Boot a [recovery stick](recovery.md) containing your public keys on the device.
It adds temporary keys valid for seven days without needing a bastion. Log in
from the LAN within seven days and add a permanent key.

On an unmanaged device, ignore the empty bastion and support port fields in the
recovery report. If the device was never provisioned
(`gvpn-exit-provision identity`), reinstall it instead.
