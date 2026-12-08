# Run the photo stack with runtime-only OAuth configuration, persistent ZFS state, and snapshot backups.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.shulker.system.modules.immich;
  stackTarget = "immich.target";
  configServiceName = "immich-config";
  networkServiceName = "docker-network-immich";
  stateServiceName = "immich-state";
  containerNames = [
    "immich_postgres"
    "immich_redis"
    "immich_machine_learning"
    "immich_server"
  ];
  containerServices = map (name: "docker-${name}.service") containerNames;
  environmentFile = config.services.onepassword-secrets.secrets.immichEnv.path;
  snapshot = "${cfg.dataset}@${cfg.backupSnapshotName}";
  snapshotPath = "${cfg.stateDir}/.zfs/snapshot/${cfg.backupSnapshotName}";
  maintenanceLock = "/run/lock/immich-maintenance.lock";

  # Render secret-bearing settings under /run and publish each file by atomic rename.
  renderConfig = pkgs.writeShellApplication {
    name = "immich-render-config";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      readonly runtime_directory=/run/immich

      if [ -z "''${DB_PASSWORD:-}" ]; then
        echo "Immich DB_PASSWORD is missing" >&2
        exit 65
      fi
      case "$DB_PASSWORD" in
        *$'\n'*|*$'\r'*)
          echo "Immich DB_PASSWORD must be single-line" >&2
          exit 65
          ;;
      esac
      if [ -z "''${OAUTH_CLIENT_ID:-}" ]; then
        echo "Immich OAUTH_CLIENT_ID is missing" >&2
        exit 65
      fi
      if [ -z "''${OAUTH_CLIENT_SECRET:-}" ]; then
        echo "Immich OAUTH_CLIENT_SECRET is missing" >&2
        exit 65
      fi

      umask 077
      tmp_json="$(mktemp "$runtime_directory/immich.json.XXXXXX")"
      tmp_server_env="$(mktemp "$runtime_directory/server.env.XXXXXX")"
      tmp_postgres_env="$(mktemp "$runtime_directory/postgres.env.XXXXXX")"
      cleanup() {
        rm -f "$tmp_json" "$tmp_server_env" "$tmp_postgres_env"
      }
      trap cleanup EXIT

      jq -n '
        {
          backup: {
            database: {
              cronExpression: "0 02 * * *",
              enabled: true,
              keepLastAmount: 14
            }
          },
          ffmpeg: {
            accel: ${builtins.toJSON cfg.transcodingAcceleration},
            accelDecode: true,
            preferredHwDevice: ${builtins.toJSON cfg.preferredHardwareDevice}
          },
          oauth: {
            autoLaunch: true,
            autoRegister: true,
            buttonText: "Sign in with Pocket ID",
            clientId: env.OAUTH_CLIENT_ID,
            clientSecret: env.OAUTH_CLIENT_SECRET,
            defaultStorageQuota: null,
            enabled: true,
            issuerUrl: ${builtins.toJSON cfg.oidcIssuer},
            mobileOverrideEnabled: false,
            mobileRedirectUri: "",
            profileSigningAlgorithm: "none",
            roleClaim: "immich_role",
            scope: "openid email profile",
            signingAlgorithm: "RS256",
            storageLabelClaim: "preferred_username",
            storageQuotaClaim: "immich_quota",
            timeout: 30000,
            tokenEndpointAuthMethod: "client_secret_post"
          },
          passwordLogin: {
            enabled: false
          },
          server: {
            externalDomain: ${builtins.toJSON cfg.publicUrl}
          },
          storageTemplate: {
            enabled: false,
            hashVerificationEnabled: true
          }
        }
      ' > "$tmp_json"

      jq -e '
        .oauth.enabled == true
        and .oauth.clientId != ""
        and .oauth.clientSecret != ""
        and .ffmpeg.accel == ${builtins.toJSON cfg.transcodingAcceleration}
        and .ffmpeg.preferredHwDevice == ${builtins.toJSON cfg.preferredHardwareDevice}
        and .passwordLogin.enabled == false
        and .storageTemplate.enabled == false
      ' "$tmp_json" >/dev/null

      printf 'DB_PASSWORD=%s\n' "$DB_PASSWORD" > "$tmp_server_env"
      printf 'POSTGRES_PASSWORD=%s\n' "$DB_PASSWORD" > "$tmp_postgres_env"

      chmod 0400 "$tmp_json" "$tmp_server_env" "$tmp_postgres_env"
      mv -f "$tmp_json" "$runtime_directory/immich.json"
      mv -f "$tmp_server_env" "$runtime_directory/server.env"
      mv -f "$tmp_postgres_env" "$runtime_directory/postgres.env"
      trap - EXIT
    '';
  };

  # Stop the Immich target for a consistent ZFS snapshot, then restart it; recover on failure.
  backupPrepare = pkgs.writeShellApplication {
    name = "immich-backup-prepare";
    runtimeInputs = [
      config.boot.zfs.package
      pkgs.coreutils
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      readonly dataset=${lib.escapeShellArg cfg.dataset}
      readonly snapshot_name=${lib.escapeShellArg cfg.backupSnapshotName}
      readonly snapshot=${lib.escapeShellArg snapshot}
      readonly target=${lib.escapeShellArg stackTarget}
      readonly server_unit="docker-immich_server.service"

      if [ "$snapshot" != "$dataset@$snapshot_name" ]; then
        echo "Refusing unexpected Immich snapshot target" >&2
        exit 64
      fi

      exec 9>${maintenanceLock}
      flock 9

      if zfs list -H -o name -t snapshot "$snapshot" >/dev/null 2>&1; then
        zfs destroy "$snapshot"
      fi

      if ! systemctl is-active --quiet "$server_unit"; then
        echo "Immich must be active before taking its backup snapshot" >&2
        exit 1
      fi

      stack_stopped=0
      snapshot_created=0
      recover() {
        status=$?
        trap - EXIT
        if [ "$stack_stopped" -eq 1 ]; then
          systemctl start "$target" ${lib.escapeShellArgs containerServices} || true
        fi
        if [ "$snapshot_created" -eq 1 ] && [ "$status" -ne 0 ]; then
          zfs destroy "$snapshot" || true
        fi
        exit "$status"
      }
      trap recover EXIT
      trap 'exit 1' INT TERM

      systemctl stop "$target" ${lib.escapeShellArgs containerServices}
      stack_stopped=1

      for unit in ${lib.escapeShellArgs containerServices}; do
        if systemctl is-active --quiet "$unit"; then
          echo "$unit failed to stop cleanly before snapshot" >&2
          exit 1
        fi
      done

      zfs snapshot "$snapshot"
      snapshot_created=1

      if [ "''${IMMICH_BACKUP_TEST_FAIL_AFTER_SNAPSHOT:-0}" = 1 ]; then
        echo "Injecting the requested Immich post-snapshot backup failure" >&2
        exit 75
      fi

      systemctl start "$target" ${lib.escapeShellArgs containerServices}
      systemctl is-active --quiet "$server_unit"
      stack_stopped=0

      trap - EXIT INT TERM
    '';
  };

  # Remove the reserved snapshot after archiving, serialized with other maintenance.
  backupCleanup = pkgs.writeShellApplication {
    name = "immich-backup-cleanup";
    runtimeInputs = [
      config.boot.zfs.package
      pkgs.util-linux
    ];
    text = ''
      readonly dataset=${lib.escapeShellArg cfg.dataset}
      readonly snapshot_name=${lib.escapeShellArg cfg.backupSnapshotName}
      readonly snapshot=${lib.escapeShellArg snapshot}

      if [ "$snapshot" != "$dataset@$snapshot_name" ]; then
        echo "Refusing unexpected Immich snapshot target" >&2
        exit 64
      fi

      exec 9>${maintenanceLock}
      flock 9

      if zfs list -H -o name -t snapshot "$snapshot" >/dev/null 2>&1; then
        zfs destroy "$snapshot"
      fi
    '';
  };

  # Verify HTTP, unit state, and container health; skip an inactive stack.
  healthCheck = pkgs.writeShellApplication {
    name = "immich-health-check";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.curl
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      exec 9>${maintenanceLock}
      flock 9

      if ! systemctl is-active --quiet docker-immich_server.service; then
        exit 0
      fi

      curl --fail --silent --show-error \
        http://${cfg.bindAddress}:${toString cfg.port}/api/server/ping >/dev/null

      for unit in ${lib.escapeShellArgs containerServices}; do
        if ! systemctl is-active --quiet "$unit"; then
          echo "$unit is not active" >&2
          exit 1
        fi
      done

      for container in ${lib.escapeShellArgs containerNames}; do
        health_status="$(docker inspect --format '{{.State.Health.Status}}' "$container")"
        if [ "$health_status" != healthy ]; then
          echo "$container is not healthy" >&2
          exit 1
        fi
      done
    '';
  };

  # Check database schema consistency without racing the snapshot lifecycle.
  schemaCheck = pkgs.writeShellApplication {
    name = "immich-schema-check";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      exec 9>${maintenanceLock}
      flock 9

      if ! systemctl is-active --quiet docker-immich_server.service; then
        exit 0
      fi

      docker exec immich_server immich-admin schema-check
    '';
  };

  gpuGroups = [
    "--group-add=${toString config.users.groups.video.gid}"
    "--group-add=${toString config.users.groups.render.gid}"
  ];

  ociServiceDefaults = {
    partOf = [ stackTarget ];
    wantedBy = [ stackTarget ];
    requires = [
      "${networkServiceName}.service"
      "${stateServiceName}.service"
    ];
    after = [
      "${networkServiceName}.service"
      "${stateServiceName}.service"
    ];
    serviceConfig = {
      Restart = lib.mkOverride 90 "always";
      RestartSec = lib.mkOverride 90 "2s";
    };
  };
in
{
  options.shulker.system.modules.immich = {
    enable = lib.mkEnableOption "Immich family photo and video storage";

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/immich";
      description = "Mount point containing all persistent Immich state.";
    };

    dataset = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Dedicated ZFS dataset mounted at stateDir.";
    };

    datasetQuotaBytes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1649267441664;
      description = "Expected ZFS dataset quota in bytes.";
    };

    bindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Host address on which to publish the Immich HTTP listener.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 23237;
      description = "Loopback HTTP port intended for Pangolin.";
    };

    publicUrl = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "https://photos.example.com";
      description = "Public HTTPS URL used by Immich web and native clients.";
    };

    oidcIssuer = lib.mkOption {
      type = lib.types.str;
      default = "";
      example = "https://sso.example.com";
      description = "External OpenID Connect issuer used for Immich authentication.";
    };

    allowSetup = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Temporarily allow creation of the first Immich administrator.";
    };

    transcodingAcceleration = lib.mkOption {
      type = lib.types.enum [
        "disabled"
        "nvenc"
        "qsv"
        "rkmpp"
        "vaapi"
      ];
      default = "disabled";
      description = "Immich FFmpeg hardware-acceleration backend.";
    };

    preferredHardwareDevice = lib.mkOption {
      type = lib.types.str;
      default = "auto";
      example = "/dev/dri/renderD128";
      description = "Immich FFmpeg preferred hardware device.";
    };

    backupSnapshotName = lib.mkOption {
      type = lib.types.str;
      default = "borgmatic";
      description = "Exact ZFS snapshot name reserved for Borgmatic backups.";
    };

    backUpData = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Include a consistent ZFS snapshot of all Immich state in Borgmatic.";
    };

    serverImage = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/immich-app/immich-server:v3.1.0@sha256:b434cb9287eea1471c9974845914d4dd328c9c2d652e446ed4930f99944f0ceb";
      description = "Digest-pinned Immich server container image.";
    };

    machineLearningImage = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/immich-app/immich-machine-learning:v3.1.0-openvino@sha256:4b6ef958e7749fc548377bb23ee219c09c74da8decee080d76dc6a388c39b013";
      description = "Digest-pinned Immich OpenVINO machine-learning image.";
    };

    valkeyImage = lib.mkOption {
      type = lib.types.str;
      default = "docker.io/valkey/valkey:9@sha256:8e8d64b405ce18f41b8e5ee20aa4687a8ed0022d1298f2ce31cdcf3a76e09411";
      description = "Digest-pinned Valkey image used by Immich.";
    };

    databaseImage = lib.mkOption {
      type = lib.types.str;
      default = "ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23";
      description = "Digest-pinned PostgreSQL and VectorChord image used by Immich.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = lib.hasPrefix "https://" cfg.publicUrl;
        message = "Immich publicUrl must use HTTPS.";
      }
      {
        assertion = lib.hasPrefix "https://" cfg.oidcIssuer;
        message = "Immich oidcIssuer must use HTTPS.";
      }
      {
        assertion = lib.elem cfg.bindAddress [
          "127.0.0.1"
          "[::1]"
        ];
        message = "Immich must remain bound to host loopback and be exposed through Pangolin.";
      }
      {
        assertion = cfg.stateDir != "" && lib.hasPrefix "/" cfg.stateDir;
        message = "Immich stateDir must be an absolute path.";
      }
      {
        assertion = cfg.dataset != "";
        message = "Immich requires a dedicated ZFS dataset.";
      }
      {
        assertion =
          cfg.preferredHardwareDevice == "auto"
          || lib.hasPrefix "/dev/dri/renderD" cfg.preferredHardwareDevice;
        message = "Immich preferredHardwareDevice must be auto or a DRM render node.";
      }
      {
        assertion = !(lib.elem "zfsutil" config.fileSystems.${cfg.stateDir}.options);
        message = "Immich uses a legacy-mounted ZFS dataset and must not enable zfsutil.";
      }
      {
        assertion = !cfg.backUpData || config.shulker.system.modules.backup.enable;
        message = "Immich backup coverage requires the Borgmatic backup module.";
      }
      {
        assertion =
          cfg.backupSnapshotName != ""
          && !(lib.hasInfix "/" cfg.backupSnapshotName)
          && !(lib.hasInfix "@" cfg.backupSnapshotName);
        message = "Immich backupSnapshotName must be a simple ZFS snapshot component.";
      }
      {
        assertion = lib.all (image: lib.hasInfix "@sha256:" image) [
          cfg.serverImage
          cfg.machineLearningImage
          cfg.valkeyImage
          cfg.databaseImage
        ];
        message = "Every Immich container image must be pinned by digest.";
      }
    ];

    shulker.system.modules.containers.enable = true;

    environment.systemPackages = [
      backupPrepare
      backupCleanup
    ];

    fileSystems.${cfg.stateDir} = {
      device = cfg.dataset;
      fsType = "zfs";
    };

    systemd.targets.immich = {
      description = "Immich photo and video stack";
      wantedBy = [ "multi-user.target" ];
    };

    systemd.services.${stateServiceName} = {
      description = "Prepare persistent Immich state";
      before = [ stackTarget ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      path = [ pkgs.coreutils ];
      script = ''
        install -d -m 0750 -o root -g root \
          ${lib.escapeShellArg cfg.stateDir}/library \
          ${lib.escapeShellArg cfg.stateDir}/model-cache
        install -d -m 0700 -o 999 -g 999 \
          ${lib.escapeShellArg cfg.stateDir}/postgres
      '';
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
    };

    systemd.services.${configServiceName} = {
      description = "Render runtime Immich configuration and credentials";
      requires = [ "opnix-secrets.service" ];
      after = [ "opnix-secrets.service" ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      unitConfig.ConditionFileNotEmpty = environmentFile;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "immich";
        RuntimeDirectoryMode = "0700";
        EnvironmentFile = environmentFile;
        ExecStart = "${renderConfig}/bin/immich-render-config";
        UMask = "0077";
      };
    };

    systemd.services.${networkServiceName} = {
      description = "Ensure the Immich Docker bridge network exists";
      path = [ config.virtualisation.docker.package ];
      requires = [ "docker.service" ];
      after = [ "docker.service" ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = "docker network inspect immich >/dev/null 2>&1 || docker network create --driver=bridge immich";
    };

    virtualisation.oci-containers.containers = {
      "immich_postgres" = {
        image = cfg.databaseImage;
        volumes = [ "${cfg.stateDir}/postgres:/var/lib/postgresql/data" ];
        environment = {
          POSTGRES_USER = "postgres";
          POSTGRES_DB = "immich";
          POSTGRES_INITDB_ARGS = "--data-checksums";
        };
        environmentFiles = [ "/run/immich/postgres.env" ];
        extraOptions = [
          "--network=immich"
          "--network-alias=database"
          "--shm-size=128mb"
        ];
        log-driver = "journald";
      };

      "immich_redis" = {
        image = cfg.valkeyImage;
        extraOptions = [
          "--network=immich"
          "--network-alias=redis"
          "--health-cmd=redis-cli ping || exit 1"
        ];
        log-driver = "journald";
      };

      "immich_machine_learning" = {
        image = cfg.machineLearningImage;
        volumes = [
          "${cfg.stateDir}/model-cache:/cache"
          "/dev/bus/usb:/dev/bus/usb"
        ];
        extraOptions = [
          "--network=immich"
          "--network-alias=immich-machine-learning"
          "--device=/dev/dri:/dev/dri"
          "--device-cgroup-rule=c 189:* rmw"
        ]
        ++ gpuGroups;
        log-driver = "journald";
      };

      "immich_server" = {
        image = cfg.serverImage;
        ports = [ "${cfg.bindAddress}:${toString cfg.port}:2283/tcp" ];
        volumes = [
          "${cfg.stateDir}/library:/data"
          "/run/immich/immich.json:/etc/immich/immich.json:ro"
          "/etc/localtime:/etc/localtime:ro"
        ];
        environment = {
          IMMICH_ALLOW_SETUP = if cfg.allowSetup then "true" else "false";
          IMMICH_CONFIG_FILE = "/etc/immich/immich.json";
          DB_HOSTNAME = "database";
          DB_USERNAME = "postgres";
          DB_DATABASE_NAME = "immich";
          REDIS_HOSTNAME = "redis";
        };
        environmentFiles = [ "/run/immich/server.env" ];
        dependsOn = [
          "immich_postgres"
          "immich_redis"
          "immich_machine_learning"
        ];
        extraOptions = [
          "--network=immich"
          "--network-alias=immich-server"
          "--device=/dev/dri:/dev/dri"
        ]
        ++ gpuGroups;
        log-driver = "journald";
      };
    };

    systemd.services."docker-immich_postgres" = lib.mkMerge [
      ociServiceDefaults
      {
        requires = [ "${configServiceName}.service" ];
        after = [ "${configServiceName}.service" ];
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/immich/postgres.env";
        };
      }
    ];

    systemd.services."docker-immich_redis" = ociServiceDefaults;

    systemd.services."docker-immich_machine_learning" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig.RequiresMountsFor = cfg.stateDir;
      }
    ];

    systemd.services."docker-immich_server" = lib.mkMerge [
      ociServiceDefaults
      {
        requires = [ "${configServiceName}.service" ];
        after = [ "${configServiceName}.service" ];
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = [
            "/run/immich/server.env"
            "/run/immich/immich.json"
          ];
        };
      }
    ];

    systemd.services.immich-health-check = {
      description = "Check Immich container and HTTP health";
      after = [ stackTarget ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${healthCheck}/bin/immich-health-check";
      };
    };

    systemd.timers.immich-health-check = {
      description = "Check Immich health every 15 minutes";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*:0/15";
        Persistent = true;
        RandomizedDelaySec = "5m";
      };
    };

    systemd.services.immich-schema-check = {
      description = "Check Immich database schema";
      after = [ stackTarget ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${schemaCheck}/bin/immich-schema-check";
      };
    };

    systemd.timers.immich-schema-check = {
      description = "Check the Immich database schema weekly";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };

    # Allow the snapshot hooks to reach ZFS through Borgmatic's device sandbox.
    systemd.services.borgmatic = lib.mkIf cfg.backUpData {
      unitConfig.RequiresMountsFor = [ cfg.stateDir ];
      serviceConfig = {
        PrivateDevices = true;
        DevicePolicy = "closed";
        DeviceAllow = [ "/dev/zfs rw" ];
        BindPaths = [ "/dev/zfs" ];
        CapabilityBoundingSet = [
          "CAP_DAC_READ_SEARCH"
          "CAP_NET_RAW"
          "CAP_SYS_ADMIN"
        ];
      };
    };

    services.borgmatic.settings.commands = lib.mkIf cfg.backUpData [
      {
        before = "action";
        when = [ "create" ];
        run = [ "${backupPrepare}/bin/immich-backup-prepare" ];
      }
      {
        after = "action";
        when = [ "create" ];
        states = [
          "finish"
          "fail"
        ];
        run = [ "${backupCleanup}/bin/immich-backup-cleanup" ];
      }
      {
        after = "error";
        when = [ "create" ];
        run = [ "${backupCleanup}/bin/immich-backup-cleanup" ];
      }
    ];

    # Archive the snapshot so application downtime ends before the remote backup begins.
    shulker.system.modules.backup.dirs = lib.mkIf cfg.backUpData [ snapshotPath ];

    services.onepassword-secrets.secrets.immichEnv = {
      reference = "op://Shulker/${config.networking.hostName}/Immich/Environment";
      services = [
        configServiceName
        "docker-immich_postgres"
        "docker-immich_server"
      ];
      owner = "root";
      group = "root";
      mode = "0400";
    };
  };
}
