{
  config,
  lib,
  ...
}:

with lib;
let
  cfg = config.shulker.system.modules.beszel.hub;
in
{
  options.shulker.system.modules.beszel.hub = {
    enable = mkEnableOption "Enable beszel hub service.";
    impermanence = mkEnableOption "Enable impermanence.";
    image = mkOption {
      type = types.str;
      default = "docker.io/henrygd/beszel:0.21.2@sha256:b0be90bd4aee2993fde763032a5098ce4386fba43cfe5031ec017b8d9e8c97a2";
      description = "Pinned OCI image reference for Beszel hub.";
    };
    appUrl = mkOption {
      type = types.str;
      default = "example.com";
      description = "Url where beszel hub will be accessible.";
    };
    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/beszel/hub";
      description = "State Directory.";
    };
    port = mkOption {
      type = types.port;
      default = 8080;
      description = "Default internal port to open beszel hub.";
    };
  };

  config = mkIf cfg.enable {
    shulker.system.modules.containers.enable = true;

    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0750 root root - -"
      "d ${cfg.stateDir}/beszel_data 0755 root root - -"
    ];

    # Serve the hub on loopback; its /beszel_data mount holds the persisted application state.
    virtualisation.oci-containers.containers."beszel-hub" = {
      image = cfg.image;
      ports = [ "127.0.0.1:${toString cfg.port}:8090/tcp" ];
      volumes = [ "${cfg.stateDir}/beszel_data:/beszel_data:rw" ];
      environment.APP_URL = cfg.appUrl;
      log-driver = "journald";
    };

    environment.persistence = mkIf cfg.impermanence {
      "/nix/persist".directories = [
        {
          directory = "${cfg.stateDir}";
          mode = "u=rwx,g=rx,o=rx";
        }
      ];
    };

    shulker.system.modules.backup.dirs = [ cfg.stateDir ];
  };
}
