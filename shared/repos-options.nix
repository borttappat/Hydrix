# Declarative git repos: one declaration per repo, shared by the host and the git VM.
#
# The host holds every clone and makes every commit, with no GitHub credential. The git VM
# (gitsync) holds the key and clones, pushes and pulls the entries with push = true
# (vm/microvm/infra/gitsync-agent.nix; shard git ensure in host/repos.nix asks it to clone).
# Other VMs see a repo only through microvmHost.byName.<vm>.repos (or vms.<vm>.repos): a
# host-side view of the working tree, "rw" (readOnlyPaths read-only, so they can edit files
# but never commit) or "ro" (read-only as a whole).
#
# Declare entries in a module imported by both the host and the git VM (hydrix-config:
# modules/repos.nix), since the git VM is not built per machine.
{
  config,
  lib,
  ...
}: let
  cfg = config.hydrix.repos;
  homeDir = "/home/${config.hydrix.username}";
in {
  options.hydrix.repos = {
    enable = lib.mkEnableOption "the shard git ensure command (clone hydrix.repos.entries through the git VM)" // {default = true;};

    owner = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "youruser";
      description = ''
        GitHub user or organisation. Entries without an explicit url clone from
        github.com/<owner>/<name>.
      '';
    };

    readOnlyPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [".git" "secrets"];
      example = [".git" "secrets" ".env"];
      description = ''
        Paths relative to a repo root that a VM sees read-only in its "rw" views
        (hydrix.microvmHost.vms.<vm>.repos; read-only on the host side, an "ro" view is
        read-only as a whole). The default keeps
        git state host-only, and secrets/ too: sops files are edited and re-encrypted on
        the host only. 
      '';
    };

    hiddenPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["secrets/master-age-key.age"];
      description = ''
        Paths relative to a repo root that every VM view ("rw" or "ro") hides: an empty file or directory,
        read-only, is mounted over each one on the host side (missing ones are skipped).
        The default covers the passphrase-encrypted master key, the one secret in the repo
        open to an offline attack; sops files are encrypted to it and stay readable.
      '';
    };

    entries = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule ({name, ...}: {
        options = {
          url = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default =
              if cfg.owner != null
              then "https://github.com/${cfg.owner}/${name}.git"
              else null;
            defaultText = lib.literalExpression ''"https://github.com/''${owner}/<name>.git"'';
            description = "HTTPS URL. The git VM clones from sshUrl when set, else from this.";
          };
          sshUrl = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default =
              if cfg.owner != null
              then "git@github.com:${cfg.owner}/${name}.git"
              else null;
            defaultText = lib.literalExpression ''"git@github.com:''${owner}/<name>.git"'';
            description = "SSH URL the git VM clones from, with its key.";
          };
          path = lib.mkOption {
            type = lib.types.str;
            default = "${homeDir}/${name}";
            defaultText = lib.literalExpression ''"/home/<username>/<name>"'';
            description = "Absolute host path of the clone.";
          };
          clone = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              shard git ensure has the git VM clone this repo when its host path is empty (needs
              push = true, which shares it with the git VM). Set false for a repo without a
              remote yet (it is still shared and pushable).
            '';
          };
          push = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = ''
              Share this repo with the git VM, so `shard git push|pull|fetch|status <name>`
              works on it.
            '';
          };
          description = lib.mkOption {
            type = lib.types.str;
            default = "";
          };
        };
      }));
      default = {};
      example = lib.literalExpression ''
        {
          notes = {};                         # github.com/<owner>/notes, cloned to ~/notes
          site = { path = "/home/user/www"; };
          vault = { clone = false; };         # no remote yet, still pushable once it has one
        }
      '';
      description = ''
        Repos the host keeps cloned. `shard git ensure` has the git VM clone empty paths;
        existing clones are never pulled or overwritten. Entries with push = true are
        shared with the git VM.
      '';
    };
  };

  # The config repo itself, always declared: cloned by shard git ensure and pushed through the
  # git VM like any other entry.
  config.hydrix.repos.entries.hydrix-config.path = lib.mkDefault config.hydrix.paths.configDir;
}
