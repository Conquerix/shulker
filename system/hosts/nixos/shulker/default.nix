{ ... }:
{
  # Shulker is the fleet's internet edge: the Pangolin tunnel entrypoint plus
  # the monitoring hub. Workload services live on the older servers.
  #
  # NOTE: Pangolin's SSO still depends on pocket-id, which runs on shulker-old.
  # Moving pocket-id here is required before shulker-old is decommissioned.
  imports = [ ./hardware.nix ];

  zramSwap.enable = true;

  shulker = {
    users.conquerix.enable = true;
    system = {
      profiles.server.enable = true;
      modules = {
        pangolin.enable = true;
        newt = {
          enable = true;
          endpoint = "https://proxy.shulker.link";
        };
        beszel.hub = {
          enable = true;
          appUrl = "https://monitor.shulker.link";
          port = 23232;
        };
      };
    };
  };

  boot.loader.grub.enable = true;
  boot.loader.grub.device = "/dev/sda";
}
