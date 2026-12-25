# Config files Hydrix writes into $HOME (plans: hydrix-config plans/config-ownership.md).
#
# Every home-manager activation (boot, and a switch that changes the home configuration) writes
# each registered file from its declared source, as a plain writable file. When the file on
# disk differs from what is about to be written (a local edit, or Hydrix's previous version),
# it is first copied to <file>.bak, replacing any older .bak. One backup per file, no recorded
# state. The files backed up in the last activation are listed in
# ~/.local/state/hydrix/config-backups, every managed file (app, path, source written,
# Hydrix's own source) in ~/.local/state/hydrix/config-files, which `hydrix config` and
# `hydrix fork <app>` read.
#
# An owned file (`hydrix fork <app>`, the config's local/files/<app>/<path>) replaces the
# declared one: it is copied into the store on its own, so other edits to the config do not
# change it.
#
# Program modules register files inside their home-manager block:
#   hydrix.configFiles.files.".config/helix/config.toml" = { source = <path>; app = "helix"; };
# Runtime outputs (wal colors, generated Lua, gaps, monitor layout) do not go through this.
{
  config,
  lib,
  pkgs,
  ...
}: let
  backup = config.hydrix.configFiles.backup;
  localDir = config.hydrix.configFiles.localDir;

  # The forked copy (hydrix fork <app>), if the config has one.
  sourceFor = rel: f: let
    adopted = localDir + "/${f.app}/${rel}";
  in
    if localDir != null && builtins.pathExists adopted
    then
      builtins.path {
        path = adopted;
        name = "hydrix-adopted-${f.app}-${lib.strings.sanitizeDerivationName (baseNameOf rel)}";
      }
    else f.source;

  # A differing file on disk is kept as <file>.bak (and listed) before it is overwritten.
  backupStep = lib.optionalString backup "if [ -f \"$f\" ] && ! ${pkgs.diffutils}/bin/cmp -s \"$src\" \"$f\"; then cp --remove-destination \"$f\" \"$f.bak\"; echo \"$rel\" >> \"$_hydrix_backups\"; fi";

  hmModule = {
    config,
    lib,
    ...
  }: let
    files = config.hydrix.configFiles.files;
    write = rel: f: ''
      _hydrix_config_file ${lib.escapeShellArg f.app} ${lib.escapeShellArg "${sourceFor rel f}"} ${lib.escapeShellArg rel} ${
        if f.executable
        then "x"
        else "-"
      } ${lib.escapeShellArg "${
        if f.hydrixSource != null
        then f.hydrixSource
        else f.source
      }"}
    '';
  in {
    options.hydrix.configFiles.files = lib.mkOption {
      internal = true;
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          source = lib.mkOption {
            type = lib.types.path;
            description = "The declared contents.";
          };
          app = lib.mkOption {
            type = lib.types.str;
            description = "The program the file belongs to (helix, fish, ...).";
          };
          hydrixSource = lib.mkOption {
            type = lib.types.nullOr lib.types.path;
            default = null;
            description = ''
              Hydrix's own version when the config's settings can replace source (helix's
              configText): hydrix fork, diff and merge compare with this. Null: source.
            '';
          };
          executable = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Mark the written file executable.";
          };
        };
      });
      default = {};
      description = "Files written into $HOME on activation, by path relative to $HOME.";
    };

    config = lib.mkIf (files != {}) {
      home.activation.hydrixConfigFiles = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _hydrix_backups="''${XDG_STATE_HOME:-$HOME/.local/state}/hydrix/config-backups"
        _hydrix_manifest="$(dirname "$_hydrix_backups")/config-files"
        mkdir -p "$(dirname "$_hydrix_backups")"
        : > "$_hydrix_backups"
        : > "$_hydrix_manifest"
        _hydrix_config_file() {
          local app="$1" src="$2" rel="$3" f="$HOME/$3"
          printf '%s\t%s\t%s\t%s\n' "$app" "$rel" "$src" "$5" >> "$_hydrix_manifest"
          mkdir -p "$(dirname "$f")"
          [ -L "$f" ] && rm -f "$f"
          ${backupStep}
          cat "$src" > "$f"
          if [ "$4" = x ]; then chmod +x "$f"; fi
        }
        ${lib.concatStrings (lib.mapAttrsToList write files)}
      '';
    };
  };
in {
  options.hydrix.configFiles.localDir = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = null;
    internal = true;
    description = "The config's local/files (set by mkFlake): forked apps' files, by <app>/<path>.";
  };

  options.hydrix.configFiles.backup = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = ''
      Before home-manager rewrites a config file Hydrix manages (helix, starship, vim, ranger,
      zathura, ...) that differs from the new version, keep the old one as <file>.bak (one per
      file, the newest replaces the last). Off: overwrite without a copy.
    '';
  };

  config = lib.mkIf config.hydrix.graphical.enable {
    home-manager.sharedModules = [hmModule];
  };
}
