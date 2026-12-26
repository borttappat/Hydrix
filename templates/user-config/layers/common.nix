# The host and every profile/task VM: what you see and type in, everywhere you work.
# Everything not set here is Hydrix's default; `hydrix diff` lists what this config changes.
{
  config,
  lib,
  pkgs,
  ...
}: {
  hydrix.colorscheme = lib.mkDefault "@COLORSCHEME@";

  # Font: family, its package and one size every app follows (try one first:
  # hydrix font try <nixpkgs font>):
  # hydrix.graphical.font = {
  #   family = lib.mkDefault "JetBrains Mono";
  #   package = lib.mkDefault pkgs.jetbrains-mono;
  #   size = lib.mkDefault 11;
  # };

  # Background opacity of terminals, bar, launcher, dashboard and notifications:
  # hydrix.graphical.ui.opacity.overlay = lib.mkDefault 0.85;

  # Editor for EDITOR/VISUAL (default: hx where Helix is installed, vim elsewhere):
  # hydrix.editor = lib.mkDefault "vim";

  # Config files Hydrix writes (helix, ...) are rewritten when home-manager activates; a copy you edited
  # is kept once as <file>.bak (listed in ~/.local/state/hydrix/config-backups). Off: no copy.
  # hydrix.configFiles.backup = lib.mkDefault false;

  # Packages everywhere (added to Hydrix's own; hydrix.packages.defaults.enable = false
  # starts from nothing):
  # environment.systemPackages = with pkgs; [ ripgrep ];

  # Your own fish abbreviations (added to Hydrix's: hydrix.graphical.fish.abbreviations):
  # home-manager.users.${config.hydrix.username}.programs.fish.shellAbbrs = {
  #   gs = "git status";
  # };

  # Shell commands after every hydrix colors set/random (HEX_CODE and file_path are set,
  # all 16 colors are in ~/.cache/wal/colors.json):
  # hydrix.graphical.walrgbExtraCommands = ''
  #   openrgb --device 0 --mode static --color "$HEX_CODE" || true
  # '';
}
