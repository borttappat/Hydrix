"""Shared data models, validation, logging, TTY prompting, and Nix options."""
from __future__ import annotations

import dataclasses
import datetime
import getpass
import os
import re
import shutil
import stat
import subprocess
import sys
from pathlib import Path
from typing import TextIO

# Release channel a fresh config pins: `stable` advances from `main` once the checks and a
# machine test pass; `main` is continuous development.
HYDRIX_STABLE_URL = "github:borttappat/Hydrix/stable"
HYDRIX_MAIN_URL = "github:borttappat/Hydrix"

SUBSTITUTERS = (
    "https://cache.nixos.org "
    "https://hyprland.cachix.org "
    "https://microvm.cachix.org "
    "https://nix-community.cachix.org"
)
TRUSTED_PUBLIC_KEYS = (
    "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY= "
    "hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc= "
    "microvm.cachix.org-1:oXnBc6hRE3eX5rSYdRyMYXnfzcCxC7yB6c2OM6+G5hU= "
    "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCUSeBc="
)

RESERVED_USERNAMES = frozenset({
    "root", "daemon", "bin", "sys", "sync", "games", "man", "lp", "mail", "news", "nobody",
})

INVALID_SERIALS = frozenset({
    "", "to be filled by o.e.m.", "to be filled by o.e.m", "default string",
    "system serial number", "not specified", "none", "n/a", "na",
    "unknown", "undefined", "chassis serial number", "type2 - board serial number",
})


class InstallerError(RuntimeError):
    """Fatal installer error with a clean user-facing message."""


class Logger:
    """Dual stdout + logfile logger without fragile process-substitution pipes."""

    def __init__(self, log_path: Path | None = None) -> None:
        self.log_path = log_path
        self._fh: TextIO | None = None
        if log_path is not None:
            log_path.parent.mkdir(parents=True, exist_ok=True)
            self._fh = log_path.open("a", encoding="utf-8", buffering=1)
        self._color = sys.stdout.isatty() and not os.environ.get("NO_COLOR")

    def close(self) -> None:
        if self._fh is not None:
            self._fh.flush()
            self._fh.close()
            self._fh = None

    def _emit(self, prefix: str, msg: str, color: str = "", stream: TextIO = sys.stdout) -> None:
        ts = datetime.datetime.now().strftime("%H:%M:%S")
        plain = f"[{ts}] {prefix}{msg}"
        if self._color and color:
            rendered = f"{color}{plain}\033[0m"
        else:
            rendered = plain
        print(rendered, file=stream, flush=True)
        if self._fh is not None:
            self._fh.write(plain + "\n")
            self._fh.flush()

    def info(self, msg: str) -> None:
        self._emit("", msg)

    def ok(self, msg: str) -> None:
        self._emit("[OK] ", msg, "\033[0;32m")

    def warn(self, msg: str) -> None:
        self._emit("[WARN] ", msg, "\033[1;33m", stream=sys.stderr)

    def err(self, msg: str) -> None:
        self._emit("[ERROR] ", msg, "\033[0;31m", stream=sys.stderr)

    def raw(self, line: str) -> None:
        print(line, flush=True)
        if self._fh is not None:
            self._fh.write(line + "\n")
            self._fh.flush()

    def write_log_only(self, text: str) -> None:
        if self._fh is not None:
            self._fh.write(text)
            if not text.endswith("\n"):
                self._fh.write("\n")
            self._fh.flush()


@dataclasses.dataclass
class PartitionInfo:
    devpath: str
    name: str
    size_bytes: int
    fstype: str = ""
    parttype: str = ""
    uuid: str = ""
    partuuid: str = ""
    mountpoint: str = ""
    is_luks: bool = False
    os_hint: str = ""


@dataclasses.dataclass
class DiskInfo:
    devpath: str
    name: str
    size_bytes: int
    model: str = ""
    is_live_media: bool = False
    is_current_os: bool = False
    partitions: list[PartitionInfo] = dataclasses.field(default_factory=list)


@dataclasses.dataclass
class HardwareProbe:
    serial: str = ""
    platform: str = "intel"  # CPU vendor, for the synthesized hardware scan only
    virt: str = "bare-metal"  # bare-metal | vmware | qemu
    vfio_enable: bool = True
    wan_mode: str = "pci-passthrough"  # pci-passthrough | macvtap
    wan_device: str = ""
    wifi_pci_address: str = ""
    wifi_pci_id: str = ""
    wifi_driver: str = ""
    wifi_ssid: str = ""
    wifi_password: str = ""
    grub_gfxmode: str = "auto"
    state_version: str = "26.11"
    is_efi: bool = True
    is_nixos: bool = False
    mem_total_mb: int = 0
    cpu_count: int = 1
    disks: list[DiskInfo] = dataclasses.field(default_factory=list)


@dataclasses.dataclass
class InstallConfig:
    mode: str = "fresh"  # fresh | add | use-existing
    # Optional Hydrix infra VMs turned on in layers/hosts.nix (fresh installs; hydrix.infra.<name>.enable)
    infra_vms: list[str] = dataclasses.field(default_factory=list)
    # Profile VMs copied from Hydrix's suggestions into profiles/ (fresh installs)
    profiles: list[str] = dataclasses.field(default_factory=list)
    username: str = "user"
    hostname: str = "hydrix"
    serial: str = ""
    state_version: str = "26.11"

    # Disk / disko
    device: str = ""
    layout: str = "full-disk-luks"  # full-disk-luks | full-disk-plain | dual-boot-luks | dual-boot-plain
    swap_size: str = "16G"
    disk_password: str = ""
    efi_partition_dev: str = ""
    efi_partition_id: str = ""
    nixos_partition_dev: str = ""
    nixos_partition_id: str = ""
    efi_bootloader_id: str = ""
    grub_extra_entries: str = ""
    old_luks_devs: list[tuple[str, str]] = dataclasses.field(default_factory=list)
    old_plain_devs: list[tuple[str, str, str]] = dataclasses.field(default_factory=list)

    # Locale
    timezone: str = "Europe/Stockholm"
    locale: str = "en_US.UTF-8"
    console_keymap: str = "us"
    xkb_layout: str = "us"
    xkb_variant: str = ""

    # Hardware
    platform: str = "intel"  # CPU vendor, for the synthesized hardware scan only
    vfio_enable: bool = True
    wifi_pci_address: str = ""
    wifi_pci_id: str = ""
    wifi_driver: str = ""
    wan_mode: str = "pci-passthrough"
    wan_device: str = ""
    wifi_ssid: str = ""
    wifi_password: str = ""
    router_type: str = "microvm"
    colorscheme: str = "hydrix"
    grub_gfxmode: str = "auto"

    # Sources & auth
    hydrix_source: str = "github"  # github | custom | local
    hydrix_url: str = HYDRIX_STABLE_URL
    hydrix_local_target: str = ""
    hydrix_remote_url: str = ""
    hydrix_remote_branch: str = ""
    cloned_repo_dir: str = ""
    cloned_repo_url: str = ""

    # Credentials (in-memory only; never written to resume state file)
    user_password: str = ""
    user_password_hash: str = ""
    sops_master_pubkey: str = ""
    git_deploy_pubkey: str = ""

    # Build throttling & remote options
    cpu_throttle: str = "normal"  # normal | reduced | minimal
    build_on: str = "local"  # local | remote | auto (for nixos-anywhere)
    no_reboot: bool = False

    def to_resume_dict(self, phase: int) -> dict[str, object]:
        """Serialize non-secret state for idempotent local-mode resume."""
        return {
            "phase": phase,
            "mode": self.mode,
            "username": self.username,
            "serial": self.serial,
            "device": self.device,
            "layout": self.layout,
            "swap_size": self.swap_size,
            "efi_partition_dev": self.efi_partition_dev,
            "efi_partition_id": self.efi_partition_id,
            "nixos_partition_dev": self.nixos_partition_dev,
            "nixos_partition_id": self.nixos_partition_id,
            "efi_bootloader_id": self.efi_bootloader_id,
            "cpu_throttle": self.cpu_throttle,
            "hydrix_source": self.hydrix_source,
            "hydrix_local_target": self.hydrix_local_target,
            "hydrix_remote_url": self.hydrix_remote_url,
            "hydrix_remote_branch": self.hydrix_remote_branch,
        }

    def apply_resume_dict(self, data: dict[str, object]) -> int:
        for key in (
            "mode", "username", "serial", "device", "layout", "swap_size",
            "efi_partition_dev", "efi_partition_id", "nixos_partition_dev",
            "nixos_partition_id", "efi_bootloader_id", "cpu_throttle",
            "hydrix_source", "hydrix_local_target", "hydrix_remote_url",
            "hydrix_remote_branch",
        ):
            if key in data and isinstance(data[key], str):
                setattr(self, key, data[key])
        return int(data.get("phase", 0))


def hydrix_src_dir() -> Path:
    env = os.environ.get("HYDRIX_SRC")
    if env and Path(env).is_dir():
        return Path(env)
    # Direct invocation from ~/Hydrix/installer/hydrix_install/
    candidate = Path(__file__).resolve().parents[2]
    if (candidate / "flake.nix").is_file():
        return candidate
    raise InstallerError("Cannot locate Hydrix source directory (HYDRIX_SRC not set)")


def make_tree_writable(root: Path) -> None:
    """Ensure files/dirs copied from the read-only Nix store (/nix/store, 0444/0555) are user-writable."""
    if not root.exists():
        return
    if root.is_dir() and not root.is_symlink():
        try:
            st = root.stat().st_mode
            os.chmod(root, st | stat.S_IWUSR | stat.S_IXUSR)
        except OSError:
            pass
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        dp = Path(dirpath)
        for d in dirnames:
            p = dp / d
            if not p.is_symlink():
                try:
                    os.chmod(p, p.stat().st_mode | stat.S_IWUSR | stat.S_IXUSR)
                except OSError:
                    pass
        for f in filenames:
            p = dp / f
            if not p.is_symlink():
                try:
                    os.chmod(p, p.stat().st_mode | stat.S_IWUSR)
                except OSError:
                    pass


def throttle_nix_args(throttle: str) -> list[str]:
    if throttle == "minimal":
        max_jobs, cores, http_conn = "1", "1", "8"
    elif throttle == "reduced":
        max_jobs, cores, http_conn = "2", "2", "16"
    else:
        max_jobs, cores, http_conn = "auto", "0", "25"
    return [
        "--option", "max-jobs", max_jobs,
        "--option", "cores", cores,
        "--option", "http-connections", http_conn,
        "--option", "connect-timeout", "15",
        "--option", "stalled-download-timeout", "60",
    ]


def throttle_cmd_prefix(throttle: str) -> list[str]:
    if throttle == "minimal":
        return ["nice", "-n", "19", "ionice", "-c", "2", "-n", "7"]
    if throttle == "reduced":
        return ["nice", "-n", "10"]
    return []


def extra_substituter_args() -> list[str]:
    return [
        "--option", "substituters", SUBSTITUTERS,
        "--option", "trusted-public-keys", TRUSTED_PUBLIC_KEYS,
    ]


def nix_env() -> dict[str, str]:
    env = os.environ.copy()
    existing = env.get("NIX_CONFIG", "")
    if "experimental-features" not in existing:
        line = "experimental-features = nix-command flakes"
        env["NIX_CONFIG"] = f"{existing}\n{line}".strip()
    return env


def shred_file(path: Path | str | None) -> None:
    if not path:
        return
    p = Path(path)
    if not p.exists():
        return
    shred = shutil.which("shred")
    if shred:
        subprocess.run([shred, "-u", str(p)], check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if p.exists():
        try:
            p.unlink()
        except OSError:
            pass


# ---- Interactive prompts (always read cleanly from /dev/tty when available) ----

def prompt(text: str, default: str = "") -> str:
    suffix = f" [{default}]" if default else ""
    try:
        val = input(f"{text}{suffix}: ").strip()
    except EOFError as exc:
        raise InstallerError("Input closed unexpectedly (non-interactive stdin)") from exc
    return val if val else default


def prompt_secret(text: str) -> str:
    return getpass.getpass(f"{text}: ")


def prompt_confirm(text: str, default: bool = True) -> bool:
    hint = "[Y/n]" if default else "[y/N]"
    while True:
        ans = prompt(f"{text} {hint}").lower()
        if not ans:
            return default
        if ans in ("y", "yes"):
            return True
        if ans in ("n", "no"):
            return False
        print("  Please enter y or n.")


def prompt_password_confirmed(label: str, min_len: int = 1) -> str:
    while True:
        p1 = prompt_secret(label)
        if not p1:
            print("  [WARN] Password cannot be empty.")
            continue
        if len(p1) < min_len:
            print(f"  [WARN] Password must be at least {min_len} characters.")
            continue
        p2 = prompt_secret(f"Confirm {label.lower()}")
        if p1 != p2:
            print("  [WARN] Passwords do not match, try again.")
            continue
        return p1


def hash_password(password: str) -> str:
    """Hash a password with yescrypt (preferred) or sha-512 via mkpasswd."""
    for method in ("yescrypt", "sha-512"):
        res = subprocess.run(
            ["mkpasswd", "-m", method, "-s"],
            input=password,
            text=True,
            capture_output=True,
            check=False,
        )
        out = res.stdout.strip()
        if res.returncode == 0 and out.startswith("$"):
            return out
    raise InstallerError("mkpasswd failed to hash password")


# ---- Input validators ----

def sanitize_serial(raw: str) -> str:
    s = re.sub(r"[ _]+", "-", raw.strip().lower())
    s = re.sub(r"[^a-z0-9-]", "", s)
    s = re.sub(r"-+", "-", s).strip("-")
    if s and not s[0].isalnum():
        s = f"h-{s}"
    return s[:63].rstrip("-")


def check_serial(value: str) -> str | None:
    if not value:
        return "Machine identifier cannot be empty"
    if len(value) > 63:
        return f"Machine identifier too long (max 63 chars, got {len(value)})"
    if not re.match(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", value):
        return "Must be lowercase alphanumeric with hyphens, starting and ending with alphanumeric"
    return None


def check_username(value: str) -> str | None:
    if not value:
        return "Username cannot be empty"
    if len(value) > 32:
        return f"Username too long (max 32 chars, got {len(value)})"
    if not re.match(r"^[a-z_][a-z0-9_-]*$", value):
        return "Must start with lowercase letter/underscore and contain only [a-z0-9_-]"
    if value in RESERVED_USERNAMES:
        return f"'{value}' is a reserved system username"
    return None


def check_nix_string(value: str, label: str = "value") -> str | None:
    if not value:
        return None
    if any(ch in value for ch in ('"', "$", "`", "\n", "\r")):
        return f"Invalid {label}: contains disallowed Nix characters"
    return None


def check_flake_url(url: str) -> str | None:
    if not url:
        return "Flake URL cannot be empty"
    if re.search(r"[;|&><`$(){}\[\]!#~]", url):
        return "Flake URL contains disallowed shell metacharacters"
    patterns = (
        r"^github:[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+(/[a-zA-Z0-9._/-]+)?(\?[a-zA-Z0-9._=&-]+)?$",
        r"^git\+https://[a-zA-Z0-9._/-]+(\?[a-zA-Z0-9._=&-]+)?$",
        r"^https://github\.com/[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+(\.git)?$",
        r"^path:[a-zA-Z0-9._/-]+$",
    )
    if any(re.match(pat, url) for pat in patterns):
        return None
    return f"Unsupported flake URL format: '{url}' (expected github:owner/repo, git+https://..., or path:/...)"


def check_wifi_ssid(ssid: str) -> str | None:
    if not ssid:
        return None
    if len(ssid) > 32:
        return f"WiFi SSID too long (max 32 chars, got {len(ssid)})"
    if any(ord(c) < 32 or ord(c) == 127 for c in ssid):
        return "WiFi SSID contains control characters"
    return check_nix_string(ssid, "WiFi SSID")


def check_wifi_password(pw: str) -> str | None:
    if not pw:
        return None
    if len(pw) < 8:
        return "WPA2/WPA3 WiFi password must be at least 8 characters"
    if len(pw) > 63:
        return "WPA2/WPA3 WiFi password must be at most 63 characters"
    return check_nix_string(pw, "WiFi password")


def human_gb(size_bytes: int) -> str:
    gb = size_bytes / (1024 ** 3)
    if gb >= 10:
        return f"{int(round(gb))}GB"
    return f"{gb:.1f}GB"


_SECRET_DIR: Path | None = None
_RAM_FS = {"tmpfs", "ramfs"}


def _fs_type(path: str) -> str:
    """Filesystem type of the mount holding path, from /proc/self/mounts."""
    best, fstype = "", ""
    real = os.path.realpath(path)
    try:
        with open("/proc/self/mounts", encoding="utf-8") as fh:
            for line in fh:
                parts = line.split()
                if len(parts) < 3:
                    continue
                mnt = parts[1].replace("\\040", " ")
                if (real == mnt or real.startswith(mnt.rstrip("/") + "/")) and len(mnt) >= len(best):
                    best, fstype = mnt, parts[2]
    except OSError:
        return ""
    return fstype


def secret_dir() -> Path:
    """A 0700 directory in RAM for every secret the installer writes (keys, passwords).

    Never /tmp or TMPDIR: on an installed host /tmp can be a disk, and shred cannot erase a
    file on a journaling or copy-on-write filesystem. Removed when the installer exits.
    """
    global _SECRET_DIR
    if _SECRET_DIR is not None and _SECRET_DIR.is_dir():
        return _SECRET_DIR
    import atexit
    import tempfile

    candidates = [os.environ.get("XDG_RUNTIME_DIR", ""), f"/run/user/{os.getuid()}", "/dev/shm", "/run"]
    for base in candidates:
        if not base or not os.path.isdir(base) or not os.access(base, os.W_OK):
            continue
        if _fs_type(base) not in _RAM_FS:
            continue
        d = Path(tempfile.mkdtemp(prefix="hydrix-install-secrets-", dir=base))
        os.chmod(d, 0o700)
        _SECRET_DIR = d
        atexit.register(lambda: (
            [shred_file(f) for f in d.rglob("*") if f.is_file()],
            shutil.rmtree(d, ignore_errors=True),
        ))
        return d
    raise InstallerError(
        "No RAM-backed directory (tmpfs) is writable, so keys and passwords would be written "
        "to disk; refusing to continue"
    )
