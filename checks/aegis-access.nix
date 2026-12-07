# Merged policy for both ordinary declarative deployment generations.
{ self, pkgs, ... }:
let
  inherit (pkgs) lib;
  hosts = [
    "enderdragon"
    "endermite"
    "phantom"
    "shulker"
    "shulker-old"
    "warden"
    "wither"
  ];
  fleet = map (name: self.nixosConfigurations.${name}.config) hosts;
  shulker = self.nixosConfigurations.shulker-old.config;
  enrolledKey = lib.trim (builtins.readFile ../system/keys/aegis.pub);
  lock = builtins.fromJSON (builtins.readFile ../flake.lock);
  aegisRule = rule: builtins.elem "aegis" rule.users;
  activeContract =
    cfg:
    let
      user = cfg.users.users.aegis;
      sameKey = lib.findFirst (
        item: lib.hasPrefix "Aegis requires its own SSH identity" item.message
      ) null cfg.assertions;
    in
    user.isNormalUser
    && !user.isSystemUser
    && user.uid == 1100
    && user.uid == cfg.shulker.users.aegis.uid
    && cfg.users.groups.aegis.gid == 1100
    && cfg.users.groups.aegis.gid == cfg.shulker.users.aegis.gid
    && user.group == "aegis"
    && user.extraGroups == [ "wheel" ]
    && user.home == "/home/aegis"
    && user.createHome
    && user.homeMode == "0700"
    && lib.getName user.shell == "bash-interactive"
    && user.hashedPassword == "!"
    && user.password == null
    && user.hashedPasswordFile == null
    && cfg.shulker.users.aegis.publicKey == enrolledKey
    && user.openssh.authorizedKeys.keys == [ "restrict ${enrolledKey}" ]
    && user.openssh.authorizedKeys.keyFiles == [ ]
    && cfg.services.openssh.settings.UsePAM == true
    && cfg.services.openssh.settings.PubkeyAuthentication == true
    && cfg.services.openssh.settings.PasswordAuthentication == false
    && cfg.services.openssh.settings.KbdInteractiveAuthentication == false
    && lib.hasInfix "Match User aegis\n  AuthenticationMethods publickey\n  AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u\nMatch all" cfg.services.openssh.extraConfig
    && cfg.security.sudo-rs.enable
    && cfg.security.sudo-rs.wheelNeedsPassword
    && lib.any (
      rule:
      rule.users == [ "aegis" ]
      && rule.runAs == "root"
      && lib.any (cmd: cmd.command == "ALL" && builtins.elem "NOPASSWD" cmd.options) rule.commands
    ) cfg.security.sudo-rs.extraRules
    && sameKey != null
    && sameKey.assertion;
  disabledContract =
    cfg:
    !(cfg.users.users ? aegis)
    && !(cfg.users.groups ? aegis)
    && !(cfg.environment.etc ? "ssh/authorized_keys.d/aegis")
    && !(lib.any aegisRule cfg.security.sudo-rs.extraRules)
    && !(lib.hasInfix "Match User aegis" cfg.services.openssh.extraConfig);
  legacyRemoved =
    cfg:
    !(cfg.shulker.system.modules ? openclaw)
    && !(cfg.systemd.services ? aegis)
    && !(cfg.users.users ? openclaw)
    && !(cfg.users.groups ? openclaw)
    && lib.all (name: !(builtins.hasAttr name cfg.services.onepassword-secrets.secrets)) [
      "aegisGatewayToken"
      "aegisInferenceKey"
      "aegisServiceAccount"
    ];
  retired = shulker.users.users.retired-aegis;
in
{
  aegis-access-contract =
    assert builtins.attrNames self.nixosConfigurations == hosts;
    assert lib.all (
      cfg:
      (if cfg.shulker.users.aegis.enable then activeContract cfg else disabledContract cfg)
      && (
        lib.elem cfg.networking.hostName [
          "shulker"
          "shulker-old"
        ]
        || cfg.shulker.users.aegis.enable
      )
      && !cfg.users.mutableUsers
      && cfg.users.enforceIdUniqueness
      && !cfg.services.userborn.enable
      && !cfg.systemd.sysusers.enable
      && !(cfg.system.activationScripts ? aegisIdentityGuard)
      && !(cfg.system.build ? aegisLegacyMigration)
      && !(cfg.home-manager.users ? aegis)
      && legacyRemoved cfg
    ) fleet;
    assert !(self.inputs ? openclaw);
    assert !(builtins.pathExists ../system/modules/nixos/services/openclaw);
    assert !(lock.nodes.${lock.root}.inputs ? openclaw);
    assert lib.all (name: !(builtins.hasAttr name lock.nodes)) [
      "openclaw"
      "nix-openclaw-tools"
      "qmd"
      "home-manager_2"
      "flake-utils_2"
      "systems_2"
      "nixpkgs_2"
      "nixpkgs_3"
    ];
    assert retired.uid == 976 && shulker.users.groups.retired-aegis.gid == 973;
    assert retired.group == "retired-aegis" && retired.isSystemUser && !retired.isNormalUser;
    assert retired.hashedPassword == "!" && !retired.createHome && retired.home == "/var/empty";
    assert lib.hasSuffix "/bin/nologin" (toString retired.shell);
    assert retired.extraGroups == [ ] && retired.openssh.authorizedKeys.keys == [ ];
    assert retired.openssh.authorizedKeys.keyFiles == [ ];
    assert
      !(lib.any (rule: builtins.elem "retired-aegis" rule.users) shulker.security.sudo-rs.extraRules);
    assert lib.all (
      cfg:
      lib.elem cfg.networking.hostName [
        "shulker"
        "shulker-old"
      ]
      || !(cfg.users.users ? retired-aegis)
    ) fleet;
    assert
      !(shulker.fileSystems ? "/var/lib/aegis") && !(shulker.fileSystems ? "/nix/persist/var/lib/aegis");
    assert builtins.elem "/nix/persist/var/lib/aegis" shulker.shulker.system.modules.backup.dirs;
    assert builtins.elem "/nix/persist/var/lib/aegis"
      shulker.services.borgmatic.settings.source_directories;
    assert !(builtins.elem "/var/lib/aegis" shulker.shulker.system.modules.backup.dirs);
    assert
      !(lib.any (
        d:
        builtins.elem d.directory [
          "/var/lib/aegis"
          "/nix/persist/var/lib/aegis"
        ]
      ) shulker.environment.persistence."/nix/persist".directories);
    assert lib.all (
      host: !(host.config.users.users ? aegis) && !(host.config.home-manager.users ? aegis)
    ) (builtins.attrValues self.darwinConfigurations);
    pkgs.runCommand "aegis-access-contract"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.openssh
        ];
      }
      ''
        python3 -B ${../tests/aegis-access.py} ${../.}
        touch "$out"
      '';
}
