# Installing a host

Install a machine in two stages: a bare NixOS from the RAM-backed installer
first, then the fleet configuration from disk. Attempting both at once fails on
any host whose closure does not fit in the installer's memory.

## Why two stages

`nixos-anywhere` copies the whole system closure into the installer it kexecs
into. That installer runs from a tmpfs sized at roughly half the machine's
memory, so a server closure of several gigabytes competes with the installer
itself for the same space. A full server host currently evaluates to about
5 GiB, which does not reliably fit.

Installing a minimal system first keeps the copied closure near 1 GiB, leaves
the switching to a running system with the disk mounted normally, and separates
partitioning and bootloader problems from configuration problems.

## Stage one: prepare the machine

The OVH rebuild is the way back to a bootable disk, because a kexec'd NixOS is
not persistent and an unprepared disk has no bootloader. `POST
/vps/{serviceName}/rebuild` accepts `imageId`, `publicSshKey` and
`doNotSendPassword`, with two constraints worth knowing:

- The key is installed for the image's default account (`debian`), not for
  `root`, and it is only honored together with `doNotSendPassword`. Sending
  `publicSshKey` alone silently falls back to the password flow, which requires
  opening the OVH Manager to reveal the generated password.
- Sending `doNotSendPassword` alone is rejected, because it is only meaningful
  with a key. The fleet's API credential is not granted `/me/sshKey`, so
  registering a named key and passing `sshKey` is not an option.

`nixos-anywhere` in this version has no `--sudo` flag and needs root SSH, so
grant root the same key before running it:

```sh
ssh debian@host 'sudo -n cp ~/.ssh/authorized_keys /root/.ssh/authorized_keys'
ssh debian@host 'sudo -n chmod 600 /root/.ssh/authorized_keys'
```

## Stage two: bootstrap flake

The fleet repository does not use disko, but this `nixos-anywhere` version runs
`kexec,disko,install,reboot` by default and needs a disko script to partition
and mount the target. Keep the bootstrap flake small and give it the same disk
shape the host's `hardware.nix` expects, so the second stage mounts the same
root: a GPT with a 1 MiB BIOS boot partition and an ext4 root labelled `nixos`,
referenced as `/dev/disk/by-label/nixos`.

Run it from an `x86_64-linux` build host. A Darwin machine evaluates the
configuration but cannot build a Linux system closure:

```sh
nix run github:nix-community/nixos-anywhere -- \
  --flake .#bootstrap \
  --target-host root@203.0.113.10 \
  --ssh-option UserKnownHostsFile=/tmp/known-hosts
```

The flake must enable `boot.loader.grub` on the disk device and authorize the
account that will run the next stage, because disko writes no bootloader and
provisions no keys of its own.

## Stage three: switch to the fleet configuration

Install the repository at `/etc/nixos` and place the 1Password service-account
token at `/etc/opnix-token`, then switch:

```sh
sudo nixos-rebuild switch --flake /etc/nixos#host
```

`opnix-secrets.service` can hit its start limit during activation, because the
switch restarts it faster than its retry budget allows. Starting it once by hand
recovers without a reboot:

```sh
sudo systemctl reset-failed opnix-secrets
sudo systemctl start opnix-secrets
```

Dependent units use `Wants=`, not `Requires=`, so an unreachable 1Password
cannot lock out SSH; `sshd-keygen` provisions a fallback host key until the
secret is available.

## Verify after the install

```sh
readlink -f /run/current-system
sudo ssh-keygen -lf /var/lib/opnix/secrets/sshed25519HostKey
resolvectl query example.com
resolvectl query dnssec-failed.org
```

The first two confirm the system matches the built configuration and that the
host key came from 1Password rather than a fallback. The last two confirm
resolution through DNS4EU over DNS-over-TLS, and the second must fail with
`DNSSEC validation failed`.

Check a closure size before deciding whether a host can be installed in one
pass at all:

```sh
nix path-info -Ssh .#nixosConfigurations.host.config.system.build.toplevel
```

## Related documentation

- [Operations](https://github.com/Conquerix/shulker/wiki/Operations)
- [Security and recovery](https://github.com/Conquerix/shulker/wiki/Operations-Security-and-Recovery)
- [Backup and restore](https://github.com/Conquerix/shulker/wiki/Operations-Backup-and-Restore)
