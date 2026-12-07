# Media server backed by the official Plex Media Server OCI container.
{
  config,
  lib,
  ...
}:

with lib;
let
  cfg = config.shulker.system.modules.plex;
in
{
  options.shulker.system.modules.plex = {
    enable = mkEnableOption "Plex media server";

    impermanence = mkEnableOption "Persist Plex state across reboots (ephemeral root)";

    openFirewall = mkOption {
      type = types.bool;
      default = false;
      description = "Open Plex's web and streaming port on the LAN.";
    };

    image = mkOption {
      type = types.str;
      default = "docker.io/plexinc/pms-docker:1.43.6.11212-fa660d0cd@sha256:78be67b5a53da4ca21c9c78614486b9e54a39715f2c4eb558b451c7ff49e02ff";
      description = "Pinned OCI image reference for Plex Media Server.";
    };

    dataDir = mkOption {
      type = types.str;
      default = "/var/lib/plex";
      description = ''
        Where Plex keeps its database, metadata and cache. This grows large;
        point it at a persistent pool (e.g. /storage/...) on servers.
      '';
    };

    mediaDirs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Host directories mounted read-only at the same paths inside the container.";
    };

    bindAddress = mkOption {
      type = types.str;
      default = "127.0.0.1";
      description = "Host address on which to publish Plex HTTP port.";
    };

    port = mkOption {
      type = types.port;
      default = 32400;
      description = "Host TCP port forwarded to Plex's container port 32400.";
    };

    transcodeTmpfsSize = mkOption {
      type = types.str;
      default = "16g";
      description = "Size of the tmpfs mounted at /transcode inside the container.";
    };

    hardwareTranscoding = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Pass /dev/dri into the container and add the plex user to render/video
        groups for GPU/QuickSync transcoding. Requires an active Plex Pass.
      '';
    };

    uid = mkOption {
      type = types.int;
      default = 193;
      description = "Fixed UID for the plex user (matches existing /var/lib/plex ownership).";
    };

    gid = mkOption {
      type = types.int;
      default = 193;
      description = "Fixed GID for the plex group (matches existing /var/lib/plex ownership).";
    };

    extraGroups = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Extra groups to add the plex user to, e.g. a shared media/torrent
        group so Plex can read downloads written by another service.
      '';
    };

    timeZone = mkOption {
      type = types.str;
      default = config.time.timeZone or "Etc/UTC";
      description = "Time zone for the Plex container.";
    };
  };

  config = mkIf cfg.enable {
    shulker.system.modules.containers.enable = true;

    users.groups.plex.gid = cfg.gid;

    users.users.plex = {
      isSystemUser = true;
      uid = cfg.uid;
      group = "plex";
      # Hardware (QuickSync / VAAPI / NVENC) transcoding needs render node access.
      extraGroups =
        (optionals cfg.hardwareTranscoding [
          "render"
          "video"
        ])
        ++ cfg.extraGroups;
    };

    systemd.tmpfiles.rules = [ "d ${cfg.dataDir} 0750 plex plex - -" ];

    virtualisation.oci-containers.containers."plex" = {
      image = cfg.image;
      ports = [ "${cfg.bindAddress}:${toString cfg.port}:32400/tcp" ];
      volumes = [
        "${cfg.dataDir}:/config:rw"
      ]
      ++ map (dir: "${dir}:${dir}:ro") cfg.mediaDirs;
      environment = {
        TZ = cfg.timeZone;
        PLEX_UID = toString cfg.uid;
        PLEX_GID = toString cfg.gid;
        # Preserve native NixOS layout where "Plex Media Server/" lives directly in dataDir.
        PLEX_MEDIA_SERVER_APPLICATION_SUPPORT_DIR = "/config";
        CHANGE_CONFIG_DIR_OWNERSHIP = "true";
      };
      extraOptions = [
        "--tmpfs=/transcode:rw,nosuid,nodev,size=${cfg.transcodeTmpfsSize}"
      ]
      ++ optionals cfg.hardwareTranscoding [ "--device=/dev/dri:/dev/dri" ];
      log-driver = "journald";
    };

    networking.firewall.allowedTCPPorts = mkIf cfg.openFirewall [ cfg.port ];

    environment.persistence = mkIf cfg.impermanence {
      "/nix/persist".directories = [
        {
          directory = cfg.dataDir;
          mode = "u=rwx,g=rx,o=";
          user = "plex";
          group = "plex";
        }
      ];
    };
  };
}
