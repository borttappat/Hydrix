# hydrix.greetd was removed (2026-12-20); SDDM (hydrix.sddm) is Hydrix's login manager.
# Old settings still evaluate, with a warning; enabling it is an error.
{
  config,
  lib,
  options,
  ...
}: let
  opt = options.hydrix.greetd;
  enabled = opt.isDefined && (config.hydrix.greetd.enable or false);
in {
  options.hydrix.greetd = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    visible = false;
    description = "Removed: SDDM (hydrix.sddm) is Hydrix's login manager.";
  };

  config = {
    warnings = lib.optional (opt.isDefined && !enabled) "hydrix.greetd was removed (SDDM is Hydrix's login manager): delete modules/greetd.nix, its import in flake.nix and any hydrix.greetd settings.";
    assertions = [
      {
        assertion = !enabled;
        message = "hydrix.greetd was removed: set hydrix.sddm.enable = true (or use services.greetd directly with hydrix.sddm.enable = false).";
      }
    ];
  };
}
