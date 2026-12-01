# Host memory wipe
#
# Two layers against reading RAM after power-off (cold boot):
#   - init_on_free=1 zeroes every page the kernel frees, all the time: memory of stopped
#     services and VMs is gone as soon as it is released.
#   - ram-wipe, at the end of shutdown and reboot, drops the page cache, turns zram off
#     (both freed, so zeroed), then fills free memory with zeroes through a size-capped
#     tmpfs.
#
# Not covered: kernel memory, ram-wipe's own pages, and the root dm-crypt key, which stays
# loaded until power is cut.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.memoryWipe;

  ramWipe = pkgs.writeShellApplication {
    name = "ram-wipe";
    runtimeInputs = with pkgs; [coreutils gawk util-linux];
    text = ''
      sync
      echo 3 > /proc/sys/vm/drop_caches || true
      # zram before the fill: under pressure it would compress the zero pages to nothing
      # and hand the same frames back, so most free memory would never be written.
      swapoff -a || true

      avail_kb=$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)
      margin_kb=${toString (cfg.marginMiB * 1024)}
      if [ "$avail_kb" -le "$margin_kb" ]; then
        echo "ram-wipe: ''${avail_kb} kB available, below the ''${margin_kb} kB margin, skipped" >&2
        exit 0
      fi

      mkdir -p /run/ram-wipe
      mount -t tmpfs -o "size=$((avail_kb - margin_kb))k,mode=0700" ram-wipe /run/ram-wipe
      # Ends with "no space left": the file is meant to fill the tmpfs.
      dd if=/dev/zero of=/run/ram-wipe/zero bs=1M status=none || true
      rm -f /run/ram-wipe/zero
      umount /run/ram-wipe
      echo "ram-wipe: overwrote $(((avail_kb - margin_kb) / 1024)) MiB of free memory"
    '';
  };
in {
  options.hydrix.memoryWipe = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.hydrix.vmType == "host";
      description = ''
        Zero memory as the kernel frees it (init_on_free=1) and overwrite free memory at
        the end of shutdown and reboot. The wipe makes power-off slower, roughly in
        proportion to free RAM.
      '';
    };

    marginMiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 512;
      description = "Memory the shutdown wipe leaves alone so the shutdown itself keeps running.";
    };
  };

  config = lib.mkIf cfg.enable {
    boot.kernelParams = ["init_on_free=1"];

    systemd.services.ram-wipe = {
      description = "Overwrite free memory before power-off";
      wantedBy = ["final.target"];
      after = ["umount.target" "final.target"];
      before = [
        "systemd-poweroff.service"
        "systemd-reboot.service"
        "systemd-halt.service"
        "systemd-kexec.service"
      ];
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = lib.getExe ramWipe;
        TimeoutStartSec = "120s";
      };
    };
  };
}
