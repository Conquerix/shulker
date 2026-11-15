# Dedicated NixOS-only operator; Shulker must first deploy the retirement generation.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.shulker.users.aegis;
  keyBlob = builtins.elemAt (lib.splitString " " cfg.publicKey) 1;
  otherKeys = lib.concatMap (user: user.openssh.authorizedKeys.keys) (
    builtins.attrValues (builtins.removeAttrs config.users.users [ "aegis" ])
  );
in
{
  options.shulker.users.aegis = {
    enable = lib.mkEnableOption "the dedicated Aegis SSH operator" // {
      default = true;
    };
    uid = lib.mkOption {
      type = lib.types.ints.between 1000 29999;
      default = 1100;
      description = "Reserved operator UID; verify availability on each host before deployment.";
    };
    gid = lib.mkOption {
      type = lib.types.ints.between 1000 29999;
      default = 1100;
      description = "Reserved operator primary GID; verify availability before deployment.";
    };
    publicKey = lib.mkOption {
      type = lib.types.strMatching "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI[A-Za-z0-9+/]{43}( [^\r\n]+)?";
      default = lib.trim (builtins.readFile ../../../keys/aegis.pub);
      description = "Aegis's distinct enrolled Ed25519 public key; never a private or shared identity.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          !config.users.mutableUsers
          && config.users.enforceIdUniqueness
          && !config.systemd.sysusers.enable
          && !config.services.userborn.enable;
        message = "Aegis requires immutable unique users and the reviewed NixOS users/groups reconciler.";
      }
      {
        assertion = !(lib.any (key: lib.hasInfix " ${keyBlob}" key) otherKeys);
        message = "Aegis requires its own SSH identity, not another host user's authorized key.";
      }
      {
        assertion = config.services.openssh.settings.UsePAM == true;
        message = "Aegis locked-password SSH access requires OpenSSH UsePAM = true.";
      }
    ];

    users.groups.aegis.gid = cfg.gid;
    users.users.aegis = {
      isNormalUser = true;
      uid = cfg.uid;
      description = "Aegis automation";
      group = "aegis";
      extraGroups = [ "wheel" ];
      home = "/home/aegis";
      createHome = true;
      homeMode = "0700";
      shell = pkgs.bashInteractive;
      hashedPassword = "!";
      openssh.authorizedKeys.keys = [ "restrict ${cfg.publicKey}" ];
    };

    services.openssh.settings.PubkeyAuthentication = true;
    services.openssh.extraConfig = ''
      Match User aegis
        AuthenticationMethods publickey
        AuthorizedKeysFile /etc/ssh/authorized_keys.d/%u
      Match all
    '';

    # Wheel satisfies sudo-rs.execWheelOnly; other users still require authentication.
    security.sudo-rs.extraRules = [
      {
        users = [ "aegis" ];
        runAs = "root";
        commands = [
          {
            command = "ALL";
            options = [ "NOPASSWD" ];
          }
        ];
      }
    ];
  };
}
