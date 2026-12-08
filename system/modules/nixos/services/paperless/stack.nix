# Run Paperless and its document-processing dependencies, with local health and schema checks.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.shulker.system.modules.paperless;
  stackTarget = "paperless.target";
  configService = "paperless-config.service";
  networkService = "docker-network-paperless.service";
  stateService = "paperless-state.service";
  environmentFile = config.services.onepassword-secrets.secrets.paperlessEnv.path;
  maintenanceLock = "/run/lock/paperless-maintenance.lock";
  containerNames = [
    "paperless_broker"
    "paperless_postgres"
    "paperless_gotenberg"
    "paperless_tika"
    "paperless_webserver"
  ];
  containerServices = map (name: "docker-${name}.service") containerNames;
  healthCheckRuntimeInputs = [
    cfg.validateStatePackage
    config.virtualisation.docker.package
    pkgs.coreutils
    pkgs.curl
    pkgs.systemd
    pkgs.util-linux
  ];

  # Validate secrets and atomically render runtime env files under /run/paperless.
  renderConfig = pkgs.writeShellApplication {
    name = "paperless-render-config";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.jq
    ];
    text = ''
      readonly runtime_directory=/run/paperless
      required_variables=(
        PAPERLESS_SECRET_KEY
        PAPERLESS_DB_PASSWORD
        PAPERLESS_OIDC_CLIENT_ID
        PAPERLESS_OIDC_CLIENT_SECRET
        PAPERLESS_FASTMAIL_USERNAME
        PAPERLESS_FASTMAIL_APP_PASSWORD
      )

      for variable in "''${required_variables[@]}"; do
        if [ -z "''${!variable:-}" ]; then
          echo "Required Paperless environment variable $variable is missing" >&2
          exit 65
        fi
        if [[ "''${!variable}" == *$'\n'* || "''${!variable}" == *$'\r'* ]]; then
          echo "Required Paperless environment variable $variable must be a single line" >&2
          exit 65
        fi
      done

      PAPERLESS_SOCIALACCOUNT_PROVIDERS="$(${pkgs.jq}/bin/jq --compact-output --null-input \
        --arg client_id "$PAPERLESS_OIDC_CLIENT_ID" \
        --arg client_secret "$PAPERLESS_OIDC_CLIENT_SECRET" \
        --arg server_url ${lib.escapeShellArg "${cfg.oidcIssuer}/.well-known/openid-configuration"} \
        '{
          openid_connect: {
            SCOPE: ["openid", "profile", "email", "groups"],
            APPS: [
              {
                provider_id: "pocket-id",
                name: "Pocket ID",
                client_id: $client_id,
                secret: $client_secret,
                settings: {
                  server_url: $server_url,
                  token_auth_method: "client_secret_post"
                }
              }
            ]
          }
        }')"

      umask 077
      tmp_db="$(mktemp "$runtime_directory/database.env.XXXXXX")"
      tmp_web="$(mktemp "$runtime_directory/webserver.env.XXXXXX")"
      cleanup() {
        rm -f "$tmp_db" "$tmp_web"
      }
      trap cleanup EXIT

      printf 'POSTGRES_PASSWORD=%s\n' "$PAPERLESS_DB_PASSWORD" > "$tmp_db"
      {
        printf 'PAPERLESS_SECRET_KEY=%s\n' "$PAPERLESS_SECRET_KEY"
        printf 'PAPERLESS_DBPASS=%s\n' "$PAPERLESS_DB_PASSWORD"
        printf 'PAPERLESS_SOCIALACCOUNT_PROVIDERS=%s\n' "$PAPERLESS_SOCIALACCOUNT_PROVIDERS"
      } > "$tmp_web"

      chmod 0400 "$tmp_db" "$tmp_web"
      mv -f "$tmp_db" "$runtime_directory/database.env"
      mv -f "$tmp_web" "$runtime_directory/webserver.env"
      trap - EXIT
    '';
  };

  # Check the complete stack and storage under the same lock used for snapshots and administration.
  healthCheck = pkgs.writeShellApplication {
    name = "paperless-health-check";
    runtimeInputs = healthCheckRuntimeInputs;
    text = ''
      if [ "''${PAPERLESS_MAINTENANCE_LOCK_HELD:-0}" != 1 ]; then
        exec 9>${maintenanceLock}
        flock 9
      fi

      for unit in ${lib.escapeShellArgs containerServices}; do
        if ! systemctl is-active --quiet "$unit"; then
          echo "$unit is not active" >&2
          exit 1
        fi
      done

      for container in ${lib.escapeShellArgs containerNames}; do
        if [ "$(docker inspect --format '{{.State.Running}}' "$container")" != true ]; then
          echo "$container is not running" >&2
          exit 1
        fi
      done

      curl --fail --silent --show-error --max-time 10 \
        http://${cfg.bindAddress}:${toString cfg.port}/ >/dev/null

      database_result="$(docker exec paperless_postgres \
        psql --username paperless --dbname paperless \
        --tuples-only --no-align --command 'SELECT 1')"
      if [ "$database_result" != 1 ]; then
        echo "Paperless PostgreSQL query failed" >&2
        exit 1
      fi

      broker_result="$(docker exec paperless_broker valkey-cli ping)"
      if [ "$broker_result" != PONG ]; then
        echo "Paperless broker did not respond" >&2
        exit 1
      fi

      docker exec paperless_webserver python -c '
      import urllib.request

      for name, url in (
          ("Tika", "http://tika:9998/version"),
          ("Gotenberg", "http://gotenberg:3000/health"),
      ):
          with urllib.request.urlopen(url, timeout=10) as response:
              if response.status != 200:
                  raise SystemExit(f"{name} health endpoint returned {response.status}")
      '

      paperless-validate-state
      echo "Paperless web, database, broker, Tika, Gotenberg, and storage are healthy"
    '';
  };

  # Run Django deployment checks and refresh the search index only when needed.
  schemaCheck = pkgs.writeShellApplication {
    name = "paperless-schema-check";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      exec 9>${maintenanceLock}
      flock 9

      if ! systemctl is-active --quiet docker-paperless_webserver.service; then
        echo "Paperless webserver service is not active" >&2
        exit 1
      fi

      docker exec paperless_webserver python manage.py check --deploy
      docker exec paperless_webserver document_index reindex --if-needed
    '';
  };

  ociServiceDefaults = {
    partOf = [ stackTarget ];
    wantedBy = [ stackTarget ];
    requires = [
      networkService
      stateService
    ];
    after = [
      networkService
      stateService
    ];
    serviceConfig = {
      Restart = lib.mkOverride 90 "always";
      RestartSec = lib.mkOverride 90 "2s";
    };
  };
in
{
  options.shulker.system.modules.paperless.healthCheckRuntimeInputs = lib.mkOption {
    type = lib.types.listOf lib.types.package;
    readOnly = true;
    internal = true;
    description = "Packages available on the Paperless health check's runtime PATH.";
  };

  config = lib.mkIf cfg.enable {
    shulker.system.modules.paperless.healthCheckRuntimeInputs = healthCheckRuntimeInputs;

    environment.systemPackages = [
      healthCheck
      schemaCheck
    ];

    systemd.targets.paperless = {
      description = "Paperless document archive stack";
      wantedBy = [ "multi-user.target" ];
    };

    systemd.services.paperless-config = {
      description = "Render runtime Paperless credentials and OIDC settings";
      requires = [ "opnix-secrets.service" ];
      after = [ "opnix-secrets.service" ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      unitConfig.ConditionFileNotEmpty = environmentFile;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        RuntimeDirectory = "paperless";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = "yes";
        EnvironmentFile = environmentFile;
        ExecStart = "${renderConfig}/bin/paperless-render-config";
        UMask = "0077";
      };
    };

    systemd.services.docker-network-paperless = {
      description = "Ensure the Paperless Docker bridge network exists";
      path = [ config.virtualisation.docker.package ];
      requires = [ "docker.service" ];
      after = [ "docker.service" ];
      partOf = [ stackTarget ];
      wantedBy = [ stackTarget ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = "docker network inspect paperless >/dev/null 2>&1 || docker network create --driver=bridge paperless";
    };

    virtualisation.oci-containers.containers = {
      "paperless_broker" = {
        image = cfg.valkeyImage;
        volumes = [ "${cfg.stateDir}/redis:/data" ];
        extraOptions = [
          "--network=paperless"
          "--network-alias=broker"
          "--health-cmd=valkey-cli ping"
          "--health-interval=30s"
          "--health-timeout=10s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };

      "paperless_postgres" = {
        image = cfg.databaseImage;
        volumes = [ "${cfg.stateDir}/postgres:/var/lib/postgresql" ];
        environment = {
          POSTGRES_DB = "paperless";
          POSTGRES_USER = "paperless";
          POSTGRES_INITDB_ARGS = "--data-checksums";
        };
        environmentFiles = [ "/run/paperless/database.env" ];
        extraOptions = [
          "--network=paperless"
          "--network-alias=database"
          "--health-cmd=pg_isready --username paperless --dbname paperless"
          "--health-interval=30s"
          "--health-timeout=10s"
          "--health-retries=5"
        ];
        log-driver = "journald";
      };

      "paperless_gotenberg" = {
        image = cfg.gotenbergImage;
        cmd = [
          "gotenberg"
          "--chromium-disable-javascript=true"
          "--chromium-allow-list=file:///tmp/.*"
        ];
        extraOptions = [
          "--network=paperless"
          "--network-alias=gotenberg"
        ];
        log-driver = "journald";
      };

      "paperless_tika" = {
        image = cfg.tikaImage;
        extraOptions = [
          "--network=paperless"
          "--network-alias=tika"
        ];
        log-driver = "journald";
      };

      "paperless_webserver" = {
        image = cfg.paperlessImage;
        ports = [ "${cfg.bindAddress}:${toString cfg.port}:8000/tcp" ];
        volumes = [
          "${cfg.stateDir}/data:/usr/src/paperless/data"
          "${cfg.stateDir}/media:/usr/src/paperless/media"
          "${cfg.stateDir}/export:/usr/src/paperless/export"
          "${cfg.stateDir}/consume:/usr/src/paperless/consume"
          "/etc/localtime:/etc/localtime:ro"
        ];
        environment = {
          PAPERLESS_DBHOST = "database";
          PAPERLESS_DBENGINE = "postgresql";
          PAPERLESS_DBNAME = "paperless";
          PAPERLESS_DBUSER = "paperless";
          PAPERLESS_REDIS = "redis://broker:6379";
          PAPERLESS_URL = cfg.publicUrl;
          PAPERLESS_TIME_ZONE = "Europe/Paris";
          # Paperless 3.0.5 safely infers French search stemming from the
          # primary OCR language; its explicit setting trips Django app init.
          PAPERLESS_OCR_LANGUAGE = cfg.ocrLanguage;
          PAPERLESS_OCR_LANGUAGES = "fra eng deu";
          PAPERLESS_DATE_PARSER_LANGUAGES = "fr+en+de";
          PAPERLESS_EMPTY_TRASH_DELAY = toString cfg.trashDelayDays;
          PAPERLESS_ARCHIVE_FILE_GENERATION = "auto";
          PAPERLESS_CONSUMER_RECURSIVE = "true";
          PAPERLESS_CONSUMER_DELETE_DUPLICATES = "false";
          PAPERLESS_AUDIT_LOG_ENABLED = "true";
          PAPERLESS_TIKA_ENABLED = "1";
          PAPERLESS_TIKA_ENDPOINT = "http://tika:9998";
          PAPERLESS_TIKA_GOTENBERG_ENDPOINT = "http://gotenberg:3000";
          PAPERLESS_APPS = "allauth.socialaccount.providers.openid_connect";
          PAPERLESS_ACCOUNT_ALLOW_SIGNUPS = "false";
          PAPERLESS_SOCIALACCOUNT_ALLOW_SIGNUPS = "true";
          PAPERLESS_SOCIAL_AUTO_SIGNUP = "true";
          PAPERLESS_DISABLE_REGULAR_LOGIN = "true";
          PAPERLESS_REDIRECT_LOGIN_TO_SSO = "true";
          PAPERLESS_SOCIAL_ACCOUNT_SYNC_GROUPS = "true";
          PAPERLESS_SOCIAL_ACCOUNT_SYNC_GROUPS_CLAIM = "groups";
          PAPERLESS_ACCOUNT_DEFAULT_HTTP_PROTOCOL = "https";
          PAPERLESS_ACCOUNT_EMAIL_VERIFICATION = "none";
          PAPERLESS_PROXY_SSL_HEADER = ''["HTTP_X_FORWARDED_PROTO", "https"]'';
          USERMAP_UID = toString cfg.uid;
          USERMAP_GID = toString cfg.gid;
        };
        environmentFiles = [ "/run/paperless/webserver.env" ];
        dependsOn = [
          "paperless_postgres"
          "paperless_broker"
          "paperless_gotenberg"
          "paperless_tika"
        ];
        extraOptions = [
          "--network=paperless"
          "--network-alias=webserver"
          "--health-cmd=curl -fsSL --max-time 2 http://localhost:8000"
          "--health-interval=30s"
          "--health-timeout=10s"
          "--health-retries=5"
          "--health-start-period=30m"
        ];
        log-driver = "journald";
      };
    };

    systemd.services."docker-paperless_broker" = lib.mkMerge [
      ociServiceDefaults
      {
        unitConfig.RequiresMountsFor = cfg.stateDir;
      }
    ];

    systemd.services."docker-paperless_postgres" = lib.mkMerge [
      ociServiceDefaults
      {
        requires = [ configService ];
        after = [ configService ];
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/paperless/database.env";
        };
      }
    ];

    systemd.services."docker-paperless_gotenberg" = ociServiceDefaults;

    systemd.services."docker-paperless_tika" = ociServiceDefaults;

    systemd.services."docker-paperless_webserver" = lib.mkMerge [
      ociServiceDefaults
      {
        requires = [ configService ];
        after = [ configService ];
        unitConfig = {
          RequiresMountsFor = cfg.stateDir;
          ConditionFileNotEmpty = "/run/paperless/webserver.env";
        };
      }
    ];

    systemd.services.paperless-health-check = {
      description = "Check Paperless container and application health";
      after = [ stackTarget ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${healthCheck}/bin/paperless-health-check";
      };
    };

    systemd.timers.paperless-health-check = {
      description = "Check Paperless health every 15 minutes";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*:0/15";
        Persistent = true;
        RandomizedDelaySec = "5m";
      };
    };

    systemd.services.paperless-schema-check = {
      description = "Check Paperless database schema and search index";
      after = [ stackTarget ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${schemaCheck}/bin/paperless-schema-check";
      };
    };

    systemd.timers.paperless-schema-check = {
      description = "Check Paperless schema and index weekly";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "weekly";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };
  };
}
