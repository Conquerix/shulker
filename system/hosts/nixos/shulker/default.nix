{
  # Shulker is the fleet's internet edge: the Pangolin tunnel entrypoint, the
  # identity provider, and the monitoring hub. Workload services live on the
  # older servers.
  imports = [ ./hardware.nix ];

  zramSwap.enable = true;

  shulker = {
    users.conquerix.enable = true;
    system = {
      profiles.server.enable = true;
      modules = {
        pangolin = {
          enable = true;
          dashboardDomain = "proxy.shulker.link";
          integrationApiDomain = "api.shulker.link";
          acmeEmail = "conquerix@shulker.link";
        };
        newt = {
          enable = true;
          endpoint = "https://proxy.shulker.link";
        };
        # The identity provider belongs on the edge: Pangolin's own SSO cannot
        # depend on a host that the tunnel fronts. Its state is not on a
        # persistence root here, so this host keeps it in /var/lib directly.
        pocket-id = {
          enable = true;
          appUrl = "https://sso.shulker.link";
          port = 23231;
        };
        beszel.hub = {
          enable = true;
          appUrl = "https://monitor.shulker.link";
          port = 23232;
        };
        beszel.agent = {
          enable = true;
          hubEndpoint = "https://monitor.shulker.link";
          extraFilesystems = "";
        };
        backup = {
          enable = true;
          hetznerStorageBoxAccount = "u515568-sub2";
        };
      };
    };
  };

  boot.loader.grub.enable = true;
  boot.loader.grub.device = "/dev/sda";
}
