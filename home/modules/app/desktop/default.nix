# Interactive workstation applications: games, media players, emulation.
#
# There is no reason for a headless server to carry Electron, Wine, VLC and an
# emulator in its closure: it costs gigabytes on every rebuild, and a closure
# that size cannot even be installed from a RAM-backed installer.
{
  config,
  lib,
  pkgs,
  ...
}:

with lib;
let
  cfg = config.shulker.home.modules.app.desktop;
in
{
  options.shulker.home.modules.app.desktop = {
    enable = mkEnableOption "desktop applications (games, media, emulation)";
  };

  config = mkIf cfg.enable {
    home.packages =
      with pkgs;
      [
        spotify
        ryubing
      ]
      # The remaining clients are only packaged for Linux.
      ++ optionals pkgs.stdenv.hostPlatform.isLinux [
        prismlauncher
        packwiz
        wineWow64Packages.waylandFull
        libvlc
        easyeffects
      ];
  };
}
