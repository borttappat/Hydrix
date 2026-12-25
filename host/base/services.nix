#                        __                           __
#.-----.-----.----.--.--|__.----.-----.-----.  .-----|__.--.--.
#|__ --|  -__|   _|  |  |  |  __|  -__|__ --|__|     |  |_   _|
#|_____|_____|__|  \___/|__|____|_____|_____|__|__|__|__|__.__|
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
in {
  programs.dconf.enable = lib.mkDefault true;

  # NetworkManager configuration
  systemd.services.NetworkManager-wait-online = {
    enable = lib.mkDefault false;
  };

  networking = {
    networkmanager = {
      enable = lib.mkDefault true;
    };
  };

  # avoid issues with #/bin/bash scripts and alike
  services.envfs.enable = lib.mkDefault true;

  # NixOS turns on speech-dispatcher for every graphical desktop (~1.3G closure with its
  # voices and audio stack). Only text-to-speech uses it (Firefox's Web Speech, screen
  # readers); the host needs neither by default. Turn it back on in machine config (a plain
  # assignment wins; mkOverride 900 beats graphical-desktop.nix's own mkDefault true).
  services.speechd.enable = lib.mkOverride 900 false;

  # ollama, LLM (disabled - testing in VM instead)
  # services.ollama.enable = true;

  # udisksctl
  services.udisks2.enable = lib.mkDefault true; #added with udisks in packages.nix

  # Lid and suspend/resume settings (mkOptionDefault so user modules/*.nix mkDefault wins)
  services.logind.settings.Login = {
    HandleLidSwitch = lib.mkOptionDefault "suspend"; # Suspend on lid close (default)
    HandleLidSwitchExternalPower = lib.mkOptionDefault "ignore"; # Ignore when on AC power
    HandleLidSwitchDocked = lib.mkOptionDefault "ignore"; # Ignore when docked/external display
  };

  # Rsync (disabled - not needed on host)
  # services.rsyncd.enable = true;

  # Enable touchpad support
  services.libinput.enable = lib.mkIf cfg.hardware.touchpad.enable true;

  # MySQL
  /*
  services.mysql = {
      enable = true;
      package = pkgs.mariadb;
  };
  */

  # Enabling auto-cpufreq
  services.auto-cpufreq.enable = lib.mkIf cfg.power.autoCpuFreq true;

  # Intel-undervolt
  #services.undervolt.enable = true;

  # SSH: disabled globally in shared/core — enable per machine with services.openssh.enable = true

  # Enabling tailscale VPN
  services.tailscale.enable = lib.mkIf cfg.services.tailscale.enable true;

  # Tailscale caches its DNS upstream on route changes; wait for the host bridge's
  # own address service too, not just resolvconf. When hostroute gates host internet,
  # keep tailscaled off at boot so it never churns offline or hijacks /etc/resolv.conf
  # while isolated (start manually with `sudo systemctl start tailscaled` after `hydrix isolate off`).
  systemd.services.tailscaled = lib.mkIf cfg.services.tailscale.enable ({
    after = ["resolvconf.service" "network-addresses-${cfg.networking.hostBridge}.service"];
    restartTriggers = [(toString config.networking.nameservers)];
  } // lib.optionalAttrs (cfg.isHost && cfg.hostroute.enable && cfg.router.type != "none") {
    wantedBy = lib.mkForce [];
    partOf = ["microvm@microvm-hostroute.service"];
  });

  # The ordering above only guards the moment of activation. Tailscale's DNS
  # manager snapshots its upstream resolvers once, whenever it (re)configures
  # DNS, and never retries on its own - if that snapshot lands during any
  # later network flap (not just a rebuild), it caches an empty upstream and
  # SERVFAILs everything outside the tailnet until something restarts it.
  # This watchdog checks real resolution only while both tailscaled AND host
  # internet (hostroute) are actually running.
  systemd.timers.tailscaled-dns-watchdog = lib.mkIf cfg.services.tailscale.enable {
    description = "Check tailscaled DNS forwarding and restart on failure";
    wantedBy = ["timers.target"];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitActiveSec = "60s";
    };
  };

  systemd.services.tailscaled-dns-watchdog = lib.mkIf cfg.services.tailscale.enable {
    description = "Tailscale DNS forwarding watchdog";
    serviceConfig.Type = "oneshot";
    path = [pkgs.getent pkgs.systemd];
    script = ''
      systemctl is-active --quiet tailscaled.service 2>/dev/null || exit 0
      ${lib.optionalString (cfg.isHost && cfg.hostroute.enable && cfg.router.type != "none") ''
        systemctl is-active --quiet microvm@microvm-hostroute.service 2>/dev/null || exit 0
      ''}
      if ! getent hosts google.com >/dev/null 2>&1; then
        echo "DNS resolution failing, restarting tailscaled to recompute upstream"
        systemctl restart tailscaled.service
      fi
    '';
  };

  # Enable i2c-bus
  hardware.i2c.enable = lib.mkIf cfg.hardware.i2c.enable true;

  # Bluetooth (host only - VMs don't import services.nix)
  hardware.bluetooth = lib.mkIf cfg.hardware.bluetooth.enable {
    enable = true;
    powerOnBoot = true;
    settings = {
      General = {
        Enable = "Source,Sink,Media,Socket";
      };
    };
  };
  services.blueman.enable = lib.mkIf cfg.hardware.bluetooth.enable true;

  # Undervolt
  # services.undervolt = {
  #     enable = false;
  #     coreOffset = -80;
  # };
}
