# Run Pangolin, its Gerbil tunnel endpoint, and Traefik as one systemd-managed stack.

{
  pkgs,
  lib,
  config,
  ...
}:
let
  cfg = config.shulker.system.modules.pangolin;
  yamlFormat = pkgs.formats.yaml { };
  traefikConfig = yamlFormat.generate "traefik_config.yml" {
    api = {
      insecure = false;
      dashboard = false;
    };
    providers = {
      http = {
        endpoint = "http://pangolin:3001/api/v1/traefik-config";
        pollInterval = "5s";
      };
      file = {
        filename = "/etc/traefik/dynamic_config.yml";
      };
    };
    experimental = {
      plugins = {
        badger = {
          moduleName = "github.com/fosrl/badger";
          version = cfg.badgerVersion;
        };
      };
    };
    log = {
      level = "INFO";
      format = "common";
    };
    certificatesResolvers = {
      letsencrypt = {
        acme = {
          httpChallenge = {
            entryPoint = "web";
          };
          email = cfg.acmeEmail;
          storage = "/letsencrypt/acme.json";
          caServer = "https://acme-v02.api.letsencrypt.org/directory";
        };
      };
    };
    entryPoints = {
      web = {
        address = ":80";
      };
      websecure = {
        address = ":443";
        transport = {
          respondingTimeouts = {
            readTimeout = "30m";
          };
        };
        http = {
          tls = {
            certResolver = "letsencrypt";
          };
          encodedCharacters = {
            allowEncodedSlash = true;
            allowEncodedQuestionMark = true;
          };
        };
      };
    };
    serversTransport = {
      insecureSkipVerify = true;
    };
    ping = {
      entryPoint = "web";
    };
  };
  dynamicConfig = yamlFormat.generate "dynamic_config.yml" {
    http = {
      middlewares = {
        badger = {
          plugin = {
            badger = {
              disableForwardAuth = true;
            };
          };
        };
        redirect-to-https = {
          redirectScheme = {
            scheme = "https";
          };
        };
      };
      routers = {
        main-app-router-redirect = {
          rule = "Host(`${cfg.dashboardDomain}`)";
          service = "next-service";
          entryPoints = [ "web" ];
          middlewares = [
            "redirect-to-https"
            "badger"
          ];
        };
        next-router = {
          rule = "Host(`${cfg.dashboardDomain}`) && !PathPrefix(`/api/v1`)";
          service = "next-service";
          entryPoints = [ "websecure" ];
          middlewares = [ "badger" ];
          tls = {
            certResolver = "letsencrypt";
          };
        };
        api-router = {
          rule = "Host(`${cfg.dashboardDomain}`) && PathPrefix(`/api/v1`)";
          service = "api-service";
          entryPoints = [ "websecure" ];
          middlewares = [ "badger" ];
          tls = {
            certResolver = "letsencrypt";
          };
        };
      }
      // lib.optionalAttrs (cfg.integrationApiDomain != null) {
        int-api-router-redirect = {
          rule = "Host(`${cfg.integrationApiDomain}`)";
          service = "int-api-service";
          entryPoints = [ "web" ];
          middlewares = [
            "redirect-to-https"
            "badger"
          ];
        };
        int-api-router = {
          rule = "Host(`${cfg.integrationApiDomain}`)";
          service = "int-api-service";
          entryPoints = [ "websecure" ];
          tls = {
            certResolver = "letsencrypt";
          };
        };
      };
      services = {
        next-service = {
          loadBalancer = {
            servers = [
              {
                url = "http://pangolin:3002";
              }
            ];
          };
        };
        api-service = {
          loadBalancer = {
            servers = [
              {
                url = "http://pangolin:3000";
              }
            ];
          };
        };
      }
      // lib.optionalAttrs (cfg.integrationApiDomain != null) {
        int-api-service = {
          loadBalancer = {
            servers = [
              {
                url = "http://pangolin:3003";
              }
            ];
          };
        };
      };
    };
    tcp = {
      serversTransports = {
        pp-transport-v1 = {
          proxyProtocol = {
            version = 1;
          };
        };
        pp-transport-v2 = {
          proxyProtocol = {
            version = 2;
          };
        };
      };
    };
  };
in
with lib;
{
  options.shulker.system.modules.pangolin = {
    enable = lib.mkEnableOption "Enable pangolin";
    impermanence = mkEnableOption "Enable impermanence.";
    stateDir = mkOption {
      type = types.str;
      default = "/var/lib/pangolin";
      description = "State Directory.";
    };
    dashboardDomain = mkOption {
      type = types.str;
      default = "proxy.shulker.link";
      description = "Public hostname for the Pangolin dashboard and API.";
    };
    acmeEmail = mkOption {
      type = types.str;
      default = "conquerix@shulker.link";
      description = "ACME registration email used by Traefik for Let's Encrypt certificates.";
    };
    integrationApiDomain = mkOption {
      type = types.nullOr types.str;
      default = "api.shulker.link";
      description = "Optional public hostname for the Pangolin Integration API.";
    };
    badgerVersion = mkOption {
      type = types.str;
      default = "v1.4.1";
      description = "Version of the fosrl/badger Traefik plugin.";
    };
  };

  config = lib.mkIf cfg.enable {

    shulker.system.modules.containers.enable = true;
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir}/config 0750 root root - -"
      "d ${cfg.stateDir}/config/letsencrypt 0750 root root - -"
      "d ${cfg.stateDir}/config/traefik/logs 0750 root root - -"
    ];

    # Gerbil container
    virtualisation.oci-containers.containers."gerbil" = {
      image = "docker.io/fosrl/gerbil:latest@sha256:431aaed724dab25e7b7b5519abd756a37401956cd4d1f9b696fedbb16f9e4ae6";
      volumes = [ "${cfg.stateDir}/config:/var/config:rw" ];
      ports = [
        "51820:51820/udp"
        "21820:21820/udp"
        "443:443/tcp"
        "80:80/tcp"
      ];
      cmd = [
        "--reachableAt=http://gerbil:3004"
        "--generateAndSaveKeyTo=/var/config/key"
        "--remoteConfig=http://pangolin:3001/api/v1/"
      ];
      dependsOn = [ "pangolin" ];
      log-driver = "journald";
      extraOptions = [
        "--cap-add=NET_ADMIN"
        "--cap-add=SYS_MODULE"
        "--network-alias=gerbil"
        "--network=pangolin"
      ];
    };
    systemd.services."docker-gerbil" = {
      serviceConfig = {
        Restart = lib.mkOverride 90 "always";
        RestartMaxDelaySec = lib.mkOverride 90 "1m";
        RestartSec = lib.mkOverride 90 "100ms";
        RestartSteps = lib.mkOverride 90 9;
      };
      after = [ "docker-network-pangolin.service" ];
      requires = [ "docker-network-pangolin.service" ];
      partOf = [ "docker-compose-pangolin-root.target" ];
      wantedBy = [ "docker-compose-pangolin-root.target" ];
    };

    # Pangolin container
    virtualisation.oci-containers.containers."pangolin" = {
      image = "docker.io/fosrl/pangolin:ee-latest@sha256:664263615d0c9042d0d8e9927b7aae938cd1f9dcf524252167314656c9ed425b";
      volumes = [ "${cfg.stateDir}/config:/app/config:rw" ];
      log-driver = "journald";
      extraOptions = [
        "--health-cmd=/usr/bin/curl -f http://localhost:3001/api/v1/"
        "--health-interval=10s"
        "--health-retries=15"
        "--health-timeout=10s"
        "--network-alias=pangolin"
        "--network=pangolin"
      ];
    };
    systemd.services."docker-pangolin" = {
      serviceConfig = {
        Restart = lib.mkOverride 90 "always";
        RestartMaxDelaySec = lib.mkOverride 90 "1m";
        RestartSec = lib.mkOverride 90 "100ms";
        RestartSteps = lib.mkOverride 90 9;
      };
      after = [ "docker-network-pangolin.service" ];
      requires = [ "docker-network-pangolin.service" ];
      partOf = [ "docker-compose-pangolin-root.target" ];
      wantedBy = [ "docker-compose-pangolin-root.target" ];
    };

    # Traefik shares Gerbil's network namespace and uses the ports published there.
    virtualisation.oci-containers.containers."traefik" = {
      image = "docker.io/traefik:v3.6@sha256:f5dba1e65167778cd5f8d1b463fc5d200f49d40c6458fc9f4b391a68ebfb9534";
      volumes = [
        "${cfg.stateDir}/config/letsencrypt:/letsencrypt:rw"
        "${traefikConfig}:/etc/traefik/traefik_config.yml:ro"
        "${dynamicConfig}:/etc/traefik/dynamic_config.yml:ro"
        "${cfg.stateDir}/config/traefik/logs:/var/log/traefik:rw"
      ];
      cmd = [ "--configFile=/etc/traefik/traefik_config.yml" ];
      dependsOn = [
        "gerbil"
        "pangolin"
      ];
      log-driver = "journald";
      extraOptions = [ "--network=container:gerbil" ];
    };
    systemd.services."docker-traefik" = {
      serviceConfig = {
        Restart = lib.mkOverride 90 "always";
        RestartMaxDelaySec = lib.mkOverride 90 "1m";
        RestartSec = lib.mkOverride 90 "100ms";
        RestartSteps = lib.mkOverride 90 9;
      };
      partOf = [ "docker-compose-pangolin-root.target" ];
      wantedBy = [ "docker-compose-pangolin-root.target" ];
    };

    # Pangolin network
    systemd.services."docker-network-pangolin" = {
      path = [ pkgs.docker ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStop = "docker network rm -f pangolin";
      };
      script = "docker network inspect pangolin || docker network create pangolin --driver=bridge";
      partOf = [ "docker-compose-pangolin-root.target" ];
      wantedBy = [ "docker-compose-pangolin-root.target" ];
    };

    # Stop containers and their network together; bind-mounted application state survives.
    systemd.targets."docker-compose-pangolin-root" = {
      unitConfig = {
        Description = "Root target generated by compose2nix.";
      };
      wantedBy = [ "multi-user.target" ];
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
    services.borgmatic.settings.sqlite_databases = [
      {
        name = "pangolin-db";
        path = "${cfg.stateDir}/config/db/db.sqlite";
      }
    ];
  };
}
