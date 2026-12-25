# The `hydrix` command inside VMs: subcommands other modules register in
# hydrix.vmCli.commands (font from theming/fonts/font-try.nix, package from
# vm/dev/hydrix-package.nix), with their usage and fish completion. The host's hydrix is
# host/hydrix-cli.nix.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cmds = config.hydrix.vmCli.commands;
  names = builtins.attrNames cmds;

  hydrix = pkgs.writeShellScriptBin "hydrix" ''
    usage() {
      cat <<'EOF'
    usage: hydrix <command>   (in a VM; the host's hydrix has more)

    ${lib.concatMapStrings (n: lib.concatMapStrings (l: "  " + l + "\n") (lib.filter (l: l != "") (lib.splitString "\n" cmds.${n}.usage))) names}
    EOF
    }
    case "''${1:-}" in
    ${lib.concatMapStrings (n: ''
        ${n}) shift; exec ${cmds.${n}.run} "$@" ;;
      '')
      names}
      ""|help|-h|--help) usage ;;
      *) echo "hydrix: unknown command $1 (in this VM: ${lib.concatStringsSep ", " names})" >&2; exit 2 ;;
    esac
  '';

  completion = pkgs.writeTextDir "share/fish/vendor_completions.d/hydrix.fish" ''
    function __hydrix_at
        set -l t (commandline -opc)
        set -e t[1]
        test (count $t) -eq $argv[1]; or return 1
        set -l i 1
        for w in $argv[2..]
            test "$t[$i]" = "$w"; or return 1
            set i (math $i + 1)
        end
    end

    complete -c hydrix -f
    complete -c hydrix -n '__hydrix_at 0' -a '${lib.concatStringsSep " " names} help'
    ${lib.concatMapStrings (n: cmds.${n}.completion) names}
  '';
in {
  options.hydrix.vmCli.commands = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        run = lib.mkOption {
          type = lib.types.str;
          description = "Executable run with the arguments after the subcommand.";
        };
        usage = lib.mkOption {
          type = lib.types.lines;
          description = "Its lines in `hydrix help`, starting with the subcommand.";
        };
        completion = lib.mkOption {
          type = lib.types.lines;
          default = "";
          description = "Fish completions (complete -c hydrix ...; __hydrix_at N WORD... is defined).";
        };
      };
    });
    default = {};
    internal = true;
    description = "Subcommands of the `hydrix` command in VMs.";
  };

  config = lib.mkIf (!(config.hydrix.isHost or false) && cmds != {}) {
    environment.systemPackages = [hydrix completion];
  };
}
