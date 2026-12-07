# Pocket ID

Shulker runs [Pocket ID](https://pocket-id.org/) as a digest-pinned OCI
container (`docker-pocket-id.service`). This module owns the NixOS OCI
container configuration, fixed UID/GID ownership, local state, SQLite
registration, Borgmatic input, and read-only secret-file bind mounts.

## Configuration and runtime

The public options are `enable`, `impermanence`, `image`, `appUrl`, `stateDir`,
`port`, `uid`, and `gid`. Defaults are disabled, the pinned upstream Pocket ID
image, `example.com`, `/var/lib/pocket-id`, port 8080, UID 995, and GID 991.
Shulker configures the service on its loopback port `127.0.0.1:23231` forwarded
to container port `1411` (`HOST=0.0.0.0`, `PORT=1411`). This module does not
create a firewall rule or public route.

The logical secrets are `pocketIdEncryptionKey`,
`pocketIdMaxminLicenseKey`, and `pocketIdSMTPPassword`. They are provisioned
with `0400` permissions owned by `pocket-id:pocket-id`, bind-mounted read-only
into `/run/secrets/`, and referenced via `ENCRYPTION_KEY_FILE`,
`MAXMIND_LICENSE_KEY_FILE`, and `SMTP_PASSWORD_FILE` with `opnix-secrets.service`
ordering and `ConditionFileNotEmpty` guards. Their values, identity data, and
any external proxy credentials must not enter this runbook.

## State, backups, and recovery

`${stateDir}/data` is bind-mounted into `/app/data` inside the container, and
`stateDir` is persisted below `/nix/persist` with the `pocket-id` user and group
when `impermanence` is enabled. The module registers the Pocket ID SQLite
database as `pocket-id-db` (`${stateDir}/data/pocket-id.db`) and includes
`stateDir` in Borgmatic. Database recovery therefore requires both the
service-state directory and the matching SQLite-aware Borgmatic recovery process.

After an approved deployment, inspect `docker-pocket-id.service`, its container
logs (`docker logs pocket-id`), and the configured local listener before
exercising the intended login flow. Validate an archive by restoring into an
empty location first. Do not restore over live identity state or rotate
encryption and mail secrets without a separate approved recovery plan.

## Related documentation

- [Services](https://github.com/Conquerix/shulker/wiki/Services)
- [Shulker host report](https://github.com/Conquerix/shulker/wiki/Host-shulker)
- [Backup and restore](https://github.com/Conquerix/shulker/wiki/Operations-Backup-and-Restore)
- [Security and recovery](https://github.com/Conquerix/shulker/wiki/Operations-Security-and-Recovery)
