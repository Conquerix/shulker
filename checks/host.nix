# Guard host-level backup, SSH recovery, and service startup contracts.
{
  inputs,
  self,
  system,
  pkgs,
  wardenConfig,
  services,
  ...
}:

let
  shulkerConfig = self.nixosConfigurations.shulker.config;
  pocketIdCfg = shulkerConfig.shulker.system.modules.pocket-id;
  pocketIdContainer = shulkerConfig.virtualisation.oci-containers.containers."pocket-id";
  pocketIdService = shulkerConfig.systemd.services."docker-pocket-id";
  shulkerSqliteDbs = shulkerConfig.services.borgmatic.settings.sqlite_databases;
  pangolinCfg = shulkerConfig.shulker.system.modules.pangolin;
  shulkerContainers = shulkerConfig.virtualisation.oci-containers.containers;
  borgmaticService = services.borgmatic;
  borgmaticSourceDirectories = wardenConfig.shulker.system.modules.backup.dirs;
  immichConfigService = services."immich-config";
  immichServerService = services."docker-immich_server";
  immichContainers = wardenConfig.virtualisation.oci-containers.containers;
  immichContainerNames = [
    "immich_server"
    "immich_machine_learning"
    "immich_redis"
    "immich_postgres"
  ];
  checkedRebuild = import ../nix/checked-rebuild.nix {
    inherit pkgs;
    opnix = inputs.opnix.packages.${system}.default;
  };
  sshdService = services.sshd;
  sshdKeygenService = services."sshd-keygen";
  storageBoxKnownHosts = wardenConfig.programs.ssh.knownHosts;
in
{
  backup-ssh-host-key-contract =
    assert builtins.hasAttr "hetzner-storage-box" storageBoxKnownHosts;
    assert builtins.elem "[u515568-sub4.your-storagebox.de]:23"
      storageBoxKnownHosts.hetzner-storage-box.hostNames;
    assert
      storageBoxKnownHosts.hetzner-storage-box.publicKey
      == "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIICf9svRenC/PLKIL9nk6K/pxQgoiFC41wTNvoIncOxs";
    pkgs.runCommand "backup-ssh-host-key-contract" { } ''
      touch "$out"
    '';

  backup-zfs-device-contract =
    assert borgmaticService.serviceConfig.PrivateDevices;
    assert borgmaticService.serviceConfig.DevicePolicy == "closed";
    assert builtins.elem "/dev/zfs rw" borgmaticService.serviceConfig.DeviceAllow;
    assert builtins.elem "/dev/zfs" borgmaticService.serviceConfig.BindPaths;
    assert builtins.elem "CAP_SYS_ADMIN" (borgmaticService.serviceConfig.CapabilityBoundingSet or [ ]);
    pkgs.runCommand "backup-zfs-device-contract" { } ''
      touch "$out"
    '';

  backup-source-order-contract =
    assert borgmaticSourceDirectories == builtins.sort builtins.lessThan borgmaticSourceDirectories;
    assert wardenConfig.services.borgmatic.settings.source_directories == borgmaticSourceDirectories;
    pkgs.runCommand "backup-source-order-contract" { } ''
      touch "$out"
    '';

  ssh-host-public-key-contract =
    assert builtins.elem "opnix-secrets.service" sshdKeygenService.after;
    assert pkgs.lib.hasInfix "ssh-keygen" sshdKeygenService.postStart;
    assert pkgs.lib.hasInfix "public_key.tmp" sshdKeygenService.postStart;
    assert pkgs.lib.hasInfix "ssh-keygen" sshdService.preStart;
    assert pkgs.lib.hasInfix "public_key.tmp" sshdService.preStart;
    pkgs.runCommand "ssh-host-public-key-contract" { } ''
      touch "$out"
    '';

  immich-service-contract =
    assert !wardenConfig.shulker.system.modules.immich.allowSetup;
    assert wardenConfig.shulker.system.modules.immich.transcodingAcceleration == "qsv";
    assert wardenConfig.shulker.system.modules.immich.preferredHardwareDevice == "/dev/dri/renderD128";
    assert builtins.hasAttr "immich-config" services;
    assert builtins.hasAttr "docker-network-immich" services;
    assert builtins.hasAttr "immich" wardenConfig.systemd.targets;
    assert builtins.all (name: builtins.hasAttr name immichContainers) immichContainerNames;
    assert builtins.all (
      name: pkgs.lib.hasInfix "@sha256:" immichContainers.${name}.image
    ) immichContainerNames;
    assert builtins.elem "immich-config.service" immichServerService.requires;
    assert builtins.elem "docker-network-immich.service" immichServerService.requires;
    assert builtins.elem "immich-config.service" immichServerService.after;
    assert builtins.elem "docker-network-immich.service" immichServerService.after;
    assert
      immichConfigService.unitConfig.ConditionFileNotEmpty
      == wardenConfig.services.onepassword-secrets.secrets.immichEnv.path;
    pkgs.runCommand "immich-service-contract" { } ''
      touch "$out"
    '';

  pocket-id-service-contract =
    assert pocketIdCfg.enable;
    assert pkgs.lib.hasInfix ":v3.0.0@sha256:" pocketIdContainer.image;
    assert pocketIdContainer.user == "${toString pocketIdCfg.uid}:${toString pocketIdCfg.gid}";
    assert !(builtins.hasAttr "PUID" pocketIdContainer.environment);
    assert !(builtins.hasAttr "PGID" pocketIdContainer.environment);
    assert !(builtins.hasAttr "EMAIL_ONE_TIME_ACCESS_AS_ADMIN_ENABLED" pocketIdContainer.environment);
    assert !(builtins.hasAttr "EMAIL_LOGIN_NOTIFICATION_ENABLED" pocketIdContainer.environment);
    assert !(builtins.hasAttr "EMAIL_API_KEY_EXPIRATION_ENABLED" pocketIdContainer.environment);
    assert (pocketIdContainer.environment.SMTP_ENABLED or null) == "true";
    assert builtins.elem "${pocketIdCfg.stateDir}/data:/app/data:rw" pocketIdContainer.volumes;
    assert builtins.elem "${pocketIdCfg.cacheDir}:/app/cache:rw" pocketIdContainer.volumes;
    assert builtins.elem "d ${pocketIdCfg.cacheDir} 0700 pocket-id pocket-id - -"
      shulkerConfig.systemd.tmpfiles.rules;
    assert builtins.elem pocketIdCfg.stateDir shulkerConfig.shulker.system.modules.backup.dirs;
    assert !(builtins.elem pocketIdCfg.cacheDir shulkerConfig.shulker.system.modules.backup.dirs);
    assert builtins.any (
      db: db.name == "pocket-id-db" && db.path == "${pocketIdCfg.stateDir}/data/pocket-id.db"
    ) shulkerSqliteDbs;
    assert builtins.any (
      db: db.name == "pocket-id-francis-db" && db.path == "${pocketIdCfg.stateDir}/data/francis.db"
    ) shulkerSqliteDbs;
    assert builtins.elem "opnix-secrets.service" pocketIdService.requires;
    assert builtins.elem "opnix-secrets.service" pocketIdService.after;
    assert builtins.length (pocketIdService.unitConfig.ConditionFileNotEmpty or [ ]) == 3;
    pkgs.runCommand "pocket-id-service-contract" { } ''
      touch "$out"
    '';

  pangolin-service-contract =
    assert pangolinCfg.enable;
    assert pangolinCfg.badgerVersion == "v1.8.0";
    assert pkgs.lib.hasInfix ":ee-1.28.3@sha256:" shulkerContainers.pangolin.image;
    assert pkgs.lib.hasInfix ":1.6.1@sha256:" shulkerContainers.gerbil.image;
    assert pkgs.lib.hasInfix "@sha256:" shulkerContainers.traefik.image;
    assert builtins.elem "51820:51820/udp" shulkerContainers.gerbil.ports;
    assert builtins.elem "21820:21820/udp" shulkerContainers.gerbil.ports;
    assert builtins.elem "443:443/tcp" shulkerContainers.gerbil.ports;
    assert builtins.elem "80:80/tcp" shulkerContainers.gerbil.ports;
    assert builtins.elem pangolinCfg.stateDir shulkerConfig.shulker.system.modules.backup.dirs;
    assert builtins.any (
      db: db.name == "pangolin-db" && db.path == "${pangolinCfg.stateDir}/config/db/db.sqlite"
    ) shulkerSqliteDbs;
    pkgs.runCommand "pangolin-service-contract" { } ''
      touch "$out"
    '';

  checked-rebuild-secret-schema-contract =
    pkgs.runCommand "checked-rebuild-secret-schema-contract"
      {
        nativeBuildInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.gnugrep
          pkgs.gnused
          pkgs.jq
        ];
      }
      ''
        ${pkgs.bash}/bin/bash ${../tests/shulker-rebuild-secret-preflight.sh} ${checkedRebuild}/bin/shulker-rebuild
        touch "$out"
      '';
}
