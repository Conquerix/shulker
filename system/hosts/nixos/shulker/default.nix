{ lib, ... }:
{
  imports = [ ./hardware.nix ];

  services.onepassword-secrets.systemdIntegration.groupByConsumer = true;
  shulker.system.hostKeyProvisioner = "opnix-sshd.service";
  systemd.services.beszel-agent.requires = [ "opnix-beszel-agent.service" ];

  # Match the bootstrap install rather than the fleet-wide compatibility default.
  system.stateVersion = lib.mkForce "26.05";
  services.openssh.settings.PermitRootLogin = lib.mkForce "no";
  zramSwap.enable = true;

  shulker = {
    users.conquerix.enable = true;
    system = {
      profiles.server.enable = true;
      modules = {
        impermanence.enable = true;
        beszel.agent = {
          enable = true;
          impermanence = true;
          hubEndpoint = "https://monitor.shulker.link";
          extraFilesystems = "/persist__Persistent Partition";
        };
      };
    };
  };
}
