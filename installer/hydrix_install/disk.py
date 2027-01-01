"""Disk selection, Partition Summary Table, dual-boot preparation, and prior-OS preservation."""
from __future__ import annotations

import os
import re
import shlex
import time

from .hw_merge import PreservedHardware
from .models import (
    DiskInfo,
    HardwareProbe,
    InstallConfig,
    InstallerError,
    Logger,
    PartitionInfo,
    human_gb,
    prompt,
    prompt_confirm,
    prompt_password_confirmed,
)
from .transport import Target

EFI_PARTTYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"


def print_partition_summary(disk: DiskInfo, cfg: InstallConfig, log: Logger) -> None:
    """Display a clear pre-format partition summary table before any destructive operation."""
    print("")
    log.info(f"=== Partition Plan for {disk.devpath} ({human_gb(disk.size_bytes)} {disk.model}) ===")
    print(f"  {'Partition':<20} {'Size':>8}  {'FS / Type':<14} {'Detected':<18} {'Action'}")
    print(f"  {'-' * 20} {'-' * 8}  {'-' * 14} {'-' * 18} {'-' * 24}")
    if not disk.partitions:
        action = f"CREATE GPT + {cfg.layout}"
        print(f"  {'(empty disk)':<20} {human_gb(disk.size_bytes):>8}  {'unpartitioned':<14} {'-':<18} {action}")
        print("")
        return

    for p in disk.partitions:
        if cfg.layout.startswith("full-disk-"):
            action = "ERASE (full-disk format)"
        elif p.devpath == cfg.efi_partition_dev:
            action = "PRESERVE (reuse as /boot)"
        elif p.devpath == cfg.nixos_partition_dev:
            action = f"ERASE -> {cfg.layout}"
        else:
            action = "PRESERVE"
        print(
            f"  {p.devpath:<20} {human_gb(p.size_bytes):>8}  "
            f"{(p.fstype or '?'):<14} {(p.os_hint or '-'):<18} {action}"
        )
    print("")


def select_disk_and_layout(
    target: Target,
    probe: HardwareProbe,
    cfg: InstallConfig,
    log: Logger,
    preserved: PreservedHardware | None = None,
) -> DiskInfo:
    """Select target disk, BTRFS disko layout, LUKS passphrase, and (for dual-boot) partitions."""
    # Check if we can reuse prior full-disk disko layout on use-existing reinstall
    if cfg.mode == "use-existing" and preserved is not None:
        if preserved.was_non_disko:
            print("")
            log.info(
                f"Machine '{cfg.serial}' was previously enrolled without disko (setup-hydrix).\n"
                "  Select a declarative BTRFS disko layout below — all machine settings and\n"
                "  custom hardware tweaks in *-hardware.nix will be preserved automatically."
            )
        elif (
            preserved.existing_device
            and preserved.existing_layout
            and not preserved.existing_layout.startswith("dual-boot-")
        ):
            match_disk = next((d for d in probe.disks if d.devpath == preserved.existing_device), None)
            if match_disk and not match_disk.is_live_media:
                print("")
                log.info(
                    f"Existing config uses: device={preserved.existing_device}, "
                    f"layout={preserved.existing_layout}"
                )
                if prompt_confirm("Reinstall onto the same disk and BTRFS layout?", default=True):
                    cfg.device = preserved.existing_device
                    cfg.layout = preserved.existing_layout
                    if preserved.existing_swap_size:
                        cfg.swap_size = preserved.existing_swap_size
                    cfg.efi_bootloader_id = preserved.existing_efi_bootloader_id or f"hydrix-{cfg.serial}"
                    if "luks" in cfg.layout:
                        cfg.disk_password = prompt_password_confirmed("Disk encryption (LUKS) password")
                    return match_disk

    # Select target disk (never silently auto-selecting live USB media!)
    if not probe.disks:
        raise InstallerError("No installable block disks found on target.")

    print("")
    log.info("=== Target Disk Selection ===")
    eligible: list[DiskInfo] = []
    for idx, d in enumerate(probe.disks, 1):
        tags: list[str] = []
        if d.is_live_media:
            tags.append("LIVE MEDIA - DO NOT SELECT")
        elif d.is_current_os:
            tags.append("CURRENT OS" + (" - replaced after kexec" if target.is_remote else " - DANGEROUS"))
        tag_str = f"  [{', '.join(tags)}]" if tags else ""
        print(f"  {idx}) {d.devpath:<15} {human_gb(d.size_bytes):>8}  {d.model}{tag_str}")
        if not d.is_live_media:
            eligible.append(d)

    default_idx = ""
    if len(eligible) == 1:
        default_idx = str(probe.disks.index(eligible[0]) + 1)

    while True:
        raw = prompt(f"Select target disk [1-{len(probe.disks)}]", default=default_idx)
        if not raw.isdigit() or not (1 <= int(raw) <= len(probe.disks)):
            log.warn(f"Enter a number between 1 and {len(probe.disks)}")
            continue
        selected = probe.disks[int(raw) - 1]
        if selected.is_live_media:
            log.warn(f"{selected.devpath} appears to be the live boot medium!")
            if not prompt_confirm("Are you ABSOLUTELY sure you want to overwrite live media?", default=False):
                continue
        break

    cfg.device = selected.devpath
    log.info(f"Selected disk: {cfg.device} ({human_gb(selected.size_bytes)} {selected.model})")

    # Select declarative BTRFS disko layout
    print("")
    log.info("=== Declarative BTRFS Disk Layout ===")
    print("  1) full-disk-luks   - Full disk BTRFS with LUKS encryption [recommended]")
    print("  2) full-disk-plain  - Full disk BTRFS, no encryption")
    print("  3) dual-boot-luks   - Dual-boot BTRFS with LUKS (preserves existing OS & EFI)")
    print("  4) dual-boot-plain  - Dual-boot BTRFS, no encryption (preserves existing OS & EFI)")
    print("")
    lchoice = prompt("Select layout [1-4]", default="1")
    cfg.layout = {
        "1": "full-disk-luks",
        "2": "full-disk-plain",
        "3": "dual-boot-luks",
        "4": "dual-boot-plain",
    }.get(lchoice, "full-disk-luks")
    log.info(f"Layout: {cfg.layout}")

    if "luks" in cfg.layout:
        cfg.disk_password = prompt_password_confirmed("Disk encryption (LUKS) password")

    if cfg.layout.startswith("dual-boot-"):
        _select_dual_boot_efi(selected, cfg, log)
        # Note: in remote mode when target is non-NixOS (current OS mounted on target disk),
        # partition shrinking / creation happens cleanly right after kexec in deploy.py.
        if target.is_nixos() or not selected.is_current_os:
            prepare_dual_boot_space(target, selected, cfg, log)
            detect_existing_os_partitions(target, cfg, log)
    else:
        cfg.efi_bootloader_id = f"hydrix-{cfg.serial}"

    if not cfg.efi_bootloader_id:
        pnum_m = re.search(r"(\d+)$", cfg.nixos_partition_dev or "")
        cfg.efi_bootloader_id = (
            f"hydrix-{cfg.serial}-{pnum_m.group(1)}"
            if (cfg.layout.startswith("dual-boot-") and pnum_m)
            else f"hydrix-{cfg.serial}"
        )

    print_partition_summary(selected, cfg, log)
    return selected


def _select_dual_boot_efi(disk: DiskInfo, cfg: InstallConfig, log: Logger) -> None:
    efi = next((p for p in disk.partitions if p.parttype == EFI_PARTTYPE), None)
    if efi is None:
        efi = next((p for p in disk.partitions if p.fstype == "vfat"), None)

    if efi is not None:
        log.info(f"Detected existing EFI partition: {efi.devpath} ({human_gb(efi.size_bytes)})")
        if prompt_confirm(f"Reuse {efi.devpath} as /boot (not reformatted)?", default=True):
            cfg.efi_partition_dev = efi.devpath
            cfg.efi_partition_id = _stable_efi_id(efi)
            return

    raw = prompt("Enter existing EFI partition path, or leave empty to create a new 512 MiB EFI")
    if raw:
        cfg.efi_partition_dev = raw
        cfg.efi_partition_id = raw


def _stable_efi_id(p: PartitionInfo) -> str:
    if p.uuid:
        return f"/dev/disk/by-uuid/{p.uuid}"
    if p.partuuid:
        return f"/dev/disk/by-partuuid/{p.partuuid}"
    return p.devpath


def resolve_stable_ids(target: Target, cfg: InstallConfig, log: Logger) -> None:
    """Resolve stable /dev/disk/by-partuuid and /dev/disk/by-uuid identifiers for dual-boot."""
    if cfg.nixos_partition_dev:
        res = target.run(f"blkid -o value -s PARTUUID '{cfg.nixos_partition_dev}' 2>/dev/null || true", check=False)
        partuuid = res.stdout.strip()
        cfg.nixos_partition_id = f"/dev/disk/by-partuuid/{partuuid}" if partuuid else cfg.nixos_partition_dev
        log.info(f"NixOS partition ID: {cfg.nixos_partition_id}")
        pnum_m = re.search(r"(\d+)$", cfg.nixos_partition_dev)
        if pnum_m:
            cfg.efi_bootloader_id = f"hydrix-{cfg.serial}-{pnum_m.group(1)}"

    if cfg.efi_partition_dev:
        res = target.run(f"blkid -o value -s UUID '{cfg.efi_partition_dev}' 2>/dev/null || true", check=False)
        uuid = res.stdout.strip()
        if uuid:
            cfg.efi_partition_id = f"/dev/disk/by-uuid/{uuid}"
        else:
            pu = target.run(f"blkid -o value -s PARTUUID '{cfg.efi_partition_dev}' 2>/dev/null || true", check=False).stdout.strip()
            cfg.efi_partition_id = f"/dev/disk/by-partuuid/{pu}" if pu else cfg.efi_partition_dev
        log.info(f"EFI partition ID  : {cfg.efi_partition_id}")


def _free_space_bytes(target: Target, device: str) -> int:
    res = target.run(
        f"parted -s '{device}' unit B print free 2>/dev/null | grep 'Free Space' | tail -1 | awk '{{print $3}}' | tr -d 'B'",
        check=False,
    )
    val = res.stdout.strip()
    return int(val) if val.isdigit() else 0


def _create_dual_boot_partitions(target: Target, device: str, cfg: InstallConfig, log: Logger) -> None:
    """Create EFI (if missing) + NixOS partition in free space via sfdisk and resolve stable IDs."""
    before = set(
        target.run(f"lsblk -rn -o PATH,TYPE '{device}' | awk '$2==\"part\"{{print $1}}'", check=True).stdout.splitlines()
    )

    def _settle_and_new() -> list[str]:
        time.sleep(2)
        target.run(f"partprobe '{device}' 2>/dev/null || true", check=False)
        target.run("udevadm settle --timeout=10 2>/dev/null || true", check=False)
        after = set(
            target.run(f"lsblk -rn -o PATH,TYPE '{device}' | awk '$2==\"part\"{{print $1}}'", check=True).stdout.splitlines()
        )
        return sorted(after - before)

    if not cfg.efi_partition_dev:
        log.info("Creating 512 MiB EFI partition...")
        target.run(f"printf 'size=512MiB,type={EFI_PARTTYPE.upper()}\\n' | sfdisk -a '{device}'", check=True)
        new_parts = _settle_and_new()
        if not new_parts:
            raise InstallerError(f"Failed to detect newly created EFI partition on {device}")
        efi_dev = new_parts[0]
        target.run(["mkfs.vfat", "-F32", efi_dev], check=True)
        cfg.efi_partition_dev = efi_dev
        before.add(efi_dev)
        log.ok(f"Created EFI partition: {efi_dev}")

    log.info("Creating NixOS partition in remaining free space...")
    target.run(f"printf ',\\n' | sfdisk -a '{device}'", check=True)
    new_parts = _settle_and_new()
    if not new_parts:
        raise InstallerError(f"Failed to detect newly created NixOS partition on {device}")
    cfg.nixos_partition_dev = new_parts[-1]
    log.ok(f"Created NixOS partition: {cfg.nixos_partition_dev}")
    resolve_stable_ids(target, cfg, log)


def prepare_dual_boot_space(target: Target, disk: DiskInfo, cfg: InstallConfig, log: Logger) -> None:
    """Ensure a target NixOS partition exists for dual-boot (use free space, reuse partition, or shrink)."""
    while True:
        pct_raw = prompt("Percentage of disk to allocate for NixOS (10-90)", default="50").rstrip("%")
        if pct_raw.isdigit() and 10 <= int(pct_raw) <= 90:
            pct = int(pct_raw)
            break
        log.warn("Enter an integer between 10 and 90")

    nixos_bytes = disk.size_bytes * pct // 100
    if not cfg.efi_partition_dev:
        nixos_bytes += 512 * 1024 * 1024

    free_bytes = _free_space_bytes(target, disk.devpath)
    if free_bytes >= nixos_bytes:
        log.info(f"{human_gb(free_bytes)} unallocated space available — no shrinking needed")
        _create_dual_boot_partitions(target, disk.devpath, cfg, log)
        return

    # Offer to reuse an existing non-EFI, non-swap partition
    reusable = [
        p for p in disk.partitions
        if p.devpath != cfg.efi_partition_dev and p.fstype != "swap"
    ]
    if reusable:
        print("")
        log.info(f"Not enough unallocated space ({human_gb(free_bytes)} free). Existing partitions:")
        for idx, p in enumerate(reusable, 1):
            print(f"  {idx}) {p.devpath:<18} {human_gb(p.size_bytes):>8}  {p.fstype or 'unformatted':<12} {p.os_hint}")
        print("")
        pick = prompt("Enter number to REUSE & ERASE a partition, or leave empty to shrink one instead")
        if pick.isdigit() and 1 <= int(pick) <= len(reusable):
            chosen = reusable[int(pick) - 1]
            cfg.nixos_partition_dev = chosen.devpath
            log.info(f"Will reuse & format {chosen.devpath} for NixOS")
            resolve_stable_ids(target, cfg, log)
            return

    # Shrink an existing partition with a supported filesystem
    shrinkable = [p for p in reusable if p.fstype in ("ntfs", "btrfs", "ext4", "ext3", "ext2", "crypto_LUKS")]
    if not shrinkable:
        raise InstallerError(
            "No shrinkable partition found (ntfs, btrfs, ext2/3/4, or LUKS). Free space manually and retry."
        )

    print("")
    log.info("Select partition to shrink:")
    best = max(range(len(shrinkable)), key=lambda i: shrinkable[i].size_bytes)
    for idx, p in enumerate(shrinkable, 1):
        print(f"  {idx}) {p.devpath:<18} {human_gb(p.size_bytes):>8}  {p.fstype:<12} {p.os_hint}")
    sel = prompt(f"Partition to shrink [1-{len(shrinkable)}]", default=str(best + 1))
    if not sel.isdigit() or not (1 <= int(sel) <= len(shrinkable)):
        raise InstallerError("Invalid shrink partition selection")
    p_shrink = shrinkable[int(sel) - 1]

    needed = nixos_bytes - free_bytes
    new_size = p_shrink.size_bytes - needed
    if new_size < 10 * (1024 ** 3):
        raise InstallerError(
            f"Shrinking {p_shrink.devpath} by {human_gb(needed)} would leave <10 GB. Choose a smaller percentage."
        )

    log.warn(
        f"Will shrink {p_shrink.devpath} ({p_shrink.fstype}): "
        f"{human_gb(p_shrink.size_bytes)} -> {human_gb(new_size)}"
    )
    if not prompt_confirm("Proceed with in-place filesystem & partition shrink?", default=False):
        raise InstallerError("Aborted by user")

    _shrink_partition(target, disk.devpath, p_shrink, new_size, log)
    _create_dual_boot_partitions(target, disk.devpath, cfg, log)


def _shrink_partition(target: Target, disk_dev: str, part: PartitionInfo, new_size_bytes: int, log: Logger) -> None:
    """Safely shrink NTFS, btrfs, ext2/3/4, or LUKS-wrapped filesystem and update GPT via sfdisk."""
    dev = part.devpath
    fstype = part.fstype
    inner_dev = dev
    luks_name = ""

    try:
        if part.is_luks or fstype == "crypto_LUKS":
            luks_name = f"hydrix-resize-{os.getpid()}"
            log.info(f"Opening LUKS container {dev} to shrink inner filesystem...")
            target.run_tty(["cryptsetup", "open", dev, luks_name], check=True)
            inner_dev = f"/dev/mapper/{luks_name}"
            fstype = target.run(f"blkid -o value -s TYPE '{inner_dev}' 2>/dev/null || true", check=False).stdout.strip()
            if not fstype:
                raise InstallerError(f"Could not detect inner filesystem inside LUKS container {dev}")
            log.info(f"Inner filesystem: {fstype}")

        fs_size = new_size_bytes - (4 * 1024 * 1024) if luks_name else new_size_bytes

        if fstype == "ntfs":
            target.run(["ntfsresize", "--no-action", "--force", "--size", str(fs_size), inner_dev], check=True)
            target.run(["ntfsresize", "--force", "--size", str(fs_size), inner_dev], check=True)
        elif fstype == "btrfs":
            mnt = f"/tmp/hydrix-resize-{os.getpid()}"
            target.run(["mkdir", "-p", mnt], check=True)
            try:
                target.run(["mount", "-o", "noatime", inner_dev, mnt], check=True)
                target.run(["btrfs", "filesystem", "resize", str(fs_size), mnt], check=True)
            finally:
                target.run(["umount", mnt], check=False)
                target.run(["rmdir", mnt], check=False)
        elif fstype in ("ext4", "ext3", "ext2"):
            target.run(["e2fsck", "-f", "-y", inner_dev], check=False)
            target.run(["resize2fs", inner_dev, f"{fs_size // 1024}K"], check=True)
        else:
            raise InstallerError(f"Unsupported filesystem '{fstype}' on {dev}; resize manually.")
    finally:
        if luks_name:
            target.run(["cryptsetup", "close", luks_name], check=False)

    devname = os.path.basename(disk_dev)
    sec_sz_raw = target.read_text(f"/sys/class/block/{devname}/queue/logical_block_size", "512")
    sector_size = int(sec_sz_raw) if sec_sz_raw.isdigit() else 512
    pnum_m = re.search(r"(\d+)$", dev)
    if not pnum_m:
        raise InstallerError(f"Cannot parse partition number from {dev}")
    new_sectors = new_size_bytes // sector_size
    log.info(f"Updating partition {pnum_m.group(1)} on {disk_dev} to {new_sectors} sectors...")
    target.run(f"printf ',{new_sectors}\\n' | sfdisk -N {pnum_m.group(1)} '{disk_dev}'", check=True)
    time.sleep(1)
    target.run(f"partprobe '{disk_dev}' 2>/dev/null || true", check=False)
    target.run("udevadm settle --timeout=10 2>/dev/null || true", check=False)


def detect_existing_os_partitions(target: Target, cfg: InstallConfig, log: Logger) -> None:
    """Record BOTH prior LUKS and plain Linux partitions on target disk for dual-boot preservation."""
    cfg.old_luks_devs.clear()
    cfg.old_plain_devs.clear()
    if not cfg.layout.startswith("dual-boot-"):
        return

    res = target.run(f"lsblk -rn -o PATH,TYPE,FSTYPE,UUID '{cfg.device}' 2>/dev/null || true", check=False)
    for line in res.stdout.splitlines():
        parts = line.split()
        if len(parts) < 2 or parts[1] != "part":
            continue
        dev = parts[0]
        if dev in (cfg.nixos_partition_dev, cfg.efi_partition_dev):
            continue
        fstype = parts[2] if len(parts) > 2 else ""
        uuid = parts[3] if len(parts) > 3 else ""

        if fstype == "crypto_LUKS" or target.run(["cryptsetup", "isLuks", dev], check=False).returncode == 0:
            if not uuid:
                uuid = target.run(
                    f"cryptsetup luksDump '{dev}' 2>/dev/null | awk '/^UUID:/{{print $2}}'", check=False
                ).stdout.strip()
            if uuid:
                cfg.old_luks_devs.append((dev, uuid))
                log.info(f"Recorded prior LUKS partition: {dev} ({uuid})")
        elif fstype in ("btrfs", "ext4", "ext3", "xfs"):
            if not uuid:
                uuid = target.run(f"blkid -o value -s UUID '{dev}' 2>/dev/null || true", check=False).stdout.strip()
            if uuid:
                cfg.old_plain_devs.append((dev, fstype, uuid))
                log.info(f"Recorded prior non-LUKS Linux partition: {dev} ({fstype}, {uuid})")


def finalize_dual_boot_entries(target: Target, cfg: InstallConfig, log: Logger) -> str:
    """Inspect mounted /mnt/boot and prior partitions to emit GC-safe GRUB entries for previous NixOS installs.

    Handles all 4 layouts:
      1. Prior GRUB EFI-kernel install (/mnt/boot/grub/grub.cfg -> /old-nixos/kernels/ + configfile)
      2. Prior systemd-boot NixOS install (/mnt/boot/loader/entries/nixos-*.conf + /EFI/nixos/)
      3. Prior non-LUKS NixOS with kernels inside root partition (btrfs @ or ext4)
      4. Prior LUKS-contained NixOS (prompts passphrase with skip option)
    """
    if not cfg.layout.startswith("dual-boot-"):
        return ""

    efi_uuid = target.run(
        f"blkid --probe -o value -s UUID '{cfg.efi_partition_dev}' 2>/dev/null "
        f"|| blkid -o value -s UUID '{cfg.efi_partition_dev}' 2>/dev/null || true",
        check=False,
    ).stdout.strip()
    if not efi_uuid:
        log.warn("Cannot determine EFI UUID — previous NixOS install entries skipped")
        return ""

    entries: list[str] = []
    found_prior_nixos = False

    # 1. Existing GRUB EFI-kernel install
    grub_cfg = target.read_text("/mnt/boot/grub/grub.cfg")
    if grub_cfg:
        has_kernels = bool(re.search(r"^\s*linux\s+/kernels/", grub_cfg, re.MULTILINE))
        has_old = bool(re.search(r"^\s*linux\s+/old-nixos/", grub_cfg, re.MULTILINE))
        if has_old and target.exists("/mnt/boot/old-nixos/grub.cfg"):
            entries.append(
                "menuentry 'Previous Hydrix/NixOS Install (full menu)' {\n"
                "  insmod part_gpt\n  insmod fat\n"
                f"  search --no-floppy --fs-uuid --set=root {efi_uuid}\n"
                "  configfile /old-nixos/grub.cfg\n"
                "}"
            )
            found_prior_nixos = True
        elif has_kernels:
            copy_sh = (
                "mkdir -p /mnt/boot/old-nixos/kernels && "
                "sed 's| /kernels/| /old-nixos/kernels/|g' /mnt/boot/grub/grub.cfg > /mnt/boot/old-nixos/grub.cfg && "
                "for kf in $(grep -oE '/kernels/[^[:space:]]+' /mnt/boot/grub/grub.cfg | sort -u); do "
                "  kn=$(basename \"$kf\"); "
                "  [ -f \"/mnt/boot/kernels/$kn\" ] && cp \"/mnt/boot/kernels/$kn\" \"/mnt/boot/old-nixos/kernels/$kn\" || true; "
                "done"
            )
            if target.run(copy_sh, check=False).returncode == 0:
                log.ok("Preserved prior GRUB NixOS kernels to /boot/old-nixos/kernels/ (GC-safe)")
                entries.append(
                    "menuentry 'Previous Hydrix/NixOS Install (full menu)' {\n"
                    "  insmod part_gpt\n  insmod fat\n"
                    f"  search --no-floppy --fs-uuid --set=root {efi_uuid}\n"
                    "  configfile /old-nixos/grub.cfg\n"
                    "}"
                )
                found_prior_nixos = True

    # 2. Prior systemd-boot NixOS install (/mnt/boot/loader/entries/nixos-*.conf)
    sd_list = target.run(
        "ls -1t /mnt/boot/loader/entries/nixos-*.conf 2>/dev/null | head -1 || true", check=False
    ).stdout.strip()
    if sd_list:
        conf_text = target.read_text(sd_list)
        k_m = re.search(r"^linux\s+(\S+)", conf_text, re.MULTILINE)
        i_m = re.search(r"^initrd\s+(\S+)", conf_text, re.MULTILINE)
        o_m = re.search(r"^options\s+(.+)$", conf_text, re.MULTILINE)
        if k_m and i_m and o_m:
            k_rel = k_m.group(1).lstrip("/")
            i_rel = i_m.group(1).lstrip("/")
            opts = o_m.group(1).strip()
            cp_res = target.run(
                "mkdir -p /mnt/boot/old-nixos/systemd-boot && "
                f"cp '/mnt/boot/{k_rel}' /mnt/boot/old-nixos/systemd-boot/vmlinuz && "
                f"cp '/mnt/boot/{i_rel}' /mnt/boot/old-nixos/systemd-boot/initrd",
                check=False,
            )
            if cp_res.returncode == 0:
                log.ok(f"Preserved prior systemd-boot NixOS entry from {os.path.basename(sd_list)}")
                entries.append(
                    "menuentry 'Previous NixOS (systemd-boot)' {\n"
                    "  insmod part_gpt\n  insmod fat\n"
                    f"  search --no-floppy --fs-uuid --set=root {efi_uuid}\n"
                    f"  linux /old-nixos/systemd-boot/vmlinuz {opts}\n"
                    "  initrd /old-nixos/systemd-boot/initrd\n"
                    "}"
                )
                found_prior_nixos = True

    # 3. Prior non-LUKS NixOS whose kernels weren't on EFI (plain btrfs/ext4 root partition)
    if not found_prior_nixos and cfg.old_plain_devs:
        for dev, fstype, uuid in cfg.old_plain_devs:
            entry = _extract_prior_nixos(target, dev, fstype, uuid[:8], f"Previous NixOS ({dev})", efi_uuid)
            if entry:
                log.ok(f"Extracted prior non-LUKS NixOS kernel/initrd from {dev} ({fstype})")
                entries.append(entry)
                found_prior_nixos = True

    # 4. Prior LUKS-contained NixOS (cryptomount referenced in old grub.cfg)
    if grub_cfg and cfg.old_luks_devs:
        for dev, uuid in cfg.old_luks_devs:
            nodash = uuid.replace("-", "")
            if not re.search(rf"cryptomount.*({re.escape(uuid)}|{re.escape(nodash)})", grub_cfg):
                continue
            if not prompt_confirm(
                f"Found prior LUKS NixOS on {dev}. Unlock it now to extract kernel/initrd to EFI?",
                default=True,
            ):
                continue
            mapper = f"hydrix-extract-{uuid[:8]}"
            try:
                target.run_tty(["cryptsetup", "open", dev, mapper], check=True)
                inner = target.run(
                    f"blkid -o value -s TYPE '/dev/mapper/{mapper}' 2>/dev/null || true", check=False
                ).stdout.strip()
                entry = _extract_prior_nixos(
                    target, f"/dev/mapper/{mapper}", inner, uuid[:8], f"Previous NixOS - LUKS ({dev})", efi_uuid
                )
                if entry:
                    log.ok(f"Extracted prior LUKS NixOS kernel/initrd from {dev}")
                    entries.append(entry)
            finally:
                target.run(["cryptsetup", "close", mapper], check=False)

    cfg.grub_extra_entries = "\n".join(entries)
    return cfg.grub_extra_entries


def _extract_prior_nixos(
    target: Target, dev: str, fstype: str, short: str, title: str, efi_uuid: str
) -> str:
    """Copy a prior NixOS's current kernel and initrd to /mnt/boot/old-nixos/<short>; return its GRUB entry.

    The filesystem is mounted read-only at its top level, so a btrfs layout with /nix in its own
    subvolume (Hydrix: @ and @nix) is found as well as a plain one. The system profile's links are
    absolute /nix/store paths, so they are resolved inside the mounted /nix, never the live system's.
    The entry passes only init= and the system's own kernel-params, as NixOS's own GRUB entries do:
    its initrd mounts root (and unlocks LUKS) from its own configuration.
    """
    mnt = f"/tmp/hydrix-probe-{short}"
    dest = f"/mnt/boot/old-nixos/{short}"
    opts = "ro,subvolid=5" if fstype == "btrfs" else "ro"
    sh = (
        f"mnt={shlex.quote(mnt)}; dest={shlex.quote(dest)}\n"
        f"mkdir -p \"$mnt\" && mount -o {opts} {shlex.quote(dev)} \"$mnt\" 2>/dev/null || exit 0\n"
        'nixdir=""\n'
        'for r in "$mnt/@" "$mnt/@root" "$mnt/root" "$mnt"; do\n'
        '  [ -f "$r/etc/NIXOS" ] || continue\n'
        '  for n in "$mnt/@nix" "$mnt/nix" "$r/nix"; do\n'
        '    [ -L "$n/var/nix/profiles/system" ] && { nixdir=$n; break; }\n'
        '  done\n'
        '  [ -n "$nixdir" ] && break\n'
        'done\n'
        'res() {\n'
        '  p=$1; n=0\n'
        '  while [ -L "$p" ] && [ $n -lt 20 ]; do\n'
        '    t=$(readlink "$p")\n'
        '    case "$t" in\n'
        '      /nix/*) p="$nixdir/${t#/nix/}" ;;\n'
        '      /*) return 1 ;;\n'
        '      *) p="$(dirname "$p")/$t" ;;\n'
        '    esac\n'
        '    n=$((n + 1))\n'
        '  done\n'
        '  printf "%s" "$p"\n'
        '}\n'
        'if [ -n "$nixdir" ] && sys=$(res "$nixdir/var/nix/profiles/system") \\\n'
        '  && k=$(res "$sys/kernel") && ird=$(res "$sys/initrd") && [ -f "$k" ] && [ -f "$ird" ]; then\n'
        '  mkdir -p "$dest" && cp "$k" "$dest/vmlinuz" && cp "$ird" "$dest/initrd" \\\n'
        '    && echo "INIT=/nix/store/${sys#"$nixdir"/store/}/init" \\\n'
        '    && echo "PARAMS=$(cat "$sys/kernel-params" 2>/dev/null)"\n'
        'fi\n'
        'umount "$mnt" 2>/dev/null; rmdir "$mnt" 2>/dev/null; exit 0\n'
    )
    out = target.run("sh -s", input_text=sh, check=False).stdout
    init = next((l[5:] for l in out.splitlines() if l.startswith("INIT=")), "")
    params = next((l[7:] for l in out.splitlines() if l.startswith("PARAMS=")), "")
    if not init.startswith("/nix/store/"):
        return ""
    return (
        f"menuentry '{title}' {{\n"
        "  insmod part_gpt\n  insmod fat\n"
        f"  search --no-floppy --fs-uuid --set=root {efi_uuid}\n"
        f"  linux /old-nixos/{short}/vmlinuz init={init} {params}\n"
        f"  initrd /old-nixos/{short}/initrd\n"
        "}"
    )


def wipe_target_before_disko(target: Target, cfg: InstallConfig, log: Logger) -> None:
    """Clean up leftover mounts/headers safely — NEVER runs partx -d on dual-boot disks!"""
    target.run("swapoff /mnt/.hydrix-install-swap /mnt/.swapfile 2>/dev/null || true", check=False)
    target.run("fuser -km /mnt 2>/dev/null || true", check=False)
    target.run("umount -R /mnt 2>/dev/null || umount -Rl /mnt 2>/dev/null || true", check=False)
    target.run("cryptsetup close cryptroot 2>/dev/null || true", check=False)

    if cfg.layout.startswith("full-disk-"):
        dev = cfg.device
        log.info(f"Wiping partition table and stale LUKS headers on {dev}...")
        target.run(f"swapoff '{dev}'?* 2>/dev/null || true", check=False)
        target.run(["partx", "-d", dev], check=False)
        target.run(["wipefs", "-a", dev], check=False)
        target.run(["sgdisk", "--zap-all", dev], check=False)
        # Zero first 2 GiB so stale LUKS2 headers at any EFI offset cannot trip disko
        target.run(["dd", "if=/dev/zero", f"of={dev}", "bs=1M", "count=2048", "status=none"], check=False)
    else:
        # Dual-boot: NEVER touch the disk partition table or other partitions!
        # Wipe signatures & stale LUKS headers ONLY on the target nixosPartition.
        part = cfg.nixos_partition_dev
        if not part:
            raise InstallerError("Dual-boot layout missing nixos_partition_dev")
        log.info(f"Wiping stale signatures/LUKS headers on dual-boot target {part} only...")
        target.run("systemctl stop udisks2.service 2>/dev/null || true", check=False)
        target.run(["umount", cfg.efi_partition_dev], check=False)
        target.run(["umount", part], check=False)
        target.run(["wipefs", "-a", part], check=False)
        target.run(["dd", "if=/dev/zero", f"of={part}", "bs=1M", "count=32", "status=none"], check=False)
    time.sleep(1)
