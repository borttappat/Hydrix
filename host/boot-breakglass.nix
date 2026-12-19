# Host-side Break-Glass Integration
#
# Wires the static bootloader entry (GRUB or Limine) that chains to the pinned
# standalone break-glass recovery system installed by `hydrix-breakglass update`,
# and records successful host boots so `rebuild` / `hydrix-breakglass status` can
# tell when the host has survived an update+reboot cycle on a newer kernel.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
  enabled = cfg.isHost && cfg.breakglass.enable;

  # GRUB-side path of /boot/hydrix-breakglass (same convention as theming/boot/runtime-colors.nix)
  grubBgDir = "${lib.optionalString (!(config.fileSystems ? "/boot")) "/boot"}/hydrix-breakglass";

  limineEnabled = config.boot.loader.limine.enable or false;
in {
  config = lib.mkIf enabled {
    # Static GRUB include: regular `rebuild`s regenerate grub.cfg without ever
    # touching or rebuilding the break-glass entry.
    boot.loader.grub.extraEntries = lib.mkIf config.boot.loader.grub.enable (lib.mkAfter ''
      if [ -f ${grubBgDir}/current/entry.cfg ]; then
        source ${grubBgDir}/current/entry.cfg
      fi
      if [ -f ${grubBgDir}/prev/entry.cfg ]; then
        source ${grubBgDir}/prev/entry.cfg
      fi
    '');

    # Forward-compatible Limine Secure Boot UKI entries (plans/secure-boot.md Stage 6).
    # Paths stay static so limine.conf's enrolled BLAKE2b hash never needs changing
    # when break-glass is updated; UEFI verifies the sbctl-signed UKI directly.
    boot.loader.limine.extraEntries = lib.mkIf limineEnabled (lib.mkAfter ''
      /Hydrix Break-Glass (current)
        protocol: efi
        path: boot():/EFI/Linux/hydrix-breakglass-current.efi

      /Hydrix Break-Glass (prev)
        protocol: efi
        path: boot():/EFI/Linux/hydrix-breakglass-prev.efi
    '');

    # Record each successful host boot (kernel release + booted system path) so
    # `hydrix-breakglass status` and `rebuild` only suggest updating break-glass
    # after the main host has actually survived a full update+reboot cycle.
    systemd.services.hydrix-boot-verified = {
      description = "Record verified host boot kernel for break-glass drift tracking";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [pkgs.coreutils pkgs.jq];
      script = ''
        mkdir -p /var/lib/hydrix
        kver=$(uname -r)
        sys=$(readlink -f /run/booted-system 2>/dev/null || echo "")
        ts=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
        jq -n \
          --arg kernel "$kver" \
          --arg system "$sys" \
          --arg bootedAt "$ts" \
          '{kernel: $kernel, system: $system, bootedAt: $bootedAt}' \
          > /var/lib/hydrix/last-good-boot.json.tmp
        mv /var/lib/hydrix/last-good-boot.json.tmp /var/lib/hydrix/last-good-boot.json
      '';
    };
  };
}
