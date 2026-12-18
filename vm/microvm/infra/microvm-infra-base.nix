# microvm-infra-base - shared base for user-declared infrastructure VMs
#
# Provides headless defaults (console socket, virtiofs store, DHCP networking,
# no nix-daemon). User infra VMs import this and add their own services.
#
# Used by hydrix.lib.mkInfraVm - not intended for direct import.
{
  config,
  lib,
  ...
}: let
  vmName = config.networking.hostName;
in {
  imports = [
    # Live NixOS switch via vsock:14504 (shard switch)
    ./vm-switch.nix
    # Serial console follows the attached terminal's size
    ../../common/serial-console.nix
    # Whole-USB-device passthrough target (opt-in, meta.nix usbPassthrough)
    ../usb-passthrough.nix
    # Password database service (opt-in, the vault VM sets hydrix.vault.agent.enable)
    ./vault-agent.nix
    # Git VM: push/pull hydrix.repos entries for the host (opt-in, infra/gitsync)
    ./gitsync-agent.nix
    # Files relay VM: encrypted inter-VM transfer relay (opt-in, infra/files)
    ./files-relay.nix
    # Hostsync inbox VM: host-side file inbox (opt-in, infra/hostsync)
    ./hostsync-agent.nix
    # USB sandbox VM: ephemeral USB storage isolation (opt-in, infra/usb-sandbox)
    ./usb-sandbox.nix
    # Per-VM files transfer agent (opt-in on infra VMs via meta.filesAgent or agent modules)
    ../../dev/files-agent.nix
    # The store share (a tier store with storeTier in meta.nix)
    ../store.nix
  ];

  config = {
    system.stateVersion = "25.05";
    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    microvm = {
      hypervisor = "qemu";
      # Verified working (gitsync) after fixing the qemu.serialConsole
      # collision below.
      qemu.machine = "microvm";
      vcpu = lib.mkOptionDefault 1;
      mem = lib.mkOptionDefault 1024;

      # Attach the virtio-balloon device (profile VMs already get this via
      # microvm-profile-base.nix; infra VMs never did, so QMP balloon requests
      # against them silently no-op with no device to target).
      balloon = lib.mkDefault true;
      deflateOnOOM = lib.mkDefault true;

      graphics.enable = false;

      # microvm.nix's own qemu.serialConsole (default true) unconditionally
      # adds its own "-serial chardev:stdio" on top of the console.sock one
      # below - two legacy serial ports total. "pc"/"q35" can host both, so
      # this went unnoticed, but "microvm" only supports one legacy serial
      # UART by design, and whichever port ttyS0 actually lands on stopped
      # being guaranteed to be the console.sock-backed one. Only ever needed
      # the one console.sock port to begin with.
      qemu.serialConsole = false;
      qemu.extraArgs = [
        "-vga"
        "none"
        "-display"
        "none"
        "-chardev"
        "socket,id=console,path=/var/lib/microvms/${vmName}/console.sock,server=on,wait=off"
        "-serial"
        "chardev:console"
      ];

      shares = [
        # Host secrets directory - always mounted; host pre-creates for all enabled VMs.
        # Empty when no secrets are provisioned (vms.<name>.secrets = [] in machine config).
        {
          tag = "vm-secrets";
          source = "/run/hydrix-secrets/${vmName}";
          mountPoint = "/mnt/vm-secrets";
          proto = "virtiofs";
          readOnly = true;
        }
        # VM config directory - used by vm-switch to receive .switch-reg nix DB dump.
        # Created by `shard build` at /var/lib/microvms/<name>/config on the host.
        {
          tag = "vm-config";
          source = "/var/lib/microvms/${vmName}/config";
          mountPoint = "/mnt/vm-config";
          proto = "9p";
          readOnly = true;
        }
      ];

      # No writableStoreOverlay is set - /nix/store stays read-only in these VMs (on a
      # store tier, store.nix adds one with its upper on the tmpfs root).
      # Ephemeral by default: any state a VM needs to survive restarts must come
      # from an explicit volume or virtiofs share declared in its own default.nix.
      volumes = [];
    };

    boot.initrd.availableKernelModules = [
      "virtio_balloon"
      "virtio_blk"
      "virtio_pci"
      "virtio_ring"
      "virtio_net"
      "virtio_scsi"
      "squashfs"
    ];
    # edd=off: no BIOS disk probe, the disks are virtio
    boot.kernelParams = ["8250.nr_uarts=1" "console=tty1" "console=ttyS0,115200n8" "edd=off"];

    networking = {
      useDHCP = true;
      enableIPv6 = false;
      networkmanager.enable = false;
      firewall.enable = false;
    };

    services.qemuGuest.enable = true;
    security.sudo.wheelNeedsPassword = false;
    nix.enable = false;
  };
}
