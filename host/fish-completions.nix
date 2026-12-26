# Fish completions for Hydrix's host commands, one file each in
# share/fish/vendor_completions.d. shard and hydrix carry their own (scripts/shard.nix,
# hydrix-cli.nix). A command that changes its arguments updates its entry here.
{
  config,
  lib,
  pkgs,
  ...
}: let
  # Shared helpers: __hydrix_vms (registry keys) and __hydrix_nth N WORD... (N words after
  # the command, the first ones WORD...).
  helpers = ''
    function __hydrix_vms
        jq -r 'keys[]' /etc/hydrix/vm-registry.json 2>/dev/null
    end

    function __hydrix_nth
        set -l t (commandline -opc)
        set -e t[1]
        test (count $t) -eq $argv[1]; or return 1
        set -l i 1
        for w in $argv[2..]
            test "$t[$i]" = "$w"; or return 1
            set i (math $i + 1)
        end
    end
  '';

  completions = {
    rebuild = ''
      complete -c rebuild -f
      complete -c rebuild -s u -l update -d 'Update the hydrix input first'
      complete -c rebuild -s U -l update-all -d 'Update every input first'
      complete -c rebuild -s a -l all -d 'Also build infra VMs built on this machine'
      complete -c rebuild -s c -l check-bases -d 'Check base image status after the build'
      complete -c rebuild -l check-microvms -d 'Show microVM status'
      complete -c rebuild -s r -l rebuild-stale -d 'Rebuild stale base images'
      complete -c rebuild -s i -l ignore-activation -d 'Continue if activation fails'
      complete -c rebuild -s v -l verbose -d 'Verbose output'
      complete -c rebuild -l test -d 'Activate without a boot entry'
      complete -c rebuild -s t -l tag -x -d 'GRUB tag for this build'
      complete -c rebuild -l dev -r -F -d 'Local Hydrix path for the hydrix input'
      complete -c rebuild -s h -l help -d Help
    '';










    hydrix-focus = ''
      complete -c hydrix-focus -f
      complete -c hydrix-focus -n '__hydrix_nth 0' -a 'on off toggle status' -d 'Per-VM override colors'
    '';

  };

  package = pkgs.symlinkJoin {
    name = "hydrix-fish-completions";
    paths = lib.mapAttrsToList (cmd: text:
      pkgs.writeTextDir "share/fish/vendor_completions.d/${cmd}.fish" (
        # One file per command, each with the helpers it uses (fish loads a file only when
        # its command is completed).
        helpers + text
      ))
    completions;
  };
in {
  config = lib.mkIf config.hydrix.isHost {
    environment.systemPackages = [package];
  };
}
