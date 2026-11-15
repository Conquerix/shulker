# Security and recovery

The NixOS configurations expect an opnix service-account token at
`/etc/opnix-token`. Secret values remain outside this repository.

Use `shulker-rebuild` for NixOS deployments. Before calling `nixos-rebuild`, it
evaluates the requested host from the prospective flake, reads the configured
token path, and asks OpNix to resolve every configured secret reference. The
resolved values exist only in a private temporary directory which is removed
before the rebuild begins. Failures report logical secret names, never values
or 1Password references. The first deployment can run the same wrapper with
`sudo nix run .#checked-rebuild -- ...`.

Rollbacks do not need this check. If 1Password is unavailable during an
emergency but the currently provisioned secrets are known to be usable, pass
`--skip-secret-check` explicitly. This is a recovery escape hatch; routine
deployments should remain fail-closed.

Local login password hashes are declared in the NixOS user configurations.
Users are immutable, so every activation restores the declared password. To
rotate a password, generate a yescrypt hash and replace the corresponding
`hashedPassword` value before rebuilding:

```sh
nix shell nixpkgs#mkpasswd --command mkpasswd -m yescrypt
```

This intentionally exposes the hashes through Git history and the Nix store,
allowing offline password cracking attempts. Use strong, unique passwords.
SSH password authentication remains disabled: the passwords provide console
and sudo access, while the configured keys provide key-only `conquerix` and
root recovery access.

## Aegis fleet access provisioning

The NixOS-only shared module declares the normal operator `aegis`, explicit
configurable UID/GID **1100:1100**, private `/home/aegis`, locked password (`!`),
one distinct Ed25519 public key enrolled in `system/keys/aegis.pub`, key-only
OpenSSH authentication and user-specific passwordless root sudo. `wheel`
membership satisfies sudo-rs's existing wheel-only execution policy without
relaxing other users' authentication. The authorized key uses `restrict`: no
PTY, forwarding or user rc. No Darwin or Home Manager account is added.
The private key remains outside the repository; no managed `/run` delivery or
new secret item is needed for an existing restricted client identity to work
after public-key installation. The user's and Hermes's configurations do not
change. Host pins, routes, client-key delivery and live SSH tests are separate.

### Two ordinary Shulker rebuilds

**Do not skip the retirement generation.** This is a pinned-backend limitation,
not a custom migration procedure. At nixpkgs revision
`d407951447dcd00442e97087bf374aad70c04cea`,
`nixos/modules/config/update-users-groups.pl` lines 154–159 and 215–221 warn
and retain an existing same-name GID/UID, while applying other declared account
properties. Declaring privileged `aegis` 1100:1100 directly over legacy
976:973 could therefore grant the old numeric identity root access.

The local Git tips `aegis-retirement` and `aegis-final` contain sequential
configuration revisions with a common upstream base. Use a clean normal host
checkout, review the diff, retain independent human/root recovery access and
exclude concurrent rebuild/account edits. A maintenance window must still have
legacy `aegis.service` inactive with no legacy-UID processes. UID976/GID973 and
free1100 on Shulker were **user-reported**, not independently live-verified.
Other hosts require their own runtime ID-availability checks before deployment;
their declarations are not authorization to activate them.

1. Deploy `aegis-retirement`. On Shulker,
   `shulker.users.aegis.enable = false` omits the operator account/group, key,
   SSH match block and sudo rule. OpenClaw is removed. The only legacy identity
   declaration is inert `retired-aegis` UID976/group973: locked password,
   nologin, no keys, supplementary privileges, service or home creation.
   With existing `users.mutableUsers = false`, normal NixOS reconciliation
   writes the new reservation and omits the old `aegis` account/group. Explicit
   declared IDs are reserved before dynamic allocation. There is no custom
   rename, allocation-map edit, runtime mask, activation hook or ownership repair.
2. Verify successful activation and the resulting state before merging the
   final revision: `getent passwd aegis` and `getent group aegis` must find
   **nothing**; `getent passwd retired-aegis` must show **976:973** with nologin;
   `getent group retired-aegis` must show **973**; `passwd -S retired-aegis`
   must show a locked password. Legacy service must be inactive/absent with no
   UID976 processes. Check selected retained directory metadata remains
   976:973; do not read/copy retained contents or change ownership. Do not proceed
   on activation failure or unexpected metadata merely because the rebuild
   command returned zero.
3. Merge `aegis-final` and deploy normally. This only enables the Shulker
   operator. Since the old name is now absent, NixOS creates `aegis` at explicit
   **1100:1100** and retains inert **976:973**. Verify `getent passwd aegis`,
   `id aegis`, locked status, declarative authorized-key fingerprint and
   user-specific sudo policy. Effective SSH/PAM and live sudo/SSH tests remain
   separate runtime validation; a successful evaluation does not establish them.

For **each** revision, after updating the clean host checkout, use the existing
unmodified checked deployment entry point:

```sh
sudo nix run .#checked-rebuild -- switch --flake .#shulker
```

This uses the existing secret preflight and ordinary NixOS activation. Preflight
resolves the prospective configured secrets into a private temporary directory
and removes it before rebuilding. It runs for dry activation too. Existing OpNix
secret changes may restart Hermes Administrator and OmniRoute; those effects
are within the approved Shulker scope. No reboot is part of this procedure.
Run from an independent host terminal, not a shell owned by the affected Agent
Zero container. No custom deployment wrapper behavior was added for Aegis.

### Allocation maps, retained data and recovery

Normal NixOS reconciliation keeps historical map keys: after retirement,
`uid-map` can contain both `aegis=976` and `retired-aegis=976`, and `gid-map`
both old names at973. That is not a current-account duplicate. The final explicit
new account updates `aegis` to1100 in both maps. Do not manually edit the maps.
The persisted `/var/lib/nixos` survives the host's ephemeral root, while explicit
UID/GID declarations reserve the intended identities during reconstruction.
A real reboot has not been validated by source review alone.

Retain `/nix/persist/var/lib/aegis`, numeric ownership, old archives, secrets and
vault items. Backups select the durable backing directory directly: no new
mount, directory creation, recursive chown or cleanup is introduced. Removing
the old `/var/lib/aegis` bind declaration does not erase its backing data; do not
require that transient path to remain populated. Older archives use the former
source path: restore the path recorded by the chosen archive. A missing backing
source is a preservation discrepancy, not permission to create an empty one.

If either activation is incomplete, stop and inspect the actual account/group,
map, service and retained-directory metadata. NixOS account-file/map writes are
not a single crash-atomic transaction. There is no custom rollback or forced
retry. **Do not roll back to a pre-retirement generation**: it can recreate
OpenClaw and the old account name. Remain on the retirement configuration if the
final operator cannot be enabled, and repair only after a reviewed recovery
assessment. No retained-data cleanup is implied by service removal.

There is intentionally no custom runtime guard. NixOS assertions enforce
configured uniqueness/backend policy, not live NSS/maps/process availability
or deployment order; those remain operator preconditions. Do not reuse UID976
for the new operator or skip the intermediate generation to avoid a second
rebuild. The superseded scripted bootstrap, patch and bundle are not this
configuration and must not be run or imported for this workflow.

Validation: `python3 -B tests/aegis-access.py .` provides small source checks;
`nix build --no-write-lock-file .#checks.x86_64-linux.aegis-access-contract`
checks the merged policy for the current generation. The unchanged pinned Perl
reconciler was also executed in a disposable chroot with its pinned Perl/module
closure and synthetic complete account specs: retirement, final creation,
repeated final reconciliation, map handling and retained ownership passed.
The unsafe direct-final boundary was reproduced (warnings, exit zero, old IDs
retained). This is not the actual host's full activation or a service,
SSH/PAM, sudo, backup or reboot test.

## Touch ID-backed remote sudo

The macOS SSH client uses the 1Password SSH agent and forwards it only to
Pangolin SSH resources matching `*.ssh`. NixOS hosts accept an agent signature
for `sudo` and `sudo -i` when it matches a key in the root-owned
`/etc/ssh/authorized_keys.d/<user>` file. The private key and Touch ID data stay
on the Mac; password-based sudo remains available when the agent is absent or
locked.

In 1Password for Mac, enable **Settings -> Developer -> Use the SSH Agent** and
Touch ID. For tighter approval scope, configure the agent to ask for each new
application and terminal session and avoid **Approve for all applications**.
1Password may reuse an approval within the configured agent session, just as
sudo caches a successful authentication for a short period.

After applying the Darwin configuration and deploying a NixOS host, verify the
effective client policy and then force a fresh sudo authentication:

```sh
ssh -G warden.ssh | grep '^forwardagent yes$'
ssh warden
test -S "$SSH_AUTH_SOCK"
ssh-add -l
sudo -k
sudo true
```

Agent forwarding gives processes running as the connected remote user access
to the forwarded socket for the lifetime of that SSH session. Keep it scoped to
trusted hosts, close sessions when finished, and retain the independent console
password and root recovery keys.

Keep `users.mutableUsers = false`, the declarative password hashes, and the
independent SSH recovery keys unless deliberately changing the recovery model.
Generated documentation and diagnostic output must not expose secret values,
secret references, generated secret paths, password hashes, or service
credentials.

## Operational safety

Deployments, reboots, credential changes, destructive storage or database work,
and Git history rewrites can affect live systems or recovery. Confirm their
scope before running them.

Before restarting a gaming host or session, check for an active game and do not
interrupt it:

```sh
pgrep -f 'steamapps/[c]ommon'
```

## Related documentation

- [Operations](https://github.com/Conquerix/shulker/wiki/Operations)
- [Services](https://github.com/Conquerix/shulker/wiki/Services)
