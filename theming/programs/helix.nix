# Helix Editor - Framework Integration (options: theming/options.nix, hydrix.graphical.helix.*)
#
# Provides:
#   - Configurable package (pkgs.helix by default, or pkgs.evil-helix)
#   - Dynamic wal-blended `base16_subtle` theme regenerated on hx launch and wal color changes
#   - Writable ~/.config/helix/config.toml activation when configText is set
{
  config,
  options,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.graphical.helix;
  username = config.hydrix.username;

  helixTheme = pkgs.writeText "helix-base16_subtle.toml" ''
    # base16_default with a statusline that sits on the terminal background.
    inherits = "base16_default"

    # wal color4, so the statusline does not blend into gray comments and text.
    "ui.statusline" = { fg = "blue" }
    "ui.statusline.inactive" = { fg = "blue", modifiers = ["dim"] }

    # Space/g/... key help: plain like the pickers, not the reversed ui.popup block.
    "ui.popup.info" = {}
    "ui.menu" = {}
    "ui.help" = {}

    # Gutter and line numbers without base16's black block.
    "ui.gutter" = {}
    "ui.linenr" = { fg = "gray" }
    "ui.linenr.selected" = { fg = "white", modifiers = ["bold"] }

    # Tab markers, faded below the text.
    "ui.virtual.whitespace" = { fg = "gray", modifiers = ["dim"] }
  '';

  helixWalTheme = pkgs.writeShellScript "helix-wal-theme" ''
    themes="''${XDG_CONFIG_HOME:-$HOME/.config}/helix/themes"
    wal="$HOME/.cache/wal/colors.json"
    sel=gray
    hex='^#[0-9a-fA-F]{6}$'
    if [ -r "$wal" ]; then
      c0=$(${pkgs.jq}/bin/jq -r '.colors.color0 // empty' "$wal" 2>/dev/null)
      c8=$(${pkgs.jq}/bin/jq -r '.colors.color8 // empty' "$wal" 2>/dev/null)
      if [[ $c0 =~ $hex && $c8 =~ $hex ]]; then
        sel="#"
        for i in 1 3 5; do
          a=$((16#''${c0:i:2})) b=$((16#''${c8:i:2}))
          sel+=$(printf %02x $((a + (b - a) * 30 / 100)))
        done
      fi
    fi
    if mkdir -p "$themes" && tmp=$(mktemp "$themes/.base16_subtle.XXXXXX"); then
      {
        cat ${helixTheme}
        printf '\n"ui.selection" = { bg = "%s" }\n"ui.selection.primary" = { bg = "%s" }\n' "$sel" "$sel"
      } > "$tmp" && mv -f "$tmp" "$themes/base16_subtle.toml" || rm -f "$tmp"
    fi
  '';

  hx = pkgs.writeShellScript "hx" ''
    ${helixWalTheme}
    exec ${cfg.package}/bin/hx "$@"
  '';

  wrappedPkg =
    if cfg.walTheme.enable
    then
      pkgs.symlinkJoin {
        name = "${cfg.package.pname or "helix"}-wal";
        paths = [cfg.package];
        postBuild = "ln -sf ${hx} $out/bin/hx";
      }
    else cfg.package;

  configFile =
    if cfg.configText != null
    then pkgs.writeText "helix-config.toml" cfg.configText
    else null;
in {
  config = lib.mkIf (config.hydrix.graphical.enable && cfg.enable) {
    environment.systemPackages = [wrappedPkg];

    home-manager.users.${username} = {lib, ...}: {
      hydrix.configFiles.files = lib.mkIf (configFile != null) {
        ".config/helix/config.toml" = {
          source = configFile;
          # A config's own configText is not Hydrix's version: forks compare with the default.
          hydrixSource = pkgs.writeText "helix-config.toml" options.hydrix.graphical.helix.configText.default;
          app = "helix";
        };
      };

      systemd.user.services.helix-wal-theme = lib.mkIf cfg.walTheme.enable {
        Unit.Description = "Regenerate the Helix theme from wal colors";
        Service = {
          Type = "oneshot";
          ExecStart = "${helixWalTheme}";
        };
      };
      systemd.user.paths.helix-wal-theme = lib.mkIf cfg.walTheme.enable {
        Unit.Description = "Watch wal colors for the Helix theme";
        Path.PathChanged = "%h/.cache/wal/colors.json";
        Install.WantedBy = ["default.target"];
      };
    };
  };
}
