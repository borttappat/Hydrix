# The help formatter every Hydrix CLI pipes its usage text through (help.awk: the format,
# help.sh: color and width). Scripts from scripts/ get it as $HYDRIX_HELP
# (host/base/hydrix-scripts.nix).
{pkgs}:
pkgs.writeShellScript "hydrix-help" ''
  export PATH=${pkgs.lib.makeBinPath [pkgs.gawk pkgs.coreutils]}:$PATH
  exec ${pkgs.bash}/bin/bash ${./help.sh} ${./help.awk}
''
