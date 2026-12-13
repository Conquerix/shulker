{
  config,
  lib,
  ...
}:

with lib;
let
  cfg = config.shulker.system.modules.pocket-id;
in
{
  options.shulker.system.modules.pocket-id = {
    enable = mkEnableOption "Enable pocket-id service";
    impermanence = mkEnableOption "Enable impermanence for pocket-id.";
    image = mkOption {
      type = types.str;
      default = "ghcr.io/pocket-id/pocket-id:v3.0.0@sha256:1245337d448f53626d7dad60babd8971360ffc1feef7950a49664b6ba69d7002";
      description = "Pinned OCI image reference for Pocket ID.";
    };
    appUrl = mkOption {
      type = types.str;
      default = "example.com";
      description = "Url where pocket-id will be accessible.";
    };
    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/pocket-id";
      description = "State Directory.";
    };
    cacheDir = mkOption {
      type = types.str;
      default = "/var/cache/pocket-id";
      description = "Executable cache directory for GeoLite data, rendered assets, and upgrade tooling.";
    };
    port = mkOption {
      type = types.port;
      default = 8080;
      description = "Default internal port to open pocket-id.";
    };
    uid = mkOption {
      type = types.int;
      default = 995;
      description = "Fixed UID for the pocket-id user.";
    };
    gid = mkOption {
      type = types.int;
      default = 991;
      description = "Fixed GID for the pocket-id group.";
    };
  };

  config = mkIf cfg.enable {
    shulker.system.modules.containers.enable = true;

    users.groups.pocket-id.gid = cfg.gid;
    users.users.pocket-id = {
      isSystemUser = true;
      uid = cfg.uid;
      group = "pocket-id";
    };

    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0755 pocket-id pocket-id - -"
      "d ${cfg.stateDir}/data 0700 pocket-id pocket-id - -"
      "d ${cfg.cacheDir} 0700 pocket-id pocket-id - -"
    ];

    virtualisation.oci-containers.containers."pocket-id" = {
      image = cfg.image;
      user = "${toString cfg.uid}:${toString cfg.gid}";
      ports = [ "127.0.0.1:${toString cfg.port}:1411/tcp" ];
      volumes = [
        "${cfg.stateDir}/data:/app/data:rw"
        "${cfg.cacheDir}:/app/cache:rw"
        "${config.services.onepassword-secrets.secrets.pocketIdEncryptionKey.path}:/run/secrets/encryption_key:ro"
        "${config.services.onepassword-secrets.secrets.pocketIdMaxminLicenseKey.path}:/run/secrets/maxmind_license_key:ro"
        "${config.services.onepassword-secrets.secrets.pocketIdSMTPPassword.path}:/run/secrets/smtp_password:ro"
      ];
      environment = {
        HOST = "0.0.0.0";
        PORT = "1411";
        TRUST_PROXY = "true";
        APP_URL = cfg.appUrl;
        APP_NAME = "Shulker SSO";
        ANALYTICS_DISABLED = "false";
        EMAILS_VERIFIED = "true";
        SMTP_ENABLED = "true";
        SMTP_USER = "service@shulker.link";
        SMTP_HOST = "smtp.fastmail.com";
        SMTP_PORT = "465";
        SMTP_FROM = "sso@shulker.link";
        SMTP_TLS = "tls";
        ENCRYPTION_KEY_FILE = "/run/secrets/encryption_key";
        MAXMIND_LICENSE_KEY_FILE = "/run/secrets/maxmind_license_key";
        SMTP_PASSWORD_FILE = "/run/secrets/smtp_password";
      };
      log-driver = "journald";
    };

    environment.persistence = mkIf cfg.impermanence {
      "/nix/persist".directories = [
        {
          directory = cfg.stateDir;
          mode = "u=rwx,g=rx,o=";
          user = "pocket-id";
          group = "pocket-id";
        }
      ];
    };

    services.onepassword-secrets.secrets.pocketIdEncryptionKey = {
      reference = "op://Shulker/${config.networking.hostName}/Pocket ID/Pocket ID Encryption Key";
      owner = "pocket-id";
      group = "pocket-id";
      mode = "0400";
      services = [ "docker-pocket-id" ];
    };

    services.onepassword-secrets.secrets.pocketIdMaxminLicenseKey = {
      reference = "op://Shulker/${config.networking.hostName}/Pocket ID/Pocket ID Maxmind License Key";
      owner = "pocket-id";
      group = "pocket-id";
      mode = "0400";
      services = [ "docker-pocket-id" ];
    };

    services.onepassword-secrets.secrets.pocketIdSMTPPassword = {
      reference = "op://Shulker/${config.networking.hostName}/Pocket ID/Pocket ID SMTP Password";
      owner = "pocket-id";
      group = "pocket-id";
      mode = "0400";
      services = [ "docker-pocket-id" ];
    };

    systemd.services.docker-pocket-id = {
      requires = [ "opnix-secrets.service" ];
      after = [ "opnix-secrets.service" ];
      unitConfig.ConditionFileNotEmpty = [
        config.services.onepassword-secrets.secrets.pocketIdEncryptionKey.path
        config.services.onepassword-secrets.secrets.pocketIdMaxminLicenseKey.path
        config.services.onepassword-secrets.secrets.pocketIdSMTPPassword.path
      ];
    };

    shulker.system.modules.backup.dirs = [ cfg.stateDir ];
    # Capture consistent SQLite dumps of both the main database and the embedded Francis actor database alongside the application files.
    services.borgmatic.settings.sqlite_databases = [
      {
        name = "pocket-id-db";
        path = "${cfg.stateDir}/data/pocket-id.db";
      }
      {
        name = "pocket-id-francis-db";
        path = "${cfg.stateDir}/data/francis.db";
      }
    ];
  };
}
