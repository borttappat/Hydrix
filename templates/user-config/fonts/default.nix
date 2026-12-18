{ config, lib, ... }:
{
  imports = [ ./iosevka.nix ./tamzen.nix ./cozette.nix ./miracode.nix ./monocraft.nix ];

  config.hydrix.graphical.font.profileMap = {
    "Iosevka" = "iosevka";
    "Tamzen" = "tamzen";
    "tamzen" = "tamzen";
    "CozetteVector" = "cozette";
    "Cozette" = "cozette";
    "JetBrains Mono" = "iosevka";
    "Hack" = "iosevka";
    "Fira Code" = "iosevka";
    "Terminus" = "iosevka";
    "Monocraft" = "monocraft";
    "Miracode" = "miracode";
  };
}
