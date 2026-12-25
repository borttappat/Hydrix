# Every profile and task VM. One VM's own settings go in profiles/<name>/.
{
  lib,
  pkgs,
  ...
}: {
  # Packages in every profile VM (added to Hydrix's):
  # environment.systemPackages = with pkgs; [ wl-clipboard ];
}
