# Glitch bursts on the Plymouth title (hydrix.glitch.splash; none with bursts =
# false: the plain splash), rendered by the same Rust `hydrix-glitch frames`
# binary used by SDDM, hyprlock and the desktop overlay (no Python or Pillow).
#
#   - build time: `hydrix-glitch frames` renders `title.png` and
#     `title-glitch-1..N.png` into the declared theme directory for the initrd
#   - runtime (followWal): after the boot-theme sync services
#     (theming/boot/runtime-colors.nix) render the theme, `hydrix-glitch frames`
#     re-renders the title and glitch frames from ~/.cache/wal/colors.json and
#     repacks the initrd overlay GRUB loads
#
# `theming/boot/plymouth.nix` embeds the `glitch_cb()` playback block directly
# in `hydrix.script` when splash glitching is enabled. Fallback boots without
# Plymouth and without the overlay, so a broken splash never blocks it.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  ply = config.hydrix.plymouth;

  pkg = pkgs.callPackage ./hydrix-ui/package.nix {};
  fontBold = "${ply.fontPackage}/share/fonts/truetype/${ply.fontFileNames.bold}";
  titleSize = builtins.floor (ply.fontSize * 1.6 * ply.titleScale);
  kerningEm = toString (6.0 / titleSize);

  # Declared splash colors (text, split, split2, block, block2).
  # While wal is active, `hydrix-glitch frames --wal-dir` substitutes
  # color1, color4, color3, color2, color4 directly.
  declaredColors = with ply.colors;
    lib.concatStringsSep "," [accent highlight warn accentBright highlight];

  glitchCmd = dir: walDir: ''
    ${pkg}/bin/hydrix-glitch frames ${lib.escapeShellArgs [
      "--font"
      fontBold
      "--height"
      (toString titleSize)
      "--kerning-em"
      kerningEm
      "--frames"
      (toString cfg.frames)
      "--bursts"
      "on"
      "--colors"
      declaredColors
      "--wal-dir"
      walDir
    ]} "${dir}/title" ${lib.escapeShellArg ply.title}
  '';

  patched = pkgs.runCommand "hydrix-plymouth-glitch" {} ''
    cp -r ${ply.declaredFiles} $out
    chmod -R u+w $out
    ${glitchCmd "$out" "/nonexistent"}
  '';
  themeFiles = ["title.png"] ++ map (i: "title-glitch-${toString i}.png") (lib.range 1 cfg.frames);

  # runtime-colors.nix's own paths and condition.
  followWal = ply.followWal && config.boot.loader.grub.enable;
  wal = "${config.users.users.${config.hydrix.username}.home}/.cache/wal";
  stage = "/var/lib/hydrix-boot-theme/plymouth";
  overlay = "/boot/hydrix/plymouth.cpio";

  sync = pkgs.writeShellScript "hydrix-plymouth-glitch-sync" ''
    set -euo pipefail
    PATH=${lib.makeBinPath [pkgs.coreutils pkgs.findutils pkgs.cpio]}
    [ -f ${stage}/hydrix.script ] || exit 0

    ${glitchCmd stage wal}

    if [ -f ${overlay} ]; then
      work=$(mktemp -d)
      trap 'rm -rf "$work"' EXIT
      mkdir -p "$work/etc"
      cp -r ${stage} "$work/etc/hydrix-plymouth"
      (cd "$work" && find etc -type f | cpio -o -H newc -R 0:0 --quiet) > ${overlay}.new
      mv ${overlay}.new ${overlay}
    fi
    echo "Plymouth glitch: applied"
  '';
in {
  config = lib.mkIf (cfg.enable && cfg.bursts && cfg.splash.enable && ply.enable) {
    boot.initrd.systemd.contents =
      lib.genAttrs (map (f: "/etc/hydrix-plymouth/${f}") themeFiles)
      (path: {source = lib.mkForce "${patched}/${baseNameOf path}";});

    # Stage 2 (shutdown splash): with followWal it reads the synced stage dir.
    environment.etc."hydrix-plymouth".source = lib.mkIf (!followWal) (lib.mkForce patched);

    systemd.services =
      lib.mkIf followWal (lib.genAttrs ["hydrix-boot-theme" "hydrix-boot-theme-init"]
        (_: {serviceConfig.ExecStartPost = [sync];}));
  };
}
