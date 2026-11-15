# Retained OpenClaw backing data only: no service, mounts, account or secret fetching.
{ ... }:
{
  # Removing the impermanence declaration does not erase its durable backing data.
  # Back up the existing directory directly; never initialize or change its ownership.
  shulker.system.modules.backup.dirs = [ "/nix/persist/var/lib/aegis" ];
}
