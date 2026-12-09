"""Lossless reconciliation of machines/<serial>-hardware.nix and machines/<serial>.nix.

Enables zero-config reinstalls of machines originally enrolled via setup-hydrix
(e.g. ext4 + hydrix.disko.enable = false) onto declarative BTRFS + disko while
preserving hand-maintained hardware tweaks (extra kernel modules, ASUS profiles,
explicit grub.gfxmodeEfi, etc.).
"""
from __future__ import annotations

import dataclasses
import re
from pathlib import Path

from .models import InstallConfig, Logger


@dataclasses.dataclass
class PreservedHardware:
    was_non_disko: bool = False
    existing_device: str = ""
    existing_layout: str = ""
    existing_swap_size: str = ""
    existing_efi_bootloader_id: str = ""
    initrd_kernel_modules: list[str] = dataclasses.field(default_factory=list)
    kernel_modules: list[str] = dataclasses.field(default_factory=list)
    extra_hardware_blocks: list[str] = dataclasses.field(default_factory=list)
    explicit_gfxmode: str = ""
    existing_platform: str = ""
    existing_wifi_pci: str = ""
    existing_is_asus: str = ""


def _extract_nix_string_list(text: str, attr_path: str) -> list[str]:
    """Extract quoted strings from `attr_path = [ "a" "b" ];`."""
    pat = re.compile(rf"^\s*{re.escape(attr_path)}\s*=\s*\[([^\]]*)\]\s*;", re.MULTILINE | re.DOTALL)
    m = pat.search(text)
    if not m:
        return []
    return re.findall(r'"([^"]+)"', m.group(1))


def _find_matching_brace(text: str, open_idx: int) -> int:
    """Return index of '}' matching '{' at open_idx, respecting strings and # comments."""
    depth = 0
    i = open_idx
    n = len(text)
    in_str = False
    while i < n:
        ch = text[i]
        if in_str:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == '"':
                in_str = False
            i += 1
            continue
        if ch == "#":
            nl = text.find("\n", i)
            i = n if nl == -1 else nl + 1
            continue
        if ch == '"':
            in_str = True
            i += 1
            continue
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return i
        i += 1
    return -1


def _extract_attr_block(text: str, name: str) -> str | None:
    """Extract `name = { ... };` block body (including the opening/closing braces)."""
    m = re.search(rf"(^|\n)([ \t]*{re.escape(name)}\s*=\s*\{{)", text)
    if not m:
        return None
    brace_start = text.find("{", m.start(2))
    brace_end = _find_matching_brace(text, brace_start)
    if brace_end == -1:
        return None
    # Include trailing semicolon if present
    end = brace_end + 1
    while end < len(text) and text[end] in " \t":
        end += 1
    if end < len(text) and text[end] == ";":
        end += 1
    return text[m.start(2):end]


def inspect_existing_hardware(hw_file: Path) -> PreservedHardware:
    """Extract disko metadata and hand-maintained hardware tweaks from an existing *-hardware.nix."""
    info = PreservedHardware()
    if not hw_file.is_file():
        return info

    text = hw_file.read_text(encoding="utf-8")

    # Strip comments only for simple key checks
    uncommented = "\n".join(line.split("#", 1)[0] for line in text.splitlines())

    disko_block = _extract_attr_block(uncommented, "disko") or ""
    if re.search(r"\benable\s*=\s*false\s*;", disko_block):
        info.was_non_disko = True
    if m := re.search(r'\bdevice\s*=\s*"([^"]+)"', disko_block):
        info.existing_device = m.group(1)
    if m := re.search(r'\blayout\s*=\s*"([^"]+)"', disko_block):
        info.existing_layout = m.group(1)
    if m := re.search(r'\bswapSize\s*=\s*"([^"]+)"', disko_block):
        info.existing_swap_size = m.group(1)
    if m := re.search(r'\befiBootloaderId\s*=\s*"([^"]+)"', disko_block):
        info.existing_efi_bootloader_id = m.group(1)

    hw_block = _extract_attr_block(text, "hardware") or ""
    hw_uncommented = "\n".join(line.split("#", 1)[0] for line in hw_block.splitlines())
    if m := re.search(r'\bplatform\s*=\s*"([^"]+)"', hw_uncommented):
        info.existing_platform = m.group(1)
    if m := re.search(r'\bwifiPciAddress\s*=\s*"([^"]+)"', hw_uncommented):
        info.existing_wifi_pci = m.group(1)
    if m := re.search(r'\bisAsus\s*=\s*(true|false)', hw_uncommented):
        info.existing_is_asus = m.group(1)
    if m := re.search(r'\bgrub\.gfxmodeEfi\s*=\s*"([^"]+)"', hw_uncommented):
        if m.group(1) != "auto":
            info.explicit_gfxmode = m.group(1)

    # Preserve hand-added sub-blocks inside hydrix.hardware (e.g. asus, bluetooth, i2c, touchpad)
    for sub in ("asus", "bluetooth", "i2c", "touchpad"):
        sub_block = _extract_attr_block(hw_block, sub)
        if sub_block is not None:
            # Ignore commented-only lines (already guaranteed because _extract_attr_block matches start-of-line)
            info.extra_hardware_blocks.append(sub_block)

    info.initrd_kernel_modules = _extract_nix_string_list(uncommented, "boot.initrd.kernelModules")
    info.kernel_modules = _extract_nix_string_list(uncommented, "boot.kernelModules")
    return info


def strip_disko_managed_sections(raw_hw_nix: str) -> str:
    """Remove fileSystems.*, swapDevices, and boot.initrd.luks.* since disko declares them."""
    lines = raw_hw_nix.splitlines(keepends=True)
    out: list[str] = []
    skipping = False
    depth = 0
    for line in lines:
        code = line.split("#", 1)[0]
        stripped = code.strip()
        delta = (code.count("{") - code.count("}")) + (code.count("[") - code.count("]"))
        if skipping:
            depth += delta
            if depth <= 0 and stripped.endswith(";"):
                skipping = False
                depth = 0
            continue
        if re.match(r"^(fileSystems\.|swapDevices\b|boot\.initrd\.luks\.)", stripped):
            depth = delta
            if depth > 0 or not stripped.endswith(";"):
                skipping = True
            else:
                depth = 0
            continue
        out.append(line)
    return "".join(out)


def _merge_module_list(nix_text: str, attr_path: str, extra: list[str]) -> str:
    """Union `extra` module names into `attr_path = [ ... ];` without duplicating."""
    if not extra:
        return nix_text
    pat = re.compile(rf"(^\s*{re.escape(attr_path)}\s*=\s*\[)([^\]]*)(\]\s*;)", re.MULTILINE | re.DOTALL)
    m = pat.search(nix_text)
    if not m:
        return nix_text
    existing = re.findall(r'"([^"]+)"', m.group(2))
    merged = list(existing)
    for mod in extra:
        if mod not in merged:
            merged.append(mod)
    if merged == existing:
        return nix_text
    rendered = " ".join(f'"{mod}"' for mod in merged)
    return nix_text[:m.start()] + f"{m.group(1)} {rendered} {m.group(3)}" + nix_text[m.end():]


def build_hardware_nix(
    raw_scan_nix: str,
    template_path: Path,
    cfg: InstallConfig,
    preserved: PreservedHardware | None = None,
    log: Logger | None = None,
) -> str:
    """Combine fresh nixos-generate-config scan, preserved hand tweaks, and hydrix.hardware/disko block."""
    body = strip_disko_managed_sections(raw_scan_nix)

    gfxmode = cfg.grub_gfxmode
    extra_blocks: list[str] = []
    if preserved is not None:
        if preserved.initrd_kernel_modules:
            body = _merge_module_list(body, "boot.initrd.kernelModules", preserved.initrd_kernel_modules)
        if preserved.kernel_modules:
            body = _merge_module_list(body, "boot.kernelModules", preserved.kernel_modules)
        if preserved.explicit_gfxmode:
            gfxmode = preserved.explicit_gfxmode
        extra_blocks = list(preserved.extra_hardware_blocks)
        if log and (preserved.initrd_kernel_modules or preserved.kernel_modules or extra_blocks or preserved.explicit_gfxmode):
            log.ok(
                "Preserved existing hardware tweaks from prior *-hardware.nix: "
                f"initrd={preserved.initrd_kernel_modules}, kernel={preserved.kernel_modules}, "
                f"blocks={len(extra_blocks)}, gfxmode={gfxmode}"
            )

    template = template_path.read_text(encoding="utf-8")
    subs = {
        "@DISKO_ENABLE@": "true",
        "@DEVICE@": cfg.device,
        "@SWAP_SIZE@": cfg.swap_size,
        "@LAYOUT@": cfg.layout,
        "@EFI_PARTITION@": cfg.efi_partition_id or cfg.efi_partition_dev,
        "@NIXOS_PARTITION@": cfg.nixos_partition_id or cfg.nixos_partition_dev,
        "@PLATFORM@": cfg.platform,
        "@IS_ASUS@": "true" if cfg.is_asus else "false",
        "@VFIO_ENABLE@": "true" if cfg.vfio_enable else "false",
        "@WIFI_PCI_ID@": cfg.wifi_pci_id,
        "@WIFI_PCI_ADDRESS@": cfg.wifi_pci_address,
        "@GRUB_GFXMODE@": gfxmode,
        "@EFI_BOOTLOADER_ID@": cfg.efi_bootloader_id,
    }
    rendered_block = template
    for k, v in subs.items():
        rendered_block = rendered_block.replace(k, v)

    # Inject any preserved sub-blocks (e.g. hydrix.hardware.asus = { ... };) right after isAsus
    if extra_blocks:
        injected = "\n\n" + "\n\n".join(extra_blocks)
        rendered_block = re.sub(
            r"(isAsus\s*=\s*(?:true|false)\s*;)",
            lambda m: m.group(1) + injected,
            rendered_block,
            count=1,
        )

    # Insert rendered_block right before the final closing '}' of raw_scan_nix
    last_brace = body.rfind("}")
    if last_brace == -1:
        return body.rstrip() + "\n\n" + rendered_block + "\n}\n"
    return body[:last_brace].rstrip() + "\n\n" + rendered_block.rstrip() + "\n}\n"


def ensure_machine_import(machine_nix: Path, rel_import: str) -> bool:
    """Idempotently add `rel_import` (e.g. `./mb-ux5406sa-grub-entries.nix`) to imports = [ ... ];."""
    if not machine_nix.is_file():
        return False
    text = machine_nix.read_text(encoding="utf-8")
    if rel_import in text:
        return False
    m = re.search(r"(imports\s*=\s*\[)", text)
    if not m:
        return False
    insert_pos = m.end()
    updated = text[:insert_pos] + f"\n    {rel_import}" + text[insert_pos:]
    machine_nix.write_text(updated, encoding="utf-8")
    return True


def machine_has_plaintext_password(machine_nix: Path) -> bool:
    """Return True if an uncommented hashedPassword assignment exists in machine_nix."""
    if not machine_nix.is_file():
        return False
    for line in machine_nix.read_text(encoding="utf-8").splitlines():
        code = line.split("#", 1)[0]
        if re.search(r"\bhashedPassword\s*=\s*\"", code):
            return True
    return False
