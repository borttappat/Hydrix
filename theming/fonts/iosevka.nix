# Iosevka Font Profile (default baseline)
#
# Iosevka is the reference font: main size 11 at 96 DPI.
{
  config,
  lib,
  ...
}: let
  isActive = config.hydrix.graphical.font._resolvedProfile == "iosevka";
in {
  config = lib.mkIf (config.hydrix.graphical.enable && isActive) {
    hydrix.graphical.font = {
      size = lib.mkOverride 1100 11;

      relations = lib.mkOverride 1100 {
        bar = 1.28; # floor(11 * 1.28) = 14px
        notifications = 1.0;
        launcher = 1.3;
        firefox = 1.2;
        gtk = 1.0;
      };
    };
  };
}
