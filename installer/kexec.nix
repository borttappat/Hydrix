# WiFi-capable Hydrix kexec tarball for `nixos-anywhere --kexec`.
#
# Unlike upstream nixos-images (which strips linux-firmware and WiFi tooling for
# Ethernet-only servers), this kexec image bundles redistributable WiFi firmware
# (Intel iwlwifi, Realtek, MediaTek, Qualcomm, Broadcom), wpa_supplicant, and a
# cpio initrd overlay hook that carries SSH authorized_keys, host keys, and
# ephemeral WiFi credentials (/run/hydrix-kexec/wifi.conf on tmpfs, never on disk or in
# /nix/store) straight into the RAM NixOS installer.
{
  nixpkgs,
  pkgs,
  lib,
  system ? "x86_64-linux",
}: let
  kexecSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      "${nixpkgs}/nixos/modules/installer/netboot/netboot-minimal.nix"
      ({
        config,
        pkgs,
        lib,
        ...
      }: {
        networking.hostName = lib.mkForce "hydrix-kexec";
        system.stateVersion = lib.trivial.release;

        # Bundle all redistributable WiFi/NIC firmware (Intel iwlwifi, Realtek, MediaTek, etc.)
        hardware.enableRedistributableFirmware = lib.mkForce true;
        hardware.enableAllFirmware = lib.mkForce false;

        # Avoid ZFS compilation while keeping all filesystems Hydrix / dual-boot uses
        boot.supportedFilesystems = lib.mkForce [
          "btrfs"
          "vfat"
          "ext4"
          "ntfs"
          "xfs"
        ];

        # Carry the cpio overlay (/hydrix-kexec) across switch_root once the root is mounted.
        # It goes to /etc/hydrix-kexec, not /run, which Stage 2 overmounts with a fresh tmpfs.
        boot.initrd.systemd.services.hydrix-kexec-carry = {
          description = "Carry Hydrix kexec files into the root";
          after = ["initrd-fs.target"];
          before = ["initrd.target"];
          wantedBy = ["initrd.target"];
          unitConfig.ConditionPathIsDirectory = "/hydrix-kexec";
          serviceConfig.Type = "oneshot";
          script = ''
            mkdir -p /sysroot/etc
            cp -a /hydrix-kexec /sysroot/etc/hydrix-kexec
            chmod 700 /sysroot/etc/hydrix-kexec
          '';
        };

        # Disable nouveau on Optimus laptops (prevents kexec GPU hangs) and enable zswap
        boot.kernelParams = [
          "nouveau.modeset=0"
          "zswap.enabled=1"
          "zswap.max_pool_percent=50"
          "zswap.compressor=zstd"
        ];

        # Keep image lean & fast to upload
        documentation.enable = lib.mkForce false;
        documentation.man.enable = lib.mkForce false;
        documentation.nixos.enable = lib.mkForce false;
        system.installer.channel.enable = lib.mkForce false;

        # Network: systemd-networkd DHCP on both wired (en*/eth*) and WiFi (wl*)
        networking.useNetworkd = lib.mkForce true;
        networking.useDHCP = lib.mkForce false;
        networking.networkmanager.enable = lib.mkForce false;
        networking.wireless.enable = lib.mkForce false;
        networking.firewall.enable = lib.mkForce false;

        systemd.network.enable = true;
        systemd.network.wait-online.enable = lib.mkForce false;
        systemd.network.networks."10-wired" = {
          matchConfig.Name = "en* eth*";
          networkConfig.DHCP = "yes";
          dhcpV4Config.RouteMetric = 100;
        };
        systemd.network.networks."20-wifi" = {
          matchConfig.Name = "wl*";
          networkConfig.DHCP = "yes";
          dhcpV4Config.RouteMetric = 200;
        };

        # SSH daemon for nixos-anywhere reconnection
        services.openssh = {
          enable = true;
          settings = {
            PermitRootLogin = lib.mkForce "prohibit-password";
            PasswordAuthentication = lib.mkForce false;
            KbdInteractiveAuthentication = lib.mkForce false;
          };
        };

        nix.settings.experimental-features = [
          "nix-command"
          "flakes"
        ];

        environment.systemPackages = with pkgs; [
          wpa_supplicant
          iw
          util-linux
          parted
          gptfdisk
          cryptsetup
          btrfs-progs
          dosfstools
          e2fsprogs
          ntfs3g
          efibootmgr
          rsync
          git
          jq
          curl
        ];

        # Restore SSH authorized_keys and host keys from cpio overlay before sshd starts
        systemd.services.hydrix-kexec-ssh-restore = {
          description = "Restore SSH keys carried across kexec";
          before = ["sshd-keygen.service" "sshd.service"];
          wantedBy = ["multi-user.target"];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            if [ -f /etc/hydrix-kexec/ssh/authorized_keys ]; then
              install -d -m 700 /root/.ssh
              install -m 600 /etc/hydrix-kexec/ssh/authorized_keys /root/.ssh/authorized_keys
            fi
            if [ -d /etc/hydrix-kexec/ssh ]; then
              install -d -m 755 /etc/ssh
              for f in /etc/hydrix-kexec/ssh/ssh_host_*; do
                [ -f "$f" ] || continue
                base=$(basename "$f")
                cp -f "$f" "/etc/ssh/$base"
                case "$base" in
                  *.pub) chmod 644 "/etc/ssh/$base" ;;
                  *)     chmod 600 "/etc/ssh/$base" ;;
                esac
              done
            fi
          '';
        };

        # Bring up WiFi automatically if wpa_supplicant.conf was injected at kexec time
        systemd.services.hydrix-kexec-wifi = {
          description = "Connect WiFi inside Hydrix kexec installer";
          after = [
            "systemd-udev-settle.service"
            "systemd-networkd.service"
          ];
          wantedBy = ["multi-user.target"];
          path = with pkgs; [
            wpa_supplicant
            iproute2
            util-linux
            kmod
            gnugrep
            coreutils
          ];
          serviceConfig = {
            Type = "simple";
            Restart = "on-failure";
            RestartSec = "3s";
          };
          script = ''
            if [ ! -f /etc/hydrix-kexec/wpa_supplicant.conf ]; then
              echo "No WiFi config injected; skipping WiFi bring-up"
              exit 0
            fi

            rfkill unblock wifi 2>/dev/null || true

            # Wait up to 30s for udev/firmware to expose a wl* interface
            IFACE=""
            for i in $(seq 1 30); do
              for d in /sys/class/net/wl*; do
                if [ -e "$d" ]; then
                  IFACE=$(basename "$d")
                  break 2
                fi
              done
              if [ "$i" -eq 3 ]; then
                modprobe iwlwifi 2>/dev/null || true
              fi
              sleep 1
            done

            if [ -z "$IFACE" ]; then
              echo "ERROR: No wireless interface (wl*) appeared after 30s" >&2
              exit 1
            fi

            echo "Starting wpa_supplicant on $IFACE..."
            ip link set "$IFACE" up || true

            # Background helper: once associated, ensure target IP is reachable if DHCP gave a different lease
            if [ -f /etc/hydrix-kexec/target-ip ]; then
              (
                . /etc/hydrix-kexec/target-ip
                for _ in $(seq 1 30); do
                  if [ "$(cat "/sys/class/net/$IFACE/operstate" 2>/dev/null)" = "up" ]; then
                    sleep 5
                    if [ -n "''${TARGET_IP_CIDR:-}" ] && ! ip -4 addr show dev "$IFACE" | grep -qF "''${TARGET_IP_CIDR%/*}"; then
                      echo "Adding pre-kexec IP $TARGET_IP_CIDR on $IFACE so nixos-anywhere can reconnect..."
                      ip addr add "$TARGET_IP_CIDR" dev "$IFACE" 2>/dev/null || true
                    fi
                    if [ -n "''${TARGET_GW:-}" ] && ! ip -4 route show default | grep -q .; then
                      ip route add default via "$TARGET_GW" dev "$IFACE" 2>/dev/null || true
                    fi
                    break
                  fi
                  sleep 1
                done
              ) &
            fi

            exec wpa_supplicant -i "$IFACE" -c /etc/hydrix-kexec/wpa_supplicant.conf
          '';
        };
      })
    ];
  };

  cfg = kexecSystem.config;
  kernel = "${cfg.system.build.kernel}/${cfg.system.boot.loader.kernelFile}";
  initrd = "${cfg.system.build.netbootRamdisk}/initrd";
  toplevel = cfg.system.build.toplevel;
  kernelParams = builtins.concatStringsSep " " cfg.boot.kernelParams;

  kexecBin = "${pkgs.pkgsStatic.kexec-tools}/bin/kexec";
  busyboxBin = "${pkgs.pkgsStatic.busybox}/bin/busybox";

  runScript = pkgs.writeScript "hydrix-kexec-run" ''
    #!/bin/sh
    set -eu

    kexec_extra_flags=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        --kexec-extra-flags)
          kexec_extra_flags="''${2:-}"
          shift 2
          ;;
        *)
          shift
          ;;
      esac
    done

    SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
    KEXEC="$SCRIPT_DIR/kexec"
    BUSYBOX="$SCRIPT_DIR/busybox"

    init="${toplevel}/init"
    kernelParams="${kernelParams}"

    # Secrets handed over by hydrix-install (WiFi PSK) live in STAGE, on /run (a tmpfs).
    # The overlay and the combined initrd are built in WORK, a private tmpfs, so no secret
    # is ever written to the disk of the OS being replaced (it survives a dual-boot install).
    STAGE=/run/hydrix-kexec
    WORK=$("$BUSYBOX" mktemp -d /run/hydrix-kexec-work.XXXXXX)
    cleanup() {
      "$BUSYBOX" umount "$WORK" 2>/dev/null || true
      rm -rf "$WORK" "$STAGE"
    }
    trap cleanup EXIT
    if ! "$BUSYBOX" mount -t tmpfs -o mode=700 hydrix-kexec "$WORK"; then
      echo "ERROR: cannot mount a tmpfs at $WORK; refusing to stage kexec secrets on disk" >&2
      exit 1
    fi
    INITRD_TMP="$WORK/overlay"
    INITRD="$WORK/initrd"

    mkdir -p "$INITRD_TMP/hydrix-kexec/ssh"
    chmod 700 "$INITRD_TMP/hydrix-kexec" "$INITRD_TMP/hydrix-kexec/ssh"

    # Extract root SSH authorized keys (including our ephemeral installer key)
    : > "$INITRD_TMP/hydrix-kexec/ssh/authorized_keys"
    for f in /root/.ssh/authorized_keys /root/.ssh/authorized_keys2 /etc/ssh/authorized_keys.d/root; do
      if [ -f "$f" ]; then
        grep -E '(ssh|ecdsa|sk)-[^ ]+ ' "$f" >> "$INITRD_TMP/hydrix-kexec/ssh/authorized_keys" 2>/dev/null || true
      fi
    done
    chmod 600 "$INITRD_TMP/hydrix-kexec/ssh/authorized_keys"

    # Preserve SSH host keys to avoid host-key mismatch warnings
    for p in /etc/ssh/ssh_host_*; do
      [ -f "$p" ] && cp -a "$p" "$INITRD_TMP/hydrix-kexec/ssh/" 2>/dev/null || true
    done

    # Pack ephemeral WiFi config & target IP hint (written by hydrix-install right before kexec)
    if [ -f "$STAGE/wifi.conf" ]; then
      cp -f "$STAGE/wifi.conf" "$INITRD_TMP/hydrix-kexec/wpa_supplicant.conf"
      chmod 600 "$INITRD_TMP/hydrix-kexec/wpa_supplicant.conf"
    fi
    if [ -f "$STAGE/target-ip" ]; then
      cp -f "$STAGE/target-ip" "$INITRD_TMP/hydrix-kexec/target-ip"
      chmod 600 "$INITRD_TMP/hydrix-kexec/target-ip"
    fi

    # Copy the initrd into WORK (the unpacked tarball stays unmodified), align it to a 4-byte
    # boundary and append the overlay cpio.gz (Linux unpacks concatenated cpio streams natively)
    cp "$SCRIPT_DIR/initrd" "$INITRD"
    sz=$(wc -c < "$INITRD")
    rem=$((sz % 4))
    if [ "$rem" -ne 0 ]; then
      pad=$((4 - rem))
      "$BUSYBOX" dd if=/dev/zero bs=1 count="$pad" >> "$INITRD" 2>/dev/null
    fi
    (
      cd "$INITRD_TMP"
      "$BUSYBOX" find hydrix-kexec | "$BUSYBOX" cpio -o -H newc 2>/dev/null | "$BUSYBOX" gzip -9
    ) >> "$INITRD"

    # Use --kexec-syscall-auto on kernels >= 6.1 (matches nixos-images)
    kexec_syscall_flags=""
    kver=$(uname -r | cut -d- -f1)
    if printf '%s\n%s\n' "6.1" "$kver" | sort -c -V 2>/dev/null; then
      kexec_syscall_flags="--kexec-syscall-auto"
    fi

    # shellcheck disable=SC2086
    "$KEXEC" --load "$SCRIPT_DIR/bzImage" \
      $kexec_syscall_flags \
      $kexec_extra_flags \
      --initrd="$INITRD" \
      --no-checks \
      --command-line="init=$init $kernelParams"

    echo "Machine will kexec into Hydrix WiFi-capable NixOS installer in 6s..."
    if command -v systemd-run >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
      systemd-run --no-block --unit=hydrix-kexec-go \
        "$BUSYBOX" sh -c "'$BUSYBOX' sleep 6; '$KEXEC' -e" >/dev/null 2>&1
    else
      "$BUSYBOX" setsid "$BUSYBOX" sh -c "'$BUSYBOX' sleep 6; '$KEXEC' -e" </dev/null >/dev/null 2>&1 &
    fi
    exit 0
  '';
in
  pkgs.runCommand "hydrix-kexec-${system}" {
    meta = {
      description = "WiFi-capable Hydrix NixOS kexec tarball for nixos-anywhere";
    };
  } ''
    mkdir -p work/kexec $out
    cp ${kernel} work/kexec/bzImage
    cp ${initrd} work/kexec/initrd
    cp ${kexecBin} work/kexec/kexec
    cp ${busyboxBin} work/kexec/busybox
    cp ${runScript} work/kexec/run
    chmod 0755 work/kexec/kexec work/kexec/busybox work/kexec/run
    tar -C work -czf "$out/hydrix-kexec-${system}.tar.gz" kexec
  ''
