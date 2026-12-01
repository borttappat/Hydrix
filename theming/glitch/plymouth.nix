# Glitch bursts on the Plymouth title (hydrix.glitch.splash; none with bursts =
# false: the plain splash), in the splash's own
# colors (wal's while a wal scheme is active). It leaves theming/boot/plymouth.nix
# as it is and patches what that renders, with plymouth-glitch.py:
#   - build time: the declared theme plus glitch frames and a patched
#     hydrix.script replace the theme files in the initrd
#   - runtime (followWal): after the boot-theme sync services
#     (theming/boot/runtime-colors.nix) render the theme, the same patch runs on
#     what they wrote, and the initrd overlay GRUB loads is repacked from it
# Fallback boots without Plymouth and without that overlay, so a broken splash
# never blocks it.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.glitch;
  ply = config.hydrix.plymouth;

  # The splash refreshes 50 times a second: frameMs in 20 ms ticks.
  hold = lib.max 1 (cfg.frameMs / 20);
  ticks = ms: toString (ms / 20);

  # Ghosts in highlight and warn, corrupted blocks in accentBright and
  # highlight: the slots the splash uses for its messages.
  declaredColors = with ply.colors; [highlight warn accentBright highlight];
  walSlots = ["color4" "color3" "color2" "color4"];

  python = pkgs.python3.withPackages (ps: [ps.pillow]);
  glitchCmd = dir: colors: ''
    ${python}/bin/python3 -I ${./plymouth-glitch.py} ${dir} \
      ${toString cfg.frames} ${toString hold} ${ticks cfg.gap.minMs} ${ticks (lib.max 0 (cfg.gap.maxMs - cfg.gap.minMs))} ${colors}
  '';

  patched = pkgs.runCommand "hydrix-plymouth-glitch" {} ''
    cp -r ${ply.declaredFiles} $out
    chmod -R u+w $out
    ${glitchCmd "$out" (lib.escapeShellArgs declaredColors)}
  '';
  themeFiles = ["hydrix.script"] ++ map (i: "glitch-${toString i}.png") (lib.range 1 cfg.frames);

  # runtime-colors.nix's own paths and condition.
  followWal = ply.followWal && config.boot.loader.grub.enable;
  wal = "${config.users.users.${config.hydrix.username}.home}/.cache/wal";
  stage = "/var/lib/hydrix-boot-theme/plymouth";
  overlay = "/boot/hydrix/plymouth.cpio";

  sync = pkgs.writeShellScript "hydrix-plymouth-glitch-sync" ''
    set -euo pipefail
    PATH=${lib.makeBinPath [pkgs.coreutils pkgs.findutils pkgs.jq pkgs.cpio]}
    [ -f ${stage}/hydrix.script ] || exit 0

    colors=(${lib.escapeShellArgs declaredColors})
    if [ -f ${wal}/.active ] && [ -f ${wal}/colors.json ]; then
      colors=()
      for slot in ${toString walSlots}; do
        # colors.json is user-writable and this runs as root: plain hex only.
        v=$(jq -r ".colors.$slot // empty" ${wal}/colors.json)
        [[ $v =~ ^#[0-9a-fA-F]{6}$ ]] || { echo "invalid wal color for $slot: '$v'" >&2; exit 1; }
        colors+=("$v")
      done
    fi
    ${glitchCmd stage ''"''${colors[@]}"''}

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
