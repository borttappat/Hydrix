# The boot font of GRUB and Plymouth, from fontPackage/fontName/fontFileNames
# (boot-font.py). With fontFileNames null, fc-scan finds the family's Regular and
# Bold faces in fontPackage, falling back to Iosevka when the package has no
# scalable face of it; otherwise the two named files are used. Both copies are
# renamed to fontName, the name GRUB's theme and Plymouth look them up by.
{
  lib,
  pkgs,
}: {
  package,
  family,
  fileNames,
}: let
  font =
    pkgs.runCommand "hydrix-boot-font" {
      nativeBuildInputs = [pkgs.fontconfig (pkgs.python3.withPackages (p: [p.fonttools]))];
      FONTCONFIG_FILE = pkgs.makeFontsConf {fontDirectories = [];};
    } ''
      export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR
      python3 ${./boot-font.py} ${
        if fileNames == null
        then lib.escapeShellArgs ["scan" family (placeholder "out") package "Iosevka" pkgs.iosevka-normal]
        else
          lib.escapeShellArgs [
            "files"
            family
            (placeholder "out")
            "${package}/share/fonts/truetype/${fileNames.regular}"
            "${package}/share/fonts/truetype/${fileNames.bold}"
          ]
      }
    '';
in {
  package = font;
  regular = "${font}/share/fonts/truetype/boot-Regular.ttf";
  bold = "${font}/share/fonts/truetype/boot-Bold.ttf";
  report = "${font}/share/hydrix/boot-font.txt";
}
