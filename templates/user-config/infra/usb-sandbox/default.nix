# USB Sandbox Infra VM
#
# Implementation lives in Hydrix (vm/microvm/infra/usb-sandbox.nix, hydrix.usbSandbox).
# Ephemeral VM for safely handling USB storage devices (`usb attach <busid> usb-sandbox`).
{...}: {
  hydrix.usbSandbox = {
    enable = true;
    meta = import ./meta.nix;
    # memory = 8192; # DEFAULT: 8192 MB (~4GB tmpfs headroom for ISO staging)
    # mountTypes = [ "vfat" "exfat" "ntfs" "ext2" "ext3" "ext4" "iso9660" "udf" ];
  };
}
