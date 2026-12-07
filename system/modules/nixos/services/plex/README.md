# Plex

Warden runs [Plex Media Server](https://www.plex.tv/) as the fleet's media
catalog and playback service. This module runs the official
`plexinc/pms-docker` OCI container via `virtualisation.oci-containers`,
preserving the host state directory layout, library media paths, and Intel QSV
hardware-transcoding device access while decoupling Plex upgrades from Nixpkgs.
Media library definitions, Plex account state, and remote-access settings remain
runtime-managed in Plex rather than declared in this repository.

## Deployment and architecture

Plex runs as `docker-plex.service` (container `plex`) using a digest-pinned
`docker.io/plexinc/pms-docker` image (`1.43.6.11212-fa660d0cd`) with UID/GID
`193:193` (`plex:plex`), an in-memory `tmpfs` mounted at `/transcode`, and
read-only bind mounts for `mediaDirs`. Warden is the only enabled host; it
mounts `/storage/hdd/torrents` read-only at the same path inside the container,
persists `/var/lib/plex` below `/nix/persist`, passes `/dev/dri` into the
container, and sets `PLEX_MEDIA_SERVER_APPLICATION_SUPPORT_DIR=/config` so the
container reads `/var/lib/plex/Plex Media Server` directly.

The public module options are:

| Option | Default | Responsibility |
| --- | --- | --- |
| `enable` | `false` | Run the Plex Media Server OCI container. |
| `image` | pinned `plexinc/pms-docker` | Digest-pinned OCI image reference decoupled from Nixpkgs. |
| `dataDir` | `/var/lib/plex` | Mounted at `/config` to store Plex's database, metadata, and preferences. |
| `mediaDirs` | `[]` | Host library paths mounted read-only at the same paths inside the container. |
| `bindAddress` | `127.0.0.1` | Host IP address publishing Plex port `32400`. |
| `port` | `32400` | Host TCP port mapped to container port `32400`. |
| `transcodeTmpfsSize` | `16g` | Size of the RAM `tmpfs` mounted at `/transcode`. |
| `openFirewall` | `false` | Open `port` on the host firewall for LAN clients. |
| `hardwareTranscoding` | `true` | Pass `/dev/dri` into the container and add `plex` to `render` and `video`. |
| `uid` / `gid` | `193` / `193` | Host UID and GID matching `/var/lib/plex` and `PLEX_UID`/`PLEX_GID`. |
| `extraGroups` | `[]` | Grant host `plex` user access to separately owned media directories. |
| `timeZone` | `config.time.timeZone` | `TZ` environment variable passed into the container. |
| `impermanence` | `false` | Persist `dataDir` below `/nix/persist`. |

Container initialization automatically maps the internal `plex` user onto the host
group IDs owning `/dev/dri/*` nodes so hardware transcoding continues to work inside
the container. Actual accelerated playback still depends on compatible hardware,
Plex settings, media format, and an eligible Plex subscription.

## Networking and exposure

Warden keeps `openFirewall = false` and binds TCP port `32400` to `127.0.0.1`,
reaching external clients over Pangolin (`https://plex.shulker.link` →
`127.0.0.1:32400` via Newt on Warden).

Do not open broad LAN firewall presets or switch to host networking unless LAN
DLNA/GDM discovery is intentionally required.

## State, secrets, and backups

`/var/lib/plex` contains `Plex Media Server/` (database, metadata, preferences,
and cache). Warden enables `impermanence`, persisting that directory under
`/nix/persist` with `plex:plex` (`193:193`) ownership. Transcoding scratch space
uses an ephemeral `/transcode` `tmpfs` in memory. Library media lives outside the
Plex state directory under `/storage/hdd/torrents`.

Secrets: none are provisioned by this module or by 1Password. Plex account
credentials, claim tokens, and server tokens live in runtime state and must
never be added to Nix or documentation.

Backups: none are registered by this module. Warden's Borgmatic source list
does not include `/var/lib/plex`, so persistence is not an off-host recovery
copy. Loss of this directory can mean rebuilding the server, rescanning media,
and losing metadata, preferences, and watch state even when the media files
survive.

## Health, change, and recovery

Check the container unit, container status, logs, `/dev/dri` group mapping,
media mount readability, and local identity endpoint on Warden:

```sh
sudo systemctl status docker-plex.service --no-pager
sudo docker logs --tail 50 plex
sudo docker exec plex id plex
sudo docker exec -u plex plex ls /storage/hdd/torrents
curl --fail http://127.0.0.1:32400/identity
```

Acceptance also requires direct playback, a library scan, and one real
hardware transcode while observing `/dev/dri/renderD128`.

Plex upgrades are managed independently of Nixpkgs by updating the pinned `image`
tag and manifest digest in `system/modules/nixos/services/plex/default.nix`. Before
an upgrade or `dataDir` change, stop `docker-plex.service`, back up `Preferences.xml`
and `Plug-in Support/Databases`, review upstream release notes, and verify
`/identity` after switching.

## Related documentation

- [Services](https://github.com/Conquerix/shulker/wiki/Services)
- [Warden host report](https://github.com/Conquerix/shulker/wiki/Host-warden)
- [Operations](https://github.com/Conquerix/shulker/wiki/Operations)
- [Backup and restore](https://github.com/Conquerix/shulker/wiki/Operations-Backup-and-Restore)
- [Security and recovery](https://github.com/Conquerix/shulker/wiki/Operations-Security-and-Recovery)
