# Assemble the GNOME workstation baseline, with optional laptop and RDP support.
{
  config,
  lib,
  pkgs,
  ...
}:

with lib;
let
  cfg = config.shulker.system.profiles.desktop;
in
{
  options.shulker.system.profiles.desktop = {
    enable = mkEnableOption "desktop profile";
    laptop = mkEnableOption "Enable features for a laptop (trackpad, battery, etc...)";
    remoteDesktop = mkEnableOption "GNOME Remote Desktop and its RDP firewall port";
  };

  config = mkIf cfg.enable {

    # Workstations take the desktop application set (gaming, media, chat
    # clients). Server hosts never enable this profile, so their closures stay
    # free of it.
    home-manager.users.conquerix.shulker.home.modules = {
      app = {
        desktop.enable = mkDefault true;
        discord.enable = mkDefault true;
        vscode.enable = mkDefault true;
      };
    };

    fonts.packages = with pkgs; [
      nerd-fonts.jetbrains-mono
      nerd-fonts.ubuntu-mono
      nerd-fonts.meslo-lg
      nerd-fonts.hack
      jetbrains-mono
    ];

    services.printing.enable = true;

    # PipeWire provides one audio stack for ALSA, PulseAudio, and JACK clients.
    security.rtkit.enable = true;
    services.pipewire = {
      enable = true;
      alsa.enable = true;
      alsa.support32Bit = true;
      pulse.enable = true;
      jack.enable = true;
    };

    hardware.bluetooth = {
      enable = true;
      settings.General.Enable = "Source,Sink,Media,Socket";
    };

    environment.systemPackages =
      with pkgs.gnomeExtensions;
      [
        lock-keys # Numlock & Capslock status on the panel
        just-perfection # Many options
        appindicator # Systray icons
        burn-my-windows # Cool animations
        dash-to-dock # Dock on dekstop
        alttab-mod # Better Alt+Tab
        vitals # CPU temp, etc
        pop-shell # Tiling window management
        no-overview # Start on the desktop instead of the Activities overview
      ]
      ++ (with pkgs; [
        pamixer
        pavucontrol
        firefox
        qt6.qtwayland
        vlc
        gnome-themes-extra
        gnome-tweaks
        papers
        wl-clipboard
      ]);

    programs._1password-gui = {
      enable = true;
      polkitPolicyOwners = [ "conquerix" ];
    };

    # Desktop environment
    services.libinput = mkIf cfg.laptop {
      enable = true;
      touchpad.tapping = true;
    };

    services.xserver = {
      enable = true;
      xkb.layout = "fr";
    };
    services.displayManager.gdm.enable = true;
    services.desktopManager.gnome.enable = true;

    # Enable the GNOME RDP components only when the host requests them.
    services.gnome.gnome-remote-desktop.enable = cfg.remoteDesktop;

    # Start the service at boot so GNOME exposes its settings panel.
    systemd.services.gnome-remote-desktop = mkIf cfg.remoteDesktop {
      wantedBy = [ "graphical.target" ];
    };

    # Open the standard RDP port only when remote desktop is requested.
    networking.firewall.allowedTCPPorts = optional cfg.remoteDesktop 3389;

    # Disable automatic logins to avoid session conflicts.
    services.displayManager.autoLogin.enable = false;
    services.getty.autologinUser = null;

    #services.gnome.gnome-keyring.enable = lib.mkForce false;
    services.udev.packages = with pkgs; [ gnome-settings-daemon ];
    environment.gnome.excludePackages = with pkgs; [
      gnome-photos
      gnome-tour
      gedit # text editor
      cheese # webcam tool
      gnome-terminal
      epiphany # web browser
      geary # email reader
      evince # document viewer
      totem # video player
      gnome-music
      gnome-characters
      tali # poker game
      iagno # go game
      hitori # sudoku game
      atomix # puzzle game
    ];
  };
}
