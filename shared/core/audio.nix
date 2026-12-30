# Audio Configuration - PipeWire + unified `audio` CLI
#
# Provides `hydrix audio` on hosts; the QuickShell bar/popups and volume keybinds run the same
# `audio` executable by store path:
#   audio speakers|headphones|bluetooth|hdmi|usb
#                                         switch output (hdmi: HDMI or DisplayPort,
#                                         USB-C included; usb: a USB audio device)
#   audio toggle                          next available output
#   audio volume [+|-|N]                  step 5%, set N%, or print
#   audio mute|unmute                     default sink
#   audio status                          output and volume, human readable
#   audio output                          "AUD SPKR|HP|BT|HDMI|USB|OUT" (bar)
#   audio level                           "VOL N%|VOL MUTED" (bar)
#   audio outputs                         kind<TAB>label<TAB>active(0|1) per switchable
#                                         output (the bar's VOL menu)
#
# Machines whose audio hardware needs custom handling override `hydrix.audio.cli`
# with a package implementing the same `audio` interface.
{
  config,
  pkgs,
  lib,
  ...
}: let
  pactl = "${pkgs.pulseaudio}/bin/pactl";
  wpctl = "${pkgs.wireplumber}/bin/wpctl";
  jq = "${pkgs.jq}/bin/jq";

  genericAudio = pkgs.writeShellScriptBin "audio" ''
    set -u
    export PATH=${lib.makeBinPath [pkgs.coreutils pkgs.gnugrep]}:$PATH

    outputs() {
      ${pactl} -f json list sinks 2>/dev/null | ${jq} -r '
        def kind: ascii_downcase
          | if test("bluez|bluetooth") then "bluetooth"
            elif test("hdmi|displayport") then "hdmi"
            elif test("headphone|headset") then "headphones"
            elif test("speaker") then "speakers"
            else "other" end;
        .[] | . as $s
        | if (.name | test("bluez")) then ["bluetooth", .name, ""]
          elif (.name | test("^alsa_output\\.usb-")) then ["usb", .name, ""]
          elif ((.ports // []) | length) > 0 then
            .ports[] | select(.availability != "not available")
            | [((.name + " " + .description) | kind), $s.name, .name]
          else [((.name + " " + .description) | kind), .name, ""] end
        | @tsv'
    }

    current() {
      local def
      def=$(${pactl} get-default-sink 2>/dev/null) || return
      ${pactl} -f json list sinks 2>/dev/null | ${jq} -r --arg d "$def" '
        .[] | select(.name == $d)
        | if (.name | test("^alsa_output\\.usb-")) then "usb" else
          (.name + " " + .description + " " + (.active_port // "")) | ascii_downcase
        | if test("bluez|bluetooth") then "bluetooth"
          elif test("hdmi|displayport") then "hdmi"
          elif test("headphone|headset") then "headphones"
          elif test("speaker") then "speakers"
          else "other" end end'
    }

    switch_to() {
      local want=$1 kind sink port
      while IFS=$'\t' read -r kind sink port; do
        [ "$kind" = "$want" ] || continue
        [ -n "$port" ] && ${pactl} set-sink-port "$sink" "$port"
        ${pactl} set-default-sink "$sink"
        echo "Switched to $want"
        return 0
      done < <(outputs)
      echo "No $want output available" >&2
      return 1
    }

    toggle() {
      local cur avail=() k next=""
      cur=$(current)
      for k in speakers headphones bluetooth; do
        outputs | cut -f1 | grep -qx "$k" && avail+=("$k")
      done
      [ ''${#avail[@]} -gt 0 ] || { echo "No switchable outputs" >&2; return 1; }
      for i in "''${!avail[@]}"; do
        if [ "''${avail[$i]}" = "$cur" ]; then
          next=''${avail[$(( (i + 1) % ''${#avail[@]} ))]}
        fi
      done
      switch_to "''${next:-''${avail[0]}}"
    }

    level() {
      local vol mute
      vol=$(${pactl} get-sink-volume @DEFAULT_SINK@ 2>/dev/null | grep -oP '\d+(?=%)' | head -1)
      [ -n "$vol" ] || { echo; return; }
      mute=$(${pactl} get-sink-mute @DEFAULT_SINK@ 2>/dev/null)
      case "$mute" in *yes*) echo "VOL MUTED" ;; *) echo "VOL $vol%" ;; esac
    }

    list_outputs() {
      local cur kind label
      local -A seen=()
      cur=$(current)
      while IFS=$'\t' read -r kind _; do
        case "$kind" in
          speakers) label=Speakers ;;
          headphones) label=Headphones ;;
          bluetooth) label=Bluetooth ;;
          hdmi) label="HDMI / DisplayPort" ;;
          usb) label="USB audio" ;;
          *) continue ;;
        esac
        [ -z "''${seen[$kind]-}" ] || continue
        seen[$kind]=1
        printf '%s\t%s\t%s\n' "$kind" "$label" "$([ "$kind" = "$cur" ] && echo 1 || echo 0)"
      done < <(outputs)
    }

    output() {
      case "$(current)" in
        speakers) echo "AUD SPKR" ;;
        headphones) echo "AUD HP" ;;
        bluetooth) echo "AUD BT" ;;
        hdmi) echo "AUD HDMI" ;;
        usb) echo "AUD USB" ;;
        other) echo "AUD OUT" ;;
        *) echo ;;
      esac
    }

    case "''${1:-}" in
      speakers | headphones | bluetooth | hdmi | usb) switch_to "$1" ;;
      toggle) toggle ;;
      volume)
        case "''${2:-}" in
          +) ${wpctl} set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+ ;;
          -) ${wpctl} set-volume @DEFAULT_AUDIO_SINK@ 5%- ;;
          "") level ;;
          *) ${wpctl} set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ "''${2%\%}%" ;;
        esac
        ;;
      mute) ${wpctl} set-mute @DEFAULT_AUDIO_SINK@ toggle ;;
      unmute) ${wpctl} set-mute @DEFAULT_AUDIO_SINK@ 0 ;;
      status) echo "Output: $(current)"; level ;;
      output) output ;;
      outputs) list_outputs ;;
      level) level ;;
      *)
        echo "usage: hydrix audio speakers|headphones|bluetooth|hdmi|usb|toggle|volume [+|-|N]|mute|unmute|status|outputs" >&2
        exit 1
        ;;
    esac
  '';
in {
  options.hydrix.audio.cli = lib.mkOption {
    type = lib.types.package;
    default = genericAudio;
    description = ''
      Package providing bin/audio, run as `hydrix audio` and by the bar, popups and
      volume keybinds. Override on machines whose audio hardware needs custom
      handling.
    '';
  };

  config = {
    security.rtkit.enable = lib.mkDefault true;

    services.pipewire = {
      enable = lib.mkDefault true;
      alsa.enable = lib.mkDefault true;
      alsa.support32Bit = lib.mkDefault true;
      pulse.enable = lib.mkDefault true;
      wireplumber.enable = lib.mkDefault true;
    };

    environment.systemPackages = [pkgs.alsa-utils];

    hydrix.cli.commands = lib.optionalAttrs config.hydrix.isHost {
      audio = {
        run = "${config.hydrix.audio.cli}/bin/audio";
        description = "Audio output and volume";
        usage = ''
          audio <command>           speakers, headphones, bluetooth, hdmi, usb, toggle
                                    (next output), volume [+|-|N], mute, unmute, status,
                                    outputs
        '';
        completion = ''
          complete -c hydrix -n '__hydrix_at 1 audio' -a speakers -d 'Switch to the speakers'
          complete -c hydrix -n '__hydrix_at 1 audio' -a headphones -d 'Switch to headphones'
          complete -c hydrix -n '__hydrix_at 1 audio' -a bluetooth -d 'Switch to Bluetooth'
          complete -c hydrix -n '__hydrix_at 1 audio' -a hdmi -d 'Switch to HDMI or DisplayPort'
          complete -c hydrix -n '__hydrix_at 1 audio' -a usb -d 'Switch to a USB audio device'
          complete -c hydrix -n '__hydrix_at 1 audio' -a toggle -d 'Next available output'
          complete -c hydrix -n '__hydrix_at 1 audio' -a volume -d 'Step 5%, set N%, or print'
          complete -c hydrix -n '__hydrix_at 1 audio' -a mute -d 'Toggle mute'
          complete -c hydrix -n '__hydrix_at 1 audio' -a unmute -d Unmute
          complete -c hydrix -n '__hydrix_at 1 audio' -a status -d 'Output and level'
          complete -c hydrix -n '__hydrix_at 1 audio' -a outputs -d 'Switchable outputs, one per line'
          complete -c hydrix -n '__hydrix_at 2 audio volume' -a '+ -'
        '';
      };
    };

    services.pulseaudio.enable = lib.mkDefault false;
  };
}
