# zellij multiplexer, themed from wal colors.
#
# ~/.config/zellij/config.kdl is a managed config file (hydrix.zellij.configText, through
# hydrix.configFiles: edits kept as .bak, forkable). zellij loads its theme once at session
# start and has no live reload, so zellij-apply-colors writes the `hydrix` theme the config
# names to ~/.config/zellij/themes/hydrix.kdl from ~/.cache/wal/colors.json, and
# refresh-colors calls it on every colorscheme change. Both `zellij` and `zj` read them;
# `zj` additionally restarts its `main` session when the config or theme changed,
# so a running server repaints (a live session otherwise keeps its start-time
# theme). Enable with hydrix.zellij.enable; the impl is gated on graphical too.
{
  config,
  options,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.zellij;
  username = config.hydrix.username;

  # The theme only: config.kdl (hydrix.zellij.configText) names it.
  applyColors = pkgs.writeShellScriptBin "zellij-apply-colors" ''
    set -eu
    out="$HOME/.config/zellij/themes/hydrix.kdl"
    wal="$HOME/.cache/wal/colors.json"
    [ -f "$wal" ] || exit 0
    theme=$(${pkgs.jq}/bin/jq -r '
        .special as $s | .colors as $c |
        "    bg \"\($s.background // $c.color0)\"",
        "    fg \"\($s.foreground // $c.color7)\"",
        "    black \"\($c.color0)\"",
        "    red \"\($c.color1)\"",
        "    green \"\($c.color2)\"",
        "    yellow \"\($c.color3)\"",
        "    blue \"\($c.color4)\"",
        "    magenta \"\($c.color5)\"",
        "    cyan \"\($c.color6)\"",
        "    white \"\($c.color7)\"",
        "    orange \"\($c.color3)\""
      ' "$wal")
    mkdir -p "$(dirname "$out")"
    tmp=$(${pkgs.coreutils}/bin/mktemp)
    printf 'themes {\n  hydrix {\n%s\n  }\n}\n' "$theme" > "$tmp"
    ${pkgs.coreutils}/bin/install -m 0644 "$tmp" "$out"
    ${pkgs.coreutils}/bin/rm -f "$tmp"
  '';

  zj = pkgs.writeShellScriptBin "zj" ''
    set -eu
    ${applyColors}/bin/zellij-apply-colors || true
    stamp="$HOME/.cache/zellij/.theme-hash"
    new=$(${pkgs.coreutils}/bin/cat "$HOME/.config/zellij/config.kdl" "$HOME/.config/zellij/themes/hydrix.kdl" 2>/dev/null | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d' ' -f1 || true)
    if [ -n "$new" ] && [ "$new" != "$(${pkgs.coreutils}/bin/cat "$stamp" 2>/dev/null || true)" ]; then
      ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$stamp")"
      ${pkgs.zellij}/bin/zellij kill-session main >/dev/null 2>&1 || true
      printf '%s' "$new" > "$stamp"
    fi
    exec ${pkgs.zellij}/bin/zellij attach --create main
  '';
in {
  config = lib.mkIf (cfg.enable && config.hydrix.graphical.enable) {
    environment.systemPackages = [pkgs.zellij pkgs.wl-clipboard zj];
    hydrix.graphical.colorHooks.zellij.command = "${applyColors}/bin/zellij-apply-colors 2>/dev/null || true";

    # The theme on activation so the first launch is themed; refresh-colors rewrites it on
    # every colorscheme change. Function form so `lib` here is home-manager's (lib.hm.dag).
    home-manager.users.${username} = {lib, ...}: {
      hydrix.configFiles.files.".config/zellij/config.kdl" = {
        source = pkgs.writeText "zellij-config.kdl" cfg.configText;
        hydrixSource = pkgs.writeText "zellij-config.kdl" options.hydrix.zellij.configText.default;
        app = "zellij";
      };

      home.activation.zellijTheme = lib.hm.dag.entryAfter ["writeBoundary"] ''
        ${applyColors}/bin/zellij-apply-colors || true
      '';
    };
  };
}
