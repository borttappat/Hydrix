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

    hostnet = ''
      complete -c hostnet -f
      complete -c hostnet -n '__hydrix_nth 0' -a on -d 'Start hostroute: host internet'
      complete -c hostnet -n '__hydrix_nth 0' -a off -d 'Stop hostroute: host isolated'
      complete -c hostnet -n '__hydrix_nth 0' -a toggle -d 'On or off'
      complete -c hostnet -n '__hydrix_nth 0' -a status -d 'Host network and Tailscale state'
      complete -c hostnet -n '__fish_seen_subcommand_from on toggle' -s y -l yes -d 'Do not ask'
    '';

    hydrix-breakglass = ''
      complete -c hydrix-breakglass -f
      complete -c hydrix-breakglass -n '__hydrix_nth 0' -a status -d 'Installed slots and drift'
      complete -c hydrix-breakglass -n '__hydrix_nth 0' -a update -d 'Build and install the current slot'
      complete -c hydrix-breakglass -n '__hydrix_nth 0' -a confirm -d 'Drop the previous slot'
      complete -c hydrix-breakglass -n '__hydrix_nth 0' -a gc -d 'Collect old break-glass builds'
      complete -c hydrix-breakglass -n '__hydrix_nth 0' -l check-drift -d 'Compare with flake.lock nixpkgs'
    '';

    usb = ''
      complete -c usb -f
      complete -c usb -n '__hydrix_nth 0' -a list -d 'Storage devices and where they are attached'
      complete -c usb -n '__hydrix_nth 0' -a attach -d 'Attach a device to a VM'
      complete -c usb -n '__hydrix_nth 0' -a detach -d 'Detach a device'
      complete -c usb -n '__hydrix_nth 0' -a host -d 'Host reads USB storage: on, off, status'
      complete -c usb -n '__hydrix_nth 2 attach' -a '(__hydrix_vms)' -d VM
      complete -c usb -n '__fish_seen_subcommand_from attach' -s y -d 'Do not ask'
      complete -c usb -n '__hydrix_nth 1 host' -a 'on off status'
    '';

    audio = ''
      complete -c audio -f
      complete -c audio -n '__hydrix_nth 0' -a speakers -d 'Switch to the speakers'
      complete -c audio -n '__hydrix_nth 0' -a headphones -d 'Switch to headphones'
      complete -c audio -n '__hydrix_nth 0' -a bluetooth -d 'Switch to Bluetooth'
      complete -c audio -n '__hydrix_nth 0' -a toggle -d 'Next available output'
      complete -c audio -n '__hydrix_nth 0' -a volume -d 'Step 5%, set N%, or print'
      complete -c audio -n '__hydrix_nth 0' -a mute -d 'Toggle mute'
      complete -c audio -n '__hydrix_nth 0' -a unmute -d Unmute
      complete -c audio -n '__hydrix_nth 0' -a status -d 'Output and level'
      complete -c audio -n '__hydrix_nth 1 volume' -a '+ -'
    '';

    vault = ''
      complete -c vault -f
      complete -c vault -n '__hydrix_nth 0' -a ls -d 'List entries'
      complete -c vault -n '__hydrix_nth 0' -a get -d 'Print an entry field'
      complete -c vault -n '__hydrix_nth 0' -a copy -d 'Copy an entry field (30s)'
      complete -c vault -n '__hydrix_nth 0' -a add -d 'Add an entry'
      complete -c vault -n '__hydrix_nth 0' -a edit -d 'Edit an entry'
      complete -c vault -n '__hydrix_nth 0' -a mv -d 'Move or rename an entry'
      complete -c vault -n '__hydrix_nth 0' -a rm -d 'Delete an entry'
      complete -c vault -n '__hydrix_nth 0' -a gen -d 'Generate a password [LENGTH]'
      complete -c vault -n '__hydrix_nth 0' -a status -d 'Locked or unlocked'
      complete -c vault -n '__hydrix_nth 0' -a unlock -d Unlock
      complete -c vault -n '__hydrix_nth 0' -a lock -d Lock
    '';

    wifi-sync = ''
      complete -c wifi-sync -f
      complete -c wifi-sync -n '__hydrix_nth 0' -a add -d 'SSID PASSWORD: router and wifi.yaml'
      complete -c wifi-sync -n '__hydrix_nth 0' -a pull -d 'Save router connections to wifi.yaml'
      complete -c wifi-sync -n '__hydrix_nth 0' -a list -d 'Networks in wifi.yaml'
      complete -c wifi-sync -n '__hydrix_nth 0' -a remove -d 'SSID: from wifi.yaml and the router'
      complete -c wifi-sync -n '__hydrix_nth 0' -a count -d 'Pending networks'
    '';

    hydrix-news = ''
      complete -c hydrix-news -f
      complete -c hydrix-news -l all -d 'Every entry'
      complete -c hydrix-news -l list -d 'One line each'
      complete -c hydrix-news -l since -x -d 'DATE or Nd'
      complete -c hydrix-news -l summary -d 'Unread count'
      complete -c hydrix-news -l mark-read -d 'Mark every entry read'
    '';

    pentest-lan = ''
      complete -c pentest-lan -f
      complete -c pentest-lan -n '__hydrix_nth 0' -a enable -d "A VM reaches the uplink's LAN"
      complete -c pentest-lan -n '__hydrix_nth 0' -a disable -d 'Take LAN access away'
      complete -c pentest-lan -n '__hydrix_nth 0' -a status -d 'LAN grants and forwards'
      complete -c pentest-lan -n '__hydrix_nth 0' -a forward -d 'add|remove PORT VM'
      complete -c pentest-lan -n '__hydrix_nth 1 enable; or __hydrix_nth 1 disable' -a '(__hydrix_vms)' -d VM
      complete -c pentest-lan -n '__hydrix_nth 1 forward' -a 'add remove'
      complete -c pentest-lan -n '__hydrix_nth 3 forward add; or __hydrix_nth 3 forward remove' -a '(__hydrix_vms)' -d VM
    '';

    hydrix-glitch = ''
      function __hydrix_glitch_keys
          string replace -rf '^([a-z_.]+) = .*' '$1' < ~/.config/hydrix/glitch.conf 2>/dev/null
      end
      complete -c hydrix-glitch -f
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a on -d 'Bursts on until the next activation'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a off -d 'Bursts off until the next activation'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a toggle -d 'Bursts on or off'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a status -d 'Bursts and runtime settings'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a get -d 'A runtime setting'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a set -d 'Set a runtime setting'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a say -d 'Show text like a workspace name'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a notify -d 'Notification history, mute, size'
      complete -c hydrix-glitch -n '__hydrix_nth 0' -a reload-colors -d 'Re-read wal and border colors'
      complete -c hydrix-glitch -n '__hydrix_nth 1 get; or __hydrix_nth 1 set' -a '(__hydrix_glitch_keys)'
      complete -c hydrix-glitch -n '__fish_seen_subcommand_from say' -l top -d 'Top right, below the bar'
      complete -c hydrix-glitch -n '__fish_seen_subcommand_from say' -l vm -x -a '(__hydrix_vms)' -d "On that VM's monitor"
      complete -c hydrix-glitch -n '__hydrix_nth 1 notify' -a 'list mute unmute size clear status'
      complete -c hydrix-glitch -n '__hydrix_nth 2 notify size' -a '+ -'
    '';

    hydrix-focus = ''
      complete -c hydrix-focus -f
      complete -c hydrix-focus -n '__hydrix_nth 0' -a 'on off toggle status' -d 'Per-VM override colors'
    '';

    hydrix-sops-setup = ''
      complete -c hydrix-sops-setup -f
      complete -c hydrix-sops-setup -l unlock -d 'Unlock the master key'
      complete -c hydrix-sops-setup -l print-key -d "The master key's public key"
      complete -c hydrix-sops-setup -l gen-master-key -d 'Create the master key'
      complete -c hydrix-sops-setup -l rekey -d 'Re-encrypt secrets for .sops.yaml'
      complete -c hydrix-sops-setup -l enroll-fido2 -d 'Unlock the master key with a FIDO2 key'
      complete -c hydrix-sops-setup -l vault-key -d "The vault database's key file"
      complete -c hydrix-sops-setup -l sync-password -d 'Sync a password into the vault'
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
