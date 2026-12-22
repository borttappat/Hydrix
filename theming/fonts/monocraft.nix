{
  config,
  lib,
  ...
}: let
  isActive = config.hydrix.graphical.font._resolvedProfile == "monocraft";
in {
  config = lib.mkIf (config.hydrix.graphical.enable && isActive) {
    hydrix.graphical.font = {
      size = lib.mkOverride 1100 12; # Main size at 96 DPI

      relations = lib.mkOverride 1100 {
        launcher = 1.2;
        notifications = 1.0;
        firefox = 1.2;
        gtk = 1.0;
      };

      familyOverrides = lib.mkOverride 1100 {};
    };
  };
}
