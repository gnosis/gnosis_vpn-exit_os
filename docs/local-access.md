# Local access over SSH

This page explains how to log in to a device from its LAN and manage SSH keys.
LAN SSH is the only access method on an
[unmanaged device](install.md#choose-your-setup), and it also works on managed
devices.

## What the device accepts

The device accepts SSH only for user `gvpn` (`root` cannot log in) with
public-key authentication and passwordless `sudo`. The firewall allows TCP port
`22` on `lan0` only from RFC1918 LAN addresses (`10.0.0.0/8`, `172.16.0.0/12`,
`192.168.0.0/16`)
([network and firewall](architecture.md#network-and-firewall)).

Forwarding port `22` on your router does not expose SSH to the internet, because
forwarded packets keep a public source IP. To administer the device from outside
its LAN, connect to the LAN through your own VPN or jump host, or use a
[support bastion](bastion.md). On an unmanaged device, `gvpn-exit-support` has
no effect on LAN SSH.

## The key in the installer

For a local key-configured build
([build it locally](install.md#build-it-locally)), `GVPN_OPERATOR_SSH_KEY` sets
the public key installed for `gvpn`. If unset, the build reads `ssh_id.pub` in
the repository root.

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

In the commands below, workstation means the machine on the device LAN (or the
Incus host for a VM).

### Copy a key over SSH

You temporarily allow SSH passwords to copy your key, then turn passwords off
and lock the `gvpn` password. Do not leave password login enabled. While
password login is on, anyone on the LAN with the `gvpn` password has root
access. Choose a strong password and finish all seven steps in one sitting.

1. On the device console (keyboard and monitor on hardware, or
   `nix develop -c just incus-console` in a VM, then press Enter), log in as
   `gvpn` with password `exit4gvpn`. Change the expired password when prompted.

2. On the device console, read the LAN IP (`<DEVICE_IP>`, before the `/`) and
   the SSH host key fingerprint:

```sh
ip -4 -br addr show lan0
ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub
```

3. On the device console, temporarily enable SSH password authentication:

```sh
echo 'PasswordAuthentication yes' | sudo tee /etc/ssh/sshd_config.d/30-gvpn-first-access.conf
sudo systemctl reload sshd
sudo sshd -T | grep -i '^passwordauthentication'
```

Make sure that the last command prints `passwordauthentication yes`.

4. On your workstation, create an SSH key pair if you do not have one:

```sh
ssh-keygen -t ed25519 -f ~/.ssh/gvpn-exit -C "<USER_COMMENT>"
```

5. On your workstation, log in once with the password and compare the host key
   fingerprint against step 2:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP>
```

Answer `yes` only if the fingerprint matches, then type `exit`.

6. On your workstation, copy your public key to the device:

```sh
ssh-copy-id -i ~/.ssh/gvpn-exit.pub gvpn@<DEVICE_IP>
```

If `ssh-copy-id` is not installed, run this instead:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP> \
  'install -d -m 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys' \
  < ~/.ssh/gvpn-exit.pub
```

Log in with the key and keep that session open:

```sh
ssh -i ~/.ssh/gvpn-exit -o PasswordAuthentication=no gvpn@<DEVICE_IP>
```

If SSH asks for the device password, stop and make sure that
`~/.ssh/authorized_keys` is owned by `gvpn` with mode `0600`.

7. On the device, inside the key session, disable SSH passwords and lock the
   `gvpn` password:

```sh
sudo rm /etc/ssh/sshd_config.d/30-gvpn-first-access.conf
sudo systemctl reload sshd
sudo sshd -T | grep -i '^passwordauthentication'
sudo passwd -l gvpn
```

Make sure that `sshd -T` prints `passwordauthentication no`. Locking the
password also closes console login.

On your workstation, in a second terminal, make sure that password login fails
with `Permission denied (publickey)`:

```sh
ssh -o PubkeyAuthentication=no gvpn@<DEVICE_IP>
```

### Type a key directly on the console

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

Find `<DEVICE_IP>` in your router DHCP lease table under `gvpn-exit`. Give the
device a fixed DHCP lease in the router so `<DEVICE_IP>` stays constant. For an
Incus VM, run `nix develop -c just incus-ssh` instead, or read the IP with
`incus list gvpn-exit`. If you must scan a LAN subnet, install
[nmap](https://nmap.org/download.html) and run:

```sh
nmap -p 22 --open <LAN_CIDR>
```

On your workstation, log in on a trusted LAN right after installation:

```sh
ssh -i ~/.ssh/gvpn-exit gvpn@<DEVICE_IP>
```

On a console-configured device, compare the prompt fingerprint against the
fingerprint you read on the console. On a key-configured device, record the
fingerprint on the device:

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

See [check the device](install.md#check-the-device) for `gvpn-exit-status` and
netdata port forwarding.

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

## When no key works any more

Boot a [recovery stick](recovery.md) containing your public keys on the device.
It adds temporary keys valid for seven days without needing a bastion. Log in
from the LAN within seven days and add a permanent key.

On an unmanaged device, ignore the empty bastion and support port fields in the
recovery report. If the device was never provisioned
(`gvpn-exit-provision identity`), reinstall it instead.
