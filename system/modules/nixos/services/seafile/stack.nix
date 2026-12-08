# Own the Seafile Pro container stack via native NixOS OCI containers and systemd units.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.shulker.system.modules.seafile;
  secret = config.services.onepassword-secrets.secrets.seafileEnv;
  composeFactory = import ./compose.nix { inherit pkgs; };
  helpers = composeFactory {
    projectName = "seafile";
    containerNames = {
      seafile = "seafile";
      database = "seafile-mariadb";
      redis = "seafile-redis";
      seasearch = "seafile-seasearch";
      notification = "seafile-notification";
      metadata = "seafile-metadata";
      onlyoffice = "seafile-onlyoffice";
    };
    networkName = "seafile-net";
    stateDir = cfg.stateDir;
    appRuntimeDir = "/run/seafile-app";
    metadataRuntimeDir = "/run/seafile-metadata";
    bindAddress = cfg.bindAddress;
    ports = {
      seafile = cfg.port;
      onlyoffice = cfg.onlyOfficePort;
      notification = cfg.notificationPort;
    };
    urls = {
      hostname = lib.removePrefix "https://" cfg.publicUrl;
      notificationPublic = cfg.notificationPublicUrl;
      notificationInternal = cfg.notificationInternalUrl;
    };
    images = {
      database = cfg.databaseImage;
      metadata = cfg.metadataImage;
      notification = cfg.notificationImage;
      onlyoffice = cfg.onlyOfficeImage;
      redis = cfg.redisImage;
      seafile = cfg.seafileImage;
      seasearch = cfg.seasearchImage;
    };
    metadata = {
      fileCountLimit = cfg.metadataFileCountLimit;
      cacheSize = cfg.metadataCacheSize;
      checkUpdateInterval = cfg.metadataCheckUpdateInterval;
    };
  };
  stackTarget = "seafile.target";
  networkService = "docker-network-seafile.service";
  stateService = "seafile-state.service";
  configService = "seafile-config.service";

  # Single-quote-free so Docker CMD-SHELL passes the full script as one -ec argument to bash.
  notificationHealthCommand = ''exec 3<>/dev/tcp/127.0.0.1/8083; printf "GET /ping HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" >&3; IFS= read -r -u 3 status; [[ "$status" == HTTP/*" 200 "* ]]; cr=$(printf "\r"); while IFS= read -r -u 3 header; do [[ "$header" != "$cr" ]] || break; done; body=; IFS= read -r -u 3 body || [[ -n "$body" ]]; [[ "$body" == "{\"ret\": \"pong\"}" ]]'';
  seasearchHealthCommand = ''token=$(printf "%s:%s" "$SS_FIRST_ADMIN_USER" "$SS_FIRST_ADMIN_PASSWORD" | /usr/bin/base64 | /usr/bin/tr -d "\n"); exec 3<>/dev/tcp/127.0.0.1/4080; printf "GET /api/permissions HTTP/1.0\r\nHost: 127.0.0.1\r\nAuthorization: Basic %s\r\nConnection: close\r\n\r\n" "$token" >&3; IFS= read -r -u 3 status; [[ "$status" == HTTP/*" 200 "* ]]'';

  # Poll until named containers become healthy; tolerate initial container registration lag.
  waitHealthy = pkgs.writeShellApplication {
    name = "seafile-wait-healthy";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
    ];
    text = ''
      timeout_seconds=1800
      if [ "''${1:-}" = --timeout ]; then
        timeout_seconds="''${2:?timeout value is required}"
        shift 2
      fi
      if [ "$#" -lt 1 ]; then
        echo "usage: seafile-wait-healthy [--timeout SECONDS] CONTAINER..." >&2
        exit 64
      fi

      deadline="$((SECONDS + timeout_seconds))"
      for container in "$@"; do
        while :; do
          health="$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container" 2>/dev/null || true)"
          if [ "$health" = healthy ]; then
            break
          fi
          if [ "$SECONDS" -ge "$deadline" ]; then
            echo "Timed out waiting for healthy Seafile container: $container" >&2
            exit 69
          fi
          sleep 1
        done
      done
    '';
  };

  ociServiceDefaults = {
    partOf = [
      stackTarget
      configService
    ];
    wantedBy = [ stackTarget ];
    requires = [
      networkService
      configService
      stateService
    ];
    after = [
      networkService
      configService
      stateService
    ];
    serviceConfig = {
      Restart = lib.mkOverride 90 "always";
      RestartSec = lib.mkOverride 90 "2s";
      TimeoutStopSec = lib.mkOverride 90 150;
    };
  };

  stackLabels = service: [
    "--label=shulker.seafile.stack=seafile"
    "--label=shulker.seafile.service=${service}"
  ];
in
{
  options.shulker.system.modules.seafile = {
    redisStartScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "Rootless-argv Redis entrypoint used by the pinned Alpine image.";
    };
    redisStartScriptText = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Source for the rootless-argv Redis entrypoint.";
    };
    seasearchEntrypointHash = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "Expected upstream SeaSearch entrypoint hash for the pinned image.";
    };
    seasearchStartScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "Fail-closed SeaSearch entrypoint wrapper for graceful shutdown.";
    };
    seasearchStartScriptText = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Source for the fail-closed SeaSearch entrypoint wrapper.";
    };
    metadataEntrypointHash = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "Expected upstream Metadata entrypoint hash for the pinned image.";
    };
    metadataStartScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "Fail-closed Metadata entrypoint wrapper for graceful shutdown.";
    };
    metadataStartScriptText = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Source for the fail-closed Metadata entrypoint wrapper.";
    };
    onlyOfficeConfig = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      internal = true;
      description = "Generated non-secret OnlyOffice local configuration.";
    };
    notificationHealthCommand = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "Notification container health probe command.";
    };
    seasearchHealthCommand = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      internal = true;
      description = "SeaSearch container health probe command.";
    };
  };

  config = lib.mkIf cfg.enable {
    shulker.system.modules.seafile = {
      inherit (helpers)
        metadataEntrypointHash
        metadataStartScript
        metadataStartScriptText
        onlyOfficeConfig
        redisStartScript
        redisStartScriptText
        seasearchEntrypointHash
        seasearchStartScript
        seasearchStartScriptText
        ;
      inherit notificationHealthCommand seasearchHealthCommand;
    };

    systemd.targets.seafile = {
      description = "Seafile Pro container stack";
      wantedBy = [ "multi-user.target" ];
    };

    systemd.services.docker-network-seafile = {
      description = "Ensure the Seafile private and egress Docker networks exist";
      path = [ config.virtualisation.docker.package ];
      requires = [ "docker.service" ];
      after = [ "docker.service" ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        if docker network inspect seafile-net >/dev/null 2>&1; then
          internal="$(docker network inspect --format '{{.Internal}}' seafile-net)"
          [ "$internal" = true ] || {
            echo "seafile-net is not internal" >&2
            exit 65
          }
        else
          docker network create --driver bridge --internal seafile-net
        fi

        if docker network inspect seafile-net-egress >/dev/null 2>&1; then
          internal="$(docker network inspect --format '{{.Internal}}' seafile-net-egress)"
          [ "$internal" = false ] || {
            echo "seafile-net-egress is unexpectedly internal" >&2
            exit 65
          }
        else
          docker network create --driver bridge seafile-net-egress
        fi
      '';
    };

    virtualisation.oci-containers.containers = {
      "seafile-mariadb" = {
        image = cfg.databaseImage;
        pull = "missing";
        environment = {
          MARIADB_AUTO_UPGRADE = "1";
          MYSQL_LOG_CONSOLE = "true";
        };
        volumes = [ "${cfg.stateDir}/database:/var/lib/mysql" ];
        extraOptions = [
          "--network=name=seafile-net,alias=database"
        ]
        ++ stackLabels "database"
        ++ [
          "--stop-timeout=120"
          "--health-cmd=/usr/bin/timeout --signal=TERM --kill-after=1s 4s /usr/local/bin/healthcheck.sh --connect --mariadbupgrade --innodb_initialized"
          "--health-interval=20s"
          "--health-timeout=8s"
          "--health-retries=10"
          "--health-start-period=30s"
        ];
        log-driver = "journald";
      };

      "seafile-redis" = {
        image = cfg.redisImage;
        pull = "missing";
        entrypoint = "/usr/local/sbin/seafile-start-redis";
        cmd = [ "/run/redis/redis.conf" ];
        environmentFiles = [ "/run/seafile-host/redis.env" ];
        volumes = [
          "${helpers.redisStartScript}:/usr/local/sbin/seafile-start-redis:ro"
        ];
        extraOptions = [
          "--network=name=seafile-net,alias=redis"
        ]
        ++ stackLabels "redis"
        ++ [
          "--tmpfs=/run/redis"
          "--stop-timeout=120"
          ''--health-cmd=REDISCLI_AUTH="$REDIS_PASSWORD" redis-cli ping | grep -qx PONG''
          "--health-interval=20s"
          "--health-timeout=5s"
          "--health-retries=10"
        ];
        log-driver = "journald";
      };

      "seafile" = {
        image = cfg.seafileImage;
        pull = "missing";
        dependsOn = [
          "seafile-mariadb"
          "seafile-redis"
        ];
        ports = [ "${cfg.bindAddress}:${toString cfg.port}:80/tcp" ];
        environmentFiles = [ "/run/seafile-host/seafile.env" ];
        environment = {
          SEAFILE_MYSQL_DB_HOST = "database";
          SEAFILE_MYSQL_DB_PORT = "3306";
          SEAFILE_MYSQL_DB_USER = "seafile";
          SEAFILE_MYSQL_DB_CCNET_DB_NAME = "ccnet_db";
          SEAFILE_MYSQL_DB_SEAFILE_DB_NAME = "seafile_db";
          SEAFILE_MYSQL_DB_SEAHUB_DB_NAME = "seahub_db";
          CACHE_PROVIDER = "redis";
          REDIS_HOST = "redis";
          REDIS_PORT = "6379";
          SEAFILE_SERVER_HOSTNAME = lib.removePrefix "https://" cfg.publicUrl;
          SEAFILE_SERVER_PROTOCOL = "https";
          SEAFILE_LOG_TO_STDOUT = "true";
          TIME_ZONE = "Europe/Paris";
          ENABLE_GO_FILESERVER = "true";
          ENABLE_SEADOC = "false";
          ENABLE_NOTIFICATION_SERVER = "true";
          INNER_NOTIFICATION_SERVER_URL = cfg.notificationInternalUrl;
          NOTIFICATION_SERVER_URL = cfg.notificationPublicUrl;
          ENABLE_SEAFILE_AI = "false";
          ENABLE_FACE_RECOGNITION = "false";
          SEAF_SERVER_STORAGE_TYPE = "disk";
          MD_FILE_COUNT_LIMIT = toString cfg.metadataFileCountLimit;
          NON_ROOT = "false";
        };
        volumes = [
          "${cfg.stateDir}/shared:/shared"
          "/run/seafile-app:/run/seafile:ro"
        ];
        extraOptions = [
          "--network=name=seafile-net,alias=seafile"
          "--network=name=seafile-net-egress,alias=seafile"
        ]
        ++ stackLabels "seafile"
        ++ [
          "--stop-timeout=120"
          "--health-cmd=pgrep -f '[s]eafevents.main' >/dev/null && curl --fail --silent http://127.0.0.1:80/ >/dev/null"
          "--health-interval=30s"
          "--health-timeout=10s"
          "--health-retries=10"
          "--health-start-period=30m"
        ];
        log-driver = "journald";
      };

      "seafile-seasearch" = {
        image = cfg.seasearchImage;
        pull = "missing";
        cmd = [ "/usr/local/sbin/seafile-start-seasearch" ];
        environmentFiles = [ "/run/seafile-host/seasearch.env" ];
        environment = {
          SS_MAX_OBJ_CACHE_SIZE = "10GB";
          SS_STORAGE_TYPE = "disk";
          SS_LOG_TO_STDOUT = "true";
          SS_LOG_LEVEL = "info";
        };
        volumes = [
          "${cfg.stateDir}/search:/opt/seasearch/data"
          "${helpers.seasearchStartScript}:/usr/local/sbin/seafile-start-seasearch:ro"
        ];
        extraOptions = [
          "--init"
          "--network=name=seafile-net,alias=seasearch"
        ]
        ++ stackLabels "seasearch"
        ++ [
          "--stop-timeout=120"
          "--health-cmd=/bin/bash -ec '${seasearchHealthCommand}'"
          "--health-interval=30s"
          "--health-timeout=5s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };

      "seafile-notification" = {
        image = cfg.notificationImage;
        pull = "missing";
        dependsOn = [
          "seafile-mariadb"
          "seafile"
        ];
        ports = [ "${cfg.bindAddress}:${toString cfg.notificationPort}:8083/tcp" ];
        environmentFiles = [ "/run/seafile-host/notification.env" ];
        environment = {
          SEAFILE_MYSQL_DB_HOST = "database";
          SEAFILE_MYSQL_DB_PORT = "3306";
          SEAFILE_MYSQL_DB_USER = "seafile";
          SEAFILE_MYSQL_DB_CCNET_DB_NAME = "ccnet_db";
          SEAFILE_MYSQL_DB_SEAFILE_DB_NAME = "seafile_db";
          SEAFILE_LOG_TO_STDOUT = "true";
          NOTIFICATION_SERVER_LOG_LEVEL = "info";
        };
        volumes = [
          "${cfg.stateDir}/shared/seafile/logs:/shared/seafile/logs"
        ];
        extraOptions = [
          "--network=name=seafile-net,alias=notification"
          "--network=name=seafile-net-egress,alias=notification"
        ]
        ++ stackLabels "notification"
        ++ [
          "--stop-timeout=120"
          "--health-cmd=/bin/bash -ec '${notificationHealthCommand}'"
          "--health-interval=30s"
          "--health-timeout=5s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };

      "seafile-metadata" = {
        image = cfg.metadataImage;
        pull = "missing";
        dependsOn = [
          "seafile-mariadb"
          "seafile-redis"
          "seafile"
        ];
        cmd = [ "/usr/local/sbin/seafile-start-metadata" ];
        environmentFiles = [ "/run/seafile-host/metadata.env" ];
        environment = {
          SEAFILE_MYSQL_DB_HOST = "database";
          SEAFILE_MYSQL_DB_PORT = "3306";
          SEAFILE_MYSQL_DB_USER = "seafile";
          SEAFILE_MYSQL_DB_SEAFILE_DB_NAME = "seafile_db";
          SEAFILE_LOG_TO_STDOUT = "true";
          MD_MAX_CACHE_SIZE = cfg.metadataCacheSize;
          MD_CHECK_UPDATE_INTERVAL = cfg.metadataCheckUpdateInterval;
          MD_FILE_COUNT_LIMIT = toString cfg.metadataFileCountLimit;
          SEAF_SERVER_STORAGE_TYPE = "disk";
          MD_STORAGE_TYPE = "disk";
          CACHE_PROVIDER = "redis";
          REDIS_HOST = "redis";
          REDIS_PORT = "6379";
        };
        volumes = [
          "${cfg.stateDir}/shared:/shared"
          "/run/seafile-metadata:/run/seafile:ro"
          "${helpers.metadataStartScript}:/usr/local/sbin/seafile-start-metadata:ro"
        ];
        extraOptions = [
          "--init"
          "--network=name=seafile-net,alias=metadata"
        ]
        ++ stackLabels "metadata"
        ++ [
          "--stop-timeout=120"
          "--health-cmd=test -r /run/seafile/seafile.conf && kill -0 1"
          "--health-interval=30s"
          "--health-timeout=5s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };

      "seafile-onlyoffice" = {
        image = cfg.onlyOfficeImage;
        pull = "missing";
        ports = [ "${cfg.bindAddress}:${toString cfg.onlyOfficePort}:80/tcp" ];
        environmentFiles = [ "/run/seafile-host/onlyoffice.env" ];
        environment = {
          JWT_ENABLED = "true";
          EXAMPLE_ENABLED = "false";
        };
        volumes = [
          "${cfg.stateDir}/onlyoffice/logs:/var/log/onlyoffice"
          "${cfg.stateDir}/onlyoffice/data:/var/www/onlyoffice/Data"
          "${cfg.stateDir}/onlyoffice/lib:/var/lib/onlyoffice"
          "${helpers.onlyOfficeConfig}:/etc/onlyoffice/documentserver/local-production-linux.json:ro"
        ];
        extraOptions = [
          "--network=name=seafile-net,alias=onlyoffice"
          "--network=name=seafile-net-egress,alias=onlyoffice"
        ]
        ++ stackLabels "onlyoffice"
        ++ [
          "--stop-timeout=120"
          ''--health-cmd=test "$(curl --fail --silent http://127.0.0.1/healthcheck)" = true''
          "--health-interval=30s"
          "--health-timeout=10s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };
    };

    systemd.services."docker-seafile-mariadb" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = secret.path;
        };
      }
    ];

    systemd.services."docker-seafile-redis" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/redis.env";
        };
      }
    ];

    systemd.services."docker-seafile" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/seafile.env";
        };
        preStart = lib.mkAfter ''
          ${waitHealthy}/bin/seafile-wait-healthy --timeout 600 seafile-mariadb seafile-redis
        '';
      }
    ];

    systemd.services."docker-seafile-seasearch" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/seasearch.env";
        };
      }
    ];

    systemd.services."docker-seafile-notification" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/notification.env";
        };
        preStart = lib.mkAfter ''
          ${waitHealthy}/bin/seafile-wait-healthy --timeout 1800 seafile-mariadb seafile
        '';
      }
    ];

    systemd.services."docker-seafile-metadata" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/metadata.env";
        };
        preStart = lib.mkAfter ''
          ${waitHealthy}/bin/seafile-wait-healthy --timeout 1800 seafile-mariadb seafile-redis seafile
        '';
      }
    ];

    systemd.services."docker-seafile-onlyoffice" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/seafile-host/onlyoffice.env";
        };
      }
    ];
  };
}
