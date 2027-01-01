# Universal System Defaults
# Applied to all Hydrix systems: host, microVMs, QEMU VMs.
# All values use lib.mkDefault so any module can override with plain assignment.
{
  config,
  pkgs,
  lib,
  ...
}: {
  imports = [../nix-settings.nix];

  # Use latest Nix with git support
  nix.package = lib.mkDefault pkgs.nixVersions.git;

  nix.settings = {
    auto-optimise-store = lib.mkDefault true;
    download-buffer-size = lib.mkDefault 524288000;
    # GC keeps the build-time dependencies (stdenv, ShellCheck, texinfo, ...) of every live
    # derivation, so a rebuild after a collection does not fetch them again (offline, the
    # supply would). They go with the last generation that needs them.
    keep-outputs = lib.mkDefault true;
    keep-derivations = lib.mkDefault true;
  };

  # Hydrix systems are flake-built and never have root channels, so keep the channels
  # directory out of NIX_PATH (nix-shell -p warned about it on every run). <nixpkgs>
  # still resolves through the system flake registry (nixpkgs=flake:nixpkgs).
  nix.channel.enable = lib.mkDefault false;

  # Disable man-cache generation (very slow, not worth the build time)
  # Plain assignment intentional: overrides fish module's lib.mkDefault true.
  # generateAtRuntime is the actual expensive part: a systemd service (mandb.service)
  # that rsyncs and reindexes every package's man pages on every activation where
  # the systemPackages closure changed at all (even unrelated packages). cache.enable
  # alone only skips baking a cache into the store, it doesn't stop this. Both must
  # be disabled together; fish's module sets both to true by default.
  documentation.man.cache.enable = false;
  documentation.man.cache.generateAtRuntime = false;

  # Weekly garbage collection
  nix.gc = {
    automatic = lib.mkDefault true;
    dates = lib.mkDefault "weekly";
    options = lib.mkDefault "--delete-older-than 10d";
  };

  # nix-ld for unpatched binaries
  programs.nix-ld.enable = lib.mkDefault true;

  # Boot settings
  boot = {
    kernelPackages = lib.mkDefault pkgs.linuxPackages_latest;
    kernelParams = lib.mkDefault ["quiet" "loglevel=3"];
    kernel.sysctl = {
      "kernel.sysrq" = lib.mkDefault 1;
      "vm.swappiness" = lib.mkDefault 10;
      "vm.vfs_cache_pressure" = lib.mkDefault 50;
      "vm.dirty_ratio" = lib.mkDefault 10;
      "vm.dirty_background_ratio" = lib.mkDefault 5;
      "kernel.nmi_watchdog" = lib.mkDefault 0;
    };
  };

  # Earlyoom prevents freezes under memory pressure
  services.earlyoom = {
    enable = lib.mkDefault true;
    freeMemThreshold = lib.mkDefault 5;
    freeSwapThreshold = lib.mkDefault 10;
    enableNotifications = lib.mkDefault true;
  };

  # Systemd optimizations
  systemd = {
    services.nix-daemon.enable = lib.mkDefault true;
    settings.Manager.DefaultTimeoutStopSec = lib.mkDefault "10s";
  };

  # File descriptor limits — nix builds and nix-daemon open many files concurrently
  security.pam.loginLimits = [
    {
      domain = "*";
      type = "soft";
      item = "nofile";
      value = "524288";
    }
    {
      domain = "*";
      type = "hard";
      item = "nofile";
      value = "524288";
    }
  ];
  systemd.services.nix-daemon.serviceConfig.LimitNOFILE = lib.mkDefault 524288;

  # Off everywhere by default; a machine or VM profile enables it on its own.
  services.openssh.enable = lib.mkDefault false;

  # Firmware: the host gets the redistributable set (GPU, audio, Bluetooth, microcode).
  # Profile and task VMs see only virtio devices and get none, unless they take USB
  # devices (vm/microvm/usb-passthrough.nix); the routers set their own.
  hardware.enableRedistributableFirmware = lib.mkOverride 1200 config.hydrix.isHost;
}
