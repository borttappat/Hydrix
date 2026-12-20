# VM settings shared by every machine, keyed by VM name (hydrix.microvmHost.byName): each
# name resolves to that machine's own VM, so nothing here knows a serial. A machine config
# overrides with a plain assignment, e.g. `hydrix.microvmHost.byName.dev.repos = {};`.
#
# A suggested starting point, not a requirement. Machine configs keep what differs per
# machine: the router's WiFi secret, which VMs autostart, VMs one machine turns off.
#
# The git VM needs no entry: it gets the GitHub key and every repo with push = true
# (modules/repos.nix) automatically.
{lib, ...}: {
  # Optional Hydrix infra VMs, all off by default (the router, router-stable, hostroute and
  # the builders are always there). A VM is built when any machine turns it on; settings for
  # the VM itself go in infra/<name>/default.nix.
  hydrix.infra = {
    # files.enable = lib.mkDefault true;        # encrypted transfers between VMs (shard files)
    # gitsync.enable = lib.mkDefault true;      # git push/pull with the GitHub key (shard git)
    # hostsync.enable = lib.mkDefault true;     # files VM -> ~/vm-inbox on the host (needs files)
    # usb-sandbox.enable = lib.mkDefault true;  # USB storage goes here, never to the host
    # vault.enable = lib.mkDefault true;        # offline KeePassXC (hydrix.passwords.backend = "vm")
  };
  # With the vault VM: frontends `vault` and `vault-pick` (Mod+P) open the database there.
  # hydrix.passwords.backend = lib.mkDefault "vm";

  hydrix.microvmHost.byName = {
    # The dev VM edits this config through a view (.git and secrets read-only) and holds no
    # credential; you review and commit on the host, the git VM pushes. Each repo is "rw"
    # (edit the working tree) or "ro" (read only).
    dev.repos = {hydrix-config = "rw";};

    # Pentest with an encrypted home and a notes repo (declare "notes" in modules/repos.nix):
    # pentest = {
    #   encryption = lib.mkDefault true;
    #   repos = {notes = "rw";};
    # };

    # comms.encryption = lib.mkDefault true;

    # Per-VM sudo password (profile & task VMs):
    #   byName.<vm>.sudoPassword = "$y$..."  (mkpasswd -m yescrypt, wins over everything)
    #   byName.<vm>.sudoPassword = "followHost"  (follows host user's /etc/shadow hash)
    # Precedence: byName.<vm>.sudoPassword > profile's hydrix.user.hashedPassword >
    # hydrix.microvmHost.sudoPasswordDefault (set in machines/<serial>.nix).
  };
}
