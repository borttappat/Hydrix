# Tamzen Font Profile
#
# Tamzen is a bitmap font: main size 13 at 96 DPI.
# Per-app relations scale from there. DPI scaling applies on top.
{
  config,
  lib,
  ...
}: let
  isActive = config.hydrix.graphical.font._resolvedProfile == "tamzen";
in {
  config = lib.mkIf (config.hydrix.graphical.enable && isActive) {
    hydrix.graphical.font = {
      # Main size: the base all relations scale from
      size = lib.mkOverride 1100 13;

      relations = lib.mkOverride 1100 {
        notifications = 0.75;
        launcher = 1.2;
        firefox = 1.3;
        gtk = 1.0;
      };

      familyOverrides = lib.mkOverride 1100 {};
    };

    # Bitmap fonts don't work for lockscreen (ImageMagick)
    hydrix.graphical.lockscreen.font = lib.mkOverride 1100 "CozetteVector";
  };
}
