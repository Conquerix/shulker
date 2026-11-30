{ ... }:
{
  # Apply deterministic DNS to the macOS network services managed by nix-darwin.
  config = {
    networking = {
      knownNetworkServices = [
        "Wi-Fi"
        "Thunderbolt Bridge"
      ];
      dns = [
        "86.54.11.100"
        "86.54.11.200"
      ];
    };
  };
}
