# Starship prompt for fish (hydrix.graphical.starship): the package, its full init script
# generated at build time, and starship.config as a writable ~/.config/starship.toml.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.graphical.starship;
  starshipToml = pkgs.writeText "starship.toml" cfg.config;
in {
  config = lib.mkIf (config.hydrix.graphical.enable && cfg.enable) {
    environment.systemPackages = [pkgs.starship];

    home-manager.users.${config.hydrix.username} = {lib, ...}: {
      # `starship init fish | source` would start starship twice in every new shell (slow over
      # a VM's virtiofs store). PATH puts this starship first, so the script calls the store
      # binary.
      programs.fish.interactiveShellInit = let
        starshipInit = pkgs.runCommand "starship-init.fish" {} ''
          PATH=${pkgs.starship}/bin:$PATH starship init fish --print-full-init > $out
        '';
      in
        lib.mkAfter "source ${starshipInit}";

      # A plain file, not a store symlink, so it can be edited between rebuilds.
      home.activation.starshipConfig = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _dir="$HOME/.config"
        mkdir -p "$_dir"
        [ -L "$_dir/starship.toml" ] && rm -f "$_dir/starship.toml"
        cat ${starshipToml} > "$_dir/starship.toml"
      '';
    };
  };
}
