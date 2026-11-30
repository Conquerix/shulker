# OVH VPS: retain the existing ext4 volume's /nix and /boot directories.
{ ... }:
{
  nixpkgs.hostPlatform = "x86_64-linux";
  boot.loader.grub = {
    enable = true;
    device = "/dev/sda";
    copyKernels = true;
  };
  boot.initrd.systemd.enable = true;
  boot.initrd.availableKernelModules = [
    "ahci"
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "sd_mod"
  ];

  fileSystems = {
    "/" = {
      device = "none";
      fsType = "tmpfs";
      options = [
        "mode=0755"
        "size=1G"
      ];
    };
    "/persist" = {
      device = "/dev/disk/by-uuid/e272400f-c363-4c49-8ff0-ef703ca6b666";
      fsType = "ext4";
      neededForBoot = true;
    };
    "/nix" = {
      device = "/persist/nix";
      fsType = "none";
      options = [ "bind" ];
      depends = [ "/persist" ];
      neededForBoot = true;
    };
    "/boot" = {
      device = "/persist/boot";
      fsType = "none";
      options = [ "bind" ];
      depends = [ "/persist" ];
      neededForBoot = true;
    };
  };

  networking.useDHCP = false;
  systemd.network.networks."10-ovh" = {
    matchConfig.Name = "ens3";
    networkConfig.DHCP = "ipv4";
  };
}
