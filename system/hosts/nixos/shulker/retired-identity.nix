# Shulker-only inert reservation of user-reported legacy ownership, not a service.
{ config, pkgs, ... }:
{
  assertions = [
    {
      assertion =
        !config.users.mutableUsers
        && config.users.enforceIdUniqueness
        && !config.systemd.sysusers.enable
        && !config.services.userborn.enable;
      message = "Legacy retirement requires immutable unique users and the reviewed NixOS users/groups reconciler.";
    }
  ];

  users.groups.retired-aegis.gid = 973;
  users.users.retired-aegis = {
    isSystemUser = true;
    uid = 976;
    group = "retired-aegis";
    description = "Retained legacy numeric ownership reservation";
    home = "/var/empty";
    createHome = false;
    shell = "${pkgs.shadow}/bin/nologin";
    hashedPassword = "!";
  };
}
