# Host clock: a floor at boot, the router's synchronized time while it runs
#
# Early in boot systemd moves a clock that reads older than the last known time
# forward to the mtime of /var/lib/systemd/timesync/clock (what timesyncd saved last).
# A hardware clock (RTC) driver that loads later, acpi-tad on some laptops, then
# registers as rtc0 and the kernel sets the system time from it once more: after a
# dead CMOS battery, back to the firmware's default date, years off. Offline (lockdown)
# nothing corrects that, and timesyncd then saves the wrong time, so the next boot's
# floor is wrong too. It hides the whole fish history, among other things: fish loads
# only entries older than the shell's start (hydrix-config
# investigations/fish-history-clock).
#
# hydrix-clock floor runs whenever an RTC device appears and once at boot: when the
# clock reads older than the newest of timesyncd's saved time, the last time taken from
# the router (/var/lib/hydrix-clock/last-good) and the nixpkgs commit this system was
# built from, it moves the clock forward to it. It only ever moves the clock forward.
#
# hydrix-clock sync runs every few minutes: it asks the router (router-stats-server,
# vsock 14506, TIME), which is always online, for its time. The router starts with the
# host's clock, so only a reply it marks synchronized (timesyncd has set it) counts,
# and the reply is untrusted VM output besides: it is refused before the floor, more
# than three years ahead of it, or more than five minutes back. An accepted time is set
# when it differs by more than two seconds, written to the RTC so the next boot starts
# close, and saved as the last known good time. When the host's own NTP is synchronized
# (online modes) it saves its own time instead and leaves the clock alone.
{
  config,
  lib,
  pkgs,
  inputs ? {},
  ...
}: let
  cfg = config.hydrix.clock;
  routerCid = (config.hydrix.networking.vmRegistry.router or {}).cid or 200;

  hydrixClock = pkgs.writeShellApplication {
    name = "hydrix-clock";
    runtimeInputs = [pkgs.coreutils pkgs.util-linux pkgs.socat pkgs.jq pkgs.systemd];
    text = ''
      state=/var/lib/hydrix-clock/last-good
      saved=/var/lib/systemd/timesync/clock
      built=${toString (inputs.nixpkgs.lastModified or 0)}  # the nixpkgs commit's time
      maxForward=$((3 * 365 * 86400))
      maxBack=300
      tolerance=2

      iso() { date -u -d "@$1" +%FT%TZ; }

      # The newest time the clock is known to have passed.
      floor_time() {
        local f=$built t
        if [ -e "$saved" ]; then
          t=$(stat -c %Y "$saved")
          [ "$t" -gt "$f" ] && f=$t
        fi
        if [ -r "$state" ]; then
          t=$(head -c 20 "$state")
          [[ "$t" =~ ^[0-9]+$ ]] && [ "$t" -gt "$f" ] && f=$t
        fi
        echo "$f"
      }

      set_clock() {
        local now
        now=$(date +%s)
        date -s "@$1" > /dev/null || { echo "Setting the clock failed"; return 1; }
        echo "Clock read $(iso "$now"), set to $(iso "$1"): $2"
        hwclock --systohc --utc || echo "Writing the RTC failed"
      }

      save_good() {
        mkdir -p "$(dirname "$state")"
        echo "$1" > "$state.tmp" && mv "$state.tmp" "$state"
      }

      do_floor() {
        local now f
        now=$(date +%s)
        f=$(floor_time)
        [ "$now" -ge "$f" ] || set_clock "$f" "the last known time"
      }

      do_sync() {
        do_floor
        if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then
          save_good "$(date +%s)"
          return 0
        fi
        local reply epoch now f
        reply=$(echo TIME | timeout 10 socat -T5 - VSOCK-CONNECT:${toString routerCid}:14506 2> /dev/null | head -c 256) || true
        # No router, or it has not synchronized yet: the next run tries again.
        epoch=$(jq -er 'select(.synced == true) | .epoch | select(type == "number" and . == floor and . > 0)' <<< "$reply" 2> /dev/null) || return 0
        now=$(date +%s)
        f=$(floor_time)
        if [ "$epoch" -lt "$f" ]; then
          echo "Router time $(iso "$epoch") is before the last known time $(iso "$f"), ignored"
          return 0
        fi
        if [ "$epoch" -gt "$(( (now > f ? now : f) + maxForward ))" ]; then
          echo "Router time $(iso "$epoch") is more than three years ahead, ignored (set it by hand: date -s)"
          return 0
        fi
        if [ "$epoch" -lt "$((now - maxBack))" ]; then
          echo "Router time $(iso "$epoch") would move the clock back from $(iso "$now"), ignored"
          return 0
        fi
        if [ "$((epoch > now ? epoch - now : now - epoch))" -gt "$tolerance" ]; then
          set_clock "$epoch" "the router's synchronized time"
        fi
        save_good "$epoch"
      }

      case "''${1:-}" in
        floor) do_floor ;;
        sync) do_sync ;;
        status)
          echo "clock      $(iso "$(date +%s)")"
          echo "floor      $(iso "$(floor_time)")"
          echo "router     $(echo TIME | timeout 10 socat -T5 - VSOCK-CONNECT:${toString routerCid}:14506 2> /dev/null | head -c 256 || echo unreachable)"
          ;;
        -h | --help | help) echo "usage: hydrix-clock floor | sync | status" ;;
        *)
          echo "usage: hydrix-clock floor | sync | status" >&2
          exit 1
          ;;
      esac
    '';
  };

  hardening = {
    CapabilityBoundingSet = ["CAP_SYS_TIME"];
    NoNewPrivileges = true;
    ProtectHome = true;
    RestrictAddressFamilies = ["AF_UNIX" "AF_VSOCK"];
  };
in {
  options.hydrix.clock = {
    floor.enable = lib.mkOption {
      type = lib.types.bool;
      default = config.hydrix.vmType == "host";
      description = ''
        Keep the host clock from going back past the last known time when an RTC driver
        that loads late resets it, as after a dead CMOS battery: the newest of timesyncd's
        saved time, the last router time (fromRouter) and the nixpkgs commit this system
        was built from. Moves the clock forward only, and writes the RTC when it does.
      '';
    };

    fromRouter.enable = lib.mkOption {
      type = lib.types.bool;
      default = config.hydrix.vmType == "host" && config.hydrix.router.type == "microvm";
      description = ''
        Set the host clock from the router VM's NTP-synchronized time every few minutes
        (router-stats-server TIME, vsock 14506), so it is right in lockdown mode too.
        Only a reply the router marks synchronized counts; one before the last known
        time, more than three years ahead or more than five minutes back is refused.
        Writes the RTC and saves the time as the last known good one.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf (cfg.floor.enable || cfg.fromRouter.enable) {
      environment.systemPackages = [hydrixClock];
    })

    (lib.mkIf cfg.floor.enable {
      systemd.services.hydrix-clock-floor = {
        description = "Move the clock forward to the last known time";
        wantedBy = ["sysinit.target"];
        after = ["systemd-modules-load.service" "local-fs.target"];
        before = ["shutdown.target"];
        conflicts = ["shutdown.target"];
        unitConfig = {
          DefaultDependencies = false;
          RequiresMountsFor = "/var/lib";
        };
        serviceConfig =
          hardening
          // {
            Type = "oneshot";
            ExecStart = "${hydrixClock}/bin/hydrix-clock floor";
          };
      };

      # The kernel sets the time from an RTC as it registers (rtc0): check right after.
      services.udev.extraRules = ''
        ACTION=="add", SUBSYSTEM=="rtc", TAG+="systemd", ENV{SYSTEMD_WANTS}+="hydrix-clock-floor.service"
      '';
    })

    (lib.mkIf cfg.fromRouter.enable {
      systemd.services.hydrix-clock-sync = {
        description = "Set the clock from the router's synchronized time";
        after = ["hydrix-clock-floor.service"];
        serviceConfig =
          hardening
          // {
            Type = "oneshot";
            ExecStart = "${hydrixClock}/bin/hydrix-clock sync";
            StateDirectory = "hydrix-clock";
          };
      };

      # The router needs a minute or so after it starts to synchronize.
      systemd.timers.hydrix-clock-sync = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnBootSec = "45s";
          OnUnitActiveSec = "5min";
        };
      };
    })
  ];
}
