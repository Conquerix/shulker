{ ... }:
{
  # Shulker-old is the legacy primary server pending cutover to shulker.
  imports = [
    ./hardware.nix
    ./retained-state.nix
    ./retired-identity.nix
  ];

  zramSwap.enable = true;

  shulker = {
    users.conquerix.enable = true;
    system = {
      profiles.server.enable = true;
      modules = {
        impermanence.enable = true;
        backup = {
          enable = true;
          hetznerStorageBoxAccount = "u515568-sub2";
        };
        pangolin = {
          enable = true;
          impermanence = true;
        };
        newt = {
          enable = true;
          endpoint = "https://proxy.shulker.link";
        };
        beszel.hub = {
          enable = true;
          impermanence = true;
          appUrl = "https://monitor.shulker.link";
          port = 23232;
        };
        beszel.agent = {
          enable = true;
          impermanence = true;
          hubEndpoint = "https://monitor.shulker.link";
          extraFilesystems = "/nix__Nix Store,/nix/persist__Persistent Partition";
        };
      };
    };
  };

  boot.loader.grub.enable = true;
  boot.loader.grub.efiSupport = true;
  boot.loader.grub.device = "nodev";
  # Install the fallback EFI path so boot does not depend on firmware entries.
  boot.loader.grub.efiInstallAsRemovable = true;

  #boot.loader.grub.mirroredBoots = [
  #  { devices = [ "/dev/disk/by-uuid/5D35-7F32" ];
  #    path = "/boot-fallback"; }
  #];
  boot.supportedFilesystems = [ "zfs" ];
  # ZFS uses a stable host ID to guard pool ownership across machines.
  networking.hostId = "6dc72d90";

  boot = {
    #kernelParams = [ "ip=144.76.176.22::144.76.176.31:255.255.255.224::enp6s0:none" ]; # Use if dhcp not available.
    initrd = {
      # Load the on-board Intel NIC before userspace for remote ZFS unlocking.
      kernelModules = [ "igb" ];
      network = {
        # Permit remote access while the initrd waits for ZFS unlocking.
        enable = true;
        ssh = {
          enable = true;
          port = 2222;
          hostKeys = [ "/nix/persist/etc/secrets/initrd/ssh_host_ed25519_key" ];
          authorizedKeys = [
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOcuA0ZxQyqfHlWrbdVT9Hu7/IQwZuh4aQa6X1gIHOSV"
          ];
        };
      };
      systemd.services.zfs-setup-root-profile = {
        description = "Prepare root .profile for ZFS unlocking via SSH";
        wantedBy = [ "initrd.target" ];
        before = [ "initrd-root-fs.target" ];
        unitConfig.DefaultDependencies = false;
        script = ''
          mkdir -p /var/empty
          echo "systemd-tty-ask-password-agent --watch" > /var/empty/.profile
        '';
        serviceConfig.Type = "oneshot";
      };
    };
  };
}
