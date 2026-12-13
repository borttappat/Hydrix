# USB Sandbox Infra VM - NixOS Configuration
#
# Ephemeral VM for safely handling USB storage devices.
# The host passes whole USB devices in with `usb attach <busid> usb-sandbox`
# (after a y/N confirmation there), hotplugged onto this VM's xHCI controller
# over its QMP socket (hydrix.microvm.usbPassthrough, enabled from meta.nix).
# The host never binds USB storage itself; this VM's kernel does all parsing.
#
# File transfer to/from other VMs uses the shared files-agent (vsock 14506),
# imported via flake.nix (hydrix.microvm.filesAgent = true in meta.nix) -
# same agent every profile VM uses, no separate copy here.
#
#   shard files transfer <src-vm>/<path> usb-sandbox/shared/
#   shard files transfer usb-sandbox/shared/<path> <dst-vm>/<dest>
#
# Paths are relative to /home/sandbox/ inside the VM.
# USB drives mount under /media/usb/, reachable as /home/sandbox/usb/.
{
  config,
  lib,
  pkgs,
  ...
}: let
  meta = import ./meta.nix;

  sandboxUser = "sandbox";
  sandboxHome = "/home/${sandboxUser}";
  vmName = "microvm-usb-sandbox";

  # Root-owned, so the user cannot swap a mountpoint for a symlink to a system path.
  mountBase = "/media/usb";

  # Filesystem types usb-mount accepts (lsblk FSTYPE). Each one is a kernel parser
  # a hostile stick can reach, so the list stays short; ntfs mounts with ntfs3.
  mountTypes = ["vfat" "exfat" "ntfs" "ext2" "ext3" "ext4" "iso9660" "udf"];

  # The sandbox user's only way to root (sudo rule below), so it validates every
  # argument: a USB disk or partition, a type from mountTypes, fixed options.
  # An encrypted partition (BitLocker, LUKS) is unlocked to /dev/mapper/usb-<name>
  # (cryptsetup asks for the password or recovery key) and that is mounted instead;
  # umount locks it again. Mappings stay read-only while the device is.
  usbMount = pkgs.writeShellScript "usb-mount" ''
    set -euo pipefail
    PATH=${lib.makeBinPath [pkgs.coreutils pkgs.gnugrep pkgs.util-linux pkgs.systemd pkgs.cryptsetup]}
    die() { echo "usb-mount: $*" >&2; exit 1; }
    dev=''${2:-}
    [[ "$dev" =~ ^/dev/sd[a-z]+[0-9]*$ ]] && [ -b "$dev" ] \
      && udevadm info -q property -n "$dev" | grep -qx ID_BUS=usb \
      || die "not a USB block device: $dev"
    name=''${dev#/dev/}
    mp=${mountBase}/$name
    map=usb-$name
    case "''${1:-}" in
      unlock)
        [ -b "/dev/mapper/$map" ] && exit 0
        case "$(lsblk -dno FSTYPE "$dev")" in
          BitLocker) type=bitlk ;;
          crypto_LUKS) type=luks ;;
          *) die "$dev is not BitLocker or LUKS encrypted" ;;
        esac
        ro=()
        [ "$(cat "/sys/class/block/$name/ro")" = 1 ] && ro=(--readonly)
        cryptsetup open --type "$type" "''${ro[@]}" "$dev" "$map"
        udevadm settle
        ;;
      mount)
        src=$dev
        [ -b "/dev/mapper/$map" ] && src=/dev/mapper/$map
        fs=$(lsblk -dno FSTYPE "$src")
        case "$fs" in
          BitLocker | crypto_LUKS) die "$dev is encrypted and still locked" ;;
        esac
        case "$fs" in
          ${lib.concatStringsSep " | " mountTypes}) ;;
          *) die "$dev: filesystem '$fs' not accepted (${toString mountTypes})" ;;
        esac
        [ "$fs" = ntfs ] && fs=ntfs3
        opts=nosuid,nodev,noexec
        case "$fs" in
          vfat | exfat | ntfs3) opts="$opts,uid=''${SUDO_UID:?},gid=''${SUDO_GID:?}" ;;
        esac
        mkdir -p "$mp"
        mount -t "$fs" -o "$opts" "$src" "$mp" || { rmdir "$mp"; exit 1; }
        ;;
      umount)
        if mountpoint -q "$mp"; then umount "$mp"; fi
        if [ -d "$mp" ]; then rmdir "$mp"; fi
        if [ -b "/dev/mapper/$map" ]; then cryptsetup close "$map"; fi
        ;;
      *) die "usage: usb-mount unlock|mount|umount /dev/sdXN" ;;
    esac
  '';

  # Scoped raw-image writer (ISO/IMG -> whole USB disk). Validates that the image
  # resolves strictly inside ~/shared/ (no arbitrary file reads) and the target is
  # an unmounted, writable whole USB block device (/dev/sdX, ID_BUS=usb).
  usbFlash = pkgs.writeShellScript "usb-flash" ''
    set -euo pipefail
    PATH=${lib.makeBinPath [pkgs.coreutils pkgs.gnugrep pkgs.util-linux pkgs.systemd]}
    die() { echo "usb-flash: $*" >&2; exit 1; }
    [ "$#" -eq 2 ] || die "usage: usb-flash <image-in-~/shared> /dev/sdX"

    img=$(realpath -e "$1" 2>/dev/null) || die "image not found: $1"
    [ -f "$img" ] || die "not a regular file: $img"
    case "$img" in
      "${sandboxHome}/shared/"*) ;;
      *) die "image must be inside ${sandboxHome}/shared/ (transfer it via 'shard files transfer')" ;;
    esac

    dev=$2
    [[ "$dev" =~ ^/dev/sd[a-z]+$ ]] && [ -b "$dev" ] \
      && udevadm info -q property -n "$dev" | grep -qx ID_BUS=usb \
      || die "not a whole USB block device (/dev/sdX): $dev"

    name=''${dev#/dev/}
    if [ "$(cat "/sys/class/block/$name/ro" 2>/dev/null || echo 1)" = 1 ]; then
      die "$dev is read-only; run 'usb rw $dev' first"
    fi
    if lsblk -nro MOUNTPOINTS "$dev" 2>/dev/null | grep -q .; then
      die "$dev has mounted partitions; run 'usb umount' first"
    fi
    for m in /dev/mapper/usb-"$name"*; do
      [ -e "$m" ] && die "$dev has an unlocked volume ($m); run 'usb umount' first"
    done

    img_bytes=$(stat -c %s "$img")
    dev_bytes=$(lsblk -bdno SIZE "$dev")
    [ "$img_bytes" -le "$dev_bytes" ] || die "image ($(numfmt --to=iec "$img_bytes")) is larger than $dev ($(numfmt --to=iec "$dev_bytes"))"

    model=$(lsblk -dno MODEL "$dev" | tr -s ' ')
    echo "Image : $img ($(numfmt --to=iec "$img_bytes"))"
    echo "Target: $dev ($(numfmt --to=iec "$dev_bytes") $model)"
    read -rp "ERASE ALL DATA on $dev and write $(basename "$img")? [y/N] " answer
    case "$answer" in
      y | Y | yes) ;;
      *) echo "Cancelled."; exit 1 ;;
    esac

    dd if="$img" of="$dev" bs=4M status=progress conv=fsync
    sync
    udevadm settle
    echo "Done! Safely detach from the host with: usb detach <busid>"
  '';
in {
  # The shared files-agent.nix (imported externally via flake.nix) expects
  # config.hydrix.username to match this VM's actual user/home directory -
  # override the host-username default that mkInfraVm applies to all infra VMs.
  hydrix.username = lib.mkForce sandboxUser;
  # Scopes the files-agent's port-8888 firewall rule to the files VM's IP on
  # this bridge, same as every profile VM's default.nix does from its own meta.nix.
  hydrix.networking.vmSubnet = meta.subnet;

  # =========================================================================
  # MICROVM CONFIGURATION
  # =========================================================================
  microvm = {
    # Ephemeral rootfs is tmpfs, sized ~50% of this by microvm-nix - needs real
    # headroom since files received through `shard files transfer` (including
    # NixOS ISOs for `usb flash`) land there. 8192 gives ~4GB of usable space.
    mem = 8192;

    interfaces = [
      {
        type = "tap";
        id = meta.tapId;
        mac = meta.tapMac;
      }
    ];

    vsock.cid = meta.vsockCid;
  };

  boot.kernelPackages = pkgs.linuxPackages_latest;

  # =========================================================================
  # NETWORK
  # =========================================================================
  networking.useDHCP = lib.mkForce false;

  systemd.network = {
    enable = true;
    networks."10-usb-sandbox" = {
      matchConfig.MACAddress = meta.tapMac;
      # Own CID as last octet, matching get_vm_ip's subnet.cid derivation in
      # scripts/shard.nix (same convention every profile VM uses).
      address = ["${meta.subnet}.${toString meta.vsockCid}/24"];
      # No gateway - isolated bridge, files VM only, no internet
      linkConfig.RequiredForOnline = "no";
    };
  };

  # =========================================================================
  # HOME LAYOUT
  # Files agent (vsock 14506) is imported externally via flake.nix - it owns
  # ~/shared and the port-8888 transfer listener itself.
  # =========================================================================
  systemd.tmpfiles.rules = [
    "d ${sandboxHome} 0750 ${sandboxUser} users -"
    "d ${mountBase} 0755 root root -"
    "L+ ${sandboxHome}/usb - - - - ${mountBase}"
  ];

  networking.firewall.enable = lib.mkForce true;

  # =========================================================================
  # USERS
  # =========================================================================
  # No wheel or disk group: files from a stick are opened as this user, so it
  # gets no general route to root or to raw devices. Root is reachable only
  # through usb-mount and usb-rw, which check their arguments.
  users.groups.sandbox = {};
  users.users.sandbox = {
    isNormalUser = true;
    group = "sandbox";
    password = "sandbox";
    shell = pkgs.bash;
  };
  services.getty.autologinUser = sandboxUser;

  # A program cannot move its caller's shell, and a shell inside a mount keeps it busy:
  # this function steps out of ~/usb before closing or reopening, and returns after rw.
  programs.bash.interactiveShellInit = ''
    usb() {
      local back=""
      case "''${1:-}" in
        umount | unmount | rw)
          case "$PWD/" in
            ${sandboxHome}/usb/* | ${mountBase}/*)
              back=$PWD
              cd ~ || return
              ;;
          esac
          ;;
      esac
      command usb "$@"
      local rc=$?
      if [ "''${1:-}" = rw ] && [ -n "$back" ] && [ -d "$back" ]; then cd "$back" || true; fi
      return "$rc"
    }
  '';

  security.sudo.extraRules = [
    {
      users = [sandboxUser];
      commands = map (command: {
        inherit command;
        options = ["NOPASSWD"];
      }) ["${usbMount}" "${usbFlash}" "/run/current-system/sw/bin/usb-rw"];
    }
  ];

  users.motd = ''

    ╔══════════════════════════════════════════════════════╗
    ║              USB SANDBOX  -  microvm-usb-sandbox     ║
    ╚══════════════════════════════════════════════════════╝

    The USB drive appears as /dev/sdX once the host attaches it
    (usb attach <busid> usb-sandbox). It arrives read-only.
    Files leave only via the files VM - nothing else has egress.

    COMMANDS
      usb                         - open every partition on the drive under ~/usb/
                                    (asks for the password or recovery key of
                                    BitLocker/LUKS ones)
      usb umount                  - close everything again (and lock encrypted ones)
      usb help                    - the attached drives, their state, what to run next
      usb rw /dev/sdX             - make the drive writable (reopens what is open)
      usb flash <iso> /dev/sdX    - write an ISO/IMG from ~/shared/ onto /dev/sdX
      usb list                    - show block devices + mount state
      usb mount|umount /dev/sdXN  - one partition only
      lsusb, lsblk                - USB device info, block device tree

    Mounts are nosuid,nodev,noexec. Accepted filesystems:
      ${toString mountTypes} (also inside BitLocker/LUKS)

    FILE TRANSFER (from host, via the files VM)
      shard files transfer <src-vm>/<path> usb-sandbox/shared/
        → lands at ~/shared/<name> here; 'cp' it into ~/usb/sdXN/ once the drive is writable
      shard files transfer usb-sandbox/shared/<path> <dst-vm>/<dest>
        → send a file back out the same way

    Ctrl+] to detach console (VM keeps running)

  '';

  # =========================================================================
  # PACKAGES
  # =========================================================================
  environment.systemPackages = with pkgs; [
    # USB & filesystem inspection
    usbutils
    exfatprogs
    ntfs3g
    # Partitioning/formatting
    dosfstools
    util-linux
    # Utilities
    gawk
    gnugrep
    gnused
    unzip
    p7zip
    iproute2
    file
    cryptsetup
    # USB helper
    (writeShellScriptBin "usb" ''
      set -uo pipefail
      helper=${usbMount}

      # The attached drives as lsblk sees them now: each partition's state, then the
      # commands that apply to them, with their real names.
      status() {
        local disk part name fs label state hint_open="" hint_rw="" hint_close=""
        mapfile -t disks < <(lsblk -dnpo NAME,TYPE -I 8 2>/dev/null | awk '$2 == "disk" { print $1 }')
        if [ ''${#disks[@]} -eq 0 ]; then
          echo "No USB drive attached. On the host: usb list, then usb attach <busid> usb-sandbox"
          return
        fi
        echo "Attached now:"
        for disk in "''${disks[@]}"; do
          echo "  $disk  $(lsblk -dno SIZE "$disk" | tr -d ' ')  $(
            [ "$(cat "/sys/class/block/$(basename "$disk")/ro")" = 1 ] && echo read-only || echo writable)"
          while read -r part; do
            fs=$(lsblk -dno FSTYPE "$part")
            [ -n "$fs" ] || continue
            label=$(lsblk -dno LABEL "$part")
            name=$(basename "$part")
            if mountpoint -q "${mountBase}/$name"; then
              state="open at ~/usb/$name ($(findmnt -no OPTIONS "${mountBase}/$name" | grep -qE '(^|,)ro(,|$)' && echo read-only || echo read-write))"
              hint_close=1
              [[ "$state" == *read-only* ]] && hint_rw="$disk"
            else
              case "$fs" in
                BitLocker | crypto_LUKS) state="locked"; hint_open=1 ;;
                ${lib.concatStringsSep " | " mountTypes}) state=closed; hint_open=1 ;;
                *) state="not opened: $fs is not an accepted filesystem" ;;
              esac
            fi
            printf '    %-10s %-12s %-28s %s\n' "$part" "$fs" "''${label:--}" "$state"
          done < <(lsblk -lnpo NAME "$disk")
        done
        echo ""
        echo "Next:"
        [ -n "$hint_open" ] && printf '  %-22s%s\n' "usb" "open the closed ones (asks for BitLocker/LUKS passwords)"
        [ -n "$hint_rw" ] && printf '  %-22s%s\n' "usb rw $hint_rw" "make it writable (reopens what is open)"
        [ -n "$hint_close" ] && printf '  %-22s%s\n' "usb umount" "close everything (locks encrypted ones)"
        [ -z "$hint_open$hint_rw$hint_close" ] && echo "  nothing to open on these drives"
      }

      usage() {
        echo "Usage: usb [command]"
        echo ""
        echo "  (none)                  open every partition on the drive under ~/usb/,"
        echo "                          unlocking BitLocker/LUKS ones (password or recovery key)"
        echo "  umount [/dev/sdXN]      close one or everything, locking encrypted ones"
        echo "  rw /dev/sdX             make the drive writable (reopens what is open)"
        echo "  flash <iso> /dev/sdX    write an ISO/IMG from ~/shared/ onto /dev/sdX"
        echo "  mount /dev/sdXN         open one partition"
        echo "  list                    show block devices + mount state"
        echo "  scan                    detect filesystems on USB drives"
        echo ""
        echo "Mounts are nosuid,nodev,noexec; FAT, exFAT and NTFS files are owned by $(whoami)."
        echo "File transfer runs on the host: shard files transfer <src-vm>/<path> usb-sandbox/shared/"
        echo ""
        status
      }

      # Unlock if encrypted, then mount; says where and whether it is writable.
      open_one() {
        local dev=$1 name fs
        name=$(basename "$dev")
        if mountpoint -q "${mountBase}/$name"; then
          echo "$dev: already open at ~/usb/$name"
          return 0
        fi
        fs=$(lsblk -dno FSTYPE "$dev")
        case "$fs" in
          BitLocker | crypto_LUKS)
            if [ ! -b "/dev/mapper/usb-$name" ]; then
              echo "$dev is $fs encrypted ($(lsblk -dno LABEL "$dev")): enter its password or recovery key"
              sudo "$helper" unlock "$dev" || return 1
            fi
            ;;
        esac
        sudo "$helper" mount "$dev" || return 1
        if [ "$(cat "/sys/class/block/$name/ro" 2>/dev/null)" = 1 ]; then
          echo "$dev: open at ~/usb/$name (read-only; 'cd ~; usb rw /dev/''${name%%[0-9]*}' to write)"
        else
          echo "$dev: open at ~/usb/$name (read-write)"
        fi
      }

      # USB partitions (or partitionless disks) that carry a filesystem or encryption.
      candidates() {
        lsblk -lnpo NAME,FSTYPE -I 8 2>/dev/null | awk 'NF == 2 { print $1 }'
      }

      case "''${1:-}" in
        "")
          mapfile -t devs < <(candidates)
          if [ ''${#devs[@]} -eq 0 ]; then
            echo "No USB drive with a filesystem (attach one from the host: usb attach <busid> usb-sandbox)"
            exit 1
          fi
          rc=0
          for d in "''${devs[@]}"; do open_one "$d" || rc=1; done
          exit "$rc"
          ;;
        mount)
          [ -n "''${2:-}" ] || { usage; exit 1; }
          open_one "$2"
          ;;
        umount | unmount)
          if [ -n "''${2:-}" ]; then
            sudo "$helper" umount "$2"
            exit
          fi
          declare -A seen=()
          for d in ${mountBase}/* /dev/mapper/usb-*; do
            [ -e "$d" ] || continue
            n=$(basename "$d")
            n=''${n#usb-}
            [ -z "''${seen[$n]:-}" ] || continue
            seen[$n]=1
            sudo "$helper" umount "/dev/$n" && echo "Closed /dev/$n"
          done
          ;;
        rw)
          [ -n "''${2:-}" ] || { echo "Usage: usb rw /dev/sdX"; exit 1; }
          usb-rw "$2" || exit 1
          # Mounts and unlocked volumes keep the read-only state they were opened with:
          # close this drive's open partitions and open them again, now writable.
          disk=$(basename "$2")
          disk=''${disk%%[0-9]*}
          reopen=()
          for d in ${mountBase}/"$disk"* /dev/mapper/usb-"$disk"*; do
            [ -e "$d" ] || continue
            n=$(basename "$d")
            n=''${n#usb-}
            [[ " ''${reopen[*]} " == *" /dev/$n "* ]] && continue
            if ! sudo "$helper" umount "/dev/$n"; then
              echo "/dev/$n is busy: leave ~/usb/$n (cd ~), then: usb umount; usb"
              exit 1
            fi
            reopen+=("/dev/$n")
          done
          for d in "''${reopen[@]}"; do open_one "$d"; done
          ;;
        flash)
          [ -n "''${2:-}" ] && [ -n "''${3:-}" ] || { echo "Usage: usb flash <image-in-~/shared> /dev/sdX"; exit 1; }
          img=$2
          [ -f "$img" ] || [ ! -f "${sandboxHome}/shared/$img" ] || img="${sandboxHome}/shared/$img"
          sudo "${usbFlash}" "$img" "$3"
          ;;
        list)
          lsblk -o NAME,SIZE,FSTYPE,LABEL,RO,MOUNTPOINT 2>/dev/null || echo "No block devices"
          ;;
        scan)
          # udev's own probe (lsblk reads its database): nothing here opens the raw device.
          lsblk -po NAME,SIZE,TYPE,FSTYPE,FSVER,LABEL -I 8 2>/dev/null || echo "No USB drives"
          ;;
        status) status ;;
        *) usage ;;
      esac
    '')
  ];
}
