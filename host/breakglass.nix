# Standalone Break-Glass Recovery System
#
# Minimal, TTY-only NixOS configuration built independently of the main host
# (`nixosConfigurations."breakglass-<machine>"`) via `hydrix.lib.mkBreakglass`.
#
# Purpose:
#   - Pinned via /nix/var/nix/gcroots/hydrix-breakglass-{current,prev}
#   - Never evaluated or rebuilt during regular `rebuild`
#   - Updated manually via `hydrix-breakglass update` once the main host has
#     survived a full update+reboot cycle
#   - Boots directly into a TTY console with direct WiFi (no VFIO), USB storage
#     allowed on host, and full Nix/git/LUKS/disk rescue tooling
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
  shardPkg = pkgs.callPackage ../scripts/shard.nix {};
in {
  imports = [
    ../shared/nix-settings.nix
    ./base/hydrix-scripts.nix
  ];

  config = {
    system.stateVersion = lib.mkDefault "25.05";
    system.nixos.label = lib.mkForce "breakglass";
    system.nixos.distroName = lib.mkDefault "Hydrix Break-Glass";

    networking.hostName = lib.mkForce "${cfg.hostname}-breakglass";

    # Mode marker for scripts (`rebuild`, `wifi-sync`, `hydrix-breakglass`, etc.)
    environment.etc."HYDRIX_MODE".text = lib.mkForce ''
      MODE=breakglass
      DESCRIPTION="Standalone break-glass recovery - direct WiFi, TTY only"
      INTERNET=direct
      VMS=disabled
      WARNING="VM isolation bypassed (recovery entry)"
    '';

    # Standalone entry: installed by `hydrix-breakglass update`, not nixos-rebuild
    boot.loader.grub.enable = lib.mkForce false;
    boot.loader.systemd-boot.enable = lib.mkForce false;
    boot.loader.efi.canTouchEfiVariables = lib.mkForce false;

    # Plain TTY console boot: no Plymouth, no VFIO, no GPU firmware bloat in initrd.
    # EFI simpledrm handles the framebuffer console cleanly, keeping initrd ~25 MB.
    boot.plymouth.enable = lib.mkForce false;
    boot.kernelParams = lib.mkForce ["loglevel=3" "plymouth.enable=0"];
    boot.initrd.kernelModules = lib.mkForce [];
    # NixOS lists btrfs in initrd.kernelModules (emptied above); as an available module it is
    # still in the initrd and loads when root is mounted
    boot.initrd.availableKernelModules =
      lib.optional (lib.any (fs: fs.fsType == "btrfs") (lib.attrValues config.fileSystems)) "btrfs";
    boot.blacklistedKernelModules = lib.mkForce [];

    # Ensure VFIO and Hyprland stay off even if machine hardware/common config sets them
    # (host/usb.nix is not imported here, so USB storage is unblocked by default)
    hydrix.hardware.vfio.enable = lib.mkForce false;
    hydrix.hyprland.enable = lib.mkForce false;

    # Hardware firmware (WiFi cards such as Intel BE201/iwlwifi need this)
    hardware.enableRedistributableFirmware = lib.mkDefault true;

    # Direct WiFi / Ethernet via NetworkManager + simple default-drop firewall
    networking.networkmanager.enable = lib.mkForce true;
    networking.useDHCP = lib.mkDefault false;
    networking.firewall = lib.mkForce {
      enable = true;
      allowedTCPPorts = [];
      allowedUDPPorts = [];
    };

    # User account shares /etc/shadow with the main host (mutableUsers = true)
    users.mutableUsers = true;
    programs.fish.enable = true;

    # shared/core/packages.nix is not imported here; hydrix.editor (vim here, helix needs
    # the graphical stack) still sets the editor, just above NixOS's mkDefault "nano".
    environment.variables = {
      EDITOR = lib.mkOverride 999 cfg.editor;
      VISUAL = lib.mkDefault cfg.editor;
    };

    users.users.${cfg.username} = {
      isNormalUser = true;
      description = cfg.user.description;
      extraGroups = [
        "wheel"
        "networkmanager"
        "dialout"
        "kvm"
      ];
      shell = pkgs.fish;
      openssh.authorizedKeys.keys = cfg.user.sshPublicKeys;
    };

    security.sudo.wheelNeedsPassword = lib.mkDefault false;

    # Trim docs to keep break-glass closure small
    documentation = {
      enable = lib.mkDefault false;
      doc.enable = lib.mkForce false;
      info.enable = lib.mkForce false;
      nixos.enable = lib.mkForce false;
    };

    # Minimal rescue & rebuild toolset
    environment.systemPackages = with pkgs;
      [
        # Multiplexers & editors
        tmux
        zellij
        vim
        helix

        # Git, Nix & secrets
        git
        gh
        nh
        nix-output-monitor
        jq
        sops
        age
        gnupg
        openssh

        # Networking & WiFi (nmcli + nmtui included in networkmanager)
        networkmanager
        iw
        wpa_supplicant
        iproute2
        curl
        wget
        rsync
        bind.dnsutils
        tcpdump

        # Disk, LUKS & filesystem recovery
        cryptsetup
        btrfs-progs
        e2fsprogs
        dosfstools
        parted
        gptfdisk
        smartmontools
        util-linux
        pciutils
        usbutils
        lsof
        file
        ripgrep
        fd
        htop
        fish
        bashInteractive
        # /home is the host's, so fish loads Hydrix's fzf and zoxide integrations
        # (theming/programs/fish.nix), which call both by name
        fzf
        zoxide

        # Hydrix microVM CLI (for emergency builder/router repairs if needed)
        shardPkg
      ]
      ++ cfg.breakglass.extraPackages;

    # Helpful TTY login banner so it is unmistakable you are in break-glass
    services.getty.helpLine = lib.mkForce ''
      Hydrix Break-Glass Recovery (direct WiFi, no VMs).
      WiFi: nmtui  |  nmcli dev wifi connect <SSID> --ask
      Rebuild main host: rebuild
    '';
  };
}
