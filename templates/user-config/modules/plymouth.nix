# Hydrix Plymouth boot animation, mirrors the GRUB theme (same title, colors).
# Option declarations + implementation live in the framework
# (theming/boot/plymouth.nix), this file just sets values.
{ config, lib, pkgs, ... }:
{
  hydrix.plymouth = {
    enable = lib.mkDefault true;
    # Reuse the trimmed Iosevka package from modules/fonts.nix instead of pulling full pkgs.iosevka.
    fontPackage = lib.mkDefault config.hydrix.graphical.font.packageMap."Iosevka";
    showMessages = lib.mkDefault true;  # Show systemd boot messages scrolling during boot
    # followWal = lib.mkDefault true;  # DEFAULT: false - follow runtime wal colors, restore-colorscheme reverts
    # showShutdownMessages = lib.mkDefault true;  # DEFAULT: follows showMessages
    # preview = lib.mkDefault false;  # DEFAULT: false - adds hydrix-plymouth-preview (splash in an XWayland window, no root/TTY)
    # fontSize = lib.mkDefault 18;  # DEFAULT: 18 — match hydrix.grub.theme.fontSize
    # messageMargin = lib.mkDefault 0.01;  # DEFAULT: 0.01 - message gap from left/right/top edges (fraction of screen height)
    # titleScale = lib.mkDefault 1.0;  # DEFAULT: 1.0 - title size relative to the GRUB title
    # barToBottom = lib.mkDefault false;  # DEFAULT: false - progress bar runs down to the bottom screen edge

    # Optional background logo (Braille/ASCII art text file or image):
    # backgroundLogo = {
    #   file = ../assets/logo.txt;           # DEFAULT: null
    #   position = lib.mkDefault "right";    # DEFAULT: "right" (clear of logs) or "center"
    #   overflowRight = lib.mkDefault 0.0;   # DEFAULT: 0.0 - fraction cropped off the right edge
    #   scale = lib.mkDefault 0.72;          # DEFAULT: 0.72 - height fraction of screen
    #   opacity = lib.mkDefault 0.22;        # DEFAULT: 0.22 - unfilled logo opacity
    #   color = lib.mkDefault "accent";      # DEFAULT: "accent" - unfilled color slot
    #   progress = {
    #     enable = lib.mkDefault true;       # DEFAULT: true - fill logo gradually as loading indicator
    #     replaceBar = lib.mkDefault true;   # DEFAULT: true - hide the vertical edge progress bar
    #     direction = lib.mkDefault "bottom-up"; # DEFAULT: "bottom-up" or "top-down"
    #     fillColor = lib.mkDefault "accent";    # DEFAULT: "accent" - matches title (follows followWal)
    #     fillOpacity = lib.mkDefault 1.0;       # DEFAULT: 1.0
    #   };
    #   glitch = {
    #     enable = lib.mkDefault true;       # DEFAULT: true - bursts via hydrix-glitch frames-raw
    #     syncWithTitle = lib.mkDefault false; # DEFAULT: false - independent slower timer
    #     gap.minMs = lib.mkDefault 2000;
    #     gap.maxMs = lib.mkDefault 5000;
    #     unit = lib.mkDefault 90;
    #   };
    # };

    # title = "HYDRIX";
    # colors = {
    #   bg           = "#000000";
    #   accent       = "#05AF5A";
    #   accentBright = "#00FF80";
    #   fg           = "#dfdfdf";
    #   error        = "#FF4444";  # fixed red, not colorscheme-derived
    #   # Boot message colors, DEFAULT: from the colorscheme
    #   ok           = "#08B860";  # [  OK  ] tag (color2)
    #   warn         = "#02D66C";  # [DEPEND] tag, [ *** ] ticker (color3)
    #   highlight    = "#00FA7D";  # unit descriptions (color4)
    #   dim          = "#9c9c9c";  # Starting lines, durations (color8)
    # };
  };
}
