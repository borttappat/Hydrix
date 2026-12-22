# CozetteVector Font Profile
#
# Cozette is a bitmap-style vector font: main size 13 at 96 DPI.
{
  config,
  lib,
  ...
}: let
  isActive = config.hydrix.graphical.font._resolvedProfile == "cozette";
in {
  config = lib.mkIf (config.hydrix.graphical.enable && isActive) {
    hydrix.graphical.font = {
      size = lib.mkOverride 1100 13;

      relations = lib.mkOverride 1100 {
        notifications = 1.0;
        launcher = 1.2;
        firefox = 1.2;
        gtk = 1.0;
      };
    };

    hydrix.graphical.lockscreen.font = lib.mkOverride 1100 "CozetteVector";
  };
}
