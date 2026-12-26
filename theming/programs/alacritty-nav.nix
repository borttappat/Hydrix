# Keyboard-only navigation in Alacritty (hydrix.graphical.alacritty.keyboardNav): vi mode,
# jump and copy hints, Ctrl+Shift font size keys, and the key list (`:` in vi mode,
# `hydrix keys`).
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.graphical.alacritty.keyboardNav;

  header = "ALACRITTY VI MODE";
  headerLine = header + lib.fixedWidthString (63 - builtins.stringLength header) " " cfg.viModeKeys;
  keysText =
    headerLine
    + "\n"
    + ''
      ───────────────────────────────────────────────────────────────
      move     h j k l   w b e  W B E   0 ^ $   { }   %
      screen   H M L  top/mid/bottom     g G  top/bottom of history
      scroll   Ctrl+u/d  half page       Ctrl+b/f  page   Ctrl+y/e line
      find     f F t T  char in line, ; , repeat
      search   / ?  forward/back   n N  next/prev   * #  word under cursor
      jump     s  label a line       S  label a word   (type the label)
      select   v  char   V  line   Ctrl+v  block   Alt+v  word
      copy     y  copy selection     Esc  clear selection
      leave    q   i   Ctrl+c        :  this help

      COPY HINTS (normal mode, type the label)
      ───────────────────────────────────────────────────────────────
      Ctrl+Shift+L  line        Ctrl+Shift+P  path     Ctrl+Shift+H  hash
      Ctrl+Shift+I  IP address  Ctrl+Shift+U  URL      Ctrl+Shift+O  open URL

      No counts (5j), no :42, no yy: use s to jump, / to search further up.
    '';
  keysFile = pkgs.writeText "alacritty-keys.txt" keysText;
  # Sized to the text: box-drawing characters are 3 bytes, the width counts columns.
  keyLines = lib.splitString "\n" (lib.removeSuffix "\n" keysText);
  keyColumns = lib.foldl' lib.max 0 (map (l: builtins.stringLength (builtins.replaceStrings ["─"] ["-"] l)) keyLines);
  # The key list in a small window over the terminal (class hydrix-keys: floating,
  # centered); any key closes it.
  showKeys = pkgs.writeShellScript "alacritty-show-keys" ''
    printf '\033[?25l'
    cat ${keysFile}
    read -rsn1
  '';

  fontSizeBind = key: arg: {
    inherit key;
    mods = "Control|Shift";
    command = {
      program = "alacritty-font-size";
      args = [arg];
    };
  };

  viMode = "Vi|~Search";
  # home-manager's alacritty module turns every `\\` in the generated TOML into `\`, so
  # regex backslashes are doubled to survive it.
  escape = lib.replaceStrings ["\\"] ["\\\\"];
  urlRegex = ''(https?://|ftp://|file:|mailto:|ssh:|git://)[^\s<>"{}|\\^`]+'';
  jumpHint = mods: regex: {
    regex = escape regex;
    action = "MoveViModeCursor";
    binding =
      {
        key = "S";
        mode = viMode;
      }
      // lib.optionalAttrs (mods != null) {inherit mods;};
  };
  copyHint = key: regex: {
    regex = escape regex;
    action = "Copy";
    binding = {
      inherit key;
      mods = "Control|Shift";
    };
  };
  keysCmd = {
    run = "${pkgs.coreutils}/bin/cat ${keysFile}";
    description = "Alacritty's keyboard navigation keys";
    usage = ''
      keys                      Alacritty's keyboard keys: vi mode, hints, font size (also `:`
                                in vi mode)
    '';
  };
in {
  config = lib.mkIf (config.hydrix.graphical.enable && cfg.enable) {
    hydrix.cli.commands.keys = lib.mkIf config.hydrix.isHost keysCmd;
    hydrix.vmCli.commands.keys = lib.mkIf (!config.hydrix.isHost) keysCmd;

    hydrix.hyprland.config.windowRules = [
      {
        match.class = "^(hydrix-keys)$";
        float = true;
        center = true;
      }
    ];

    home-manager.users.${config.hydrix.username} = {
      # The old name, for one release. Low priority: a config from an older template installs
      # its own vikeys.
      home.packages = [
        (lib.lowPrio (pkgs.writeShellScriptBin "vikeys" ''
          echo "vikeys is now hydrix keys" >&2
          exec ${pkgs.coreutils}/bin/cat ${keysFile}
        ''))
      ];

      programs.alacritty.settings = {
        keyboard.bindings = [
          (fontSizeBind cfg.fontSizeKeys.up "up")
          (fontSizeBind cfg.fontSizeKeys.down "down")
          (fontSizeBind cfg.fontSizeKeys.reset "reset")
          {
            key = "Q";
            mode = viMode;
            action = "ToggleViMode";
          }
          {
            key = ":";
            mods = "Shift";
            mode = viMode;
            command = {
              program = "alacritty";
              args = [
                "--class"
                "hydrix-keys"
                "--title"
                "alacritty-keys"
                "-o"
                "window.dimensions.columns=${toString (keyColumns + 2)}"
                "-o"
                "window.dimensions.lines=${toString (builtins.length keyLines + 1)}"
                "-e"
                "${showKeys}"
              ];
            };
          }
        ];

        # Setting hints.enabled replaces Alacritty's default URL hint, so it is restated (O).
        hints.enabled = [
          (jumpHint null ''\S.*'')
          (jumpHint "Shift" ''\S+'')
          (copyHint "L" ''\S.*'')
          (copyHint "P" ''(~|\.{1,2})?/[^\s:'"]+'')
          (copyHint "H" "[0-9a-f]{7,64}")
          (copyHint "I" ''[0-9]{1,3}(\.[0-9]{1,3}){3}(:[0-9]+|/[0-9]{1,2})?'')
          (copyHint "U" urlRegex)
          {
            regex = escape urlRegex;
            command = "${pkgs.xdg-utils}/bin/xdg-open";
            post_processing = true;
            mouse.enabled = true;
            binding = {
              key = "O";
              mods = "Control|Shift";
            };
          }
        ];
      };
    };
  };
}
