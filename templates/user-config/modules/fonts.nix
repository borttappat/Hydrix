{ config, lib, pkgs, ... }:
let
  # Iosevka in its normal width, every weight and slant: the Extended width is the
  # other half of the package and unused. The files are copied out, so the full
  # package is only needed to build this, not kept in the closure.
  iosevkaNormal = pkgs.runCommand "iosevka-normal-${pkgs.iosevka.version}" {} ''
    mkdir -p $out/share/fonts/truetype
    for f in ${pkgs.iosevka}/share/fonts/truetype/Iosevka-*.ttf; do
      case "''${f##*/}" in
        Iosevka-Extended*) ;;
        *) cp "$f" $out/share/fonts/truetype/ ;;
      esac
    done
  '';
in
{
  imports = [ ../fonts ];

  hydrix.graphical.font = {

    # ─── Font packages ─────────────────────────────────────────────────
    # Packages installed on the host graphical environment.
    packages = with pkgs; [ iosevkaNormal cozette tamzen monocraft miracode ];

    # Map font family names → nix packages (used by Stylix for rendering)
    packageMap = with pkgs; {
      "Iosevka"        = iosevkaNormal;
      "JetBrains Mono" = jetbrains-mono;
      "Hack"           = hack-font;
      "Tamzen"         = tamzen;
      "CozetteVector"  = cozette;
      "Cozette"        = cozette;
      "Terminus"       = terminus_font;
      "Fira Code"      = fira-code;
      "Monocraft"      = monocraft;
      "Miracode"       = miracode;
    };

    # Always-installed packages (emoji, serif fallbacks)
    extraPackages = with pkgs; [ dejavu_fonts noto-fonts-color-emoji ];

    # Packages installed in microVMs
    vmPackages = with pkgs; [ iosevkaNormal tamzen scientifica gohufont font-awesome noto-fonts noto-fonts-color-emoji ];

    # ─── Font family and size ──────────────────────────────────────────
    # Set here for a shared default across all machines, or override per
    # machine in machines/<serial>.nix with plain assignment.
    # Note: Firefox reads user.js/userChrome.css only at startup, so restart
    # open Firefox windows after rebuilding a font change (pywalfox colors still
    # update live).
    #
    # family = lib.mkDefault "Iosevka";   # Must be a key in packageMap above
    # size   = lib.mkDefault 10;          # Base size at 96 DPI (supports decimals)

    # ─── Per-app size multipliers ──────────────────────────────────────
    # Final size = base × relation (alacritty uses base size or overrides.alacritty).
    # Override individual apps without changing the base size.
    #
    # relations = lib.mkDefault {
    #   launcher  = 1.0;
    #   notifications = 1.0;
    #   firefox   = 1.2;
    #   gtk       = 1.0;
    # };

    # ─── Per-app font family overrides ────────────────────────────────
    # Use a different font for specific apps while keeping the main family elsewhere.
    #
    # familyOverrides = lib.mkDefault {
    #   launcher = "Tamzen";
    #   glitch = "CozetteVector";  # glitch titles: workspace names, notifications,
    #                              # LOGIN/LOCKED, lock and SDDM clock; scalable
    #                              # fonts only, a bitmap one falls back to the splash's
    # };

    # ─── Fixed size overrides (bypass DPI scaling) ─────────────────────
    # Pins an app to an exact pixel size regardless of DPI or relations.
    # Useful for bitmap fonts that only render well at specific sizes.
    #
    # overrides = lib.mkDefault {
    #   alacritty = 10.5;
    # };
  };
}
