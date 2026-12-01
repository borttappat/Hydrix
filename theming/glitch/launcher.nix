# hydrix-launcher (Rust, hydrix-ui/launcher/, hydrix.glitch.launcher): replaces wofi as the menu
# behind Hydrix's hydrix-menu (wofi-launcher on $mod+D / $mod+Shift+D, vm-launch,
# vm-select, focus-wofi, the encrypted VM unlock prompt). Text only, drawn like
# the wofi style (translucent panel, accent selection). It glitches and fades in
# like the Plymouth title, taking input from the start, and glitches out while
# it fades on Escape or a choice.
#
# Sizes come from the same options the wofi style used (font relation `wofi`,
# ui.rofiWidth/rofiHeight, panelRadius, shadow strength); opacity from
# ui.opacity.overlayOverrides.launcher, else wofi's;
# colors from wal at every open (color0/color7/color4). Glitch timing from
# hydrix.glitch (frames held frameMs, in 20 ms ticks).
#
# Font: the wofi font family (familyOverrides.wofi, else the main family),
# found with fc-match at each open. Only scalable fonts render; a bitmap family
# falls back to Iosevka.
{
  config,
  lib,
  pkgs,
  ...
}: let
  font = config.hydrix.graphical.font;
  ui = config.hydrix.graphical.ui;
  sc = config.hydrix.graphical.scaling.computed;

  cfg = config.hydrix.glitch;
  pkg = pkgs.callPackage ./hydrix-ui/package.nix {};

  family = font.familyOverrides.wofi or font.family;
  fallbackFont = "${pkgs.iosevka}/share/fonts/truetype/Iosevka-Regular.ttf";
  # Same size as the wofi style: base x relation, at least 11px.
  fontSize = lib.max 11 (builtins.floor (font.size * (font.relations.wofi or 1.0)));
  # scaling.computed.shadow {blur = 2; alpha = 0.9;}, as numbers.
  shadowOn = ui.shadow.enable && ui.shadow.strength > 0;
  shadowBlur =
    if shadowOn
    then
      (sc.shadow {
        blur = 2;
        alpha = 0.9;
      }).room
    else 0;
  shadowAlpha =
    if shadowOn
    then lib.min 1.0 (0.9 * ui.shadow.strength)
    else 0;
  opacity = let
    o = ui.opacity;
  in
    o.overlayOverrides.launcher or o.overlayOverrides.wofi or o.overlay;
  frameTicks = lib.max 1 (cfg.frameMs / 20);

  args = lib.escapeShellArgs [
    "--font-size"
    (toString fontSize)
    "--width"
    (toString ui.rofiWidth)
    "--height"
    (toString ui.rofiHeight)
    "--radius"
    (toString sc.panelRadius)
    "--shadow-blur"
    (toString shadowBlur)
    "--shadow-alpha"
    (toString shadowAlpha)
    "--opacity"
    (toString opacity)
    "--frames"
    (toString cfg.launcher.openFrames)
    "--close-frames"
    (toString cfg.launcher.closeFrames)
    "--frame-ticks"
    (toString frameTicks)
    "--strength"
    (toString cfg.launcher.strength)
    "--terminal"
    config.hydrix.terminal
    # background, foreground, accent while no wal palette exists
    "--colors"
    "#0c0c0c,#d8dee9,#7aa2f7"
  ];

  launcher = pkgs.writeShellScriptBin "hydrix-launcher" ''
    found=$(${pkgs.fontconfig}/bin/fc-match -f '%{file}\n%{scalable}' ${lib.escapeShellArg "${family}:style=Regular"})
    file=''${found%%$'\n'*}
    if [ "''${found#*$'\n'}" != True ] || [ ! -f "$file" ]; then
      echo "hydrix-launcher: ${family} is not a scalable font, using Iosevka" >&2
      file=${fallbackFont}
    fi
    exec ${pkg}/bin/hydrix-launcher --font "$file" ${args} "$@"
  '';
in {
  config = lib.mkIf (cfg.enable && cfg.launcher.enable && config.hydrix.graphical.enable && config.hydrix.hyprland.enable) {
    # Below a user's lib.mkDefault (see default.nix, `derived`).
    hydrix.graphical.ui.launcher.menu = lib.mkOverride 1200 "${launcher}/bin/hydrix-launcher";
    environment.systemPackages = [launcher];
  };
}
