# __NAME_CAP__ Profile Packages
#
# Profile-specific package set. Add packages for this VM here.
# Core VM packages (editors, shell, utils) come from Hydrix (hydrix.packages.defaults) and layers/guests.nix.
# Custom packages: every *.nix file in packages/ (hydrix package pull, or copied in by hand).
#
{ config, lib, pkgs, ... }:

{
  environment.systemPackages = with pkgs; [
    # Add your packages here
  ];
}
