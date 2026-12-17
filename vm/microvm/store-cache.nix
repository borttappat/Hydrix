# The VM's writable store layer (nix-overlay.qcow2 at /nix/.rw-store) as a cache, or wiped at
# each boot (hydrix.microvm.persistence.storeCache).
#
# /nix/store in a profile VM is an overlay: the read-only shared store (/nix/.ro-store, the
# host store or the VM's tier view) under the writable layer. Nix's database
# (/nix/var/nix) is on the tmpfs root by default and refilled at each boot from the system's
# registration only (regInfo, `nix-store --load-db` in boot.postBootCommands), so whatever
# the VM fetched or built is unregistered after a reboot: the files stay on the volume and
# Nix fetches or builds them again.
#
# "persistent" moves /nix/var/nix onto the volume, so the database and the files it records
# live and die together (until `shard -p` deletes the volume). Each boot, before the overlay
# is mounted, entries in the writable layer for paths the shared store has are removed: the
# shared copy is authoritative. That clears the whiteouts a garbage collection writes for
# shared paths (which would hide them once a later view brings them back) and anything that
# changed files of a shared path. The initrd comes from the host, so guest root cannot skip
# this. After boot, `nix-store --verify` drops database entries whose path vanished.
#
# "ephemeral" empties the writable layer at each boot instead.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.microvm;
  persistent = cfg.persistence.storeCache == "persistent";
  rw = "/sysroot${config.microvm.writableStoreOverlay}";
  ro = "/sysroot/nix/.ro-store";
in {
  config = lib.mkIf (cfg.shareStore && config.microvm.writableStoreOverlay != null) (lib.mkMerge [
    {
      boot.initrd.systemd.services.hydrix-store-overlay-prep = {
        description = "Prepare the writable store layer (${cfg.persistence.storeCache})";
        requiredBy = ["sysroot-nix-store.mount"];
        # rw-sysroot-nix-store creates the overlay's upper and work directories (NixOS
        # overlayfs.nix), so this runs first.
        before = ["sysroot-nix-store.mount" "rw-sysroot-nix-store.service"];
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = "${rw} ${ro}";
        };
        # The initrd can start this again after the overlay is up (the mount's Requires= pulls
        # it in when the units are reloaded): RemainAfterExit keeps it done, and the guard
        # below never touches the writable layer under a mounted overlay.
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          # Its summary line shows with the boot messages on the console.
          StandardOutput = "journal+console";
        };
        script =
          ''
            while read -r _ mnt _; do
              if [ "$mnt" = /sysroot/nix/store ]; then
                echo "Store overlay already mounted: writable layer left as it is"
                exit 0
              fi
            done < /proc/self/mounts
          ''
          + (
            if persistent
            then ''
              mkdir -p -m 0755 ${rw}/var/nix /sysroot/nix/var/nix
              if [ -d ${rw}/store ]; then
                # One listing of the shared store (a single readdir over virtiofs) instead of
                # a lookup per cached path.
                shopt -s nullglob dotglob
                declare -A shared=()
                for e in ${ro}/*; do shared[''${e##*/}]=1; done
                kept=0 dropped=0
                for e in ${rw}/store/*; do
                  if [ -n "''${shared[''${e##*/}]-}" ] || [ -c "$e" ]; then
                    rm -rf -- "$e"
                    dropped=$((dropped + 1))
                  else
                    kept=$((kept + 1))
                  fi
                done
                echo "Writable store layer: $kept cached paths kept, $dropped dropped (shared or whiteout), ''${SECONDS}s"
              fi
              mount --bind ${rw}/var/nix /sysroot/nix/var/nix
            ''
            else ''
              rm -rf -- ${rw}/store ${rw}/work ${rw}/var
              mkdir -p -m 0755 ${rw}/store ${rw}/work
            ''
          );
      };
    }

    (lib.mkIf persistent {
      # Mounted in the initrd above; declared here so systemd orders it after its source at
      # shutdown (a bind mount depends on the mount holding its source).
      fileSystems."/nix/var/nix" = {
        device = "${config.microvm.writableStoreOverlay}/var/nix";
        fsType = "none";
        options = ["bind"];
      };

      systemd.services.hydrix-store-cache-verify = {
        description = "Drop store database entries whose path vanished";
        wantedBy = ["nix-daemon.socket"];
        before = ["nix-daemon.socket" "nix-daemon.service" "shutdown.target"];
        after = ["local-fs.target"];
        conflicts = ["shutdown.target"];
        unitConfig.DefaultDependencies = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        # A path the shared store dropped (an exact view sync) while a cached path still
        # needs it stays listed; nix-store reports it here.
        script = ''
          ${config.nix.package}/bin/nix-store --verify || true
        '';
      };

      # Nix collects at min-free only while building or substituting, so evaluations (a
      # source copy per changed flake, a .drv per derivation) can fill the volume unseen.
      # A full volume leaves the database unopenable and Nix unusable. This checks the free
      # space every 15 minutes and collects only below min-free, up to max-free: no regular
      # collection walks the shared store.
      systemd.services.hydrix-store-cache-gc = lib.mkIf config.nix.enable {
        description = "Collect the store cache when its volume runs low";
        after = ["hydrix-store-cache-verify.service"];
        serviceConfig.Type = "oneshot";
        path = [config.nix.package];
        script = let
          minFree = toString config.nix.settings.min-free;
          maxFree = toString config.nix.settings.max-free;
        in ''
          free=$(df --output=avail -B1 ${config.microvm.writableStoreOverlay} | tail -n 1)
          if [ "$free" -lt ${minFree} ]; then
            echo "Store cache: $((free / 1048576)) MiB free, below min-free; collecting"
            nix-store --gc --max-freed $((${maxFree} - free))
          fi
        '';
      };
      systemd.timers.hydrix-store-cache-gc = lib.mkIf config.nix.enable {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "5min";
          OnUnitActiveSec = "15min";
        };
      };
    })
  ]);
}
