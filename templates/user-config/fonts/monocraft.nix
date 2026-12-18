{
  config,
  lib,
  ...
}: let
  isActive = config.hydrix.graphical.font._resolvedProfile == "monocraft";
in {
  config = lib.mkIf (config.hydrix.graphical.enable && isActive) {
    hydrix.graphical.font = {
      size = lib.mkDefault 12; # Main size at 96 DPI

      relations = lib.mkDefault {
        launcher = 1.2;
        notifications = 1.0;
        firefox = 1.2;
        gtk = 1.0;
      };

      familyOverrides = lib.mkDefault {};
    };
  };
}
