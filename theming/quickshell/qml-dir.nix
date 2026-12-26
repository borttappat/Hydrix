# One QuickShell module's QML directory: its files from ./modules.nix, in three layers.
#   1. Hydrix's copy of each file (./qml).
#   2. hydrix.quickshell.overrideDir (the whole-suite overlay, `hydrix fork quickshell`):
#      only the module's own file names are taken from it.
#   3. hydrix.quickshell.<module>.overrideDir (`hydrix fork quickshell-<module>`): every file
#      in it, so a fork can also add files. A file deleted from the fork falls back to 2 or 1.
# Then config.json, which the module generates.
{
  config,
  lib,
  pkgs,
}: module: configJson: let
  files = (import ./modules.nix).${module};
  suiteDir = config.hydrix.quickshell.overrideDir;
  moduleDir = config.hydrix.quickshell.${module}.overrideDir;
in
  pkgs.runCommand "hydrix-quickshell-${module}" {} ''
    for f in ${lib.escapeShellArgs files}; do
      mkdir -p "$out/$(dirname "$f")"
      cp ${./qml}/"$f" "$out/$f"
      ${lib.optionalString (suiteDir != null) ''
      if [ -f "${suiteDir}/$f" ]; then cp -f "${suiteDir}/$f" "$out/$f"; fi
    ''}
    done
    ${lib.optionalString (moduleDir != null) ''
      cp -rf --no-preserve=mode,ownership "${moduleDir}/." "$out/"
    ''}
    cp -f ${configJson} "$out/config.json"
  ''
