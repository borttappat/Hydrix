# hydrix.microvm.* option declarations — split out from microvm-profile-base.nix
# so libvirt/disk-image builds (hydrix.lib.mkVM) can import just the option
# schema, letting profiles/<name>/default.nix set hydrix.microvm.* (including
# via lib.mkDefault/lib.mkForce) without pulling in the full microVM
# implementation (vsock, virtiofs, TAP networking, etc.) that doesn't apply
# to a plain disk image.
{
  config,
  lib,
  ...
}: {
  options.hydrix.microvm = {
    audio.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable audio: PipeWire/WirePlumber/rtkit in the guest plus PulseAudio-over-vsock forwarding to host PipeWire in waypipe mode. Off unless the VM opts in with `audio = true` in its meta.nix, which also allows its CID through the host's audio bridge (vsock:14505).";
    };

    notifyForward.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Forward VM desktop notifications (org.freedesktop.Notifications) to the host over vsock instead of rendering them locally. The VM has no notification daemon otherwise, so notify-send and app notifications silently fail unless this is on. The host only accepts notifications from VMs whose meta.nix sets notifyForward = true, so set this from that same value.";
    };

    terminalDaemon.enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Keep one alacritty running in the VM (alacritty --daemon) while waypipe is connected, so a new terminal (hypr-ws-app/Mod+Return, shard -a <vm> alacritty) opens as a window of that process at once instead of starting alacritty. Terminals share the process: if it exits, they all close. Launches it cannot serve fall back to a normal start.";
    };

    storeCache = lib.mkOption {
      type = lib.types.enum ["auto" "always"];
      default = "auto";
      description = ''
        virtiofs cache mode for the VM's read-only view of the host /nix/store. "auto" makes
        the guest revalidate file attributes with the host, a round trip on many lookups, which
        slows every program start. "always" lets the guest keep them: store paths never change,
        but a path the guest looked up before the host built it can stay invisible to it for a
        while, so test live switches (shard -r) with it before relying on it.
      '';
    };

    vcpu = lib.mkOption {
      type = lib.types.int;
      default = 2;
      description = "Number of virtual CPUs";
    };

    mem = lib.mkOption {
      type = lib.types.int;
      default = 2304; # Avoid QEMU hang at exactly 2GB (microvm-nix#171)
      description = "Guest memory in MB. With memoryReclaim (default) the VM keeps all of it and returns what it does not use; with hydrix.vmElastic.shrinkMemory it is the ceiling the balloon works below. Read by the host to auto-populate hydrix.vmElastic.vms.<name>.memCeilingMb.";
    };

    # ===== Returning idle memory from inside the guest =====
    memoryReclaim = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Let the guest drop cold page cache by itself, so the free pages go back
          to the host through free page reporting. The VM keeps its whole `mem`
          (no balloon wait when it needs memory) and costs the host only what it
          uses. Pairs with hydrix.vmElastic.shrinkMemory = false on the host.
        '';
      };
      intervalSec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 30;
        description = "Seconds between reclaim passes.";
      };
      percent = lib.mkOption {
        type = lib.types.ints.between 1 100;
        default = 50;
        description = "Share of the inactive (cold) file cache reclaimed per pass. Cache in use stays on the active list and is kept.";
      };
      compactMinMb = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = 256;
        description = ''
          Compact guest memory when more than this many MB sit free in blocks
          smaller than reportingOrder: freed memory comes back fragmented, and
          free page reporting skips those pieces, so the host keeps them. null:
          never compact.
        '';
      };
      compactIntervalSec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 300;
        description = "Least time between two compactions (each moves pages, which costs CPU).";
      };
      compactRetrySec = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = "Time before the next compaction when one left more than compactMinMb in small blocks, as a busy guest's churn can.";
      };
      reportingOrder = lib.mkOption {
        type = lib.types.nullOr (lib.types.ints.between 0 10);
        default = 5;
        description = ''
          Smallest free block the guest reports to the host, as a page order
          (5: 128KB). The kernel default (9, 2MB) leaves scattered free memory with
          the host, more so with page_alloc.shuffle. null keeps the default.
        '';
      };
    };

    # ===== Elastic CPU/RAM floors =====
    # memCeilingMb/cpuCeilingPct always derive from mem/vcpu above - only the
    # floors need declaring. Read by the host (flake.nix) to auto-populate
    # hydrix.vmElastic.vms.<name> per machine; a machine config can still
    # override any specific field with a plain assignment there.
    memLowFloorMb = lib.mkOption {
      type = lib.types.int;
      default = 2048;
      description = "Elastic daemon, with hydrix.vmElastic.shrinkMemory only: memory resting point when usage is low but a window is open.";
    };

    memFloorMb = lib.mkOption {
      type = lib.types.int;
      default = 1536;
      description = "Elastic daemon, with hydrix.vmElastic.shrinkMemory only: memory floor when no windows are open at all.";
    };

    cpuLowFloorPct = lib.mkOption {
      type = lib.types.int;
      default = 60;
      description = "Elastic daemon: CPU floor (percent of one core) while a window is open but idle, or while the balloon is still shrinking.";
    };

    cpuFloorPct = lib.mkOption {
      type = lib.types.int;
      default = 20;
      description = "Elastic daemon: true CPU floor (percent of one core) with no windows open and memory settled.";
    };

    vsockCid = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Unique vsock CID for this VM (must be unique per VM, >2)";
    };

    bridge = lib.mkOption {
      type = lib.types.str;
      default = "br-browse";
      description = "Network bridge to attach TAP interface to";
    };

    configPath = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/microvms/${config.hydrix.vm.storeName}/config";
      description = "Host path for VM config (read-only 9p mount)";
    };

    tapId = lib.mkOption {
      type = lib.types.str;
      default = "mv-${lib.substring 0 10 config.hydrix.vm.storeName}";
      description = "TAP interface ID (max 15 chars on Linux)";
    };

    shareStore = lib.mkOption {
      type = lib.types.bool;
      default = true; # Share host /nix/store for instant startup (no squashfs build)
      description = "Share host /nix/store via virtiofs (faster rebuilds, instant startup)";
    };

    hostRepos = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          path = lib.mkOption {
            type = lib.types.str;
            description = "Absolute path of the working tree, the same on host and guest.";
          };
          readOnly = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Share it read-only (an \"ro\" repo); otherwise writable.";
          };
        };
      });
      default = {};
      example = {hydrix-config.path = "/home/user/hydrix-config";};
      description = ''
        Host working trees to mount, keyed by repo name. Served from the host-side view
        built for hydrix.microvmHost.vms.<vm>.repos, which enforces each repo's mode on
        the host. Set from that same value in flake.nix.
      '';
    };

    persistence = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable persistent home directory via qcow2 volume";
      };

      homeSize = lib.mkOption {
        type = lib.types.int;
        default = 10240;
        description = "Home volume size in MB";
      };

      volumePath = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/microvms/${config.hydrix.vm.storeName}/home.qcow2";
        description = "Path to the qcow2 volume for home persistence";
      };

      extraVolumes = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Volume name (used in path)";
            };
            size = lib.mkOption {
              type = lib.types.int;
              description = "Volume size in MB";
            };
            mountPoint = lib.mkOption {
              type = lib.types.str;
              description = "Mount point inside VM";
            };
          };
        });
        default = [];
        description = "Additional persistent volumes";
      };

      storeOverlaySize = lib.mkOption {
        type = lib.types.int;
        default = 20480;
        description = "Size in MB for persistent store overlay (for in-VM rebuilds). Thin-provisioned.";
      };

      storeCache = lib.mkOption {
        type = lib.types.enum ["persistent" "ephemeral"];
        default =
          if config.hydrix.microvm.persistence.enable
          then "persistent"
          else "ephemeral";
        defaultText = lib.literalExpression ''if persistence.enable then "persistent" else "ephemeral"'';
        description = ''
          What the VM's writable store layer (nix-overlay.qcow2) keeps between boots
          (vm/microvm/store-cache.nix).

          "persistent": a cache. Nix's database lives on the same volume, so whatever the
          VM fetched or built (nix run, nix shell, nix develop, nix profile) stays valid
          until `shard -p` deletes the volume. At each boot the shared store wins: an entry
          in the writable layer for a path the shared store has is removed, so nothing
          shadows the system across boots.

          "ephemeral": the writable layer is emptied at each boot, before it is mounted.
        '';
      };
    };

    # Encryption options for persistent volumes
    encryption = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable LUKS encryption for persistent volumes.
          When enabled, volumes are encrypted with a password prompted at start.
          Use 'shard encrypt-setup <name>' (or 'shard -b <name>' on first build)
          to set up the encrypted volume.
        '';
      };

      mandatory = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Require encryption for this VM type.
          If true, the VM will refuse to start without encrypted volumes.
          Recommended for pentest VMs to protect sensitive data.
        '';
      };
    };

    # Static IP for this VM on its primary bridge (null = DHCP)
    # Used by the files VM to know where to reach each VM for file transfers.
    staticIp = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Static IP for this VM on its primary bridge. Null = DHCP.";
    };

    xwayland.enable = lib.mkEnableOption ''
      X11 compatibility via xwayland-satellite (--xwls in waypipe-vsock) for
      X11-only apps such as Java AWT/Swing (Burp Suite, Ghidra) inside this VM'';
  };
}
