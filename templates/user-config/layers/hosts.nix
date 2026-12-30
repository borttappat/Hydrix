# Every machine (the host itself): desktop, host packages and the infra VMs it runs.
# One machine's own settings go in machines/<serial>.nix.
{
  config,
  lib,
  pkgs,
  ...
}: {
  # Optional Hydrix infra VMs, all off unless turned on here (the router, router-stable,
  # gate and the supply VMs are always there). Settings for one of them go in
  # infra/<name>/default.nix.
  hydrix.infra = {
    # transfer.enable = lib.mkDefault true;        # encrypted transfers between VMs (shard transfer)
    # git.enable = lib.mkDefault true;      # git push/pull with the GitHub key (shard git)
    # inbox.enable = lib.mkDefault true;     # transfer VM -> ~/vm-inbox on the host (needs transfer)
    # usb.enable = lib.mkDefault true;  # USB storage goes here, never to the host
    # vault.enable = lib.mkDefault true;        # offline KeePassXC (hydrix.passwords.backend = "vm")
  };
  # With the vault VM: frontends `hydrix vault` and `vault-pick` (Mod+P) open the database there.
  # hydrix.passwords.backend = lib.mkDefault "vm";

  # Per-VM settings by name (enable, autostart, secrets, encryption, repos, sudoPassword).
  # To let the dev VM edit this config, uncomment dev.repos below (off by default). It gets a
  # view of ~/hydrix-config: .git and secrets read-only, no credential; you review and commit
  # on the host, the git VM pushes. Applies at the dev VM's next start.
  hydrix.microvmHost.byName = {
    # dev.repos = {hydrix-config = "rw";};
    # comms.encryption = lib.mkDefault true;
  };

  # More repos for shard git ensure and the git VM (this config is declared already):
  # hydrix.repos.owner = "your-github-user";
  # hydrix.repos.entries.notes = {};

  # Hyprland binds by name, changed or added without forking (hydrix fork hyprland-binds
  # takes the whole set):
  # hydrix.hyprland.binds.nixSearch = {
  #   mods = ["SUPER"];
  #   key = "N";
  #   exec = "firefox https://search.nixos.org";
  # };

  # Host-only packages (added to Hydrix's):
  # environment.systemPackages = with pkgs; [ krita ];
}
