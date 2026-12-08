# Create portable database dumps and consistent snapshots for Borgmatic, with failure recovery.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.shulker.system.modules.paperless;
  stackTarget = "paperless.target";
  webserverUnit = "docker-paperless_webserver.service";
  postgresUnit = "docker-paperless_postgres.service";
  brokerUnit = "docker-paperless_broker.service";
  gotenbergUnit = "docker-paperless_gotenberg.service";
  tikaUnit = "docker-paperless_tika.service";
  dependencyUnits = [
    tikaUnit
    gotenbergUnit
    brokerUnit
    postgresUnit
  ];
  allUnits = [ webserverUnit ] ++ dependencyUnits;
  snapshot = "${cfg.dataset}@${cfg.backupSnapshotName}";
  snapshotPath = "${cfg.stateDir}/.zfs/snapshot/${cfg.backupSnapshotName}";
  maintenanceLock = "/run/lock/paperless-maintenance.lock";
  # Publish each PostgreSQL dump only after its archive catalogue is readable; keep the latest fourteen.
  logicalBackupScript = ''
    readonly dumps_dir=${lib.escapeShellArg "${cfg.stateDir}/dumps"}

    if [ "''${PAPERLESS_MAINTENANCE_LOCK_HELD:-0}" != 1 ]; then
      exec 9>${maintenanceLock}
      flock 9
    fi

    if ! systemctl is-active --quiet ${lib.escapeShellArg postgresUnit}; then
      echo "Paperless PostgreSQL service must be active before creating a logical database dump" >&2
      exit 69
    fi
    if [ "$(docker inspect --format '{{.State.Running}}' paperless_postgres)" != true ]; then
      echo "Paperless PostgreSQL container is not running" >&2
      exit 69
    fi

    temporary_dump="$(mktemp "$dumps_dir/.paperless-dump.XXXXXXXXXX")"
    cleanup_temporary_dump() {
      rm -f -- "$temporary_dump"
    }
    trap cleanup_temporary_dump EXIT
    trap 'exit 1' INT TERM

    docker exec paperless_postgres pg_dump \
      --username paperless \
      --dbname paperless \
      --format custom >"$temporary_dump"
    docker exec --interactive paperless_postgres pg_restore --list \
      <"$temporary_dump" >/dev/null

    chmod 0600 "$temporary_dump"
    completed_dump="$dumps_dir/paperless-$(date --utc +%Y%m%dT%H%M%S.%NZ).dump"
    mv -- "$temporary_dump" "$completed_dump"
    trap - EXIT INT TERM

    mapfile -d "" -t dumps < <(
      find "$dumps_dir" -maxdepth 1 -type f -name 'paperless-*.dump' \
        -printf '%T@ %p\0' | sort --zero-terminated --numeric-sort --reverse
    )
    for ((index = 14; index < ''${#dumps[@]}; index++)); do
      dump_path="''${dumps[$index]#* }"
      case "$dump_path" in
        "$dumps_dir"/paperless-*.dump) rm -f -- "$dump_path" ;;
        *)
          echo "Refusing unexpected Paperless logical dump path" >&2
          exit 65
          ;;
      esac
    done

    echo "Created and validated a Paperless PostgreSQL logical dump"
  '';
  logicalBackup = pkgs.writeShellApplication {
    name = "paperless-logical-backup";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.findutils
      pkgs.systemd
      pkgs.util-linux
    ];
    text = logicalBackupScript;
  };
  # Pause writers, dump PostgreSQL, snapshot the stopped stack, then resume and verify it.
  backupPrepareScript = ''
    readonly dataset=${lib.escapeShellArg cfg.dataset}
    readonly snapshot_name=${lib.escapeShellArg cfg.backupSnapshotName}
    readonly snapshot=${lib.escapeShellArg snapshot}
    readonly target=${lib.escapeShellArg stackTarget}
    readonly webserver_unit=${lib.escapeShellArg webserverUnit}
    readonly postgres_unit=${lib.escapeShellArg postgresUnit}
    readonly broker_unit=${lib.escapeShellArg brokerUnit}
    readonly gotenberg_unit=${lib.escapeShellArg gotenbergUnit}
    readonly tika_unit=${lib.escapeShellArg tikaUnit}

    if [ "$snapshot_name" != borgmatic ] || [ "$snapshot" != "$dataset@$snapshot_name" ]; then
      echo "Refusing unexpected Paperless snapshot target" >&2
      exit 64
    fi

    exec 9>${maintenanceLock}
    flock 9

    if zfs list -H -o name -t snapshot "$snapshot" >/dev/null 2>&1; then
      zfs destroy "$snapshot"
    fi

    fail_backup() { echo "Paperless backup failed: $1" >&2; exit 69; }

    if ! timeout 10 systemctl is-active --quiet "$webserver_unit"; then
      fail_backup "Paperless webserver must be active before taking its backup snapshot"
    fi

    PAPERLESS_MAINTENANCE_LOCK_HELD=1 \
      ${config.systemd.services.paperless-health-check.serviceConfig.ExecStart}

    wait_container_healthy() {
      local container="$1" attempt running health
      for ((attempt = 0; attempt < 60; attempt++)); do
        if running="$(timeout 10 docker inspect --format '{{.State.Running}}' "$container" 2>/dev/null)" && [ "$running" = true ]; then
          health="$(timeout 10 docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{end}}' "$container" 2>/dev/null)" || return 1
          case "$health" in
            healthy) return 0 ;;
            starting) ;;
            *) return 1 ;;
          esac
        fi
        sleep 5
      done
      return 1
    }

    resume_stack() {
      if [ "$stopped_deps" -eq 1 ]; then
        timeout 180 systemctl start "$target" "$postgres_unit" "$broker_unit" "$gotenberg_unit" "$tika_unit" "$webserver_unit" || return 1
        wait_container_healthy paperless_postgres || return 1
        wait_container_healthy paperless_broker || return 1
        wait_container_healthy paperless_webserver || return 1
      elif [ "$stopped_webserver" -eq 1 ]; then
        timeout 10 systemctl is-active --quiet "$postgres_unit" || return 1
        timeout 10 systemctl is-active --quiet "$broker_unit" || return 1
        timeout 10 systemctl is-active --quiet "$gotenberg_unit" || return 1
        timeout 10 systemctl is-active --quiet "$tika_unit" || return 1
        wait_container_healthy paperless_postgres || return 1
        wait_container_healthy paperless_broker || return 1
        timeout 150 systemctl start "$webserver_unit" || return 1
        wait_container_healthy paperless_webserver || return 1
      fi
    }

    stopped_webserver=0
    stopped_deps=0
    snapshot_created=0
    recover() {
      status=$?
      trap - EXIT HUP INT TERM
      if [ "$status" -ne 0 ] && { [ "$stopped_deps" -eq 1 ] || [ "$stopped_webserver" -eq 1 ]; }; then
        if ! resume_stack; then
          echo "Paperless backup recovery incomplete: services did not become healthy" >&2
          status=69
        fi
      fi
      if [ "$snapshot_created" -eq 1 ] && [ "$status" -ne 0 ]; then
        if zfs list -H -o name -t snapshot "$snapshot" >/dev/null 2>&1; then
          zfs destroy "$snapshot" || echo "Paperless backup snapshot cleanup failed" >&2
        fi
      fi
      exit "$status"
    }
    trap recover EXIT
    trap 'exit 75' HUP INT TERM

    stopped_webserver=1
    timeout 150 systemctl stop "$webserver_unit" || fail_backup "webserver stop failed"
    if timeout 10 systemctl is-active --quiet "$webserver_unit"; then
      fail_backup "webserver remained active before dump"
    fi

    PAPERLESS_MAINTENANCE_LOCK_HELD=1 \
      timeout --kill-after=30 900 ${logicalBackup}/bin/paperless-logical-backup

    stopped_deps=1
    timeout 180 systemctl stop "$target" ${lib.escapeShellArgs dependencyUnits} || fail_backup "dependency stop failed"
    for unit in ${lib.escapeShellArgs allUnits}; do
      if timeout 10 systemctl is-active --quiet "$unit"; then
        fail_backup "$unit remained active before snapshot"
      fi
    done

    snapshot_created=1
    zfs snapshot "$snapshot"

    if [ "''${PAPERLESS_BACKUP_TEST_FAIL_AFTER_SNAPSHOT:-0}" = 1 ]; then
      echo "Injecting the requested Paperless post-snapshot backup failure" >&2
      exit 75
    fi

    resume_stack || fail_backup "container resume failed"
    stopped_deps=0
    stopped_webserver=0
    PAPERLESS_MAINTENANCE_LOCK_HELD=1 \
      ${config.systemd.services.paperless-health-check.serviceConfig.ExecStart}

    trap - EXIT HUP INT TERM
  '';
  backupPrepare = pkgs.writeShellApplication {
    name = "paperless-backup-prepare";
    runtimeInputs = [
      config.boot.zfs.package
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.systemd
      pkgs.util-linux
      logicalBackup
    ];
    text = backupPrepareScript;
  };
  # Remove only the reserved snapshot after Borgmatic finishes or fails.
  backupCleanupScript = ''
    readonly dataset=${lib.escapeShellArg cfg.dataset}
    readonly snapshot_name=${lib.escapeShellArg cfg.backupSnapshotName}
    readonly snapshot=${lib.escapeShellArg snapshot}

    if [ "$snapshot_name" != borgmatic ] || [ "$snapshot" != "$dataset@$snapshot_name" ]; then
      echo "Refusing unexpected Paperless snapshot cleanup target" >&2
      exit 64
    fi

    exec 9>${maintenanceLock}
    flock 9

    if zfs list -H -o name -t snapshot "$snapshot" >/dev/null 2>&1; then
      zfs destroy "$snapshot"
    fi
  '';
  backupCleanup = pkgs.writeShellApplication {
    name = "paperless-backup-cleanup";
    runtimeInputs = [
      config.boot.zfs.package
      pkgs.util-linux
    ];
    text = backupCleanupScript;
  };
  # Refresh the portable document export and record the exact version required for import.
  preUpgradeExport = pkgs.writeShellApplication {
    name = "paperless-pre-upgrade-export";
    runtimeInputs = [
      config.virtualisation.docker.package
      pkgs.coreutils
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      readonly state_dir=${lib.escapeShellArg cfg.stateDir}
      readonly export_dir="$state_dir/export"
      readonly current_export="$export_dir/current"

      if [ "$export_dir" != ${lib.escapeShellArg "${cfg.stateDir}/export"} ]; then
        echo "Refusing unexpected Paperless export path" >&2
        exit 64
      fi

      exec 9>${maintenanceLock}
      flock 9

      if ! systemctl is-active --quiet ${lib.escapeShellArg webserverUnit}; then
        echo "Paperless must be active before creating a portable export" >&2
        exit 69
      fi
      PAPERLESS_MAINTENANCE_LOCK_HELD=1 \
        ${config.systemd.services.paperless-health-check.serviceConfig.ExecStart}

      install -d -m 0750 -o ${toString cfg.uid} -g ${toString cfg.gid} "$current_export"
      docker exec paperless_webserver document_exporter \
        /usr/src/paperless/export/current \
        --delete \
        --compare-checksums \
        --compare-json \
        --no-progress-bar

      {
        printf 'paperless_version=%s\n' ${lib.escapeShellArg cfg.version}
        printf 'completed_at=%s\n' "$(date --utc --iso-8601=seconds)"
        printf '%s\n' 'API tokens are not included and must be regenerated after import.'
        printf '%s\n' 'Import requires this exact Paperless version.'
      } >"$current_export/paperless-version.txt"
      chmod 0640 "$current_export/paperless-version.txt"
      chown ${toString cfg.uid}:${toString cfg.gid} "$current_export/paperless-version.txt"

      echo "Paperless ${cfg.version} portable export completed"
    '';
  };
in
{
  options.shulker.system.modules.paperless = {
    logicalBackupScript = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Logical backup source exposed for evaluation contracts.";
    };

    backupPrepareScript = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Snapshot preparation source exposed for evaluation contracts.";
    };

    backupCleanupScript = lib.mkOption {
      type = lib.types.lines;
      readOnly = true;
      internal = true;
      description = "Snapshot cleanup source exposed for evaluation contracts.";
    };
  };

  config = lib.mkIf cfg.enable {
    shulker.system.modules.paperless = {
      inherit
        backupCleanupScript
        backupPrepareScript
        logicalBackupScript
        ;
    };

    environment.systemPackages = [
      backupCleanup
      backupPrepare
      logicalBackup
      preUpgradeExport
    ];

    systemd.services.paperless-logical-backup = {
      description = "Create a validated Paperless PostgreSQL logical dump";
      requires = [ postgresUnit ];
      after = [ postgresUnit ];
      unitConfig.RequiresMountsFor = cfg.stateDir;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${logicalBackup}/bin/paperless-logical-backup";
      };
    };

    systemd.timers.paperless-logical-backup = {
      description = "Create a daily Paperless PostgreSQL logical dump";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "1h";
      };
    };

    # Grant the backup hooks access to ZFS inside Borgmatic's restricted service environment.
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
        run = [ "${backupPrepare}/bin/paperless-backup-prepare" ];
      }
      {
        after = "action";
        when = [ "create" ];
        states = [
          "finish"
          "fail"
        ];
        run = [ "${backupCleanup}/bin/paperless-backup-cleanup" ];
      }
      {
        after = "error";
        when = [ "create" ];
        run = [ "${backupCleanup}/bin/paperless-backup-cleanup" ];
      }
    ];

    # Borg reads the immutable snapshot while the live service is already running again.
    shulker.system.modules.backup.dirs = lib.mkIf cfg.backUpData [ snapshotPath ];
  };
}
