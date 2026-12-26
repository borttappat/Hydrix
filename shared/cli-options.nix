# Subcommands of the `hydrix` command, registered by the modules that own them: the host's
# (host/hydrix-cli.nix) and the VMs' (shared/core/vm-cli.nix). Declared for every system, so a
# module that registers one evaluates everywhere it is imported (break-glass included, which
# has no `hydrix` command).
{lib, ...}: let
  commandType = lib.types.attrsOf (lib.types.submodule {
    options = {
      run = lib.mkOption {
        type = lib.types.str;
        description = "Executable run with the arguments after the subcommand.";
      };
      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "One line for its completion at `hydrix <TAB>`.";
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
in {
  options.hydrix.vmCli.commands = lib.mkOption {
    type = commandType;
    default = {};
    internal = true;
    description = "Subcommands of the `hydrix` command in VMs.";
  };
  options.hydrix.cli.previews = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule {
      options = {
        run = lib.mkOption {
          type = lib.types.str;
          description = "Executable run with the arguments after `hydrix preview <name>`.";
        };
        description = lib.mkOption {
          type = lib.types.str;
          description = "One line for `hydrix preview` and its completion.";
        };
      };
    });
    default = {};
    internal = true;
    description = "Previews behind `hydrix preview <name>` (boot splash, GRUB, SDDM, QuickShell parts).";
  };
  options.hydrix.cli.commands = lib.mkOption {
    type = commandType;
    default = {};
    internal = true;
    description = "Subcommands of the host's `hydrix` command.";
  };
}
