# Zathura PDF Viewer
#
# The base zathurarc is written as a plain writable file via home.activation
# (not xdg.configFile, which symlinks into the read-only nix store), editable
# freely between rebuilds, like hyprland/eww in hydrix-config. Rebuild
# restores it to the settings below.
#
# A launch wrapper builds a temp --config-dir from that same writable file
# plus colors read fresh from the wal cache, so every new window opens with
# the current colorscheme and any live zathurarc edits (adapted from
# https://github.com/GideonWolfe/Zathura-Pywal). Already-open windows are
# updated live via zathura's D-Bus interface (org.pwmt.zathura.ExecuteCommand
# runs a command exactly as if typed in the inputbar) -- called from
# refresh-colors, so a colorscheme change applies immediately with no
# restart needed.
#
# All non-color settings come from hydrix.graphical.zathura.* options, set
# defaults here or override in hydrix-config/modules/zathura.nix.
{
  config,
  lib,
  pkgs,
  hasStylix ? false,
  ...
}: let
  username = config.hydrix.username;
  ui = config.hydrix.graphical.ui;
  z = config.hydrix.graphical.zathura;
  jq = "${pkgs.jq}/bin/jq";
  gdbus = "${pkgs.glib}/bin/gdbus";

  # See "Stylix (opt-in theming)" in DOCUMENTATION.md. Note: under
  # handOffToStylix, hydrix.graphical.zathura.* (recolor, padding,
  # scroll/zoom, sandbox, mappings, extraConfig) stops applying -- those are
  # only ever delivered via the wrapper below, and Stylix's own zathura
  # target manages ~/.config/zathura/zathurarc itself.
  handOffToStylix = hasStylix && config.hydrix.graphical.stylix.exclusive;

  boolStr = b:
    if b
    then "true"
    else "false";

  mappingLines =
    lib.concatStringsSep "\n"
    (lib.mapAttrsToList (k: v: "map ${k} ${v}") z.mappings);

  zathurarc = pkgs.writeText "zathurarc" ''
    # Recolor
    set recolor               ${boolStr z.recolor}
    set recolor-reverse-video ${boolStr z.recolorReverseVideo}
    set recolor-keephue       ${boolStr z.recolorKeepHue}

    # UI (scaled by DPI)
    set statusbar-h-padding ${toString ui.padding}
    set statusbar-v-padding ${toString ui.padding}
    set page-v-padding      ${toString ui.border}

    # Clipboard
    set selection-clipboard ${z.selectionClipboard}

    # Scroll
    set scroll-page-aware  ${boolStr z.scrollPageAware}
    set scroll-full-overlap ${z.scrollFullOverlap}
    set scroll-step         ${toString z.scrollStep}

    # Zoom
    set zoom-min  ${toString z.zoomMin}
    set zoom-max  ${toString z.zoomMax}
    set zoom-step ${toString z.zoomStep}

    # Search
    set incremental-search ${boolStr z.incrementalSearch}

    # Sandbox
    set sandbox ${z.sandbox}

    # Key mappings
    ${mappingLines}

    ${z.extraConfig}
  '';

  # Shared: read the current wal cache and build a bash array `COMMANDS` of
  # girara `set <option> "<value>"` strings. Sourced by both the launch
  # wrapper (writes them into a temp config) and the live-reload script
  # (pushes them into already-open windows via D-Bus). Silently produces an
  # empty COMMANDS array if the wal cache doesn't exist yet.
  colorCommands = ''
    WAL_COLORS="$HOME/.cache/wal/colors.json"
    COMMANDS=()
    if [ -f "$WAL_COLORS" ]; then
      COLOR0=$(${jq} -r '.colors.color0' "$WAL_COLORS")
      COLOR1=$(${jq} -r '.colors.color1' "$WAL_COLORS")
      COLOR3=$(${jq} -r '.colors.color3' "$WAL_COLORS")
      COLOR4=$(${jq} -r '.colors.color4' "$WAL_COLORS")
      BG=$(${jq} -r '.special.background' "$WAL_COLORS")
      FG=$(${jq} -r '.special.foreground' "$WAL_COLORS")

      COMMANDS=(
        "set notification-error-bg \"$BG\""
        "set notification-error-fg \"$COLOR1\""
        "set notification-warning-bg \"$BG\""
        "set notification-warning-fg \"$COLOR3\""
        "set notification-bg \"$BG\""
        "set notification-fg \"$COLOR4\""
        "set completion-group-bg \"$BG\""
        "set completion-group-fg \"$COLOR4\""
        "set completion-bg \"$COLOR0\""
        "set completion-fg \"$FG\""
        "set completion-highlight-bg \"$COLOR4\""
        "set completion-highlight-fg \"$BG\""
        "set index-bg \"$BG\""
        "set index-fg \"$COLOR4\""
        "set index-active-bg \"$COLOR4\""
        "set index-active-fg \"$BG\""
        "set inputbar-bg \"$COLOR0\""
        "set inputbar-fg \"$FG\""
        "set statusbar-bg \"$COLOR0\""
        "set statusbar-fg \"$FG\""
        "set highlight-color \"$COLOR3\""
        "set highlight-active-color \"$COLOR4\""
        "set default-bg \"$BG\""
        "set default-fg \"$FG\""
        "set render-loading-bg \"$BG\""
        "set render-loading-fg \"$FG\""
        "set recolor-lightcolor \"$BG\""
        "set recolor-darkcolor \"$FG\""
      )
    fi
  '';

  # Wraps the real zathura binary: every launch builds a temp config dir
  # containing the writable base zathurarc (home.activation seeds it, the
  # user can edit it between rebuilds) plus colors read fresh from the wal
  # cache, then execs zathura against it -- a brand new window always opens
  # with the current colorscheme and any live zathurarc edits, no dependency
  # on any previous refresh-colors run having written a separate include
  # file.
  zathuraWrapped = pkgs.writeShellScriptBin "zathura" ''
    set -eu
    tmp=$(${pkgs.coreutils}/bin/mktemp -d)
    trap '${pkgs.coreutils}/bin/rm -rf "$tmp"' EXIT

    if [ -f "$HOME/.config/zathura/zathurarc" ]; then
      ${pkgs.coreutils}/bin/cat "$HOME/.config/zathura/zathurarc" > "$tmp/zathurarc"
    fi

    ${colorCommands}
    for cmd in "''${COMMANDS[@]}"; do
      echo "$cmd" >> "$tmp/zathurarc"
    done

    exec ${pkgs.zathura}/bin/zathura --config-dir="$tmp" "$@"
  '';

  # Pushes fresh colors into every already-running zathura window live.
  # Bus name template is `org.pwmt.zathura.PID-<pid>` (one per instance);
  # ExecuteCommand takes a single string executed exactly as if typed in the
  # inputbar, so each `set` line is pushed as its own call.
  zathuraReloadColors = pkgs.writeShellScriptBin "zathura-reload-colors" ''
    set -eu
    export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(${pkgs.coreutils}/bin/id -u)}"
    if [ -z "''${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then
      export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
    fi

    buses=$(${gdbus} call --session \
        --dest org.freedesktop.DBus \
        --object-path /org/freedesktop/DBus \
        --method org.freedesktop.DBus.ListNames 2>/dev/null \
        | ${pkgs.coreutils}/bin/tr ',' '\n' \
        | ${pkgs.gnugrep}/bin/grep -o 'org\.pwmt\.zathura\.PID-[0-9]*' || true)
    if [ -z "$buses" ]; then
      exit 0
    fi

    ${colorCommands}
    if [ "''${#COMMANDS[@]}" -eq 0 ]; then
      exit 0
    fi

    if [ -d "$XDG_RUNTIME_DIR" ]; then
      exec 9>"$XDG_RUNTIME_DIR/zathura-reload-colors.lock"
      ${pkgs.util-linux}/bin/flock 9
    fi

    for bus in $buses; do
      (
        for cmd in "''${COMMANDS[@]}"; do
          ${gdbus} call --session \
            --dest "$bus" \
            --object-path /org/pwmt/zathura \
            --method org.pwmt.zathura.ExecuteCommand \
            "'$cmd'" >/dev/null 2>&1 || true
        done
      ) &
    done
    wait
  '';
in {
  config = lib.mkMerge [
    (lib.optionalAttrs hasStylix (lib.mkIf (config.hydrix.graphical.enable && !handOffToStylix) {
      home-manager.users.${username}.stylix.targets.zathura.enable = lib.mkForce false;
    }))

    (lib.mkIf (config.hydrix.graphical.enable && !handOffToStylix) {
      home-manager.users.${username} = {lib, ...}: {
        hydrix.configFiles.files.".config/zathura/zathurarc" = {
          source = zathurarc;
          app = "zathura";
        };

        # Watch the wal cache directly from the user session so open zathura
        # windows update live on both host and VMs whenever colors.json changes
        # (including vsock theme sync into microVMs and wal-sync in libvirt VMs).
        systemd.user.services.zathura-colors = {
          Unit.Description = "Reload open zathura windows from wal colors";
          Service = {
            Type = "oneshot";
            ExecStart = "${zathuraReloadColors}/bin/zathura-reload-colors";
          };
        };

        systemd.user.paths.zathura-colors = {
          Unit.Description = "Watch wal colors for zathura";
          Path.PathChanged = "%h/.cache/wal/colors.json";
          Install.WantedBy = ["default.target"];
        };

        # Shadows pkgs.zathura's system .desktop so xdg-open and app launchers
        # invoke the wal-themed wrapper instead of the unwrapped binary.
        xdg.desktopEntries."org.pwmt.zathura" = {
          name = "Zathura";
          genericName = "Document Viewer";
          exec = "${zathuraWrapped}/bin/zathura %U";
          terminal = false;
          type = "Application";
          categories = ["Office" "Viewer"];
          mimeType = [
            "application/pdf"
            "application/oxps"
            "application/epub+zip"
            "application/postscript"
            "application/eps"
            "application/x-eps"
            "image/eps"
            "image/x-eps"
            "image/vnd.djvu"
            "image/vnd.djvu+multipage"
            "application/x-cbz"
            "application/x-cbr"
            "application/vnd.comicbook+zip"
            "application/vnd.comicbook-rar"
          ];
        };
      };
    })

    (lib.mkIf config.hydrix.graphical.enable {
      home-manager.users.${username} = {
        xdg.mimeApps = {
          enable = lib.mkDefault true;
          defaultApplications = {
            "application/pdf" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/oxps" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/epub+zip" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/postscript" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/eps" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/x-eps" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "image/eps" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "image/x-eps" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "image/vnd.djvu" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "image/vnd.djvu+multipage" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/x-cbz" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/x-cbr" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/vnd.comicbook+zip" = lib.mkDefault ["org.pwmt.zathura.desktop"];
            "application/vnd.comicbook-rar" = lib.mkDefault ["org.pwmt.zathura.desktop"];
          };
        };
      };

      environment.systemPackages =
        if handOffToStylix
        then [pkgs.zathura]
        else [
          (lib.hiPrio zathuraWrapped)
          pkgs.zathura
        ];

      # Open windows, over zathura's D-Bus interface; new ones read the wal cache at launch.
      hydrix.graphical.colorHooks = lib.mkIf (!handOffToStylix) {
        zathura = {
          command = "${zathuraReloadColors}/bin/zathura-reload-colors 2>/dev/null || true";
          init = true;
        };
      };
    })
  ];
}
