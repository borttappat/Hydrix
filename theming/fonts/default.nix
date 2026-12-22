# Font Profile Loader
#
# Auto-selects a font profile based on font.family (hydrix.graphical.font.profileMap).
# Each profile (<name>.nix here) provides per-app sizes, family overrides and UI
# adjustments one step below lib.mkDefault, so any value a config sets wins.
#
# To add a font: a profile module of your own that checks _resolvedProfile, plus its
# family in profileMap.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.graphical;

  # Map font family names to profile names (populated by hydrix.graphical.font.profileMap option)
  familyToProfile = cfg.font.profileMap;

  effectiveProfile =
    if cfg.font.profile != null
    then cfg.font.profile
    else familyToProfile.${cfg.font.family} or "iosevka";
in {
  imports = [./iosevka.nix ./tamzen.nix ./cozette.nix ./miracode.nix ./monocraft.nix];

  # Options defined here rather than in modules/options.nix because they
  # are internal to the font profile subsystem
  options.hydrix.graphical.font.profile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = ''
      Font profile name. Auto-detected from font.family if null.
      Profiles provide per-app font sizes, family overrides, and UI adjustments.
      User config in machines/<serial>.nix overrides profile defaults.
    '';
  };

  options.hydrix.graphical.font._resolvedProfile = lib.mkOption {
    type = lib.types.str;
    readOnly = true;
    default = effectiveProfile;
    internal = true;
  };
}
