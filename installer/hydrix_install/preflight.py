"""Preflight environment checks and local live-ISO RAM / swap / TMPDIR hardening."""
from __future__ import annotations

import datetime
import email.utils
import os
import shutil
import subprocess
from pathlib import Path

from .models import InstallerError, Logger, prompt, prompt_confirm
from .transport import LocalTarget, Target


def check_required_tools(tools: list[str], log: Logger) -> None:
    missing = [t for t in tools if shutil.which(t) is None]
    if missing:
        raise InstallerError(
            "Required tool(s) not found on PATH: " + ", ".join(missing)
            + "\nRun via `nix run github:borttappat/Hydrix#install` so all tools are bundled."
        )
    log.info(f"Preflight tools OK ({len(tools)} verified)")


def check_clock(target: Target, log: Logger) -> None:
    """Verify wall clock is sane so TLS fetches to github.com / cache.nixos.org don't fail."""
    res = target.run("date -u +%Y", check=False)
    try:
        year = int(res.stdout.strip())
    except ValueError:
        year = 0

    if year >= 2025:
        return

    log.warn(f"System clock looks wrong (year={year or 'unknown'}) — HTTPS/TLS downloads may fail!")
    if target.is_remote:
        log.warn("Continuing (controller handles HTTPS fetches in remote mode), or fix target clock via NTP.")
        return

    if prompt_confirm("Attempt to sync local clock now (timedatectl / HTTP Date header)?", default=True):
        target.run("timedatectl set-ntp true 2>/dev/null || true", check=False)
        # Fallback: read Date header over plain HTTP (no TLS cert dependency!)
        hdr = subprocess.run(
            ["curl", "-fsSI", "--max-time", "10", "http://cache.nixos.org"],
            capture_output=True,
            text=True,
            check=False,
        )
        for line in hdr.stdout.splitlines():
            if line.lower().startswith("date:"):
                dt = email.utils.parsedate_to_datetime(line.split(":", 1)[1].strip())
                iso = dt.astimezone(datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
                target.run(["date", "-u", "-s", iso], check=False)
                log.ok(f"Clock synced to {iso} UTC")
                return
        log.warn("Could not sync clock automatically; set it manually if TLS fails.")


def check_network(log: Logger) -> None:
    """Verify controller internet reachability to GitHub and cache.nixos.org before prompting."""
    endpoints = ("https://github.com", "https://cache.nixos.org/nix-cache-info")
    while True:
        failed: list[str] = []
        for url in endpoints:
            res = subprocess.run(
                ["curl", "-fsSI", "--max-time", "10", url],
                capture_output=True,
                text=True,
                check=False,
            )
            if res.returncode != 0:
                failed.append(url)
        if not failed:
            log.ok("Network check passed (github.com & cache.nixos.org reachable)")
            return

        log.warn("Network connectivity check failed for: " + ", ".join(failed))
        print("")
        print("  If you are on a live NixOS ISO without WiFi yet, open another TTY or connect via:")
        print("    Graphical ISO : nmtui   or   nmcli dev wifi connect <SSID> password <PASS>")
        print("    Minimal ISO   : wpa_supplicant / iwd (iwctl station wlan0 connect <SSID>)")
        print("")
        choice = prompt("  [r] Retry  [c] Continue anyway (local/offline)  [q] Quit", default="r").lower()
        if choice.startswith("q"):
            raise InstallerError("Aborted due to missing network connectivity")
        if choice.startswith("c"):
            log.warn("Continuing without verified internet connectivity")
            return


def preflight_target(target: Target, log: Logger) -> None:
    """Verify target firmware, privileges, RAM, and live tmpfs headroom."""
    if not target.is_remote and os.geteuid() != 0:
        raise InstallerError("Local installation must be run as root (use sudo).")

    if not target.is_remote and not target.is_nixos():
        raise InstallerError(
            "Local mode requires a NixOS live environment (nixos-install / nixos-enter).\n"
            "To install onto a non-NixOS machine, run `hydrix-install remote root@<ip>` from a Nix machine."
        )

    if not target.is_efi():
        raise InstallerError(
            "Target is not booted in UEFI mode (/sys/firmware/efi missing).\n"
            "Hydrix disko layouts require UEFI + GPT. Reboot the target in UEFI mode and retry."
        )
    log.ok("Target firmware: UEFI")

    check_clock(target, log)

    mem_res = target.run("awk '/MemTotal/ {printf \"%d\", $2/1024}' /proc/meminfo", check=False)
    mem_mb = int(mem_res.stdout.strip()) if mem_res.stdout.strip().isdigit() else 0
    if mem_mb:
        log.info(f"Target RAM: {mem_mb / 1024:.1f} GB")
        if target.is_remote and mem_mb < 1400:
            log.warn("Target has <1.5 GB RAM — kexec into NixOS installer may fail on very low RAM.")

    if not target.is_remote:
        df_res = target.run("df -BG --output=avail / | tail -1 | tr -dc '0-9'", check=False)
        avail_gb = int(df_res.stdout.strip()) if df_res.stdout.strip().isdigit() else 0
        log.info(f"Live / free space: {avail_gb} GB")
        if avail_gb < 2:
            log.warn("Live root tmpfs has <2 GB free; TMPDIR will move to /mnt once partitioned.")


# ---- Local live-ISO memory / swap / TMPDIR discipline ----

def ensure_early_zram(log: Logger) -> bool:
    """Best-effort zram swap before disk partitioning so Phase 1 never OOMs."""
    swaps = Path("/proc/swaps").read_text(encoding="utf-8", errors="ignore")
    if "zram" in swaps:
        return True
    if not Path("/dev/zram0").exists():
        subprocess.run(["modprobe", "zram", "num_devices=1"], check=False, stderr=subprocess.DEVNULL)
    if not Path("/dev/zram0").exists():
        return False

    try:
        mem_kb = 0
        for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
            if line.startswith("MemTotal:"):
                mem_kb = int(line.split()[1])
                break
        if mem_kb <= 0:
            return False
        zram_bytes = mem_kb * 1024 * 3 // 2
        Path("/sys/block/zram0/disksize").write_text(str(zram_bytes), encoding="utf-8")
        subprocess.run(["mkswap", "/dev/zram0"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        subprocess.run(["swapon", "-p", "100", "/dev/zram0"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        log.info(f"Early zram swap enabled ({zram_bytes // (1024 ** 3)} GB)")
        return True
    except (OSError, subprocess.CalledProcessError):
        return False


def get_non_zram_swap_gb(swaps_text: str | None = None) -> int:
    """Count ONLY real disk/file swap (excluding zram, which is still backed by RAM)."""
    if swaps_text is None:
        try:
            swaps_text = Path("/proc/swaps").read_text(encoding="utf-8")
        except OSError:
            return 0
    total_kb = 0
    for line in swaps_text.splitlines()[1:]:
        parts = line.split()
        if len(parts) < 3:
            continue
        dev = parts[0]
        if "zram" in dev:
            continue
        try:
            total_kb += int(parts[2])
        except ValueError:
            pass
    return total_kb // (1024 * 1024)


def ensure_disk_swap(log: Logger, mnt: Path = Path("/mnt"), target_total_gb: int = 32) -> Path | None:
    """Create a NoCOW on-disk swapfile on /mnt if physical RAM + real disk swap < 32 GB."""
    swapfile = mnt / ".hydrix-install-swap"
    if swapfile.exists():
        # Already active?
        swaps = Path("/proc/swaps").read_text(encoding="utf-8", errors="ignore")
        if str(swapfile) in swaps:
            return swapfile

    mem_kb = 0
    for line in Path("/proc/meminfo").read_text(encoding="utf-8").splitlines():
        if line.startswith("MemTotal:"):
            mem_kb = int(line.split()[1])
            break
    mem_gb = mem_kb // (1024 * 1024)
    disk_swap_gb = get_non_zram_swap_gb()
    real_total_gb = mem_gb + disk_swap_gb

    if real_total_gb >= target_total_gb:
        log.info(f"Memory OK ({mem_gb} GB RAM + {disk_swap_gb} GB disk swap >= {target_total_gb} GB)")
        return None

    needed_gb = target_total_gb - real_total_gb
    stat = os.statvfs(mnt)
    avail_gb = (stat.f_bavail * stat.f_frsize) // (1024 ** 3)
    # Cap swapfile at 25% of free space on /mnt so we never starve the Nix store
    capped_gb = min(needed_gb, max(4, avail_gb // 4)) if avail_gb >= 12 else 0
    if capped_gb <= 0:
        log.warn(f"Low free space on {mnt} ({avail_gb} GB) — skipping temporary install swapfile")
        return None

    fstype = subprocess.run(
        ["findmnt", "-n", "-o", "FSTYPE", str(mnt)],
        capture_output=True, text=True, check=False,
    ).stdout.strip()

    log.info(
        f"Creating {capped_gb} GB temporary swapfile on {mnt} ({fstype}) "
        f"(RAM={mem_gb} GB, disk swap={disk_swap_gb} GB; zram excluded)..."
    )
    try:
        swapfile.write_bytes(b"")
        if fstype == "btrfs":
            subprocess.run(["chattr", "+C", str(swapfile)], check=False, stderr=subprocess.DEVNULL)
        subprocess.run(
            ["dd", "if=/dev/zero", f"of={swapfile}", "bs=1M", f"count={capped_gb * 1024}", "status=none"],
            check=True,
        )
        os.chmod(swapfile, 0o600)
        subprocess.run(["mkswap", str(swapfile)], check=True, stdout=subprocess.DEVNULL)
        subprocess.run(["swapon", str(swapfile)], check=True)
        log.ok(f"Temporary disk swap active: {swapfile} ({capped_gb} GB)")
        return swapfile
    except (OSError, subprocess.CalledProcessError) as exc:
        log.warn(f"Could not create temporary swapfile ({exc}); continuing without disk swap")
        swapfile.unlink(missing_ok=True)
        return None


def activate_mnt_tmpdir(log: Logger, mnt: Path = Path("/mnt")) -> Path:
    """Redirect TMPDIR off RAM-backed /tmp onto disk-backed /mnt/.hydrix-tmp."""
    tmp = mnt / ".hydrix-tmp"
    tmp.mkdir(parents=True, exist_ok=True)
    os.chmod(tmp, 0o700)
    os.environ["TMPDIR"] = str(tmp)
    log.info(f"TMPDIR redirected to {tmp} (off live-ISO tmpfs)")
    return tmp


def teardown_local_install_resources(log: Logger, mnt: Path = Path("/mnt")) -> None:
    """Clean up temporary swapfile, /mnt/.hydrix-tmp, and early zram swap."""
    swapfile = mnt / ".hydrix-install-swap"
    if swapfile.exists():
        subprocess.run(["swapoff", str(swapfile)], check=False, stderr=subprocess.DEVNULL)
        swapfile.unlink(missing_ok=True)
        log.info("Removed temporary install swapfile")

    tmp = mnt / ".hydrix-tmp"
    if tmp.exists():
        if os.environ.get("TMPDIR") == str(tmp):
            os.environ["TMPDIR"] = "/tmp"
        shutil.rmtree(tmp, ignore_errors=True)

    swaps = Path("/proc/swaps").read_text(encoding="utf-8", errors="ignore")
    if "/dev/zram0" in swaps:
        subprocess.run(["swapoff", "/dev/zram0"], check=False, stderr=subprocess.DEVNULL)
        try:
            Path("/sys/block/zram0/reset").write_text("1", encoding="utf-8")
        except OSError:
            pass
