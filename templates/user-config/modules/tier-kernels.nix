# Optional, for advanced users: one custom guest kernel per tier, never one per VM.
# Off by default: every VM runs the stock nixpkgs kernel, which comes ready-built
# from cache.nixos.org. A custom kernel compiles locally (about an hour per kernel
# update, not in any binary cache); only worth it with a cache shared between
# machines. With enable = true, flake.nix enables `profile` below on every profile
# VM (on a store tier or not) and every task slot.
#
# Every VM of a tier gets the exact same settings (mkForce), so they evaluate to
# one shared kernel derivation: the host compiles it once per kernel update and
# every VM reuses it. A tier builder never builds a kernel. Keep any hardware
# class (`wireless`, `usbPeripherals`, ...) needed by any VM in the tier.
{
  enable = false;

  profile = {lib, ...}: {
    hydrix.vmKernel = lib.mkForce {
      enable = true;
      hardened = true;
      # Keep USB/wireless drivers if any VM in the tier passes through a USB WiFi adapter.
      wireless = true;
      usbPeripherals = true;
      bluetooth = false;
      sound = false;
      graphics = false;
    };
  };
}
