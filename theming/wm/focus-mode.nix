# Focus Mode
#
# Locks all VM keybindings to a single VM type regardless of workspace.
# Workspaces 1 (host) and 10 (router) are never overridden.
#
{ config, lib, pkgs, ... }:
let
  VM_REGISTRY = "/etc/hydrix/vm-registry.json";

  # The VMs with a display (profile VMs and task slots, never infra) from the registry at
  # runtime; fall back to a built-in list
  getValidTypes = ''
    VM_REGISTRY="${VM_REGISTRY}"
    if [[ -f "$VM_REGISTRY" ]]; then
      VALID_TYPES=$(${pkgs.jq}/bin/jq -r 'to_entries[] | select(.value.hasDisplay) | .key' "$VM_REGISTRY" 2>/dev/null | tr '\n' ' ')
    else
      VALID_TYPES="browsing pentest dev comms lurking"
    fi
  '';

  focus = pkgs.writeShellScriptBin "focus" ''
    FOCUS_FILE="$HOME/.cache/hydrix/focus-mode"
    ${getValidTypes}

    case "''${1:-status}" in
        off)
            rm -f "$FOCUS_FILE"
            ${pkgs.libnotify}/bin/notify-send -a focus -t 3000 "Focus mode off" "VM keybindings follow the workspace again" || true
            ;;
        status)
            if [[ -f "$FOCUS_FILE" ]]; then
                echo "Focus mode: $(cat "$FOCUS_FILE")"
            else
                echo "Focus mode: off"
            fi
            ;;
        *)
            # Validate type
            valid=false
            for t in $VALID_TYPES; do
                if [[ "$1" == "$t" ]]; then
                    valid=true
                    break
                fi
            done
            if ! $valid; then
                echo "Unknown type: $1"
                echo "Valid types: $VALID_TYPES off (or menu)"
                exit 1
            fi
            mkdir -p "$(dirname "$FOCUS_FILE")"
            echo "$1" > "$FOCUS_FILE"
            ${pkgs.libnotify}/bin/notify-send -a focus -t 3000 "Focus mode on: $1" "VM keybindings go to $1 on every workspace but 1 and 10" || true
            ;;
    esac
  '';

  buildMenu = ''
    FOCUS_FILE="$HOME/.cache/hydrix/focus-mode"
    current=""
    [[ -f "$FOCUS_FILE" ]] && current=$(cat "$FOCUS_FILE")
    ${getValidTypes}

    options=""
    for t in $VALID_TYPES off; do
        if [[ "$t" == "$current" ]] || { [[ "$t" == "off" ]] && [[ -z "$current" ]]; }; then
            options="''${options}+ $t\n"
        else
            options="''${options}  $t\n"
        fi
    done
  '';

  menu = "${import ./hyprland/menu.nix {inherit config lib pkgs;}}/bin/hydrix-menu";

  stripMarker = "${pkgs.gnused}/bin/sed 's/^+ //; s/^  //'";

  focus-menu = pkgs.writeShellScriptBin "focus-menu" ''
    ${buildMenu}
    lines=$(echo -e "$options" | ${pkgs.gnugrep}/bin/grep -c .)
    selected=$(echo -e "$options" | ${menu} dmenu --prompt Focus --width 200 --lines "$lines")
    [[ -z "$selected" ]] && exit 0
    selected=$(echo "$selected" | ${stripMarker})
    exec ${focus}/bin/focus "$selected"
  '';

  focusCmd = pkgs.writeShellScript "hydrix-focus-mode" ''
    case "''${1:-}" in
      menu) exec ${focus-menu}/bin/focus-menu ;;
      *) exec ${focus}/bin/focus "$@" ;;
    esac
  '';
in {
  config = lib.mkIf config.hydrix.hyprland.enable {
    hydrix.cli.commands.focus = {
      run = "${focusCmd}";
      description = "send VM keybindings to one VM on every workspace";
      usage = ''
        focus [status|off|menu|<vm>]
                                  focus mode: VM binds go to <vm> on every workspace but
                                  1 and 10; menu picks one
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 focus' -a 'status off menu'
        complete -c hydrix -n '__hydrix_at 1 focus' -a '(jq -r "to_entries[] | select(.value.hasDisplay) | .key" /etc/hydrix/vm-registry.json 2>/dev/null)' -d VM
      '';
    };
  };
}
