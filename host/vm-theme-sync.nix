# VM Theme Sync Module
#
# Shares the host's entire wal cache directory to VMs via virtiofs,
# replacing the old model where the host pushes only a BG hex via vsock
# and each VM runs Python pywal (~500ms) to regenerate caches.
#
# ═══════════════════════════════════════════════════════════════════════
# COLOR FLOW — How colors reach VM terminals
# ═══════════════════════════════════════════════════════════════════════
#
# ┌─── HOST ────────────────────────────────────────────────────────────┐
# │ walrgb <image>                                                      │
# │   └→ pywal generates ~/.cache/wal/{colors.json, sequences, ...}     │
# │        └→ refresh-colors restarts wal-cache-notify (first step)     │
# │             └→ wal-cache-notify sends "REFRESH" to VM vsock:14503   │
# └─────────────────────────────────────────────────────────────────────┘
#          │ virtiofs share (wal-cache tag)
#          ▼
# ┌─── VM ──────────────────────────────────────────────────────────────┐
# │ /mnt/wal-cache  ←  host's ~/.cache/wal (read-only virtiofs)         │
# │   └→ ~/.cache/wal  real directory, populated by wal-cache-link svc  │
# │      (never a symlink — VM wal cache is isolated from host)         │
# │                                                                     │
# │ STARTUP (boot-time, before any terminal opens):                     │
# │   wal-cache-link service:                                           │
# │     1. Ensures ~/.cache/wal is a real directory (removes symlink    │
# │        if present from older installs)                              │
# │     2. Copies /mnt/wal-cache/* → ~/.cache/wal/ (host colors)        │
# │     3. Generates ~/.config/alacritty/colors-runtime.toml via jq     │
# │                                                                     │
# │ TERMINAL OPEN:                                                      │
# │   alacritty starts → reads alacritty.toml (nix store, immutable)    │
# │     └→ general.import = ["~/.config/alacritty/colors-runtime.toml"] │
# │          └→ all 16 ANSI colors + primary fg/bg loaded from TOML     │
# │   fish starts → NO escape sequences applied (Stylix fish disabled,  │
# │                  wal sequences not sourced — VMs use config import) │
# │   starship renders prompt                                           │
# │                                                                     │
# │ RUNTIME REFRESH (host changes wallpaper while VM is running):       │
# │   vm-colorscheme-refresh vsock handler receives "REFRESH"           │
# │     1. Re-generates colors-runtime.toml from updated wal cache      │
# │        (new terminals will pick up new colors on start)             │
# │     2. Refreshes running terminals and apps:                        │
# │        - OSC escape sequences to running terminals                  │
# │        - pywalfox, swaync updates                                   │
# │        Note: SIGUSR1 to alacritty is NOT used (unreliable)          │
# └─────────────────────────────────────────────────────────────────────┘
#
# ═══════════════════════════════════════════════════════════════════════
# WHAT THIS MODULE DISABLES (and why)
# ═══════════════════════════════════════════════════════════════════════
#
# VM user service (disabled):
#   init-wal-cache                — ran wal -q --theme on login, destroyed
#                                   our symlink and regenerated with nord
#
# Stylix conflicts (disabled):
#   stylix.targets.fish (system)  — base16-untitled.fish sourced in
#                                   /etc/fish/config.fish, applied OSC
#                                   escape sequences on every interactive
#                                   shell start, overriding alacritty's
#                                   config-based colors with build-time
#                                   Stylix palette. The home-manager
#                                   stylix.targets.fish.enable = false
#                                   only affects HM-level config, not
#                                   the system /etc/fish/config.fish.
#
# ═══════════════════════════════════════════════════════════════════════
# HOST-SIDE SERVICES
# ═══════════════════════════════════════════════════════════════════════
#
#   wal-cache-ensure    — oneshot: mkdir ~/.cache/wal (virtiofs needs it)
#   wal-cache-init      — oneshot: pre-populate wal cache from wallpaper/colorscheme
#   wal-cache-notify    : oneshot started by refresh-colors, sends
#                         REFRESH to vsock:14503 on all running VMs
#   hydrix borders      — CLI: toggle per-VM override colors (on/off/toggle/status)
#
# ═══════════════════════════════════════════════════════════════════════
# VM-SIDE SERVICES
# ═══════════════════════════════════════════════════════════════════════
#
#   wal-cache-link          — oneshot: copies host colors into VM's own
#                             ~/.cache/wal + generates colors-runtime.toml
#   vm-colorscheme-refresh  — vsock listener: copies updated host colors,
#                             re-generates TOML + refreshes running apps
#
# ═══════════════════════════════════════════════════════════════════════
# OPTIONS
# ═══════════════════════════════════════════════════════════════════════
#
#   hydrix.vmThemeSync.enable           — bool, default false
#   hydrix.vmThemeSync.useHostWal       — bool, default true
#     true:  copy host colors into VM's own ~/.cache/wal on boot + refresh
#            VM has an isolated local wal cache; /mnt/wal-cache is read-only
#     false: VM keeps own colorscheme, no virtiofs share
#   hydrix.vmThemeSync.focusDaemon.dynamicColorMap — attrs
#     Maps VM types to wal color keys (e.g. pentest → color1)
#   hydrix.vmThemeSync.focusDaemon.{baseColor,hostColor,gradientAngle}
#     Active border is a gradient: first stop (VM/host color) → baseColor
#
# ═══════════════════════════════════════════════════════════════════════
# NIXOS MODULE SYSTEM NOTES
# ═══════════════════════════════════════════════════════════════════════
#
# microvm.shares guard: uses plain `if hasMicrovmShares` (not mkIf)
#   because mkIf false does NOT prevent option path resolution —
#   the host has microvm.* options (from microvm.nixosModules.host)
#   but NOT microvm.shares (that's only in the guest module).
#   Plain `if` on `options ? microvm && options.microvm ? shares`
#   avoids the "option does not exist" error at evaluation time.
#
# Infinite recursion: the plain `if` guard must NOT reference config.*
#   values (like isHost), only options-level checks. Config values inside
#   are wrapped in mkIf for proper lazy evaluation.
#
{
  config,
  lib,
  pkgs,
  options,
  ...
}: let
  cfg = config.hydrix.vmThemeSync;
  username = config.hydrix.username;
  vmType = config.hydrix.vmType;
  isHost = config.hydrix.isHost;
  hasMicrovmShares = (options ? microvm) && (options.microvm ? shares);
  # Same plain-`if` guard as hasMicrovmShares above (not mkIf) for the same
  # reason: mkIf false does not prevent "option does not exist" errors.
  hasStylix = options ? stylix;
  jq = "${pkgs.jq}/bin/jq";
  # hydrix.graphical.colorHooks, each program's color reload (theming/color-hooks.nix)
  colorHooks = import ../theming/color-hooks.nix {inherit config lib pkgs;};

  # Script to generate colors-runtime.toml from host wal colors
  # Used by both boot-time init and vsock refresh handler, always as the user
  generateAlacrittyColors = pkgs.writeShellScript "generate-alacritty-colors" ''
    USERNAME="${username}"
    RUNTIME_TOML="/home/$USERNAME/.config/alacritty/colors-runtime.toml"
    WAL_COLORS="/home/$USERNAME/.cache/wal/colors.json"

    if [ ! -f "$WAL_COLORS" ]; then
      echo "No wal colors at $WAL_COLORS"
      exit 1
    fi

    ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$RUNTIME_TOML")"
    ${jq} -r '
      "[colors.primary]\n" +
      "background = \"" + (.special.background // .colors.color0) + "\"\n" +
      "foreground = \"" + (.special.foreground // .colors.color7) + "\"\n\n" +
      "[colors.cursor]\n" +
      "cursor = \"" + (.special.cursor // .special.foreground // .colors.color7) + "\"\n" +
      "text = \"CellBackground\"\n\n" +
      "[colors.normal]\n" +
      "black = \"" + .colors.color0 + "\"\n" +
      "red = \"" + .colors.color1 + "\"\n" +
      "green = \"" + .colors.color2 + "\"\n" +
      "yellow = \"" + .colors.color3 + "\"\n" +
      "blue = \"" + .colors.color4 + "\"\n" +
      "magenta = \"" + .colors.color5 + "\"\n" +
      "cyan = \"" + .colors.color6 + "\"\n" +
      "white = \"" + .colors.color7 + "\"\n\n" +
      "[colors.bright]\n" +
      "black = \"" + .colors.color8 + "\"\n" +
      "red = \"" + (.colors.color9 // .colors.color1) + "\"\n" +
      "green = \"" + (.colors.color10 // .colors.color2) + "\"\n" +
      "yellow = \"" + (.colors.color11 // .colors.color3) + "\"\n" +
      "blue = \"" + (.colors.color12 // .colors.color4) + "\"\n" +
      "magenta = \"" + (.colors.color13 // .colors.color5) + "\"\n" +
      "cyan = \"" + (.colors.color14 // .colors.color6) + "\"\n" +
      "white = \"" + (.colors.color15 // .colors.color7) + "\"" +
      ${import ../theming/programs/alacritty-runtime-colors.nix "(.special.background // .colors.color0)"}
    ' "$WAL_COLORS" > "$RUNTIME_TOML.tmp"
    ${pkgs.coreutils}/bin/mv "$RUNTIME_TOML.tmp" "$RUNTIME_TOML"
  '';
in {
  options.hydrix.vmThemeSync = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Enable VM theme sync via shared wal cache";
    };

    useHostWal = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Copy host wal colors into VM's own local cache (false = VM uses own colorscheme)";
    };

    focusDaemon = {
      dynamicColorMap = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {
          pentest = "color1";
          browsing = "color2";
          comms = "color5";
          dev = "color6";
          lurking = "color7";
        };
        description = "Map VM types to wal color keys for dynamic mode (first gradient stop)";
      };

      baseColor = lib.mkOption {
        type = lib.types.str;
        default = "color4";
        description = "Wal color key used as the second stop of every active border gradient";
      };

      hostColor = lib.mkOption {
        type = lib.types.str;
        default = "color3";
        description = "Wal color key used as the first gradient stop for host windows";
      };

      gradientAngle = lib.mkOption {
        type = lib.types.int;
        default = 45;
        description = "Angle in degrees of the active border gradient";
      };
    };
  };

  config = lib.mkIf cfg.enable (lib.mkMerge [
    # =========================================================================
    # HOST-SIDE CONFIGURATION
    # =========================================================================
    (lib.mkIf isHost {
      # 1. Ensure wal cache dir exists at boot (before VMs start)
      # Virtiofsd crashes if the source path doesn't exist, and VMs start
      # at multi-user.target — before the user session creates the dir.
      systemd.tmpfiles.rules = [
        "d /home/${username}/.cache/wal 0755 ${username} users -"
      ];

      # Also keep the user service for redundancy
      systemd.user.services.wal-cache-ensure = {
        description = "Ensure wal cache directory exists for VM virtiofs";
        wantedBy = ["default.target"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.coreutils}/bin/mkdir -p /home/${username}/.cache/wal";
        };
      };

      # 2. Pre-populate wal cache on first boot if empty
      systemd.user.services.wal-cache-init = {
        description = "Initialize wal cache from declared colorscheme";
        wantedBy = ["default.target"];
        after = ["wal-cache-ensure.service"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [pkgs.pywal];
        script = let
          colorscheme = config.hydrix.colorscheme;
          configDir = config.hydrix.paths.configDir;
        in ''
          WAL_COLORS="/home/${username}/.cache/wal/colors.json"
          if [ -f "$WAL_COLORS" ]; then
            echo "wal cache already populated, skipping"
            exit 0
          fi
          echo "Generating wal cache from colorscheme: ${colorscheme}"
          SCHEME=""
          if [ -f "${configDir}/colorschemes/${colorscheme}.json" ]; then
            SCHEME="${configDir}/colorschemes/${colorscheme}.json"
          fi
          if [ -n "$SCHEME" ]; then
            wal -q --theme "$SCHEME"
          else
            echo "Colorscheme file not found: ${colorscheme}"
            exit 1
          fi
        '';
      };

      # 3. Notify all running VMs to refresh colors. Started by the host's
      # refresh-colors (restart --no-block), the last step of every color change,
      # so VMs copy a complete wal cache and a newer change replaces a push still
      # in flight. No path unit on colors.json: systemd stops watching while the
      # service runs (drops the last of quick changes), and quick applies hit the
      # start limit, which fails the path unit for the rest of the session.
      systemd.user.services.wal-cache-notify = {
        description = "Notify VMs of color change via vsock";
        unitConfig.StartLimitIntervalSec = 0;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = let
            notifyScript = pkgs.writeShellScript "notify-vms-colorscheme" ''
              PORT=14503
              LOG="/tmp/notify-vms-colorscheme.log"
              VM_REGISTRY="/etc/hydrix/vm-registry.json"
              log() { echo "$(date '+%H:%M:%S') $*" >> "$LOG"; }

              [[ -f "$VM_REGISTRY" ]] || exit 0
              while IFS=$'\t' read -r vm cid; do
                [[ -z "$vm" || -z "$cid" ]] && continue
                systemctl is-active --quiet "microvm@$vm.service" 2>/dev/null || continue
                (
                  result=$(echo "REFRESH" | ${pkgs.socat}/bin/socat -t5 - "VSOCK-CONNECT:$cid:$PORT" 2>/dev/null || echo "FAIL")
                  log "$vm (cid=$cid): $result"
                ) &
              done < <(${pkgs.jq}/bin/jq -r '.[] | select(.vmName and .cid) | [.vmName, (.cid | tostring)] | @tsv' "$VM_REGISTRY")
              wait
            '';
          in
            notifyScript;
        };
      };
    })

    # =========================================================================
    # VM-SIDE CONFIGURATION (useHostWal = true)
    # =========================================================================

    # 5. Virtiofs share for host wal cache
    # Uses plain `if` on hasMicrovmShares (doesn't depend on config, avoids infinite recursion)
    # The mkIf inside guards on actual config values
    (
      if hasMicrovmShares
      then {
        microvm.shares = lib.mkIf (!isHost && cfg.useHostWal) [
          {
            tag = "wal-cache";
            source = "/home/${username}/.cache/wal";
            mountPoint = "/mnt/wal-cache";
            proto = "virtiofs";
            readOnly = true;
          }
        ];
      }
      else {}
    )

    (lib.mkIf (!isHost && cfg.useHostWal) {
      # 6. Copy host wal cache into VM's own local directory
      # The VM has an isolated ~/.cache/wal — writes from restore-colorscheme,
      # wal-sync, pywal, etc. stay inside the VM and never reach the host.
      # /mnt/wal-cache (host's cache, read-only virtiofs) is the source of truth;
      # we copy from it at boot and on every REFRESH signal from the host.
      systemd.services.wal-cache-link = {
        description = "Copy host wal cache into VM local directory";
        wantedBy = ["multi-user.target"];
        # As the user, not root: everything it writes is under the user's home, which the
        # user controls (a symlink planted there must not get root's rights). The home
        # directory comes from tmpfiles.
        after = ["local-fs.target" "systemd-tmpfiles-setup.service"] ++ lib.optionals (hasMicrovmShares && config.hydrix.microvm.persistence.enable) ["home.mount"];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = username;
          Group = "users";
        };
        path = [pkgs.util-linux pkgs.coreutils];
        script = ''
          WAL_DIR="$HOME/.cache/wal"

          if ! mountpoint -q /mnt/wal-cache 2>/dev/null; then
            echo "wal-cache mount not present, skipping"
            exit 0
          fi

          # Remove any legacy symlink from older installs and create a real directory
          if [ -L "$WAL_DIR" ]; then
            rm "$WAL_DIR"
          fi
          mkdir -p "$WAL_DIR"

          # Copy host wal cache files into VM's own directory
          cp -f /mnt/wal-cache/* "$WAL_DIR/" 2>/dev/null || true

          # The files programs read when they start (alacritty's runtime colors, GTK, ...)
          if [ -f "$WAL_DIR/colors.json" ]; then
            ${colorHooks} init
            echo "Ran the init color hooks from the host wal cache"
          fi
        '';
      };

      # 7. Refresh server on vsock port 14503
      systemd.services.vm-colorscheme-refresh = {
        description = "VM colorscheme refresh server (vsock)";
        wantedBy = ["multi-user.target"];
        after = ["network.target" "wal-cache-link.service"];
        serviceConfig = {
          Type = "simple";
          ExecStart = let
            server = pkgs.writeShellScript "vm-colorscheme-refresh-server" ''
              while true; do
                ${pkgs.socat}/bin/socat VSOCK-LISTEN:14503,reuseaddr,fork EXEC:"${handler}",nofork
              done
            '';
            handler = pkgs.writeShellScript "vm-colorscheme-refresh-handler" ''
              # Read and discard the incoming message (REFRESH or BG hex)
              ${pkgs.coreutils}/bin/cat > /dev/null

              # Copy updated host colors from read-only virtiofs mount into VM's local cache, as
              # the user (it writes into the user's home)
              if ${pkgs.util-linux}/bin/mountpoint -q /mnt/wal-cache 2>/dev/null; then
                ${pkgs.util-linux}/bin/runuser -u ${username} -- \
                  ${pkgs.coreutils}/bin/cp -f /mnt/wal-cache/* "/home/${username}/.cache/wal/" 2>/dev/null || true
              fi

              # Push wal sequences to all of the user's open terminal pts devices.
              # Running as root lets us write to any pts regardless of ownership.
              # This updates ANSI palette (starship, fastfetch, cursor color) in all
              # running terminals without requiring alacritty live_config_reload.
              SEQ_FILE="/home/${username}/.cache/wal/sequences"
              if [ -f "$SEQ_FILE" ]; then
                for pts in /dev/pts/[0-9]*; do
                  if [ "$(${pkgs.coreutils}/bin/stat -c %U "$pts" 2>/dev/null)" = "${username}" ]; then
                    { ${pkgs.coreutils}/bin/cat "$SEQ_FILE"; printf '\033]112\007'; } > "$pts" 2>/dev/null || true
                  fi
                done
              fi

              UID_NUM=$(${pkgs.coreutils}/bin/id -u "${username}" 2>/dev/null || echo 1000)
              LOG="/tmp/vm-colorscheme-refresh.log"

              # The init color hooks (alacritty's runtime colors, GTK, notifications) at once and
              # synchronously: they are cheap, and new windows read their files. The others
              # (pywalfox, zathura, zellij, ...) in the background, logged: they can lag, and the
              # vsock connection's pipe closes once this handler returns.
              as_user() {
                ${pkgs.sudo}/bin/sudo -u "${username}" \
                  HOME="/home/${username}" \
                  DISPLAY=:100 \
                  XDG_RUNTIME_DIR="/run/user/$UID_NUM" \
                  DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_NUM/bus" \
                  PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${username}/bin:/nix/var/nix/profiles/default/bin" \
                  "$@"
              }
              rc=0
              as_user ${colorHooks} init >>"$LOG" 2>&1 || rc=$?
              echo "$(${pkgs.coreutils}/bin/date -Iseconds) init color hooks exit=$rc" >>"$LOG"
              as_user ${colorHooks} rest >>"$LOG" 2>&1 &

              echo "OK: refreshed"
            '';
          in
            server;
          Restart = "always";
          RestartSec = 5;
        };
      };

      # 8. VM-local-cache scripts; refresh-colors replaces the theming/graphical one
      environment.systemPackages = [
        # wal-sync: pull host colors into VM's local cache (manual trigger)
        (pkgs.writeShellScriptBin "wal-sync" ''
          WAL_DIR="$HOME/.cache/wal"
          if ! ${pkgs.util-linux}/bin/mountpoint -q /mnt/wal-cache 2>/dev/null; then
            echo "Host wal cache not mounted at /mnt/wal-cache — run hydrix colors set on the host first"
            exit 1
          fi
          mkdir -p "$WAL_DIR"
          ${pkgs.coreutils}/bin/cp -f /mnt/wal-cache/* "$WAL_DIR/" 2>/dev/null || true
          echo "Host colors synced to VM cache"
          refresh-colors
        '')

        # refresh-colors: full manual refresh (TOML, terminal sequences, GTK, apps).
        (lib.hiPrio (pkgs.writeShellScriptBin "refresh-colors" ''
          export PATH="/run/current-system/sw/bin:/etc/profiles/per-user/${username}/bin:/nix/var/nix/profiles/default/bin:''${PATH:-}"
          WAL_COLORS="$HOME/.cache/wal/colors.json"
          if [ ! -f "$WAL_COLORS" ]; then
            echo "No wal colors at $WAL_COLORS"
            exit 1
          fi

          # The files new windows read (alacritty's runtime colors, GTK, ...)
          ${colorHooks} init

          # Push wal sequences to all owned terminal pts devices
          WAL_SEQUENCES="$HOME/.cache/wal/sequences"
          if [ -f "$WAL_SEQUENCES" ]; then
            for pts in /dev/pts/[0-9]*; do
              if [ -O "$pts" ] 2>/dev/null; then
                { ${pkgs.coreutils}/bin/cat "$WAL_SEQUENCES"; printf '\033]112\007'; } > "$pts" 2>/dev/null || true
              fi
            done
          fi

          # Every other program's reload (pywalfox, zathura, zellij, ...)
          ${colorHooks} rest
        ''))
      ];

      # Alacritty's runtime colors from the host's wal cache, run by the color hooks
      hydrix.graphical.colorHooks.alacritty = {
        command = "${generateAlacrittyColors}";
        init = true;
      };

      # 10. Disable init-wal-cache — it rm -rf's ~/.cache/wal and regenerates
      # from the VM's own colorscheme, overwriting the host colors we copied in
      home-manager.users.${username} = {...}: {
        systemd.user.services.init-wal-cache = lib.mkForce {
          Unit.Description = "Initialize pywal cache (disabled by vm-theme-sync)";
          Service = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.coreutils}/bin/true";
          };
          Install.WantedBy = ["default.target"];
        };
      };
    })

    # 9. Disable Stylix fish target (system-level). See "Stylix (opt-in
    # theming)" in DOCUMENTATION.md for the hasStylix/exclusive pattern.
    (
      if hasStylix
      then {
        stylix.targets.fish.enable = lib.mkIf (!isHost && cfg.useHostWal && !config.hydrix.graphical.stylix.exclusive) (lib.mkForce false);
      }
      else {}
    )

    # VM-SIDE with useHostWal = false adds nothing: no share, no refresh
    # server, and init-wal-cache builds the cache from the VM's own colorscheme.
  ]);
}
