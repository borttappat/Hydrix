# Nix settings every Hydrix system that runs Nix shares: shared/core (host, profile VMs) and
# the supply VMs, which skip core. Binary caches and their keys live only here.
{lib, ...}: {
  nix.settings = {
    experimental-features = ["nix-command" "flakes"];
    max-jobs = lib.mkDefault "auto";
    cores = lib.mkDefault 0;
    # Nix fsyncs its database but not the files of a new store path, so a crash right
    # after a build can leave a path registered valid with empty files on disk.
    fsync-store-paths = lib.mkDefault true;
    substituters = [
      "https://cache.nixos.org"
      "https://nix-community.cachix.org"
    ];
    trusted-public-keys = [
      "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
    ];
  };
}
