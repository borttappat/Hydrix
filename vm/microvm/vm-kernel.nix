# Trimmed guest kernel for VMs (hydrix.vmKernel).
#
# VMs only see virtio devices, so the guest kernel can strip unused physical
# hardware drivers and optionally enforce signed-modules-only + kernel lockdown.
# Compiles locally (off by default); configure per tier in modules/tier-kernels.nix
# so all VMs in a tier share one kernel derivation.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.vmKernel;
  no = lib.mkForce lib.kernel.no;
  yes = lib.mkForce lib.kernel.yes;
in {
  options.hydrix.vmKernel = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Build a trimmed guest kernel (linuxPackages_latest) with bluetooth, wifi and unused peripheral drivers stripped. Compiled locally; set per tier in modules/tier-kernels.nix, not per VM.";
    };

    bluetooth = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep bluetooth support (this VM owns real bluetooth hardware).";
    };

    wireless = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep wireless LAN support (this VM owns a real wifi radio, e.g. via VFIO or USB passthrough).";
    };

    usbPeripherals = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep USB storage/HID drivers (this VM handles real USB devices, e.g. usb-sandbox).";
    };

    sound = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep the sound subsystem (this VM forwards audio, e.g. over pulse-vsock).";
    };

    hardened = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Signed modules only (MODULE_SIG_FORCE) and kernel lockdown in integrity mode.";
    };

    graphics = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep vendor GPU (DRM) drivers. Headless VMs render with llvmpipe, so real GPU drivers are dead weight.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.initrd.includeDefaultModules = false;
    security.lsm = lib.mkIf cfg.hardened (lib.mkBefore ["lockdown"]);

    boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor (pkgs.linuxPackages_latest.kernel.override {
      ignoreConfigErrors = true;
      structuredExtraConfig =
        {
          MEDIA_SUPPORT = no;
          INPUT_JOYSTICK = no;
          INPUT_TABLET = no;
          INPUT_TOUCHSCREEN = no;

          SOUND =
            if cfg.sound
            then yes
            else no;
          SND =
            if cfg.sound
            then yes
            else no;

          FUSION = no;
          HYPERV = no;
          INFINIBAND = no;
          CRYPTO_DEV_CCP = no;
          STAGING = no;
          STAGING_MEDIA = no;
          "8139TOO_8129" = no;
        }
        // lib.optionalAttrs cfg.hardened {
          MODULE_SIG = yes;
          MODULE_SIG_FORCE = yes;
          MODULE_SIG_ALL = yes;
          MODULE_SIG_SHA512 = yes;
          SECURITY_LOCKDOWN_LSM = yes;
          SECURITY_LOCKDOWN_LSM_EARLY = yes;
          LOCK_DOWN_KERNEL_FORCE_INTEGRITY = yes;
        }
        // lib.optionalAttrs (!cfg.bluetooth) {
          BT = no;
          BT_BREDR = no;
          BT_HCIBTUSB = no;
          BT_HCIUART = no;
          BT_HCIVHCI = no;
          BT_RFCOMM = no;
          BT_BNEP = no;
          BT_HIDP = no;
        }
        // lib.optionalAttrs (!cfg.wireless) {
          CFG80211 = no;
          MAC80211 = no;
          WLAN = no;
          RFKILL = no;
        }
        // lib.optionalAttrs (!cfg.usbPeripherals) {
          USB_HID = no;
          USB_STORAGE = no;
          USB_PRINTER = no;
        }
        // lib.optionalAttrs (!cfg.graphics) {
          DRM_AMDGPU = no;
          DRM_RADEON = no;
          DRM_NOUVEAU = no;
          DRM_I915 = no;
          DRM_VMWGFX = no;
          DRM_QXL = no;

          FB_3DFX_ACCEL = no;
          FB_ATY_CT = no;
          FB_ATY_GX = no;
          FB_NVIDIA_I2C = no;
          FB_RIVA_I2C = no;
          FB_SAVAGE_ACCEL = no;
          FB_SAVAGE_I2C = no;
          FB_SIS_300 = no;
          FB_SIS_315 = no;
        };
    }));
  };
}
