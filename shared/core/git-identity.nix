# The git identity of ~/hydrix-config (hydrix.paths.configDir), in that repo's own .git/config:
# user.name is the machine's name, so `git log` there shows which machine made each commit.
# The global ~/.gitconfig stays untouched. Skipped where .git is read-only (a VM with a repo
# view): virtiofsd enforces that on the host, so `test -w` still says writable in the guest
# and only a write attempt can tell. A failed write must not abort the rest of the activation.
{
  config,
  lib,
  ...
} @ args: let
  # Not a named argument: VM builds never pass machineName, and the module system forces
  # every named argument.
  machineName = args.machineName or "unknown";
  inherit (config.hydrix) username;
in {
  options.hydrix.gitIdentity.enable =
    lib.mkEnableOption "the machine-named git identity in the config repo's .git/config"
    // {default = true;};

  # With the graphical setup, which brings the home-manager user.
  config = lib.mkIf (config.hydrix.gitIdentity.enable && config.hydrix.graphical.enable) {
    home-manager.users.${username} = {
      lib,
      pkgs,
      ...
    }: {
      # mkDefault: a config's own hydrixGitIdentity step replaces this one.
      home.activation.hydrixGitIdentity = lib.mkDefault (lib.hm.dag.entryAfter ["writeBoundary"] ''
        repo="${config.hydrix.paths.configDir}"
        if [ -d "$repo/.git" ]; then
          if $DRY_RUN_CMD ${pkgs.git}/bin/git -C "$repo" config --local user.name "${machineName}" 2>/dev/null; then
            $DRY_RUN_CMD ${pkgs.git}/bin/git -C "$repo" config --local user.email "${username}@${machineName}.hydrix.local"
          else
            echo "hydrixGitIdentity: $repo/.git is not writable, skipping"
          fi
        fi
      '');
    };
  };
}
