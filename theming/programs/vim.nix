# vim (hydrix.graphical.vim): the package and ~/.vimrc as a writable file.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.graphical.vim;
  vimrc = pkgs.writeText "vimrc" cfg.vimrc;
in {
  config = lib.mkIf (config.hydrix.graphical.enable && cfg.enable) {
    environment.systemPackages = [pkgs.vim];

    home-manager.users.${config.hydrix.username} = {lib, ...}: {
      # A plain file, not a store symlink, so it can be edited between rebuilds. mkDefault: a
      # config's own vimConfig step replaces this one.
      home.activation.vimConfig = lib.mkDefault (lib.hm.dag.entryAfter ["writeBoundary"] ''
        [ -L "$HOME/.vimrc" ] && rm -f "$HOME/.vimrc"
        cat ${vimrc} > "$HOME/.vimrc"
      '');
    };
  };
}
