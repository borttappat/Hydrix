# First-class Nix-packaged Hydrix installer CLI (`nix run github:borttappat/Hydrix#install`).
#
# Bundles Python 3 stdlib CLI + pinned runtime tools (nixos-anywhere, disko, age, sops,
# git, gh, openssh, disk/filesystem utilities) and injects HYDRIX_SRC pointing at this
# exact flake revision in the Nix store.
#
# Host-owned tools (sudo, systemctl, nixos-install, nixos-enter, nixos-generate-config,
# udevadm, nmcli) are intentionally left unwrapped so live-ISO setuid wrappers and
# systemd/D-Bus versions always match the running kernel.
{
  pkgs,
  lib,
  self,
}: let
  runtimeTools = with pkgs; [
    # Remote & declarative disk deployment
    nixos-anywhere
    disko
    openssh

    # Secrets, auth, git, password hashing
    age
    sops
    git
    gh
    mkpasswd

    # Disk & filesystem tools (used in local live-ISO mode and dual-boot prep)
    gptfdisk
    parted
    util-linux
    cryptsetup
    btrfs-progs
    dosfstools
    ntfs3g
    e2fsprogs
    efibootmgr
    psmisc
    kmod

    # Network & core utilities
    curl
    jq
    iproute2
    iw
    gnugrep
    gnused
    gawk
    findutils
    coreutils
  ];
in
  pkgs.runCommand "hydrix-install" {
    nativeBuildInputs = [pkgs.makeWrapper];
    meta = {
      description = "Hydrix first-class NixOS installer (nixos-anywhere remote + live-ISO local)";
      mainProgram = "hydrix-install";
    };
  } ''
    mkdir -p $out/bin $out/lib
    cp -r ${./hydrix_install} $out/lib/hydrix_install
    rm -rf $out/lib/hydrix_install/__pycache__

    makeWrapper ${pkgs.python3}/bin/python3 $out/bin/hydrix-install \
      --add-flags "-m hydrix_install.cli" \
      --set PYTHONPATH "$out/lib" \
      --set HYDRIX_SRC "${self}" \
      --prefix PATH : "${lib.makeBinPath runtimeTools}"
  ''
