"""Unified hardware, network, and disk probing over LocalTarget or SshTarget."""
from __future__ import annotations

import json
import os
import re
import secrets
from typing import Any

from .models import DiskInfo, HardwareProbe, Logger, PartitionInfo, sanitize_serial
from .transport import Target

# Single self-contained POSIX/bash probe executed on the target in one round-trip.
# Uses only standard sysfs + util-linux tools (works on minimal NixOS ISO, Ubuntu, Debian, Arch, Fedora).
_TARGET_PROBE_SH = r"""
set -u
export LC_ALL=C

read_first() {
  for p in "$@"; do
    if [ -r "$p" ]; then
      v=$(tr -d '\r\n' < "$p" 2>/dev/null || true)
      if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
    fi
  done
}

# Board / product name
board_name=$(read_first /sys/class/dmi/id/board_name)
product_name=$(read_first /sys/class/dmi/id/product_name)
sys_vendor=$(read_first /sys/class/dmi/id/sys_vendor)
board_vendor=$(read_first /sys/class/dmi/id/board_vendor)

# CPU vendor
cpu_vendor="generic"
if grep -q "GenuineIntel" /proc/cpuinfo 2>/dev/null; then
  cpu_vendor="intel"
elif grep -q "AuthenticAMD" /proc/cpuinfo 2>/dev/null; then
  cpu_vendor="amd"
fi

# Virtualization & physical ethernet interface
virt="bare-metal"
wan_device=""
if printf '%s' "$sys_vendor" | grep -qi "vmware"; then
  virt="vmware"
elif printf '%s' "$sys_vendor" | grep -qiE "qemu|kvm"; then
  virt="qemu"
fi
if [ "$virt" != "bare-metal" ]; then
  for d in /sys/class/net/*; do
    [ -e "$d" ] || continue
    iface=$(basename "$d")
    case "$iface" in
      lo|br-*|tap*|veth*|virbr*|docker*|dummy*|wl*) continue ;;
    esac
    if [ -e "$d/device" ]; then
      wan_device="$iface"
      break
    fi
  done
fi

# WiFi PCI (Strategy 1: wl*, Strategy 2: vfio-pci class 0x028000, Strategy 3: all PCI class 0x028000)
wifi_pci_addr=""
wifi_pci_id=""
pci_id_for() {
  v=$(cat "/sys/bus/pci/devices/$1/vendor" 2>/dev/null || true)
  d=$(cat "/sys/bus/pci/devices/$1/device" 2>/dev/null || true)
  if [ -n "$v" ] && [ -n "$d" ]; then
    printf '%s:%s' "${v#0x}" "${d#0x}"
  fi
}

for iface in /sys/class/net/wl*; do
  [ -e "$iface/device" ] || continue
  p=$(readlink -f "$iface/device" 2>/dev/null || true)
  a=$(basename "$p" 2>/dev/null || true)
  if [ -n "$a" ] && [ "$a" != "device" ]; then
    wifi_pci_addr="$a"
    wifi_pci_id=$(pci_id_for "$a")
    break
  fi
done
if [ -z "$wifi_pci_addr" ]; then
  for dev in /sys/bus/pci/drivers/vfio-pci/*/ /sys/bus/pci/devices/*/; do
    [ -e "${dev}class" ] || continue
    cls=$(cat "${dev}class" 2>/dev/null || true)
    if [ "$cls" = "0x028000" ]; then
      a=$(basename "${dev%/}")
      wifi_pci_addr="$a"
      wifi_pci_id=$(pci_id_for "$a")
      break
    fi
  done
fi

# The card's host driver (for hydrix.hardware.vfio.blacklistedModules): the bound one, or,
# when vfio-pci already holds it, what its modalias resolves to
wifi_driver=""
if [ -n "$wifi_pci_addr" ]; then
  wifi_driver=$(basename "$(readlink -f "/sys/bus/pci/devices/$wifi_pci_addr/driver/module" 2>/dev/null)" 2>/dev/null || true)
  case "$wifi_driver" in
    vfio_pci|vfio-pci|module|.|"")
      wifi_driver=$(modprobe -R "$(cat "/sys/bus/pci/devices/$wifi_pci_addr/modalias" 2>/dev/null)" 2>/dev/null | grep -v '^vfio' | head -1 || true)
      ;;
  esac
fi

# Display resolution from DRM sysfs (works on TTY/Wayland/SSH without xrandr)
drm_res=""
for status_f in /sys/class/drm/card*-*/status; do
  [ -r "$status_f" ] || continue
  if [ "$(cat "$status_f" 2>/dev/null)" = "connected" ]; then
    modes_f="${status_f%/status}/modes"
    if [ -r "$modes_f" ]; then
      drm_res=$(head -n 1 "$modes_f" 2>/dev/null || true)
      [ -n "$drm_res" ] && break
    fi
  fi
done

# Current WiFi SSID / password (best-effort across nmcli, iwgetid, iw, wpa_cli)
wifi_ssid=""
wifi_pass=""
if command -v nmcli >/dev/null 2>&1; then
  wifi_show=$(nmcli dev wifi show 2>/dev/null || true)
  if [ -n "$wifi_show" ]; then
    wifi_ssid=$(printf '%s\n' "$wifi_show" | sed -n 's/^SSID:[[:space:]]*//p' | head -1)
    wifi_pass=$(printf '%s\n' "$wifi_show" | sed -n 's/^Password:[[:space:]]*//p' | head -1)
  fi
  if [ -z "$wifi_ssid" ]; then
    wifi_ssid=$(nmcli -t -f active,ssid dev wifi 2>/dev/null | sed -n 's/^yes://p' | head -1 || true)
  fi
fi
if [ -z "$wifi_ssid" ] && command -v iwgetid >/dev/null 2>&1; then
  wifi_ssid=$(iwgetid -r 2>/dev/null || true)
fi
if [ -z "$wifi_ssid" ] && command -v iw >/dev/null 2>&1; then
  for iface in /sys/class/net/wl*; do
    [ -e "$iface" ] || continue
    wifi_ssid=$(iw dev "$(basename "$iface")" link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -1 || true)
    [ -n "$wifi_ssid" ] && break
  done
fi

# NixOS version / firmware / memory / CPUs
is_efi="false"; [ -d /sys/firmware/efi ] && is_efi="true"
is_nixos="false"; [ -f /etc/NIXOS ] && is_nixos="true"
nixos_ver=""
if command -v nixos-version >/dev/null 2>&1; then
  nixos_ver=$(nixos-version 2>/dev/null | grep -oE '^[0-9]+\.[0-9]+' || true)
fi
mem_mb=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null || echo 0)
cpus=$(nproc 2>/dev/null || echo 1)

# Live/root backing mount sources (for live-media safety filtering)
live_sources=""
for mp in / /iso /nix/.ro-store /run/medium /run/archiso/bootmnt /cdrom; do
  src=$(findmnt -n -o SOURCE "$mp" 2>/dev/null | sed 's/\[.*\]//' || true)
  [ -n "$src" ] && live_sources="${live_sources}${mp}=${src};"
done

printf 'board_name=%s\n' "$board_name"
printf 'product_name=%s\n' "$product_name"
printf 'sys_vendor=%s\n' "$sys_vendor"
printf 'cpu_vendor=%s\n' "$cpu_vendor"
printf 'virt=%s\n' "$virt"
printf 'wan_device=%s\n' "$wan_device"
printf 'wifi_pci_addr=%s\n' "$wifi_pci_addr"
printf 'wifi_pci_id=%s\n' "$wifi_pci_id"
printf 'wifi_driver=%s\n' "$wifi_driver"
printf 'drm_res=%s\n' "$drm_res"
printf 'wifi_ssid=%s\n' "$wifi_ssid"
printf 'wifi_pass=%s\n' "$wifi_pass"
printf 'is_efi=%s\n' "$is_efi"
printf 'is_nixos=%s\n' "$is_nixos"
printf 'nixos_ver=%s\n' "$nixos_ver"
printf 'mem_mb=%s\n' "$mem_mb"
printf 'cpus=%s\n' "$cpus"
printf 'live_sources=%s\n' "$live_sources"
"""


def _derive_serial(board_name: str, product_name: str) -> str:
    """Match Hydrix's rebuild/installer convention: mb-<board_name> (non-root readable)."""
    for prefix, raw in (("mb", board_name), ("prod", product_name)):
        cleaned = sanitize_serial(raw)
        if cleaned and cleaned not in ("default-string", "not-applicable", "to-be-filled-by-o-e-m"):
            return f"{prefix}-{cleaned[:50]}".rstrip("-")
    return f"hydrix-{secrets.token_hex(4)}"


def _probe_disks(target: Target, live_sources_raw: str, log: Logger) -> list[DiskInfo]:
    res = target.run(
        ["lsblk", "--json", "-b", "-o", "NAME,PATH,SIZE,MODEL,TYPE,FSTYPE,PARTTYPE,UUID,PARTUUID,MOUNTPOINT,PKNAME"],
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        log.warn(
            f"Full lsblk probe failed (rc={res.returncode}: {(res.stderr or '').strip()[:160]}); retrying with minimal columns..."
        )
        res = target.run(
            ["lsblk", "--json", "-b", "-o", "NAME,SIZE,MODEL,TYPE,FSTYPE,MOUNTPOINT"],
            check=False,
        )
    if res.returncode != 0 or not res.stdout.strip():
        log.warn(f"lsblk returned no disk data (rc={res.returncode}: {(res.stderr or '').strip()[:200]})")
        return []

    try:
        data: dict[str, Any] = json.loads(res.stdout)
    except json.JSONDecodeError as exc:
        log.warn(f"Failed to parse lsblk JSON ({exc}); raw output: {res.stdout[:200]!r}")
        return []

    # Resolve parent disks of live-media mountpoints and current root
    live_mp_devs: dict[str, str] = {}
    for item in live_sources_raw.split(";"):
        if "=" in item:
            mp, src = item.split("=", 1)
            live_mp_devs[mp] = src

    live_disk_names: set[str] = set()
    root_disk_names: set[str] = set()

    def _collect_parent_disks(dev_src: str, bucket: set[str]) -> None:
        if not dev_src.startswith("/dev/"):
            return
        # Walk inverse dependency chain (-s) all the way up through LUKS/LVM/partitions to the base disk
        out = target.run(["lsblk", "-s", "-no", "NAME", dev_src], check=False).stdout
        for line in out.splitlines():
            tok = line.strip().lstrip("`|-─└├ ")
            if tok:
                bucket.add(tok)
        base = re.sub(r"p?[0-9]+$", "", os.path.basename(dev_src))
        if base:
            bucket.add(base)

    for mp, src in live_mp_devs.items():
        if mp == "/":
            _collect_parent_disks(src, root_disk_names)
        else:
            _collect_parent_disks(src, live_disk_names)

    # On a live ISO, / is overlay/tmpfs; /iso or /nix/.ro-store or /run/medium identifies the USB.
    # Also check if any mounted partition is a squashfs/iso9660 live stick.
    disks: list[DiskInfo] = []
    for blk in data.get("blockdevices", []):
        if blk.get("type") != "disk":
            continue
        name = blk.get("name", "")
        if re.match(r"^(loop|sr|fd|zram|ram)", name):
            continue
        path = blk.get("path") or f"/dev/{name}"
        size_bytes = int(blk.get("size") or 0)
        model = (blk.get("model") or "").strip()

        parts: list[PartitionInfo] = []
        has_iso_fs = (blk.get("fstype") or "") in ("iso9660", "squashfs")
        for child in blk.get("children") or []:
            if child.get("type") != "part":
                continue
            cname = child.get("name", "")
            cpath = child.get("path") or f"/dev/{cname}"
            fstype = (child.get("fstype") or "").strip()
            parttype = (child.get("parttype") or "").strip().lower()
            mp = (child.get("mountpoint") or "").strip()
            if fstype in ("iso9660", "squashfs") or mp in ("/iso", "/run/medium", "/cdrom"):
                has_iso_fs = True

            is_luks = fstype == "crypto_LUKS"
            if not is_luks and not fstype:
                # blkid/lsblk sometimes misses LUKS2 headers in live environments
                if target.run(["cryptsetup", "isLuks", cpath], check=False).returncode == 0:
                    is_luks = True
                    fstype = "crypto_LUKS"

            os_hint = ""
            if parttype == "c12a7328-f81f-11d2-ba4b-00a0c93ec93b":
                os_hint = "EFI System"
            elif fstype == "ntfs":
                os_hint = "Windows / NTFS"
            elif is_luks:
                os_hint = "LUKS encrypted"
            elif fstype == "btrfs":
                os_hint = "Linux (btrfs)"
            elif fstype in ("ext4", "ext3", "ext2", "xfs"):
                os_hint = f"Linux ({fstype})"
            elif fstype == "swap":
                os_hint = "swap"

            parts.append(PartitionInfo(
                devpath=cpath,
                name=cname,
                size_bytes=int(child.get("size") or 0),
                fstype=fstype,
                parttype=parttype,
                uuid=(child.get("uuid") or "").strip(),
                partuuid=(child.get("partuuid") or "").strip(),
                mountpoint=mp,
                is_luks=is_luks,
                os_hint=os_hint,
            ))

        is_live = has_iso_fs or (name in live_disk_names)
        is_current_os = name in root_disk_names
        disks.append(DiskInfo(
            devpath=path,
            name=name,
            size_bytes=size_bytes,
            model=model,
            is_live_media=is_live,
            is_current_os=is_current_os,
            partitions=parts,
        ))
    return disks


def probe_target(target: Target, log: Logger) -> HardwareProbe:
    """Run full hardware + disk probe on the target (local or remote over SSH)."""
    log.info("Probing target hardware and disks...")
    res = target.run("bash -s", input_text=_TARGET_PROBE_SH, check=True)
    kv: dict[str, str] = {}
    for line in res.stdout.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()

    virt = kv.get("virt", "bare-metal")
    vfio_enable = virt == "bare-metal"
    wan_mode = "pci-passthrough" if vfio_enable else "macvtap"
    wan_device = kv.get("wan_device", "")
    if virt == "vmware" and not wan_device:
        wan_device = "ens33"
    elif virt == "qemu" and not wan_device:
        wan_device = "ens3"

    raw_pci = kv.get("wifi_pci_addr", "")
    wifi_pci = raw_pci.removeprefix("0000:") if raw_pci else ""
    wifi_id = kv.get("wifi_pci_id", "")
    if vfio_enable and not wifi_pci:
        log.warn("Could not detect WiFi hardware — using placeholder 00:14.3 (edit after install if needed)")
        wifi_pci = "00:14.3"
        wifi_id = "8086:0000"

    serial = _derive_serial(kv.get("board_name", ""), kv.get("product_name", ""))
    drm_res = kv.get("drm_res", "") or "auto"
    state_ver = kv.get("nixos_ver", "") or "26.05"

    disks = _probe_disks(target, kv.get("live_sources", ""), log)

    probe = HardwareProbe(
        serial=serial,
        platform=kv.get("cpu_vendor", "intel"),
        virt=virt,
        vfio_enable=vfio_enable,
        wan_mode=wan_mode,
        wan_device=wan_device,
        wifi_pci_address=wifi_pci,
        wifi_pci_id=wifi_id,
        wifi_driver=kv.get("wifi_driver", ""),
        wifi_ssid=kv.get("wifi_ssid", ""),
        wifi_password=kv.get("wifi_pass", ""),
        grub_gfxmode=drm_res,
        state_version=state_ver,
        is_efi=kv.get("is_efi") == "true",
        is_nixos=kv.get("is_nixos") == "true",
        mem_total_mb=int(kv.get("mem_mb") or 0),
        cpu_count=int(kv.get("cpus") or 1),
        disks=disks,
    )

    log.info(f"  Board ID  : {probe.serial}")
    log.info(f"  Platform  : {probe.platform} ({probe.virt})")
    if probe.vfio_enable:
        log.info(f"  WiFi PCI  : {probe.wifi_pci_address} ({probe.wifi_pci_id}, driver {probe.wifi_driver or 'unknown'})")
    else:
        log.info(f"  WAN       : {probe.wan_device} ({probe.wan_mode})")
    log.info(f"  Display   : {probe.grub_gfxmode}")
    log.info(f"  Disks     : {len(probe.disks)} detected")
    return probe
