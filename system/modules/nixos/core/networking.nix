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
        # DNS-over-TLS validates the certificate against the server name, and
        # DNS4EU's certificate only carries DNS SANs for *.joindns4.eu, so the
        # TLS name must be appended after '#' instead of relying on the address.
        DNS = [
          "86.54.11.100#unfiltered.joindns4.eu"
          "86.54.11.200#unfiltered.joindns4.eu"
        ];
        FallbackDNS = [
          "86.54.11.100#unfiltered.joindns4.eu"
          "86.54.11.200#unfiltered.joindns4.eu"
        ];
        Domains = [ "~." ];
        DNSSEC = true;
        DNSOverTLS = "yes";
      };
    };

    systemd.network.wait-online.enable = lib.mkForce true;
    boot.initrd.systemd.network.wait-online.enable = lib.mkForce true;
  };
}
