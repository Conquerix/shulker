# Pocket ID

Shulker runs [Pocket ID](https://pocket-id.org/) as a digest-pinned OCI
container (`docker-pocket-id.service`). This module owns the NixOS OCI
container configuration, fixed UID/GID ownership, local state, SQLite
registration, Borgmatic input, and read-only secret-file bind mounts.

## Configuration and runtime

The public options are `enable`, `impermanence`, `image`, `appUrl`, `stateDir`,
`cacheDir`, `port`, `uid`, and `gid`. Defaults are disabled, the pinned upstream
Pocket ID v3 image, `example.com`, `/var/lib/pocket-id`, `/var/cache/pocket-id`,
port 8080, UID 995, and GID 991. Shulker configures the service on its loopback
port `127.0.0.1:23231` forwarded to container port `1411` (`HOST=0.0.0.0`,
`PORT=1411`). The distroless v3 container runs directly as `${uid}:${gid}`
(`995:991`) rather than using `PUID` or `PGID` environment variables. This
module does not create a firewall rule or public route.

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
when `impermanence` is enabled. `${cacheDir}` is created with `0700`
`pocket-id:pocket-id` permissions, bind-mounted into `/app/cache` on an
executable filesystem for GeoLite data, rendered cache assets, and upgrade
tooling, and excluded from impermanence persistence and Borgmatic backups.

Pocket ID v3 stores application data and embedded Francis actor state in two
separate SQLite databases under `${stateDir}/data`. The module registers both
with Borgmatic (`pocket-id-db` for `${stateDir}/data/pocket-id.db` and
`pocket-id-francis-db` for `${stateDir}/data/francis.db`) and includes
`stateDir` in Borgmatic source directories. Database recovery therefore requires
both the service-state directory and the matching SQLite-aware Borgmatic
recovery process.

Upgrading from Pocket ID v2 to v3 performs an irreversible schema and data
migration on first boot while preserving `ENCRYPTION_KEY_FILE` continuity. Take
a fresh Borgmatic backup and pre-upgrade copy of `${stateDir}/data` while the
service is stopped before running a major-version upgrade. After an approved
deployment, inspect `docker-pocket-id.service`, container health, container logs
(`docker logs pocket-id`, including any duplicate-email case warnings), and the
configured local listener before exercising the intended login flow. Validate an
archive by restoring into an empty location first. Do not restore over live
identity state or rotate encryption and mail secrets without a separate approved
recovery plan.

## Related documentation

- [Services](https://github.com/Conquerix/shulker/wiki/Services)
- [Shulker host report](https://github.com/Conquerix/shulker/wiki/Host-shulker)
- [Backup and restore](https://github.com/Conquerix/shulker/wiki/Operations-Backup-and-Restore)
- [Security and recovery](https://github.com/Conquerix/shulker/wiki/Operations-Security-and-Recovery)
