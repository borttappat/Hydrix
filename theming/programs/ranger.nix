# ranger, the default file manager (hydrix.fileManager = "ranger"; Mod+Shift+F, the files
# popup): themed previews and editable config files. Settings, mappings and rifle rules come
# from programs.ranger in the config.
#
# Previews follow the terminal's 16 (wal) colors: ranger's scope.sh asks highlight and
# pygmentize for 256-color output whenever the terminal supports it, and colors 16-255 are
# xterm's fixed palette, which wal never sets. Images preview as text through chafa.
{
  config,
  lib,
  pkgs,
  ...
}: {
  config = lib.mkIf (config.hydrix.graphical.enable && config.hydrix.fileManager == "ranger") {
    home-manager.users.${config.hydrix.username} = {lib, ...} @ hmArgs: let
      # home-manager writes rifle.conf only when the config has rifle rules.
      hasRifle = hmArgs.config.programs.ranger.rifle != [];
      scope = pkgs.runCommand "ranger-scope.sh" {} ''
        cp ${hmArgs.config.programs.ranger.package}/share/doc/ranger/config/scope.sh $out
        chmod +w $out
        substituteInPlace $out \
          --replace-fail \
            '# img2txt --gamma=0.6 --width="''${PV_WIDTH}" -- "''${FILE_PATH}" && exit 4' \
            '${pkgs.chafa}/bin/chafa --format symbols --colors 256 --polite on --animate off --size "''${PV_WIDTH}x''${PV_HEIGHT}" -- "''${FILE_PATH}" && exit 0' \
          --replace-fail \
            'if [[ "$( tput colors )" -ge 256 ]]; then' \
            'if false; then' \
          --replace-fail \
            'env COLORTERM=8bit bat --color=always --style="''${BAT_STYLE}" \' \
            'env COLORTERM=8bit ${pkgs.bat}/bin/bat --theme=ansi --color=always --style="''${BAT_STYLE}" \'
        chmod +x $out
      '';
    in {
      programs.ranger.enable = lib.mkDefault true;

      # After the config's own settings in rc.conf, so previews always use the script below.
      programs.ranger.extraConfig = lib.mkAfter ''
        set use_preview_script true
        set preview_script ~/.config/ranger/scope.sh
      '';

      # rc.conf and rifle.conf as plain files, editable between rebuilds (rebuild restores them).
      xdg.configFile."ranger/rc.conf".enable = lib.mkForce false;
      xdg.configFile."ranger/rifle.conf" = lib.mkIf hasRifle {enable = lib.mkForce false;};

      hydrix.configFiles.files =
        {
          ".config/ranger/rc.conf" = {
            source = hmArgs.config.xdg.configFile."ranger/rc.conf".source;
            app = "ranger";
          };
          ".config/ranger/scope.sh" = {
            source = scope;
            app = "ranger";
            executable = true;
          };
        }
        // lib.optionalAttrs hasRifle {
          ".config/ranger/rifle.conf" = {
            source = hmArgs.config.xdg.configFile."ranger/rifle.conf".source;
            app = "ranger";
          };
        };
    };
  };
}
