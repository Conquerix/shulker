# Guard Seafile storage, container startup, secrets, and account boundaries.
{
  system,
  pkgs,
  wardenConfig,
  services,
  ...
}:

let
  seafile = wardenConfig.shulker.system.modules.seafile;
  seafileConfigService = services."seafile-config";
  seafileNetworkService = services."docker-network-seafile";
  seafileStateService = services."seafile-state";
  seafileTarget = wardenConfig.systemd.targets.seafile;
  ociContainers = wardenConfig.virtualisation.oci-containers.containers;
  seafileContainerNames = [
    "seafile"
    "seafile-mariadb"
    "seafile-metadata"
    "seafile-notification"
    "seafile-onlyoffice"
    "seafile-redis"
    "seafile-seasearch"
  ];
  systemPackageNames = map pkgs.lib.getName wardenConfig.environment.systemPackages;
  seafileBootstrapPackageNames = [
    "seafile-list-users"
    "seafile-license-status"
    "seafile-promote-oauth-admin"
    "seafile-revoke-oauth-admin"
    "seafile-reset-native-admin"
    "seafile-bootstrap-status"
  ];
  seafileBootstrapPackages = builtins.filter (
    package: builtins.elem (pkgs.lib.getName package) seafileBootstrapPackageNames
  ) wardenConfig.environment.systemPackages;
in
{
  seafile-core-contract =
    assert seafile.enable;
    assert seafile.version == "13.0.25";
    assert seafile.licenseUserLimit == 3;
    assert seafile.stateDir == "/storage/flash/seafile";
    assert seafile.dataset == "flash_pool/flash/storage/seafile";
    assert seafile.datasetQuotaBytes == 1649267441664;
    assert seafile.bindAddress == "127.0.0.1";
    assert seafile.port == 23239;
    assert seafile.onlyOfficePort == 23240;
    assert seafile.notificationPort == 23241;
    assert seafile.publicUrl == "https://files.shulker.link";
    assert seafile.onlyOfficePublicUrl == "https://office.shulker.link";
    assert seafile.oidcIssuer == "https://sso.shulker.link";
    assert seafile.oauthCallbackUrl == "https://files.shulker.link/oauth/callback/";
    assert seafile.notificationPublicUrl == "https://files.shulker.link/notification";
    assert seafile.notificationInternalUrl == "http://seafile-notification:8083";
    assert seafile.onlyOfficeApiUrl == "https://office.shulker.link/web-apps/apps/api/documents/api.js";
    assert seafile.metadataFileCountLimit == 100000;
    assert seafile.metadataCacheSize == "1GB";
    assert seafile.metadataCheckUpdateInterval == "30m";
    assert seafile.logicalDumpRetention == 14;
    assert
      seafile.editableExtensions == [
        "docx"
        "xlsx"
        "pptx"
        "csv"
      ];
    assert
      seafile.seafileImage
      == "docker.io/seafileltd/seafile-pro-mc:13.0.25@sha256:82fa05a844303912066a7ded86864dbf6fb45273f08f6448a0842863beefabb4";
    assert
      seafile.databaseImage
      == "docker.io/library/mariadb:10.11.18@sha256:992d5668eb9a5f153253c2f13d4e72717b7c24a27f271f47647af3b7e5a3c109";
    assert
      seafile.redisImage
      == "docker.io/library/redis:7.4.10-alpine@sha256:9702d01c1f10c3ea9f48211b4362e44f154ff02d063e6f7268eba804059f53bf";
    assert
      seafile.seasearchImage
      == "docker.io/seafileltd/seasearch:1.0.4@sha256:192284f4f2fe7ca879fdfb8301dd0ebc6a5da6efaa4a99c53febfad8a75b7edc";
    assert
      seafile.notificationImage
      == "docker.io/seafileltd/notification-server:13.0.21@sha256:be7b6c6887b921a86ec4990c0c8b0b57f7f5ba3046dcf0adb007bbc80abaec86";
    assert
      seafile.metadataImage
      == "docker.io/seafileltd/seafile-md-server:13.0.22@sha256:8ccee7ea9139c288a24bf1d7e29c5a1579256ee5f887eb93967e790f571eb973";
    assert
      seafile.onlyOfficeImage
      == "docker.io/onlyoffice/documentserver:9.4.0.1@sha256:e231bc62da8c1f0c1f78188f8c7e17e67716f38955d0ad1d703cf911ad6db84b";
    assert pkgs.lib.all (image: pkgs.lib.hasInfix "@sha256:" image) [
      seafile.seafileImage
      seafile.databaseImage
      seafile.redisImage
      seafile.seasearchImage
      seafile.notificationImage
      seafile.metadataImage
      seafile.onlyOfficeImage
    ];
    assert builtins.hasAttr "seafile-state" services;
    assert seafileStateService.unitConfig.RequiresMountsFor == seafile.stateDir;
    assert pkgs.lib.any (
      package: (package.pname or package.name) == "diffutils"
    ) seafile.validateStateRuntimeInputs;
    assert pkgs.lib.any (
      package: (package.pname or package.name) == "diffutils"
    ) seafile.parseEnvironmentRuntimeInputs;
    assert
      wardenConfig.services.onepassword-secrets.secrets.seafileEnv.services == [
        "seafile-config"
        "docker-seafile-redis"
        "docker-seafile"
        "docker-seafile-seasearch"
        "docker-seafile-notification"
        "docker-seafile-metadata"
        "docker-seafile-onlyoffice"
      ];
    pkgs.runCommand "seafile-core-contract" { } ''
      touch "$out"
    '';

  # Run evaluated scripts with fixture paths and simulated host/container boundaries.
  seafile-runtime-state-machine-contract =
    let
      validator = pkgs.writeText "seafile-validate-state-under-test" ''
        ${seafile.validateStateScript}
      '';
      validatorPackage = pkgs.writeShellApplication {
        name = "seafile-validate-state-contract-wrapper";
        text = seafile.validateStateScript;
      };
      parserPackage = pkgs.writeShellApplication {
        name = "seafile-parse-environment";
        runtimeInputs = [ pkgs.coreutils ];
        text = seafile.parseEnvironmentScript;
      };
      rendererPackage = pkgs.writeShellApplication {
        name = "seafile-render-runtime-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
          pkgs.util-linux
          parserPackage
        ];
        text = seafile.renderRuntimeConfigScript;
      };
      reconcilerPackage = pkgs.writeShellApplication {
        name = "seafile-reconcile-runtime-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnugrep
          pkgs.util-linux
          parserPackage
        ];
        text = seafile.reconcileRuntimeConfigScript;
      };
    in
    pkgs.runCommand "seafile-runtime-state-machine-contract"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.findutils
          pkgs.gawk
          pkgs.gnugrep
          pkgs.gnused
          pkgs.util-linux
          validatorPackage
        ];
      }
      ''
        ${pkgs.bash}/bin/bash ${../tests/seafile-runtime-state-machine.sh} \
          ${validator} \
          ${rendererPackage}/bin/seafile-render-runtime-config \
          ${reconcilerPackage}/bin/seafile-reconcile-runtime-config
        touch "$out"
      '';

  seafile-stack-contract =
    let
      seafileOci = pkgs.lib.genAttrs seafileContainerNames (name: ociContainers.${name});
      environmentKeys = container: builtins.attrNames (container.environment or { });
      publications = pkgs.lib.concatMap (name: seafileOci.${name}.ports or [ ]) seafileContainerNames;
      hasOption = option: container: builtins.elem option (container.extraOptions or [ ]);
      hasOptionPrefix =
        prefix: container:
        pkgs.lib.any (option: pkgs.lib.hasPrefix prefix option) (container.extraOptions or [ ]);
      networkOptions =
        container:
        pkgs.lib.filter (option: pkgs.lib.hasPrefix "--network=" option) (container.extraOptions or [ ]);
      ociJson = builtins.toJSON seafileOci;
      # Adapt container paths only; keep entrypoint text available for portability checks.
      redisStartScriptUnderTest = pkgs.writeText "seafile-start-redis-under-test" (
        seafile.redisStartScriptText
      );
      redisStartScriptRuntimeUnderTest = pkgs.writeText "seafile-start-redis-runtime-under-test" (
        builtins.replaceStrings
          [
            "/run/redis"
            "/usr/bin/setpriv"
            "/usr/local/bin/redis-server"
          ]
          [
            "$TMPDIR/redis-runtime"
            "$TMPDIR/redis-stubs/setpriv"
            "$TMPDIR/redis-stubs/redis-server"
          ]
          seafile.redisStartScriptText
      );
      notificationHealthProbeUnderTest = pkgs.writeTextFile {
        name = "seafile-notification-health-probe-under-test";
        executable = true;
        text = ''
          #!${pkgs.bash}/bin/bash
          set -e
          ${builtins.replaceStrings
            [
              ''exec 3<>/dev/tcp/127.0.0.1/8083; printf "GET /ping HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n" >&3; ''
            ]
            [ ''exec 3<"$1"; '' ]
            seafile.notificationHealthCommand
          }
        '';
      };
      # Matching, ambiguous, and changed entrypoints test the pinned-image patch boundary.
      metadataEntrypointText = ''
        #!/bin/bash
        cd "$METADATA_TEST_DIR"
        ./seaf-md-server
      '';
      metadataEntrypointUnderTest = pkgs.writeText "seafile-metadata-entrypoint-under-test" metadataEntrypointText;
      metadataAmbiguousEntrypointText = metadataEntrypointText + ''
        ./seaf-md-server
      '';
      metadataAmbiguousEntrypointUnderTest = pkgs.writeText "seafile-metadata-ambiguous-entrypoint-under-test" metadataAmbiguousEntrypointText;
      metadataHashDriftEntrypointUnderTest =
        pkgs.writeText "seafile-metadata-hash-drift-entrypoint-under-test"
          (metadataEntrypointText + "# upstream drift\n");
      metadataStartScriptUnderTest = pkgs.writeText "seafile-start-metadata-under-test" (
        seafile.metadataStartScriptText
      );
      metadataStartScriptRuntimeUnderTest = pkgs.writeTextFile {
        name = "seafile-start-metadata-runtime-under-test";
        executable = true;
        text =
          builtins.replaceStrings
            [
              "/opt/scripts/entrypoint.sh"
              seafile.metadataEntrypointHash
              "/bin/bash"
            ]
            [
              (toString metadataEntrypointUnderTest)
              (builtins.hashString "sha256" metadataEntrypointText)
              "${pkgs.bash}/bin/bash"
            ]
            seafile.metadataStartScriptText;
      };
      metadataAmbiguousStartScriptRuntimeUnderTest = pkgs.writeTextFile {
        name = "seafile-start-metadata-ambiguous-runtime-under-test";
        executable = true;
        text =
          builtins.replaceStrings
            [
              "/opt/scripts/entrypoint.sh"
              seafile.metadataEntrypointHash
              "/bin/bash"
            ]
            [
              (toString metadataAmbiguousEntrypointUnderTest)
              (builtins.hashString "sha256" metadataAmbiguousEntrypointText)
              "${pkgs.bash}/bin/bash"
            ]
            seafile.metadataStartScriptText;
      };
      metadataHashDriftStartScriptRuntimeUnderTest = pkgs.writeTextFile {
        name = "seafile-start-metadata-hash-drift-runtime-under-test";
        executable = true;
        text =
          builtins.replaceStrings
            [
              "/opt/scripts/entrypoint.sh"
              "/bin/bash"
            ]
            [
              (toString metadataHashDriftEntrypointUnderTest)
              "${pkgs.bash}/bin/bash"
            ]
            seafile.metadataStartScriptText;
      };
      metadataServerUnderTest = pkgs.writeTextFile {
        name = "seaf-md-server-under-test";
        executable = true;
        text = ''
          #!${pkgs.bash}/bin/bash
          trap 'sleep 1; printf completed >"$METADATA_TEST_DIR/completed"; exit 0' TERM
          printf ready >"$METADATA_TEST_DIR/ready"
          while :; do
            sleep 1
          done
        '';
      };
      seasearchEntrypointText = ''
        #!/bin/bash
        cd "$SEASEARCH_TEST_DIR"
        ./seasearch
        echo idle
      '';
      seasearchEntrypointUnderTest = pkgs.writeText "seafile-seasearch-entrypoint-under-test" seasearchEntrypointText;
      seasearchHashDriftEntrypointUnderTest =
        pkgs.writeText "seafile-seasearch-hash-drift-entrypoint-under-test"
          (seasearchEntrypointText + "# upstream drift\n");
      seasearchStartScriptUnderTest = pkgs.writeText "seafile-start-seasearch-under-test" (
        seafile.seasearchStartScriptText
      );
      seasearchStartScriptRuntimeUnderTest = pkgs.writeTextFile {
        name = "seafile-start-seasearch-runtime-under-test";
        executable = true;
        text =
          builtins.replaceStrings
            [
              "/opt/scripts/entrypoint.sh"
              seafile.seasearchEntrypointHash
              "/bin/bash"
            ]
            [
              (toString seasearchEntrypointUnderTest)
              (builtins.hashString "sha256" seasearchEntrypointText)
              "${pkgs.bash}/bin/bash"
            ]
            seafile.seasearchStartScriptText;
      };
      seasearchHashDriftStartScriptRuntimeUnderTest = pkgs.writeTextFile {
        name = "seafile-start-seasearch-hash-drift-runtime-under-test";
        executable = true;
        text =
          builtins.replaceStrings
            [
              "/opt/scripts/entrypoint.sh"
              "/bin/bash"
            ]
            [
              (toString seasearchHashDriftEntrypointUnderTest)
              "${pkgs.bash}/bin/bash"
            ]
            seafile.seasearchStartScriptText;
      };
      seasearchServerUnderTest = pkgs.writeTextFile {
        name = "seasearch-under-test";
        executable = true;
        text = ''
          #!${pkgs.bash}/bin/bash
          trap 'sleep 1; printf completed >"$SEASEARCH_TEST_DIR/completed"; exit 0' TERM
          printf ready >"$SEASEARCH_TEST_DIR/ready"
          while :; do
            sleep 1
          done
        '';
      };
      seasearchFailingServerUnderTest = pkgs.writeTextFile {
        name = "seasearch-failing-under-test";
        executable = true;
        text = ''
          #!${pkgs.bash}/bin/bash
          exit 23
        '';
      };
    in
    # The exact component, network, and systemd unit sets prevent accidental exposure or stack drift.
    assert pkgs.lib.all (name: builtins.hasAttr name ociContainers) seafileContainerNames;
    assert !(builtins.hasAttr "seafile-compose" services);
    assert !(builtins.hasAttr "seafile-image-pull" services);
    assert !(builtins.hasAttr "seafile-compose-recovery" services);
    assert !(builtins.hasAttr "seafile-compose-recovery" wardenConfig.systemd.timers);
    assert seafileTarget.wantedBy == [ "multi-user.target" ];
    assert pkgs.lib.hasInfix "seafile-net" seafileNetworkService.script;
    assert pkgs.lib.hasInfix "seafile-net-egress" seafileNetworkService.script;
    assert pkgs.lib.hasInfix "--internal" seafileNetworkService.script;
    assert
      networkOptions seafileOci."seafile" == [
        "--network=name=seafile-net,alias=seafile"
        "--network=name=seafile-net-egress,alias=seafile"
      ];
    assert seafileOci."seafile".environment.SEAFILE_LOG_TO_STDOUT == "true";
    assert hasOption
      "--health-cmd=pgrep -f '[s]eafevents.main' >/dev/null && curl --fail --silent http://127.0.0.1:80/ >/dev/null"
      seafileOci."seafile";
    assert
      networkOptions seafileOci."seafile-onlyoffice" == [
        "--network=name=seafile-net,alias=onlyoffice"
        "--network=name=seafile-net-egress,alias=onlyoffice"
      ];
    assert
      networkOptions seafileOci."seafile-notification" == [
        "--network=name=seafile-net,alias=notification"
        "--network=name=seafile-net-egress,alias=notification"
      ];
    assert
      networkOptions seafileOci."seafile-mariadb" == [ "--network=name=seafile-net,alias=database" ];
    assert networkOptions seafileOci."seafile-redis" == [ "--network=name=seafile-net,alias=redis" ];
    assert
      networkOptions seafileOci."seafile-seasearch" == [ "--network=name=seafile-net,alias=seasearch" ];
    assert
      networkOptions seafileOci."seafile-metadata" == [ "--network=name=seafile-net,alias=metadata" ];
    assert
      publications == [
        "127.0.0.1:23239:80/tcp"
        "127.0.0.1:23241:8083/tcp"
        "127.0.0.1:23240:80/tcp"
      ];
    assert pkgs.lib.all (container: container.log-driver == "journald") (
      builtins.attrValues seafileOci
    );
    assert pkgs.lib.all (container: container.pull == "missing") (builtins.attrValues seafileOci);
    assert pkgs.lib.all (hasOption "--stop-timeout=120") (builtins.attrValues seafileOci);
    assert pkgs.lib.all (container: !(container.privileged or false)) (builtins.attrValues seafileOci);
    # Bind mounts and environmentFiles allowlists enforce per-container state and least-privilege secret access.
    assert hasOption "--tmpfs=/run/redis" seafileOci."seafile-redis";
    assert seafileOci."seafile-redis".entrypoint == "/usr/local/sbin/seafile-start-redis";
    assert seafileOci."seafile-redis".cmd == [ "/run/redis/redis.conf" ];
    assert
      seafileOci."seafile-redis".volumes == [
        "${seafile.redisStartScript}:/usr/local/sbin/seafile-start-redis:ro"
      ];
    assert
      seafileOci."seafile".volumes == [
        "/storage/flash/seafile/shared:/shared"
        "/run/seafile-app:/run/seafile:ro"
      ];
    assert
      seafileOci."seafile-mariadb".volumes == [
        "/storage/flash/seafile/database:/var/lib/mysql"
      ];
    assert
      seafileOci."seafile-seasearch".volumes == [
        "/storage/flash/seafile/search:/opt/seasearch/data"
        "${seafile.seasearchStartScript}:/usr/local/sbin/seafile-start-seasearch:ro"
      ];
    assert
      seafileOci."seafile-notification".volumes == [
        "/storage/flash/seafile/shared/seafile/logs:/shared/seafile/logs"
      ];
    assert
      seafileOci."seafile-metadata".volumes == [
        "/storage/flash/seafile/shared:/shared"
        "/run/seafile-metadata:/run/seafile:ro"
        "${seafile.metadataStartScript}:/usr/local/sbin/seafile-start-metadata:ro"
      ];
    assert
      seafileOci."seafile-onlyoffice".volumes == [
        "/storage/flash/seafile/onlyoffice/logs:/var/log/onlyoffice"
        "/storage/flash/seafile/onlyoffice/data:/var/www/onlyoffice/Data"
        "/storage/flash/seafile/onlyoffice/lib:/var/lib/onlyoffice"
        "${seafile.onlyOfficeConfig}:/etc/onlyoffice/documentserver/local-production-linux.json:ro"
      ];
    assert seafileOci."seafile-mariadb".environmentFiles == [ ];
    assert seafileOci."seafile-redis".environmentFiles == [ "/run/seafile-host/redis.env" ];
    assert seafileOci."seafile".environmentFiles == [ "/run/seafile-host/seafile.env" ];
    assert seafileOci."seafile-seasearch".environmentFiles == [ "/run/seafile-host/seasearch.env" ];
    assert
      seafileOci."seafile-notification".environmentFiles == [ "/run/seafile-host/notification.env" ];
    assert seafileOci."seafile-metadata".environmentFiles == [ "/run/seafile-host/metadata.env" ];
    assert seafileOci."seafile-onlyoffice".environmentFiles == [ "/run/seafile-host/onlyoffice.env" ];
    assert environmentKeys seafileOci."seafile-redis" == [ ];
    assert
      environmentKeys seafileOci."seafile-onlyoffice" == [
        "EXAMPLE_ENABLED"
        "JWT_ENABLED"
      ];
    assert
      environmentKeys seafileOci."seafile-notification" == [
        "NOTIFICATION_SERVER_LOG_LEVEL"
        "SEAFILE_LOG_TO_STDOUT"
        "SEAFILE_MYSQL_DB_CCNET_DB_NAME"
        "SEAFILE_MYSQL_DB_HOST"
        "SEAFILE_MYSQL_DB_PORT"
        "SEAFILE_MYSQL_DB_SEAFILE_DB_NAME"
        "SEAFILE_MYSQL_DB_USER"
      ];
    assert
      environmentKeys seafileOci."seafile-metadata" == [
        "CACHE_PROVIDER"
        "MD_CHECK_UPDATE_INTERVAL"
        "MD_FILE_COUNT_LIMIT"
        "MD_MAX_CACHE_SIZE"
        "MD_STORAGE_TYPE"
        "REDIS_HOST"
        "REDIS_PORT"
        "SEAFILE_LOG_TO_STDOUT"
        "SEAFILE_MYSQL_DB_HOST"
        "SEAFILE_MYSQL_DB_PORT"
        "SEAFILE_MYSQL_DB_SEAFILE_DB_NAME"
        "SEAFILE_MYSQL_DB_USER"
        "SEAF_SERVER_STORAGE_TYPE"
      ];
    assert !(builtins.hasAttr "MYSQL_ROOT_PASSWORD" seafileOci."seafile-mariadb".environment);
    assert
      environmentKeys seafileOci."seafile-seasearch" == [
        "SS_LOG_LEVEL"
        "SS_LOG_TO_STDOUT"
        "SS_MAX_OBJ_CACHE_SIZE"
        "SS_STORAGE_TYPE"
      ];
    assert
      seafileOci."seafile-onlyoffice".environment.EXAMPLE_ENABLED == "false"
      && seafileOci."seafile-onlyoffice".environment.JWT_ENABLED == "true";
    assert
      seafileOci."seafile".dependsOn == [
        "seafile-mariadb"
        "seafile-redis"
      ];
    assert
      seafileOci."seafile-notification".dependsOn == [
        "seafile-mariadb"
        "seafile"
      ];
    assert
      seafileOci."seafile-metadata".dependsOn == [
        "seafile-mariadb"
        "seafile-redis"
        "seafile"
      ];
    assert pkgs.lib.all (forbidden: !(pkgs.lib.hasInfix forbidden ociJson)) [
      "/storage/flash/immich"
      "caddy"
      "seadoc"
      "webdav"
      "elasticsearch"
      "network_mode"
      ''"privileged":true''
    ];
    assert pkgs.lib.all (
      name:
      seafileOci.${name}.image == {
        "seafile-mariadb" = seafile.databaseImage;
        "seafile-metadata" = seafile.metadataImage;
        "seafile-notification" = seafile.notificationImage;
        "seafile-onlyoffice" = seafile.onlyOfficeImage;
        "seafile-redis" = seafile.redisImage;
        "seafile" = seafile.seafileImage;
        "seafile-seasearch" = seafile.seasearchImage;
      }
      .${name}
    ) seafileContainerNames;
    # Native OCI systemd unit wiring owns startup ordering, config reload atomicity, and health waits.
    assert pkgs.lib.all (
      name:
      let
        unit = services."docker-${name}";
      in
      unit.partOf == [
        "seafile.target"
        "seafile-config.service"
      ]
      && builtins.elem "seafile.target" unit.wantedBy
      && builtins.elem "docker-network-seafile.service" unit.requires
      && builtins.elem "seafile-config.service" unit.requires
      && builtins.elem "seafile-state.service" unit.requires
      && builtins.elem "docker-network-seafile.service" unit.after
      && builtins.elem "seafile-config.service" unit.after
      && builtins.elem "seafile-state.service" unit.after
      && unit.unitConfig.RequiresMountsFor == seafile.stateDir
      && (unit.unitConfig.ConditionFileNotEmpty or "") != ""
    ) seafileContainerNames;
    assert !(builtins.elem seafile.port wardenConfig.networking.firewall.allowedTCPPorts);
    assert !(builtins.elem seafile.onlyOfficePort wardenConfig.networking.firewall.allowedTCPPorts);
    assert !(builtins.elem seafile.notificationPort wardenConfig.networking.firewall.allowedTCPPorts);
    assert hasOption
      "--health-cmd=/usr/bin/timeout --signal=TERM --kill-after=1s 4s /usr/local/bin/healthcheck.sh --connect --mariadbupgrade --innodb_initialized"
      seafileOci."seafile-mariadb";
    assert hasOption "--health-timeout=8s" seafileOci."seafile-mariadb";
    assert !(pkgs.lib.hasInfix "'" seafile.notificationHealthCommand);
    assert hasOption "--health-cmd=/bin/bash -ec '${seafile.notificationHealthCommand}'"
      seafileOci."seafile-notification";
    assert hasOption "--init" seafileOci."seafile-metadata";
    assert seafileOci."seafile-metadata".cmd == [ "/usr/local/sbin/seafile-start-metadata" ];
    assert !(builtins.hasAttr "TINI_KILL_PROCESS_GROUP" seafileOci."seafile-metadata".environment);
    assert
      seafile.metadataEntrypointHash
      == "cd9a0609e3928af93c4601a9565ea9e0e3795915c206d1bd6375eb6e55649f98";
    assert hasOption "--init" seafileOci."seafile-seasearch";
    assert seafileOci."seafile-seasearch".cmd == [ "/usr/local/sbin/seafile-start-seasearch" ];
    assert !(pkgs.lib.hasInfix "'" seafile.seasearchHealthCommand);
    assert hasOption "--health-cmd=/bin/bash -ec '${seafile.seasearchHealthCommand}'"
      seafileOci."seafile-seasearch";
    assert hasOptionPrefix "--health-cmd=" seafileOci."seafile-redis";
    assert hasOptionPrefix "--health-cmd=" seafileOci."seafile-metadata";
    assert hasOptionPrefix "--health-cmd=" seafileOci."seafile-onlyoffice";
    assert
      seafile.seasearchEntrypointHash
      == "6e091fbbe7453bb577f2243b85bbae36735a8a22339677ad9d1a052ef3304995";
    pkgs.runCommand "seafile-stack-contract" { } ''
      test "$(head -n 1 ${redisStartScriptUnderTest})" = '#!/bin/sh'
      ! grep -F '/nix/store' ${redisStartScriptUnderTest}
      test "$(head -n 1 ${metadataStartScriptUnderTest})" = '#!/bin/bash'
      grep -F -x 'exec /bin/bash "$patched_entrypoint"' ${metadataStartScriptUnderTest} >/dev/null
      test "$(head -n 1 ${seasearchStartScriptUnderTest})" = '#!/bin/bash'
      grep -F -x 'exec /bin/bash "$patched_entrypoint"' ${seasearchStartScriptUnderTest} >/dev/null

      redis_runtime_dir="$TMPDIR/redis-runtime"
      redis_stub_dir="$TMPDIR/redis-stubs"
      redis_tool_log="$TMPDIR/redis-tools.log"
      mkdir -p "$redis_runtime_dir" "$redis_stub_dir"
      : >"$redis_runtime_dir/redis.conf"
      chmod 0777 "$redis_runtime_dir"
      chmod 0666 "$redis_runtime_dir/redis.conf"
      cat >"$redis_stub_dir/chown" <<'EOF'
      #!${pkgs.runtimeShell}
      set -eu
      printf 'chown:%s\n' "$*" >>"$REDIS_TOOL_LOG"
      EOF
      cat >"$redis_stub_dir/setpriv" <<'EOF'
      #!${pkgs.runtimeShell}
      set -eu
      test "$1" = --reuid
      test "$2" = 999
      test "$3" = --regid
      test "$4" = 1000
      test "$5" = --clear-groups
      shift 5
      printf 'setpriv:%s\n' "''${1##*/}" >>"$REDIS_TOOL_LOG"
      exec "$@"
      EOF
      cat >"$redis_stub_dir/redis-server" <<'EOF'
      #!${pkgs.runtimeShell}
      set -eu
      test "$#" -eq 1
      test -r "$1"
      test "''${REDIS_PASSWORD+x}" != x
      grep -E '^requirepass .+$' "$1" >/dev/null
      grep -F -x 'save ""' "$1" >/dev/null
      grep -F -x 'appendonly no' "$1" >/dev/null
      EOF
      chmod +x "$redis_stub_dir/chown" "$redis_stub_dir/setpriv" "$redis_stub_dir/redis-server"
      REDIS_TOOL_LOG="$redis_tool_log" \
        REDIS_PASSWORD=fixture-redis-password \
        PATH="$redis_stub_dir:${pkgs.coreutils}/bin:${pkgs.gnugrep}/bin" \
        ${pkgs.runtimeShell} ${redisStartScriptRuntimeUnderTest}
      test "$(grep -F -c 'setpriv:test' "$redis_tool_log")" -eq 1
      test "$(grep -F -c 'setpriv:redis-server' "$redis_tool_log")" -eq 1
      grep -F -x 'chown:999:1000 '$TMPDIR'/redis-runtime' "$redis_tool_log" >/dev/null
      grep -F -x 'chown:999:1000 '$TMPDIR'/redis-runtime/redis.conf' "$redis_tool_log" >/dev/null
      test "$(stat -c %a "$redis_runtime_dir")" = 700
      test "$(stat -c %a "$redis_runtime_dir/redis.conf")" = 600

      printf 'HTTP/1.0 200 OK\r\nContent-Length: 16\r\n\r\n{"ret": "pong"}\n' \
        >notification-good.response
      printf 'HTTP/1.0 200 OK\r\nContent-Length: 17\r\n\r\n{"ret": "wrong"}\n' \
        >notification-wrong.response
      ${notificationHealthProbeUnderTest} notification-good.response
      if ${notificationHealthProbeUnderTest} notification-wrong.response; then
        echo "Notification health probe accepted an unexpected response body" >&2
        exit 1
      fi

      metadata_test_dir="$TMPDIR/metadata-wrapper"
      mkdir -p "$metadata_test_dir"
      ln -s ${metadataServerUnderTest} "$metadata_test_dir/seaf-md-server"
      if METADATA_TEST_DIR="$metadata_test_dir" \
        ${metadataHashDriftStartScriptRuntimeUnderTest} >metadata-hash-drift.output 2>&1
      then
        echo "Metadata wrapper accepted an unexpected upstream entrypoint hash" >&2
        exit 1
      fi
      grep -F 'metadata entrypoint does not match the pinned image' metadata-hash-drift.output >/dev/null

      if METADATA_TEST_DIR="$metadata_test_dir" \
        ${metadataAmbiguousStartScriptRuntimeUnderTest} >metadata-ambiguous.output 2>&1
      then
        echo "Metadata wrapper accepted an ambiguous server launch" >&2
        exit 1
      fi
      grep -F 'metadata entrypoint server launch is ambiguous' metadata-ambiguous.output >/dev/null

      ${
        if pkgs.stdenv.hostPlatform.isLinux then
          ''TINI_SUBREAPER=1 METADATA_TEST_DIR="$metadata_test_dir" ${pkgs.tini}/bin/tini -- ${pkgs.bash}/bin/bash ${metadataStartScriptRuntimeUnderTest}''
        else
          ''METADATA_TEST_DIR="$metadata_test_dir" ${pkgs.bash}/bin/bash ${metadataStartScriptRuntimeUnderTest}''
      } &
      metadata_pid=$!
      cleanup_metadata_fixture() {
        kill -KILL "$metadata_pid" 2>/dev/null || true
        wait "$metadata_pid" 2>/dev/null || true
      }
      trap cleanup_metadata_fixture EXIT
      for _ in $(seq 1 500); do
        test ! -e "$metadata_test_dir/ready" || break
        sleep 0.01
      done
      test -e "$metadata_test_dir/ready"
      kill -TERM "$metadata_pid"
      wait "$metadata_pid"
      test -e "$metadata_test_dir/completed"
      trap - EXIT

      seasearch_test_dir="$TMPDIR/seasearch-wrapper"
      mkdir -p "$seasearch_test_dir"
      ln -s ${seasearchServerUnderTest} "$seasearch_test_dir/seasearch"
      if SEASEARCH_TEST_DIR="$seasearch_test_dir" \
        ${seasearchHashDriftStartScriptRuntimeUnderTest} >seasearch-hash-drift.output 2>&1
      then
        echo "SeaSearch wrapper accepted an unexpected upstream entrypoint hash" >&2
        exit 1
      fi
      grep -F 'SeaSearch entrypoint does not match the pinned image' seasearch-hash-drift.output >/dev/null

      ${
        if pkgs.stdenv.hostPlatform.isLinux then
          ''TINI_SUBREAPER=1 SEASEARCH_TEST_DIR="$seasearch_test_dir" ${pkgs.tini}/bin/tini -- ${pkgs.bash}/bin/bash ${seasearchStartScriptRuntimeUnderTest}''
        else
          ''SEASEARCH_TEST_DIR="$seasearch_test_dir" ${pkgs.bash}/bin/bash ${seasearchStartScriptRuntimeUnderTest}''
      } &
      seasearch_pid=$!
      cleanup_seasearch_fixture() {
        kill -KILL "$seasearch_pid" 2>/dev/null || true
        wait "$seasearch_pid" 2>/dev/null || true
      }
      trap cleanup_seasearch_fixture EXIT
      for _ in $(seq 1 500); do
        test ! -e "$seasearch_test_dir/ready" || break
        sleep 0.01
      done
      test -e "$seasearch_test_dir/ready"
      kill -TERM "$seasearch_pid"
      wait "$seasearch_pid"
      test -e "$seasearch_test_dir/completed"
      trap - EXIT

      seasearch_failure_dir="$TMPDIR/seasearch-wrapper-failure"
      mkdir -p "$seasearch_failure_dir"
      ln -s ${seasearchFailingServerUnderTest} "$seasearch_failure_dir/seasearch"
      set +e
      SEASEARCH_TEST_DIR="$seasearch_failure_dir" \
        ${pkgs.bash}/bin/bash ${seasearchStartScriptRuntimeUnderTest} \
        >seasearch-immediate-failure.output 2>&1
      seasearch_failure_status=$?
      set -e
      test "$seasearch_failure_status" -eq 23
      ! grep -F -x idle seasearch-immediate-failure.output
      touch "$out"
    '';

  # Secret schema and unit dependencies must match runtime rendering requirements.
  seafile-secret-contract =
    assert
      seafile.requiredEnvironmentKeys == [
        "INIT_SEAFILE_MYSQL_ROOT_PASSWORD"
        "SEAFILE_MYSQL_DB_PASSWORD"
        "REDIS_PASSWORD"
        "JWT_PRIVATE_KEY"
        "SEAHUB_SECRET_KEY"
        "INIT_SEAFILE_ADMIN_EMAIL"
        "INIT_SEAFILE_ADMIN_PASSWORD"
        "INIT_SS_ADMIN_USER"
        "INIT_SS_ADMIN_PASSWORD"
        "SEAFILE_OAUTH_CLIENT_ID"
        "SEAFILE_OAUTH_CLIENT_SECRET"
        "ONLYOFFICE_JWT_SECRET"
      ];
    assert
      builtins.attrNames wardenConfig.shulker.system.secretPreflight.schemas.seafileEnv.exactKeys
      == builtins.sort builtins.lessThan seafile.requiredEnvironmentKeys;
    assert
      wardenConfig.shulker.system.secretPreflight.schemas.seafileEnv.exactKeys.SEAFILE_MYSQL_DB_PASSWORD.pattern
      == "^[A-Za-z0-9._~!@+,/:=-]+$";
    assert
      wardenConfig.shulker.system.secretPreflight.schemas.seafileEnv.exactKeys.SEAHUB_SECRET_KEY.minLength
      == 50;
    assert seafileConfigService.serviceConfig.Type == "oneshot";
    assert seafileConfigService.serviceConfig.RemainAfterExit;
    assert seafileConfigService.serviceConfig.RuntimeDirectoryPreserve == "yes";
    assert
      seafileConfigService.unitConfig.ConditionFileNotEmpty
      == wardenConfig.services.onepassword-secrets.secrets.seafileEnv.path;
    assert builtins.elem "opnix-secrets.service" seafileConfigService.requires;
    assert builtins.elem "seafile-state.service" seafileConfigService.requires;
    assert builtins.elem "opnix-secrets.service" seafileConfigService.after;
    assert builtins.elem "seafile-state.service" seafileConfigService.after;
    assert pkgs.lib.hasInfix "/run/seafile-host" seafile.runtimeConfigContractText;
    assert pkgs.lib.hasInfix "/run/seafile-app" seafile.runtimeConfigContractText;
    assert pkgs.lib.hasInfix "/run/seafile-metadata" seafile.runtimeConfigContractText;
    assert pkgs.lib.hasInfix "RuntimeDirectoryPreserve" seafile.runtimeConfigContractText;
    assert pkgs.lib.hasInfix "--container-project" seafile.renderRuntimeConfigScript;
    assert pkgs.lib.hasInfix "label=shulker.seafile.stack=$container_project"
      seafile.renderRuntimeConfigScript;
    assert pkgs.lib.hasInfix "label=com.docker.compose.project=$container_project"
      seafile.renderRuntimeConfigScript;
    pkgs.runCommand "seafile-secret-contract" { } ''
      touch "$out"
    '';

  seafile-identity-boundary-contract =
    pkgs.runCommand "seafile-identity-boundary-contract"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.jq
        ];
      }
      ''
        ${pkgs.bash}/bin/bash ${../tests/seafile-identity-boundary.sh} \
          ${../.}/scripts/validate-seafile-identities.sh
        touch "$out"
      '';

  seafile-restore-identity-contract =
    let
      identify = pkgs.writeText "seafile-restore-identify-native-admin.py" seafile.restoreIdentifyNativeAdminScript;
      reset = pkgs.writeText "seafile-restore-reset-native-admin.py" seafile.restoreResetNativeAdminScript;
      verify = pkgs.writeText "seafile-restore-verify-native-admin.py" seafile.restoreVerifyNativeAdminScript;
    in
    pkgs.runCommand "seafile-restore-identity-contract"
      {
        nativeBuildInputs = [ pkgs.python3 ];
      }
      ''
        python ${../tests/seafile-restore-identity.py} \
          --identify ${identify} \
          --reset ${reset} \
          --verify ${verify}
        touch "$out"
      '';

  # Verify account policy and explicit Python success proofs despite wrapper noise.
  seafile-bootstrap-contract =
    let
      settings = pkgs.writeText "seahub_settings.py" seafile.seahubSettingsText;
      status = pkgs.writeText "seafile-bootstrap-status.py" seafile.bootstrapStatusPython;
      contract = seafile.bootstrapContractText;
      pythonResultProtocol = pkgs.writeShellApplication {
        name = "seafile-python-result-protocol-under-test";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gawk
        ];
        text = ''
          ${seafile.pythonResultProtocolShell}
          run_seafile_python_command "$@"
        '';
      };
      pythonResultEmitter = pkgs.writeShellScript "seafile-python-result-emitter" ''
        marker="SHULKER_SEAFILE_RESULT:''${SHULKER_SEAFILE_RESULT_TOKEN:?}"
        payload="SHULKER_SEAFILE_PAYLOAD:''${SHULKER_SEAFILE_RESULT_TOKEN:?}:"
        case "''${1:-}" in
          success) printf '%s\n' "''${payload}fixture-result" "$marker" "" 'Done.' ;;
          noisy-success)
            printf '%s\n' \
              'Load disk config: fixture commits' \
              'Load disk config: fixture fs' \
              'Load disk config: fixture blocks' \
              "''${payload}fixture-result" "$marker" "" 'Done.'
            ;;
          empty) printf '%s\n' "$marker" "" 'Done.' ;;
          masked-failure) printf '%s\n' 'Traceback: fixture child failure' "" 'Done.' ;;
          nonzero) printf '%s\n' "''${payload}fixture-result" "$marker" "" 'Done.'; exit 7 ;;
          reversed) printf '%s\n' "''${payload}fixture-result" 'Done.' "$marker" ;;
          trailing) printf '%s\n' "''${payload}fixture-result" "$marker" unexpected 'Done.' ;;
          duplicate) printf '%s\n' "''${payload}fixture-result" "$marker" "$marker" 'Done.' ;;
          oversized)
            head --bytes=1048577 /dev/zero | tr '\0' x
            printf '%s\n' "$marker" "" 'Done.'
            ;;
          *) exit 64 ;;
        esac
      '';
      revokeStart = "from django.contrib.sessions.models import Session";
      revokeAfterStart = builtins.elemAt (pkgs.lib.splitString revokeStart contract) 1;
      revokeBody = builtins.unsafeDiscardStringContext (
        builtins.elemAt (pkgs.lib.splitString "\nfrom seaserv import ccnet_api" revokeAfterStart) 0
      );
      revokeScript = pkgs.writeText "seafile-revoke-oauth-admin.py" ''
        ${seafile.managementPythonPrelude}

        ${revokeStart}${revokeBody}
      '';

    in
    assert pkgs.lib.all (name: builtins.elem name systemPackageNames) seafileBootstrapPackageNames;
    assert builtins.length seafileBootstrapPackages == builtins.length seafileBootstrapPackageNames;
    assert pkgs.lib.hasInfix "/run/lock/seafile-maintenance.lock" contract;
    assert pkgs.lib.hasInfix "shulker.seafile.stack" contract;
    assert pkgs.lib.hasInfix "SEAFILE_ADMIN_USER_ID" contract;
    assert pkgs.lib.hasInfix "SocialAuthUser" contract;
    assert pkgs.lib.hasInfix "provider=\"pocket-id\"" contract;
    assert pkgs.lib.hasInfix "license_user_limit = 3" contract;
    assert pkgs.lib.hasInfix "active_user_count > license_user_limit" contract;
    assert pkgs.lib.hasInfix "docker restart seafile" contract;
    assert pkgs.lib.hasInfix "reset-admin.sh" contract;
    assert pkgs.lib.hasInfix "INIT_SEAFILE_ADMIN_EMAIL" contract;
    assert pkgs.lib.hasInfix "INIT_SEAFILE_ADMIN_PASSWORD" contract;
    assert pkgs.lib.hasInfix "DJANGO_SETTINGS_MODULE" seafile.managementPythonPrelude;
    assert pkgs.lib.hasInfix "django.setup()" seafile.managementPythonPrelude;
    assert pkgs.lib.hasInfix "SHULKER_SEAFILE_RESULT_TOKEN" contract;
    assert pkgs.lib.hasInfix "run_seafile_python_command" contract;
    assert !(pkgs.lib.hasInfix "set_password(" contract);
    assert !(pkgs.lib.hasInfix "create_user(" contract);
    assert !(pkgs.lib.hasInfix "DISABLE_ADFS_USER_PWD_LOGIN" seafile.seahubSettingsText);
    assert !(pkgs.lib.hasInfix "pangolin" (pkgs.lib.toLower (contract + seafile.seahubSettingsText)));
    pkgs.runCommand "seafile-bootstrap-contract"
      {
        nativeBuildInputs = [
          pkgs.python3
        ]
        ++ pkgs.lib.optionals (system == "x86_64-linux") seafileBootstrapPackages;
      }
      ''
        export SEAHUB_SECRET_KEY=fixture-secret-key
        export JWT_PRIVATE_KEY=fixture-private-key
        export SEAFILE_MYSQL_DB_PASSWORD=fixture-database-password
        export SEAFILE_OAUTH_CLIENT_ID=fixture-client-id
        export SEAFILE_OAUTH_CLIENT_SECRET=fixture-client-secret
        export ONLYOFFICE_JWT_SECRET=fixture-office-secret
        python - ${settings} <<'PY'
        import runpy
        import sys

        settings = runpy.run_path(sys.argv[1])
        expected = {
            "TIME_ZONE": "Europe/Paris",
            "ENABLE_OAUTH": True,
            "OAUTH_CREATE_UNKNOWN_USER": True,
            "OAUTH_ACTIVATE_USER_AFTER_CREATION": True,
            "OAUTH_ENABLE_INSECURE_TRANSPORT": False,
            "OAUTH_PROVIDER": "pocket-id",
            "OAUTH_REDIRECT_URL": "https://files.shulker.link/oauth/callback/",
            "OAUTH_AUTHORIZATION_URL": "https://sso.shulker.link/authorize",
            "OAUTH_TOKEN_URL": "https://sso.shulker.link/api/oidc/token",
            "OAUTH_USER_INFO_URL": "https://sso.shulker.link/api/oidc/userinfo",
            "OAUTH_SCOPE": ["openid", "profile", "email"],
            "OAUTH_ATTRIBUTE_MAP": {
                "sub": (True, "uid"),
                "name": (False, "name"),
                "email": (False, "contact_email"),
            },
            "CLIENT_SSO_VIA_LOCAL_BROWSER": True,
            "ENABLE_SSO_USER_CHANGE_PASSWORD": False,
            "ENABLE_SETTINGS_VIA_WEB": False,
            "ENABLE_METADATA_MANAGEMENT": True,
            "METADATA_SERVER_URL": "http://seafile-metadata:8084",
            "SHARE_LINK_FORCE_USE_PASSWORD": True,
            "SHARE_LINK_PASSWORD_MIN_LENGTH": 12,
            "SHARE_LINK_PASSWORD_STRENGTH_LEVEL": 3,
            "SHARE_LINK_EXPIRE_DAYS_DEFAULT": 7,
            "SHARE_LINK_EXPIRE_DAYS_MAX": 30,
            "UPLOAD_LINK_EXPIRE_DAYS_DEFAULT": 7,
            "UPLOAD_LINK_EXPIRE_DAYS_MAX": 30,
            "SHARE_LINK_LOGIN_REQUIRED": False,
            "ENABLE_ONLYOFFICE": True,
            "ONLYOFFICE_APIJS_URL": "https://office.shulker.link/web-apps/apps/api/documents/api.js",
            "ONLYOFFICE_EDIT_FILE_EXTENSION": ("docx", "xlsx", "pptx", "csv"),
            "ENABLE_WIKI": False,
        }
        for key, value in expected.items():
            assert settings.get(key) == value, (key, settings.get(key))
        assert not any(
            key.startswith("OAUTH_") and any(term in key for term in ("ADMIN", "GROUP", "ROLE"))
            for key in settings
        )
        assert settings["DATABASES"] == {
            "default": {
                "ENGINE": "django.db.backends.mysql",
                "NAME": "seahub_db",
                "USER": "seafile",
                "PASSWORD": "fixture-database-password",
                "HOST": "database",
                "PORT": "3306",
                "OPTIONS": {"charset": "utf8mb4"},
            }
        }
        assert settings["ONLYOFFICE_JWT_SECRET"] == "fixture-office-secret"
        PY

        python ${../tests/seafile-revoke-admin.py} ${revokeScript}
        python ${../tests/seafile-bootstrap-identity.py} --status ${status}

        protocol=${pythonResultProtocol}/bin/seafile-python-result-protocol-under-test
        emitter=${pythonResultEmitter}
        test "$("$protocol" "$emitter" success)" = fixture-result
        test "$("$protocol" "$emitter" noisy-success)" = fixture-result
        test -z "$("$protocol" "$emitter" empty)"
        for mode in masked-failure nonzero reversed trailing duplicate oversized; do
          if "$protocol" "$emitter" "$mode" >protocol.stdout 2>protocol.stderr; then
            echo "result protocol unexpectedly accepted $mode" >&2
            exit 1
          fi
          grep -F 'Seafile management Python operation' protocol.stderr >/dev/null
          ! grep -F 'Traceback: fixture child failure' protocol.stdout protocol.stderr
        done
        ! "$protocol" "$emitter" success \
          | grep -E 'SHULKER_SEAFILE_(RESULT|PAYLOAD)|Done\.|Load disk config'

        touch "$out"
      '';
}
