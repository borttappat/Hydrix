# Fonts: the family's package (hydrix.graphical.font.package), the DejaVu and emoji
# fallbacks and extraPackages, on the host and in every VM with the graphical
# environment. Every size follows hydrix.graphical.font.size (theming/options.nix).
{
  config,
  lib,
  pkgs,
  ...
}: let
  font = config.hydrix.graphical.font;
in {
  imports = [./font-try.nix];

  config = lib.mkIf config.hydrix.graphical.enable {
    fonts.packages =
      lib.optional (font.package != null) font.package
      ++ [pkgs.dejavu_fonts pkgs.noto-fonts-color-emoji]
      ++ font.extraPackages;
  };
}
