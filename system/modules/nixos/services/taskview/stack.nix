# Direct loopback targets for Pangolin; schema changes complete before writers start.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.shulker.system.modules.taskview;
  stackTarget = "taskview.target";
  networkService = "docker-network-taskview.service";
  stateService = "taskview-state.service";
  configService = "taskview-config.service";
  migrationService = "taskview-migration.service";
  dockerBin = "${config.virtualisation.docker.package}/bin/docker";

  dbEnv = {
    DB_HOST = "database";
    DB_PORT = "5432";
    DB_NAME = "taskview";
    DB_USER = "taskview";
  };

  healthOptions = testCmd: [
    "--stop-timeout=60"
    "--health-cmd=${testCmd}"
    "--health-interval=30s"
    "--health-timeout=10s"
    "--health-retries=5"
    "--health-start-period=30s"
  ];

  ociServiceDefaults = {
    partOf = [ stackTarget ];
    wantedBy = [ stackTarget ];
    startLimitBurst = 5;
    serviceConfig = {
      Restart = lib.mkOverride 90 "on-failure";
      RestartSec = lib.mkOverride 90 "2s";
    };
  };

  appServiceDefaults = lib.mkMerge [
    ociServiceDefaults
    {
      partOf = [ migrationService ];
      requires = [
        migrationService
        networkService
        stateService
      ];
      after = [
        migrationService
        networkService
        stateService
      ];
    }
  ];

  health = pkgs.writeShellApplication {
    name = "taskview-health-check";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.curl
      pkgs.jq
      cfg.validateStatePackage
    ];
    text = ''
      taskview-validate-state
      for name in database api web mcp centrifugo; do
        [ "$(docker inspect --format '{{.State.Health.Status}}' "taskview-$name")" = healthy ]
      done
      curl --fail --silent --show-error --max-time 10 http://127.0.0.1:${toString cfg.apiPort}/module/auth/login-options | jq -e 'type == "object"' >/dev/null
      curl --fail --silent --show-error --max-time 10 http://127.0.0.1:${toString cfg.mcpPort}/health | jq -e '.status == "ok"' >/dev/null
    '';
  };

  migrate = pkgs.writeShellApplication {
    name = "taskview-migrate";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.util-linux
      pkgs.coreutils
    ];
    text = ''
      exec ${pkgs.bash}/bin/bash ${./migrate.sh} \
        ${lib.escapeShellArg cfg.stateDir} \
        /run/lock/taskview-maintenance.lock \
        ${cfg.validateStatePackage}/bin/taskview-validate-state \
        ${cfg.backupPreparePackage}/bin/taskview-backup-prepare \
        ${lib.escapeShellArg dockerBin} \
        ${lib.escapeShellArg cfg.images.migration}
    '';
  };
in
{
  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      health
    ];

    systemd.targets.taskview = {
      description = "TaskView household task management";
      wantedBy = [ "multi-user.target" ];
    };

    systemd.services.docker-network-taskview = {
      description = "Ensure isolated TaskView Docker bridge networks exist";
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
        docker network inspect taskview_private >/dev/null 2>&1 || docker network create --driver=bridge --internal taskview_private
        docker network inspect taskview_egress >/dev/null 2>&1 || docker network create --driver=bridge taskview_egress
      '';
    };

    virtualisation.oci-containers.containers = {
      "taskview-database" = {
        image = cfg.images.database;
        environment = {
          POSTGRES_DB = "taskview";
          POSTGRES_USER = "taskview";
          POSTGRES_INITDB_ARGS = "--data-checksums";
        };
        environmentFiles = [ "/run/taskview/database.env" ];
        volumes = [ "${cfg.stateDir}/postgres:/var/lib/postgresql/data" ];
        extraOptions = [
          "--network=name=taskview_private,alias=database"
        ]
        ++ healthOptions "pg_isready -U taskview -d taskview && psql -U taskview -d taskview -tAc 'SELECT 1' | grep -qx 1";
        log-driver = "journald";
      };

      "taskview-centrifugo" = {
        image = cfg.images.centrifugo;
        # The root-owned bind mount contains signing keys; no unprivileged host access.
        user = "0:0";
        ports = [ "127.0.0.1:${toString cfg.centrifugoPort}:8000/tcp" ];
        volumes = [ "/run/taskview/centrifugo.json:/centrifugo/config.json:ro" ];
        cmd = [
          "centrifugo"
          "--config=/centrifugo/config.json"
          "--health.enabled"
        ];
        dependsOn = [ "taskview-database" ];
        extraOptions = [
          "--network=name=taskview_private,alias=centrifugo"
          "--network=name=taskview_egress,alias=centrifugo"
        ]
        ++ healthOptions "wget -q -O /dev/null http://127.0.0.1:9000/health";
        log-driver = "journald";
      };

      "taskview-api" = {
        image = cfg.images.api;
        ports = [ "127.0.0.1:${toString cfg.apiPort}:1401/tcp" ];
        environment = dbEnv // {
          APP_PORT = "1401";
          APP_URL = cfg.publicUrl;
          API_PUBLIC_URL = cfg.apiPublicUrl;
          AUTH_LOGIN_METHODS = "password,sso";
          ALLOW_PUBLIC_REGISTRATION = "false";
          PASSWORD_CHANGE_CONFIRMATION = "email";
          INVITE_EMAIL_ENABLED = "true";
          PM2_INSTANCES = "1";
          DB_POOL_MAX = "10";
          JWT_ALG = "HS256";
          ACCESS_LIFE_TIME = "1d";
          REFRESH_LIFE_TIME = "2d";
          CORS_REMOVE_DEFAULT_ALLOWED_ORIGINS = "true";
          CORS_ALLOWED_ORIGINS = "${cfg.publicUrl},capacitor://app.taskview.tech,https://app.taskview.tech";
          TRUST_PROXY = cfg.trustProxy;
          CENTRIFUGO_API_URL = "http://centrifugo:9000";
          CENTRIFUGO_PUBLIC_URL = cfg.centrifugoPublicUrl;
        };
        environmentFiles = [ "/run/taskview/api.env" ];
        dependsOn = [
          "taskview-database"
          "taskview-centrifugo"
        ];
        extraOptions = [
          "--network=name=taskview_private,alias=api"
          "--network=name=taskview_egress,alias=api"
        ]
        ++ healthOptions "node -e \"fetch('http://127.0.0.1:1401/module/auth/login-options').then(async r=>{if(!r.ok)throw Error();await r.json()}).catch(()=>process.exit(1))\"";
        log-driver = "journald";
      };

      "taskview-web" = {
        image = cfg.images.web;
        ports = [ "127.0.0.1:${toString cfg.webPort}:80/tcp" ];
        environment.TASKVIEW_API_URL = cfg.apiPublicUrl;
        dependsOn = [ "taskview-api" ];
        extraOptions = [
          "--network=name=taskview_egress,alias=web"
        ]
        ++ healthOptions "wget -q -O - http://127.0.0.1/ | grep -qi '<!doctype html>'";
        log-driver = "journald";
      };

      "taskview-mcp" = {
        image = cfg.images.mcp;
        ports = [ "127.0.0.1:${toString cfg.mcpPort}:3100/tcp" ];
        environment = {
          TASKVIEW_URL = "http://api:1401";
          MCP_HTTP_PORT = "3100";
        };
        dependsOn = [ "taskview-api" ];
        extraOptions = [
          "--network=name=taskview_egress,alias=mcp"
        ]
        ++ healthOptions "node -e \"fetch('http://127.0.0.1:3100/health').then(async r=>{if(!r.ok||(await r.json()).status!=='ok')throw Error()}).catch(()=>process.exit(1))\"";
        log-driver = "journald";
      };
    };

    systemd.services.docker-taskview-database = lib.mkMerge [
      ociServiceDefaults
      {
        requires = [
          networkService
          stateService
          configService
        ];
        after = [
          networkService
          stateService
          configService
        ];
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/taskview/database.env";
        };
      }
    ];

    systemd.services.taskview-migration = {
      description = "Run TaskView pre-migration backup and database migrations";
      requires = [
        "docker-taskview-database.service"
        stateService
        configService
        networkService
      ];
      after = [
        "docker-taskview-database.service"
        stateService
        configService
        networkService
      ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      restartTriggers = [ cfg.images.migration ];
      unitConfig = {
        RequiresMountsFor = cfg.stateDir;
        ConditionFileNotEmpty = "/run/taskview/migration.env";
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${migrate}/bin/taskview-migrate";
        TimeoutStartSec = 900;
        UMask = "0077";
      };
    };

    systemd.services.docker-taskview-centrifugo = lib.mkMerge [
      appServiceDefaults
      {
        requires = [ configService ];
        after = [ configService ];
        unitConfig.ConditionFileNotEmpty = "/run/taskview/centrifugo.json";
      }
    ];

    systemd.services.docker-taskview-api = lib.mkMerge [
      appServiceDefaults
      {
        requires = [ configService ];
        after = [ configService ];
        unitConfig.ConditionFileNotEmpty = "/run/taskview/api.env";
      }
    ];

    systemd.services.docker-taskview-web = appServiceDefaults;

    systemd.services.docker-taskview-mcp = appServiceDefaults;

    systemd.services.taskview-health-check = {
      description = "Check TaskView containers and application health";
      after = [ stackTarget ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${health}/bin/taskview-health-check";
      };
    };

    systemd.timers.taskview-health-check = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*:0/15";
        RandomizedDelaySec = "2m";
        Persistent = true;
      };
    };
  };
}
