# Elastic CPU/RAM policy for microVMs: fluid resource scaling instead of a
# fixed hard allocation. Proven on lurking + comms in hydrix-config before
# promotion here - see hydrix-config's per-machine config for real-world
# per-VM values (memFloorMb/memLowFloorMb/cpuFloorPct/cpuLowFloorPct all
# need empirical tuning per profile, there's no universal default).
#
# Mechanism:
# - RAM: microvm.nix's per-VM current/bin/microvm-balloon <target-mb> script
#   (QMP "balloon", requires microvm.balloon = true, already on for all
#   profile VMs).
# - CPU: `systemctl set-property --runtime <unit> CPUQuota=<pct>%` on the
#   VM's own systemd unit. No vCPU hotplug exists under the "microvm" qemu
#   machine type (no ACPI), and a cgroup quota is fluid rather than a hard
#   allocation anyway - the guest never sees its vCPU count change.
# - Idle-absolute: zero Hyprland clients matching this VM's waypipe title
#   prefix -> immediate floor, no debounce.
# - Otherwise: guest CPU/RAM usage (from vm-metrics, vsock 14501) below
#   lowPct for lowDebounceTicks consecutive polls -> gradual step down
#   toward the low floor. Above highPct -> immediate step up to ceiling.
#   Between the two: hold.
#
# Deliberately separate from hydrix.microvmHost.balloonTrim: that's a coarse
# periodic timer (fixed percentage of declared ceiling, no window-awareness,
# no CPU management) meant as a lightweight safety net for VMs that don't
# opt into this. Both manipulate the same balloon, so don't enable both for
# the same VM - they'd fight each other.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.vmElastic;

  mkPollScript = name: vmCfg:
    pkgs.writeShellScript "vm-elastic-${name}" ''
      set -euo pipefail
      VM_DIR="/var/lib/microvms/${vmCfg.unitName}"
      UNIT="microvm@${vmCfg.unitName}.service"
      HOST_UID=$(id -u ${vmCfg.hostUsername})
      # hyprctl runs through setpriv, not runuser: runuser opens a PAM session
      # per call, two journal lines each, several times per tick per VM.
      HOST_GID=$(id -g ${vmCfg.hostUsername})
      # Keyed by unitName (matches the vm_name field the bar's poller already
      # writes to its cache) so the display side can find this without any
      # separate name-mapping. This is the only place cur_mem is visible
      # from outside this process - vm-metrics' own rammb can't be used for
      # display, see the comment above the ram= computation below. Writes
      # "cur_mem ceiling_mb" so the display side can subtract out however
      # much the balloon has taken away and isolate real usage, rather than
      # showing raw allocation (which is a capacity number, not a usage
      # number - not what "VRAM" should mean here).
      STATE_FILE="/run/vm-elastic-mem-${vmCfg.unitName}"
      CEILING_MB=${toString vmCfg.memCeilingMb}
      SHRINK_MEM=${
        if vmCfg.shrinkMemory
        then "1"
        else "0"
      }
      # Host pressure (hydrix.vmElastic.hostPressure): 1 while host MemAvailable
      # is under lowPct of RAM, back to 0 once it is over highPct again. Off:
      # a low line of 0%, which MemAvailable never goes under.
      pressure=0
      PRESSURE_LOW=${toString (
        if cfg.hostPressure.enable
        then cfg.hostPressure.lowPct
        else 0
      )}
      PRESSURE_HIGH=${toString cfg.hostPressure.highPct}

      mem_low_streak=0
      cpu_low_streak=0
      cur_mem=${toString vmCfg.memCeilingMb}
      cur_cpu=${toString vmCfg.cpuCeilingPct}
      confirmed_ready=0
      printf '%s %s\n' "$cur_mem" "$CEILING_MB" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"

      # virtio-balloon does bounded work per request and then stops even if
      # the guest hasn't reached the target yet - it needs to be re-prompted
      # to keep converging, it won't grind toward an old target on its own.
      # So this always re-issues the request (cheap, and self-correcting) and
      # tracks cur_mem from the guest's own reported actual, not from what we
      # asked for, so the ramp math below stays honest about real state.
      # Always re-issues, even once converged: this is also our only way to
      # detect drift. deflateOnOOM can autonomously give memory back outside
      # this loop entirely if the guest signals real pressure - if we stop
      # asking once we think we're converged, we'd never notice and the
      # guest would just creep upward uncorrected.
      #
      # Talks QMP directly instead of running microvm.nix's microvm-balloon:
      # that script prints the last BALLOON_CHANGE event it happens to catch,
      # and when the balloon is already at the target no event comes, so it
      # prints 0. cur_mem then froze at a stale value while the balloon sat
      # elsewhere, and the next step's target equalled the real size, so
      # nothing ever changed again (config VM stuck at "5192" with 4564 real).
      # query-balloon returns the real size every time. The socket path comes
      # from microvm-balloon itself, relative to VM_DIR like the runner's.
      # Without a target it only reads the size (the startup read below).
      set_mem() {
        local target=''${1:-}
        local sock out req=""
        sock=$(grep -o 'UNIX:[^,]*' "$VM_DIR/current/bin/microvm-balloon" 2>/dev/null | head -n 1) || return 0
        sock=''${sock#UNIX:}
        [ -n "$sock" ] || return 0
        [ -n "$target" ] && req="{\"execute\":\"balloon\",\"arguments\":{\"value\":$((target * 1048576))}}"
        out=$(
          printf '%s\n' '{"execute":"qmp_capabilities"}' $req '{"execute":"query-balloon"}' \
            | (cd "$VM_DIR" && socat -t1 STDIO "UNIX:$sock,shut-none") 2>/dev/null \
            | jq -r 'select(.return.actual? != null) | .return.actual / 1048576 | floor' 2>/dev/null \
            | tail -n 1
        ) || return 0
        case "$out" in "" | "0" | *[!0-9]*) return 0 ;; esac
        if [ "$out" != "$cur_mem" ]; then
          echo "vm-elastic-${name}: mem -> ''${out}MB (target ''${target:-none}MB)"
          cur_mem=$out
          printf '%s %s\n' "$cur_mem" "$CEILING_MB" > "$STATE_FILE.tmp" && mv "$STATE_FILE.tmp" "$STATE_FILE"
        fi
      }

      # Start from the real size: a daemon restarted by activation used to
      # assume the ceiling, so its first step down could grow the VM instead
      # (config at 5980 asked for 6964). Before QEMU's socket exists, as at
      # VM start, cur_mem stays the ceiling, which is then also the truth.
      set_mem

      # Always re-issues, same reasoning as set_mem: cur_cpu starts as an
      # assumption (the declared ceiling), not a real read of the systemd
      # unit's actual CPUQuota. systemctl set-property --runtime persists
      # across daemon restarts, so if a previous incarnation left the real
      # quota throttled, a fresh daemon's very first "set_cpu ceiling" call
      # (during the confirmed_ready boot-hold) would silently no-op forever
      # against its own stale assumption - the real quota never gets
      # corrected until some other value happens to differ from that
      # assumption, which may never happen. Confirmed live: cur_cpu tracked
      # "200" from startup while the real CPUQuota stayed at a leftover 640ms
      # (64%) through an entire session, including multiple ticks where
      # guest cpu% crossed 90+ and should have forced ceiling.
      set_cpu() {
        local target=$1
        if systemctl set-property --runtime "$UNIT" CPUQuota="$target%" >/dev/null 2>&1; then
          [ "$target" != "$cur_cpu" ] && echo "vm-elastic-${name}: cpu -> ''${target}%"
          cur_cpu=$target
        fi
      }

      # A single balloon request under memory pressure often only makes
      # partial progress (virtio-balloon does bounded work per call, see
      # set_mem above). Retries with short sleeps instead of waiting for the
      # next normal poll tick, so real relief takes seconds, not tens of
      # seconds. A short retry budget isn't enough for a large jump (e.g.
      # 1.5GB -> 8GB ceiling) to actually complete - it would make partial
      # progress, run out of retries, and just stop at whatever intermediate
      # value it reached. That plateau then sits untouched (the ratio often
      # drops enough once partially inflated that "high" doesn't re-fire)
      # until idle-absolute pulls it back down again - a real, observed
      # failure mode ("climbs partway then plateaus") with too few retries.
      # 30 tries gives real room to reach the full target instead of an
      # arbitrary partial one.
      relieve_mem() {
        local target=$1
        local tries=0
        # Under host pressure a VM that runs short grows 1GB at a time, not to
        # its ceiling, so relieving one guest cannot undo the squeeze at once.
        if [ "$pressure" = 1 ] && [ "$target" -gt $((cur_mem + 1024)) ]; then
          target=$((cur_mem + 1024))
        fi
        # Second argument names the trigger, logged only when it grows the VM.
        [ -n "''${2:-}" ] && [ "$cur_mem" -lt "$target" ] && echo "vm-elastic-${name}: relieve ($2)"
        set_mem "$target"
        while [ "$cur_mem" -lt "$target" ] && [ "$tries" -lt 30 ]; do
          sleep 1
          set_mem "$target"
          tries=$((tries + 1))
        done
      }

      # One step down toward $1, stopping where MemAvailable would fall under
      # memHeadroomHighMb. The floors are guesses; real need differs per VM
      # and session. Stepping past it dropped MemAvailable under
      # memAvailableMinMb, which sends the VM back to its ceiling: config
      # (about 2.2GB in use) hit 405MB available at 2874MB, browsing 295MB at
      # 4.1GB, one full 8GB sawtooth a minute. mem_settled says no step is
      # left, for the CPU floor below.
      step_down() {
        local floor=$1 step new
        # shrinkMemory off: the VM keeps its whole mem and returns cold cache
        # itself (hydrix.microvm.memoryReclaim), so only CPU steps down here.
        if [ "$SHRINK_MEM" = 0 ] && [ "$pressure" = 0 ]; then
          mem_settled=1
          return 0
        fi
        step=$(( (cur_mem - floor) * ${toString vmCfg.stepPct} / 100 ))
        if [ -n "$availmb_now" ] && [ "$step" -gt $((availmb_now - ${toString vmCfg.memHeadroomHighMb})) ]; then
          step=$((availmb_now - ${toString vmCfg.memHeadroomHighMb}))
        fi
        if [ "$step" -lt 32 ]; then
          mem_settled=1
          return 0
        fi
        mem_settled=0
        new=$((cur_mem - step))
        [ "$new" -lt "$floor" ] && new=$floor
        set_mem "$new"
      }

      # read -t on a pipe nobody writes to: a fork-free sleep.
      check_host_pressure() {
        local key val _ total=0 avail=0 pct
        while read -r key val _; do
          case "$key" in
            MemTotal:) total=$val ;;
            MemAvailable:)
              avail=$val
              break
              ;;
          esac
        done < /proc/meminfo
        [ "$total" -gt 0 ] || return 0
        pct=$((avail * 100 / total))
        if [ "$pressure" = 0 ] && [ "$pct" -lt "$PRESSURE_LOW" ]; then
          pressure=1
          echo "vm-elastic-${name}: host pressure, $((avail / 1024))MB available ($pct%), shrinking"
        elif [ "$pressure" = 1 ] && [ "$pct" -ge "$PRESSURE_HIGH" ]; then
          pressure=0
          echo "vm-elastic-${name}: host pressure over, $((avail / 1024))MB available ($pct%)"
        fi
      }

      # Wake immediately when Hyprland switches to this VM's workspace instead of
      # waiting up to pollIntervalSec (2s) while a fresh app launch is capped at
      # cpuFloorPct. A read-write FIFO keeps read -t working as the heartbeat
      # even if Hyprland restarts and the background socket2 watcher reconnects.
      wake_dir=$(mktemp -d)
      wake_fifo="$wake_dir/wake"
      mkfifo -m 600 "$wake_fifo"
      exec {tick}<>"$wake_fifo"
      (
        while true; do
          sig=$(ls "/run/user/$HOST_UID/hypr/" 2>/dev/null | head -1) || sig=""
          sock="/run/user/$HOST_UID/hypr/$sig/.socket2.sock"
          if [ -n "$sig" ] && [ -S "$sock" ]; then
            setpriv --reuid="$HOST_UID" --regid="$HOST_GID" --clear-groups \
              socat -u "UNIX-CONNECT:$sock" STDOUT 2>/dev/null \
              | while IFS= read -r ev; do
                  case "$ev" in
                    "workspacev2>>${toString vmCfg.workspace},"*|"focusedmonv2>>"*",${toString vmCfg.workspace}")
                      printf '\n' >&"$tick" 2>/dev/null || exit 0
                      ;;
                  esac
                done || true
          fi
          sleep 2
        done
      ) &
      wake_pid=$!
      trap 'kill "$wake_pid" 2>/dev/null || true; rm -rf "$wake_dir"' EXIT

      while true; do
        read -rt ${toString vmCfg.pollIntervalSec} -u "$tick" || true
        # Drains queued wake-ups. A timeout of 0 only tests for input without
        # consuming it, so it needs a small nonzero one.
        while read -rt 0.01 -u "$tick" 2>/dev/null; do :; done
        check_host_pressure

        # Hold ceiling unconditionally until waypipe has actually finished
        # connecting - gated on the real readiness signal (display-mode's
        # own STATUS, vsock 14509) instead of a guessed fixed duration. A
        # timed grace window gets this wrong in both directions: too short
        # for a genuinely slow boot (still strangles it mid-boot), and pure
        # elapsed-time keeps forcing the ceiling for the guessed duration
        # even on boots that are ready far sooner. This also covers
        # set-property --runtime persisting across restarts - a VM
        # restarted right after being throttled to the idle floor would
        # otherwise inherit that quota for its whole boot.
        #
        # Only actually query STATUS until confirmed_ready flips - waypipe's
        # own reconnection logic (waypipe-connect) hammers this exact port
        # hard during a restart (up to 30 retries of waypipe-reconnect plus
        # 15 of STATUS). Continuing to poll the same port every tick forever
        # would make this daemon an uninvited concurrent user of it for the
        # VM's entire lifetime, not just during boot.
        if [ "$confirmed_ready" = "0" ]; then
          dm_status=$(printf 'STATUS\n' | socat -T2 - VSOCK-CONNECT:${toString vmCfg.cid}:14509 2>/dev/null) || dm_status=""
          [ "$dm_status" = "waypipe" ] && confirmed_ready=1
        fi
        if [ "$confirmed_ready" = "0" ]; then
          mem_low_streak=0
          cpu_low_streak=0
          set_cpu ${toString vmCfg.cpuCeilingPct}
          relieve_mem ${toString vmCfg.memCeilingMb}
          continue
        fi

        metrics=$(echo all | socat -T2 - VSOCK-CONNECT:${toString vmCfg.cid}:14501 2>/dev/null) || continue
        cpu=$(printf '%s\n' "$metrics" | sed -n 's/^cpu=//p')
        rammb_now=$(printf '%s\n' "$metrics" | sed -n 's/^rammb=//p')
        # availmb is optional: older vm-metrics builds (guest not yet rebuilt
        # with this field) don't emit it. Only the new hard-floor check below
        # is skipped in that case - never block the whole tick on it, or
        # every VM's daemon would freeze in place until individually rebuilt.
        availmb_now=$(printf '%s\n' "$metrics" | sed -n 's/^availmb=//p')
        top=$(printf '%s\n' "$metrics" | sed -n 's/^top=\([^ ]*\).*/\1/p')
        [ -z "$cpu" ] && continue
        [ -z "$rammb_now" ] && continue
        case "$cpu$rammb_now" in *[!0-9]*) continue ;; esac
        case "$availmb_now" in *[!0-9]*) availmb_now="" ;; esac

        # Headroom (absolute MB), not a percentage: rammb_now / cur_mem
        # necessarily rises toward rammb_now / rammb_now = 100% as cur_mem
        # is squeezed down near the guest's real baseline usage, purely
        # mechanically, with zero change in actual memory pressure. For any
        # VM whose baseline sits at a non-trivial fraction of its floor
        # (comms: ~1.9GB baseline against a 2048MB low floor, from real
        # Signal/Firefox userland even with no window open), that made the
        # ratio permanently un-droppable below the low-band cutoff (stuck
        # ~22-23%, never <20%) while simultaneously making the high-band
        # cutoff fire on ordinary convergence, not genuine distress -
        # producing an endless sawtooth: descend from ratio math, then
        # immediately get yanked back to the ceiling by the same math one
        # tick later. Comparing an absolute MB margin against real usage
        # instead keeps both directions honest regardless of how close
        # cur_mem gets to actual baseline.
        headroom=$((cur_mem - rammb_now))
        [ "$headroom" -lt 0 ] && headroom=0

        # kswapd active in the guest means it's already fighting for memory -
        # a target being too aggressive for what this guest actually needs,
        # not something to keep pushing toward. Relieve immediately rather
        # than trust a static floor value can never be wrong.
        #
        # Only while MemAvailable is short too: every step down makes the
        # guest drop page cache to fill the balloon, so kswapd shows up as
        # top on a guest with gigabytes available. Treating that as distress
        # snapped browsing back to its ceiling after every step (8192 ->
        # 6962 -> 5980 -> 8192 with 3GB used, 4.3GB available).
        case "$top" in
          kswapd*)
            if [ -z "$availmb_now" ] || [ "$availmb_now" -lt ${toString vmCfg.memHeadroomHighMb} ]; then
              mem_low_streak=0
              cpu_low_streak=0
              # Restore CPU too, not just RAM: a throttled CPU quota starves
              # the guest's own reclaim work of the cycles it needs to
              # recover, which is what makes real distress slow to clear.
              set_cpu ${toString vmCfg.cpuCeilingPct}
              relieve_mem ${toString vmCfg.memCeilingMb} "kswapd, ''${availmb_now:-?}MB available"
              continue
            fi
            ;;
        esac

        # Second, independent safety net alongside kswapd: MemAvailable is a
        # real, reclaim-aware kernel estimate, unlike rammb (Active(anon)+
        # Inactive(anon)+Shmem) it doesn't ignore non-anon pinned memory
        # (kernel slab, actively-mapped binaries/libraries) - a guest can be
        # genuinely tight on those even while rammb looks perfectly flat.
        # Catches a tightening margin before the kernel is forced into
        # active reclaim, rather than only reacting once kswapd already
        # fired. Deliberately not the primary descent signal (see the
        # headroom comment above) - MemAvailable mechanically drops on every
        # balloon deflation same as the old MemTotal-MemAvailable formula
        # did, so using it continuously would reintroduce that exact
        # coupling. A hard floor, checked only for genuine low-margin
        # emergencies, doesn't have that problem.
        if [ -n "$availmb_now" ] && [ "$availmb_now" -lt ${toString vmCfg.memAvailableMinMb} ]; then
          mem_low_streak=0
          cpu_low_streak=0
          set_cpu ${toString vmCfg.cpuCeilingPct}
          relieve_mem ${toString vmCfg.memCeilingMb} "''${availmb_now}MB available"
          continue
        fi

        # Host pressure over: a VM that returns memory itself gets all of it
        # back at once. Free for the host until the guest touches it.
        if [ "$SHRINK_MEM" = 0 ] && [ "$pressure" = 0 ] && [ "$cur_mem" -lt ${toString vmCfg.memCeilingMb} ]; then
          relieve_mem ${toString vmCfg.memCeilingMb} "host pressure over"
        fi

        # hyprctl needs both vars - XDG_RUNTIME_DIR alone isn't enough, it
        # fails outright without HYPRLAND_INSTANCE_SIGNATURE. Computed once
        # here, reused for both the workspace-active check below and the
        # windows count further down.
        HYPR_SIG=$(ls "/run/user/$HOST_UID/hypr/" 2>/dev/null | head -1) || HYPR_SIG=""

        # Being on this VM's workspace at all is a far earlier and cheaper
        # signal than waiting for measured CPU/RAM usage to climb - that only
        # happens once an app is already running and already struggling
        # under a throttled quota (measured live: a fresh app launch spent
        # several seconds capped before the daemon's own reactive checks
        # caught up, even at a 2s poll interval). Switching to the
        # workspace, even before any window has opened yet, holds ceiling
        # unconditionally - same priority as genuine load below.
        active_ws=$(setpriv --reuid="$HOST_UID" --regid="$HOST_GID" --clear-groups \
          env XDG_RUNTIME_DIR="/run/user/$HOST_UID" HYPRLAND_INSTANCE_SIGNATURE="$HYPR_SIG" hyprctl activeworkspace -j 2>/dev/null \
          | jq -r '.id' 2>/dev/null) || active_ws=""

        # High usage always wins, even with zero windows open - a VM can be
        # under real load (e.g. still booting, or a background task) despite
        # nothing being open yet. Checked before the idle-absolute branch
        # below so a "no windows" read can never starve genuine load.
        high=0
        if [ "$active_ws" = "${toString vmCfg.workspace}" ]; then
          mem_low_streak=0
          cpu_low_streak=0
          # Under host pressure the VM in use keeps its size but does not grow.
          if [ "$pressure" = 0 ]; then
            relieve_mem ${toString vmCfg.memCeilingMb} "workspace ${toString vmCfg.workspace} active"
          fi
          set_cpu ${toString vmCfg.cpuCeilingPct}
          high=1
        fi
        if [ "$headroom" -lt ${toString vmCfg.memHeadroomLowMb} ]; then
          mem_low_streak=0
          relieve_mem ${toString vmCfg.memCeilingMb} "headroom ''${headroom}MB"
          high=1
        fi
        if [ "$cpu" -gt ${toString vmCfg.highPct} ]; then
          cpu_low_streak=0
          set_cpu ${toString vmCfg.cpuCeilingPct}
          high=1
        fi
        [ "$high" = "1" ] && continue

        # Matching by the waypipe [name] title prefix (not workspace.id)
        # since the workspace can also hold unrelated host-side windows
        # (terminals, etc.) that would otherwise be mistaken for this VM
        # being in use.
        windows=$(setpriv --reuid="$HOST_UID" --regid="$HOST_GID" --clear-groups \
          env XDG_RUNTIME_DIR="/run/user/$HOST_UID" HYPRLAND_INSTANCE_SIGNATURE="$HYPR_SIG" hyprctl clients -j 2>/dev/null \
          | jq "[.[] | select(.title | startswith(\"${vmCfg.titlePrefix}\"))] | length" 2>/dev/null) || windows=""

        if [ "$windows" = "0" ]; then
          mem_low_streak=0
          cpu_low_streak=0

          # Step down gradually even here - starting immediately (no
          # debounce, "zero windows" is unambiguous) but never asking the
          # guest to give up several GB in one shot. An instant jump from
          # ceiling to floor can overwhelm the guest's reclaim path badly
          # enough to read as real distress and trigger a violent snap back.
          mem_settled=1
          if [ "$cur_mem" -gt ${toString vmCfg.memFloorMb} ]; then
            step_down ${toString vmCfg.memFloorMb}
          fi

          # Keep CPU at the less-aggressive floor until RAM has actually
          # settled, only dropping to the true minimum once there's nothing
          # left to reclaim. Dropping both at once can starve the guest of
          # the cycles it needs to process its own memory transition, badly
          # enough to make waypipe/display-mode stop answering entirely.
          mem_diff=$((cur_mem > ${toString vmCfg.memFloorMb} ? cur_mem - ${toString vmCfg.memFloorMb} : ${toString vmCfg.memFloorMb} - cur_mem))
          if [ "$mem_diff" -le 64 ] || [ "$mem_settled" = "1" ]; then
            set_cpu ${toString vmCfg.cpuFloorPct}
          else
            set_cpu ${toString vmCfg.cpuLowFloorPct}
          fi
          continue
        fi

        # RAM and CPU are independent tracks: each reacts to its own usage
        # only, so e.g. an idle CPU doesn't block RAM from deflating while
        # RAM usage is still high, and vice versa. High-usage case is
        # already handled above, so only the low band is left to check here.
        if [ "$headroom" -gt ${toString vmCfg.memHeadroomHighMb} ]; then
          mem_low_streak=$((mem_low_streak + 1))
          if [ "$mem_low_streak" -ge ${toString vmCfg.lowDebounceTicks} ]; then
            step_down ${toString vmCfg.memLowFloorMb}
          fi
        else
          mem_low_streak=0
        fi

        if [ "$cpu" -lt ${toString vmCfg.lowPct} ]; then
          cpu_low_streak=$((cpu_low_streak + 1))
          if [ "$cpu_low_streak" -ge ${toString vmCfg.lowDebounceTicks} ]; then
            cpu_step=$(( (cur_cpu - ${toString vmCfg.cpuLowFloorPct}) * ${toString vmCfg.stepPct} / 100 ))
            new_cpu=$(( cur_cpu - cpu_step ))
            [ "$new_cpu" -lt ${toString vmCfg.cpuLowFloorPct} ] && new_cpu=${toString vmCfg.cpuLowFloorPct}
            set_cpu "$new_cpu"
          fi
        else
          cpu_low_streak=0
        fi
      done
    '';

  vmSubmodule = lib.types.submodule {
    options = {
      enable = lib.mkEnableOption "elastic CPU/RAM scaling for this VM";

      shrinkMemory = lib.mkOption {
        type = lib.types.bool;
        default = cfg.shrinkMemory;
        defaultText = lib.literalExpression "config.hydrix.vmElastic.shrinkMemory";
        description = "Balloon this VM down while idle. See hydrix.vmElastic.shrinkMemory.";
      };

      unitName = lib.mkOption {
        type = lib.types.str;
        description = "Full microvm instance name, e.g. microvm-lurking-<serial> (matches /var/lib/microvms/<name> and microvm@<name>.service).";
      };
      cid = lib.mkOption {
        type = lib.types.int;
        description = "vsock CID for vm-metrics (port 14501).";
      };
      titlePrefix = lib.mkOption {
        type = lib.types.str;
        description = "waypipe --title-prefix for this VM (e.g. \"[lurking]\"), used to tell a real forwarded window apart from unrelated host windows sharing the same workspace.";
      };
      workspace = lib.mkOption {
        type = lib.types.int;
        description = "This VM's assigned Hyprland workspace number. While it's the active workspace, resources are held at ceiling unconditionally - switching to a VM's workspace is a far earlier and cheaper signal of intent to use it than waiting for measured CPU/RAM usage to climb, which only happens after an app is already running (and struggling).";
      };
      hostUsername = lib.mkOption {
        type = lib.types.str;
        default = config.hydrix.username;
      };

      memCeilingMb = lib.mkOption {
        type = lib.types.int;
        description = "Matches this VM's declared hydrix.microvm.mem.";
      };
      memLowFloorMb = lib.mkOption {
        type = lib.types.int;
        description = "Resting point when usage is low but a window is open.";
      };
      memFloorMb = lib.mkOption {
        type = lib.types.int;
        description = "Absolute floor when no windows are open at all.";
      };
      memAvailableMinMb = lib.mkOption {
        type = lib.types.int;
        default = 512;
        description = "Hard safety floor on the guest's real MemAvailable (not rammb) - below this, relieve immediately regardless of what rammb/headroom says. Catches non-anon pinned memory (kernel slab, actively-mapped binaries) that rammb's anon+shmem total doesn't account for. Ignored (no effect) for guests running a vm-metrics build predating the availmb field.";
      };

      cpuCeilingPct = lib.mkOption {
        type = lib.types.int;
        description = "Matches this VM's declared vcpu count * 100.";
      };
      cpuLowFloorPct = lib.mkOption {type = lib.types.int;};
      cpuFloorPct = lib.mkOption {type = lib.types.int;};

      memHeadroomHighMb = lib.mkOption {
        type = lib.types.int;
        default = 768;
        description = "Safe to deflate further once (cur_mem - real usage) exceeds this many MB. Absolute margin, not a percentage - see the comment above the headroom computation for why a ratio breaks once cur_mem approaches a VM's real baseline usage.";
      };
      memHeadroomLowMb = lib.mkOption {
        type = lib.types.int;
        default = 256;
        description = "Genuine distress once (cur_mem - real usage) falls below this many MB - relieve back to the ceiling. Keep a gap above memHeadroomHighMb (hysteresis) so it doesn't fight itself right at the boundary.";
      };

      lowPct = lib.mkOption {
        type = lib.types.int;
        default = 20;
        description = "CPU-only low-usage cutoff (guest cpu= is a true percentage of quota, not subject to the same fixed-baseline problem as RAM).";
      };
      highPct = lib.mkOption {
        type = lib.types.int;
        default = 80;
        description = "CPU-only high-usage cutoff.";
      };
      lowDebounceTicks = lib.mkOption {
        type = lib.types.int;
        default = 15;
        description = "Consecutive low samples required before starting to deflate. Scales with pollIntervalSec - default (15 * 2s = 30s) preserves the same real-world debounce as the original 3 * 10s, only the high-usage reaction time (unbounced) got faster.";
      };
      stepPct = lib.mkOption {
        type = lib.types.int;
        default = 20;
        description = "Percent of the remaining range to shed per tick while ramping down.";
      };
      pollIntervalSec = lib.mkOption {
        type = lib.types.int;
        default = 2;
        description = "How often to poll guest CPU/RAM. This bounds high-usage reaction latency directly (no debounce on the way up) - a fresh app launch can run under the low floor for up to this long before the daemon notices and restores ceiling. Lowered from 10 to 2 specifically to fix that: a real app cold-start (e.g. a browser) was measurably slow under the old value since it spent its first several seconds throttled.";
      };
    };
  };
in {
  options.hydrix.vmElastic.shrinkMemory = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Balloon idle VMs down toward memLowFloorMb/memFloorMb. Off (default): every
      VM keeps its whole mem, so it never waits for the balloon to grow back, and
      each guest returns cold page cache itself (hydrix.microvm.memoryReclaim,
      on by default), which free page reporting hands back to the host. Turn it
      on for a VM whose guest has memoryReclaim off. CPU scaling is unaffected.
    '';
  };

  options.hydrix.vmElastic.hostPressure = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Shrink running VMs while the host runs short of memory. Below lowPct of
        host RAM available, every elastic daemon balloons its VM down, keeping
        the guest's real usage plus memHeadroomHighMb (cache and slack go first);
        the VM on the active workspace keeps its size, and a VM that runs short
        grows 1GB at a time. Above highPct again, VMs without shrinkMemory get
        their whole mem back. Idle unless the VMs together outgrow the host.
      '';
    };
    lowPct = lib.mkOption {
      type = lib.types.ints.between 1 99;
      default = 10;
      description = "Host MemAvailable, in percent of RAM, below which VMs are shrunk.";
    };
    highPct = lib.mkOption {
      type = lib.types.ints.between 1 99;
      default = 20;
      description = "Host MemAvailable, in percent of RAM, above which shrunk VMs get their memory back. Above lowPct, so the two do not flap.";
    };
  };

  options.hydrix.vmElastic.vms = lib.mkOption {
    type = lib.types.attrsOf vmSubmodule;
    default = {};
    description = "Per-VM elastic CPU/RAM scaling policies (balloon + cgroup CPUQuota). Auto-derived from hydrix.networking.vmRegistry for profiles with elastic fields in meta.nix; override any field per machine with a plain assignment. Mutually exclusive with hydrix.microvmHost.balloonTrim for the same VM.";
  };

  config.hydrix.vmElastic.vms =
    lib.mapAttrs (name: r: {
      enable = lib.mkDefault true;
      unitName = lib.mkDefault r.vmName;
      cid = lib.mkDefault r.cid;
      titlePrefix = lib.mkDefault "[${name}]";
      workspace = lib.mkDefault r.workspace;
      memCeilingMb = lib.mkDefault r.memCeilingMb;
      memLowFloorMb = lib.mkDefault r.memLowFloorMb;
      memFloorMb = lib.mkDefault r.memFloorMb;
      cpuCeilingPct = lib.mkDefault (r.vcpuCeiling * 100);
      cpuLowFloorPct = lib.mkDefault r.cpuLowFloorPct;
      cpuFloorPct = lib.mkDefault r.cpuFloorPct;
    }) (lib.filterAttrs (_: r:
      (r.workspace or null)
      != null
      && (r.memCeilingMb or null) != null
      && (r.vcpuCeiling or null) != null
      && (r.memLowFloorMb or null) != null
      && (r.memFloorMb or null) != null
      && (r.cpuLowFloorPct or null) != null
      && (r.cpuFloorPct or null) != null)
    config.hydrix.networking.vmRegistry);

  config.assertions = [
    {
      assertion = cfg.hostPressure.highPct > cfg.hostPressure.lowPct;
      message = "hydrix.vmElastic.hostPressure.highPct must be above lowPct, or VMs flap between shrunk and full.";
    }
  ];

  config.systemd.services =
    lib.mapAttrs' (
      name: vmCfg:
        lib.nameValuePair "vm-elastic-${name}" (lib.mkIf vmCfg.enable {
          description = "Elastic CPU/RAM policy for ${vmCfg.unitName}";
          # Runs exactly while its VM runs: started with it (wantedBy), stopped
          # with it (partOf). requisite, not requires/bindsTo: starting this
          # unit, e.g. when activation restarts it, must never start the VM.
          after = ["microvm@${vmCfg.unitName}.service"];
          requisite = ["microvm@${vmCfg.unitName}.service"];
          partOf = ["microvm@${vmCfg.unitName}.service"];
          wantedBy = ["microvm@${vmCfg.unitName}.service"];
          path = [pkgs.socat pkgs.jq pkgs.util-linux pkgs.hyprland pkgs.systemd pkgs.coreutils];
          serviceConfig = {
            Type = "simple";
            ExecStart = "${mkPollScript name vmCfg}";
            Restart = "always";
            RestartSec = 5;
          };
        })
    )
    cfg.vms;
}
