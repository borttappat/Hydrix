# A microVM's store: hydrix.microvm.storeSource shared read-only at /nix/.ro-store, the host's
# /nix/store or a tier store. Imported by the profile, infra and both router bases; a profile
# VM with shareStore off boots from its own store disk instead.
#
# A tier store (storeSource other than /nix/store): microvm.nix only treats a share with source "/nix/store" as the store, so the overlay
# lower, its boot ordering and storeOnDisk are set here. A VM without a writable store layer
# (infra VMs) gets one with its upper on the tmpfs root: microvm.nix mounts a store share
# with any other source only through an overlay. init= and the closure registration
# (regInfo=, loaded into the guest's Nix database at boot) lose their string context and the
# runner gets no system symlink: the host builds the runner without realising the system.
# The tier supply VM builds system.build.tierSystem, which holds both, into the tier store.
#
# A VM on the host store (no tier) with hydrix.microvm.hostStoreView set shares a view of
# only its closure, /var/lib/hydrix/stores/views/<name>/nix/store, instead of the whole host
# store: the host copies it there before each start (hydrix-store-view@<name>,
# host/microvm/store-view.nix). Mounted like a tier store; its system stays in the host store,
# so the runner keeps init=, regInfo= and its system symlink as microvm.nix makes them.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.microvm;
  # Only profile VMs have shareStore; every other VM shares.
  shared = cfg.shareStore or true;
  tierStore = shared && cfg.storeSource != "/nix/store";
  hostView = shared && cfg.storeSource == "/nix/store" && cfg.hostStoreView != null;
  # Same derivation as microvm.nix's regInfo (store-disk.nix), built in the tier store.
  tierRegInfo = pkgs.closureInfo {rootPaths = [config.system.build.toplevel];};
in {
  config = lib.mkMerge [
    (lib.mkIf shared {
      microvm.shares = [
        {
          tag = "nix-store";
          source =
            if hostView
            then "/var/lib/hydrix/stores/views/${cfg.hostStoreView}/nix/store"
            else cfg.storeSource;
          mountPoint = "/nix/.ro-store";
          proto = "virtiofs";
          # Host-enforced (virtiofsd --readonly): guest root could remount its own ro mount rw.
          readOnly = true;
          cache = cfg.storeCache or "auto";
        }
      ];
    })

    (lib.mkIf (tierStore || hostView) {
      microvm.storeOnDisk = lib.mkForce false;
      microvm.writableStoreOverlay = lib.mkDefault "/nix/.rw-store";
      # microvm.nix enables nix-daemon with a writable store layer; a VM without Nix has none.
      systemd.services.nix-daemon.enable = lib.mkIf (!config.nix.enable) false;
      systemd.sockets.nix-daemon.enable = lib.mkIf (!config.nix.enable) false;
      fileSystems = {
        "/nix/.ro-store".neededForBoot = true;
        "/nix/store".overlay.lowerdir = lib.mkForce ["/nix/.ro-store"];
      };
    })

    (lib.mkIf tierStore {
      microvm.systemSymlink = false;
      microvm.kernelParams = lib.mkForce (config.boot.kernelParams
        ++ ["init=${builtins.unsafeDiscardStringContext config.system.build.toplevel}/init"]
        ++ lib.optional (config.microvm.registerClosure && config.nix.enable)
        "regInfo=${builtins.unsafeDiscardStringContext tierRegInfo}/registration");
      system.build.tierSystem = pkgs.linkFarm "hydrix-tier-system" [
        {
          name = "system";
          path = config.system.build.toplevel;
        }
        {
          name = "registration";
          path = tierRegInfo;
        }
      ];
      # What the host builds for a tier VM, before the tier build: the runner, and the kernel
      # outputs the tier system links (the runner holds only bzImage). The kernel is compiled
      # on the host, and shard exports it to the host cache for the tier supply VM.
      system.build.tierHost = pkgs.linkFarm "hydrix-tier-host" [
        {
          name = "runner";
          path = config.microvm.declaredRunner;
        }
        {
          name = "kernel";
          path = config.boot.kernelPackages.kernel;
        }
        {
          name = "kernel-modules";
          path = config.boot.kernelPackages.kernel.modules;
        }
      ];
    })
  ];
}
