# Disko Implementation - Generate disk config from hydrix.disko.* options
#
# This module generates disko.devices configuration based on the selected layout.
# Users set simple options, module generates the full BTRFS subvolume structure.
{ config, lib, pkgs, options, ... }:

let
  cfg = config.hydrix;
  diskoCfg = cfg.disko;

  # Common BTRFS mount options
  btrfsOpts = [ "compress=zstd:1" "noatime" "space_cache=v2" "discard=async" ];

  # Common subvolumes for all layouts
  commonSubvolumes = {
    "@" = {
      mountpoint = "/";
      mountOptions = btrfsOpts;
    };
    "@home" = {
      mountpoint = "/home";
      mountOptions = btrfsOpts;
    };
    "@nix" = {
      mountpoint = "/nix";
      mountOptions = btrfsOpts;
    };
    "@persist" = {
      mountpoint = "/persist";
      mountOptions = btrfsOpts;
    };
    "@log" = {
      mountpoint = "/var/log";
      mountOptions = btrfsOpts;
    };
    "@vms" = {
      mountpoint = "/var/lib/libvirt/images";
      mountOptions = [ "noatime" "space_cache=v2" "discard=async" ];
    };
    "@vm-bases" = {
      mountpoint = "/var/lib/libvirt/bases";
      mountOptions = [ "noatime" "space_cache=v2" "discard=async" ];
    };
    # MicroVM instances — nodatacow prevents fragmentation of qcow2/luks volumes
    "@microvms" = {
      mountpoint = "/var/lib/microvms";
      mountOptions = [ "nodatacow" "noatime" "space_cache=v2" "discard=async" ];
    };
    "@snapshots" = {
      mountpoint = "/.snapshots";
      mountOptions = btrfsOpts;
    };
    "@swap" = {
      mountpoint = "/.swap";
      swap.swapfile.size = diskoCfg.swapSize;
    };
  };

in {
  # disko.* exists only with the disko input's module (a flake without that input, e.g. one
  # that brings its own disks through mkFlake's hosts, never sets hydrix.disko.enable).
  config = lib.mkIf (cfg.isHost && diskoCfg.enable) (lib.optionalAttrs (options ? disko) {
    disko.devices = lib.mkMerge [
      # =========================================================================
      # FULL DISK PLAIN (no encryption)
      # =========================================================================
      (lib.mkIf (diskoCfg.layout == "full-disk-plain") {
        disk.main = {
          type = "disk";
          device = diskoCfg.device;
          content = {
            type = "gpt";
            partitions = {
              ESP = {
                size = "1G";
                type = "EF00";
                content = {
                  type = "filesystem";
                  format = "vfat";
                  mountpoint = "/boot";
                  mountOptions = [ "defaults" "umask=0077" ];
                };
              };
              root = {
                size = "100%";
                content = {
                  type = "btrfs";
                  extraArgs = [ "-f" "-L" "nixos" ];
                  subvolumes = commonSubvolumes;
                };
              };
            };
          };
        };
      })

      # =========================================================================
      # FULL DISK LUKS (encrypted)
      # =========================================================================
      (lib.mkIf (diskoCfg.layout == "full-disk-luks") {
        disk.main = {
          type = "disk";
          device = diskoCfg.device;
          content = {
            type = "gpt";
            partitions = {
              ESP = {
                size = "1G";
                type = "EF00";
                content = {
                  type = "filesystem";
                  format = "vfat";
                  mountpoint = "/boot";
                  mountOptions = [ "defaults" "umask=0077" ];
                };
              };
              luks = {
                size = "100%";
                content = {
                  type = "luks";
                  name = "cryptroot";
                  passwordFile = "/tmp/luks-password";
                  settings = {
                    allowDiscards = true;
                    bypassWorkqueues = true;
                  };
                  content = {
                    type = "btrfs";
                    extraArgs = [ "-f" "-L" "nixos" ];
                    subvolumes = commonSubvolumes;
                  };
                };
              };
            };
          };
        };
      })

      # =========================================================================
      # DUAL BOOT LUKS (preserve existing EFI)
      # The installer pre-creates the NixOS partition; disko formats it directly
      # without touching the partition table (no sgdisk --clear).
      # =========================================================================
      (lib.mkIf (diskoCfg.layout == "dual-boot-luks") {
        disk.nixos = {
          type = "disk";
          device = diskoCfg.nixosPartition;
          content = {
            type = "luks";
            name = "cryptroot";
            passwordFile = "/tmp/luks-password";
            settings = {
              allowDiscards = true;
              bypassWorkqueues = true;
            };
            content = {
              type = "btrfs";
              extraArgs = [ "-f" "-L" "nixos" ];
              subvolumes = commonSubvolumes;
            };
          };
        };
      })

      # =========================================================================
      # DUAL BOOT PLAIN (preserve existing EFI, no encryption)
      # =========================================================================
      (lib.mkIf (diskoCfg.layout == "dual-boot-plain") {
        disk.nixos = {
          type = "disk";
          device = diskoCfg.nixosPartition;
          content = {
            type = "btrfs";
            extraArgs = [ "-f" "-L" "nixos" ];
            subvolumes = commonSubvolumes;
          };
        };
      })
    ];
  } // {
    assertions = [{
      assertion = options ? disko;
      message = "hydrix.disko.enable needs the disko flake input (inputs.disko), which hydrix.lib.mkFlake passes on when the flake declares it.";
    } {
      # Break-glass and the installer's chain entries are GRUB entries
      assertion = !(config.boot.loader.systemd-boot.enable || lib.attrByPath ["boot" "loader" "limine" "enable"] false config);
      message = "A hydrix.disko install boots with GRUB (break-glass and the installer's boot entries are GRUB entries): turn the other boot loader off.";
    }];

    # For dual-boot, /boot is the reused EFI partition; declare it explicitly
    # since disko doesn't manage it (we avoid nodev to prevent automount conflicts).
    fileSystems."/boot" = lib.mkIf (lib.hasPrefix "dual-boot" diskoCfg.layout) {
      device = diskoCfg.efiPartition;
      fsType = "vfat";
      options = [ "defaults" "umask=0077" ];
    };

    # Boot loader config
    boot.loader = {
      grub = {
        enable = true;
        efiSupport = true;
        # useOSProber: detects Windows, Ubuntu, and other Linux installs on every
        # rebuild and adds them to the GRUB menu automatically. The installer's
        # static EFI scan only handles previous NixOS/Hydrix installs (via
        # grub-entries.nix/configfile); os-prober covers everything else.
        useOSProber = cfg.boot.osProber;
        # Chain-boot entries use insmod cryptodisk + cryptomount -u <UUID>
        # directly, so no global LUKS scan at GRUB startup is needed.
        # (enableCryptodisk = true would prompt for all LUKS devices before
        # the menu is shown, and is incorrect here since Hydrix kernel/initrd
        # are on the unencrypted EFI partition.)
        extraEntries = lib.mkIf (diskoCfg.grubExtraEntries != "") diskoCfg.grubExtraEntries;
        # Small EFI System Partitions (often ~1G) fill up with kernel/initrd
        # copies once enough generations x specialisations accumulate.
        configurationLimit = 10;
        # Each install gets its own EFI directory and UEFI boot entry so that
        # a second install cannot overwrite the first's EFI binary.  The ID is
        # set per-machine in machines/<serial>.nix via hydrix.disko.efiBootloaderId.
        mirroredBoots = [
          {
            devices = [ "nodev" ];
            path = "/boot";
            efiBootloaderId = diskoCfg.efiBootloaderId;
          }
        ];
      };
      efi = {
        canTouchEfiVariables = true;
        efiSysMountPoint = "/boot";
      };
      timeout = 10;
    };
  });
}
