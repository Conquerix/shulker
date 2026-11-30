# Provide NetworkManager defaults while waiting for usable links at boot.
{
  lib,
  ...
}:
{
  config = {
    networking.networkmanager = {
      enable = lib.mkDefault true;
      dns = "systemd-resolved";
    };

    networking.nameservers = [
      "86.54.11.100"
      "86.54.11.200"
    ];

    services.resolved = {
      enable = true;
      settings.Resolve = {
        Domains = [ "~." ];
        FallbackDNS = [
          "86.54.11.100"
          "86.54.11.200"
        ];
      };
    };

    systemd.network.wait-online.enable = lib.mkForce true;
    boot.initrd.systemd.network.wait-online.enable = lib.mkForce true;
  };
}
