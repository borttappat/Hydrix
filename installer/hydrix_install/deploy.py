"""Deployment engines: Remote (nixos-anywhere over SSH) and Local (phased resumable live ISO)."""
from __future__ import annotations

import json
import os
import re
import resource
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path

from .disk import (
    detect_existing_os_partitions,
    finalize_dual_boot_entries,
    prepare_dual_boot_space,
    wipe_target_before_disko,
)
from .hw_merge import PreservedHardware, machine_has_plaintext_password
from .models import (
    DiskInfo,
    InstallConfig,
    InstallerError,
    Logger,
    extra_substituter_args,
    hash_password,
    hydrix_src_dir,
    make_tree_writable,
    nix_env,
    prompt,
    prompt_confirm,
    prompt_password_confirmed,
    prompt_secret,
    _fs_type,
    secret_dir,
    shred_file,
    throttle_cmd_prefix,
    throttle_nix_args,
)
from .offline import prebuild_breakglass_entry, prebuild_firstboot_vms, prebuild_tier_router, seed_offline_flake_inputs
from .preflight import (
    activate_mnt_tmpdir,
    ensure_disk_swap,
    teardown_local_install_resources,
)
from .repo import generate_grub_entries_nix, generate_hardware_config
from .sops import init_sops, load_user_password_secret, save_user_password_secret, verify_fresh_secrets
from .transport import LocalTarget, SshTarget, Target

RESUME_STATE_PATH = Path("/mnt/var/lib/hydrix-install.state")


def _raise_nofile() -> None:
    try:
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        target_lim = min(1048576, hard)
        if soft < target_lim:
            resource.setrlimit(resource.RLIMIT_NOFILE, (target_lim, hard))
    except (OSError, ValueError):
        pass


def init_git_repo(config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """Initialize or update git repo inside config_dir, preserving existing history."""
    log.info("Committing configuration in git...")
    git_dir = config_dir / ".git"
    if not git_dir.is_dir():
        subprocess.run(["git", "-C", str(config_dir), "init", "-b", "main"], check=True, stdout=subprocess.DEVNULL)

    subprocess.run(["git", "-C", str(config_dir), "config", "--local", "user.name", cfg.serial], check=False)
    subprocess.run(
        ["git", "-C", str(config_dir), "config", "--local", "user.email", f"{cfg.username}@{cfg.serial}.hydrix.local"],
        check=False,
    )
    # Stage tracked + newly generated files (force-add encrypted secrets/*.yaml and secrets/*.age)
    subprocess.run(["git", "-C", str(config_dir), "add", "."], check=False)
    secrets_dir = config_dir / "secrets"
    if secrets_dir.is_dir():
        for pat in ("*.yaml", "*.age", "*.key", ".sops.yaml"):
            for f in secrets_dir.glob(pat):
                subprocess.run(["git", "-C", str(config_dir), "add", "-f", str(f.relative_to(config_dir))], check=False)

    diff = subprocess.run(["git", "-C", str(config_dir), "diff", "--cached", "--quiet"], check=False)
    if diff.returncode != 0:
        msg = {
            "add": f"Add machine: {cfg.serial}",
            "use-existing": f"Reconcile hardware/disko config for {cfg.serial}",
        }.get(cfg.mode, f"Initial Hydrix configuration for {cfg.serial}")
        subprocess.run(
            [
                "git", "-C", str(config_dir),
                "-c", "user.name=Hydrix Installer",
                "-c", "user.email=installer@hydrix",
                "commit", "-m", msg,
            ],
            check=False,
            stdout=subprocess.DEVNULL,
        )

    if cfg.cloned_repo_url:
        has_origin = subprocess.run(
            ["git", "-C", str(config_dir), "remote", "get-url", "origin"],
            capture_output=True, check=False,
        ).returncode == 0
        if not has_origin:
            subprocess.run(["git", "-C", str(config_dir), "remote", "add", "origin", cfg.cloned_repo_url], check=False)
        # The branch tracks the same branch on origin, so `shard git pull` knows what to pull.
        branch = subprocess.run(
            ["git", "-C", str(config_dir), "branch", "--show-current"], capture_output=True, text=True, check=False,
        ).stdout.strip()
        if branch:
            subprocess.run(["git", "-C", str(config_dir), "config", f"branch.{branch}.remote", "origin"], check=False)
            subprocess.run(["git", "-C", str(config_dir), "config", f"branch.{branch}.merge", f"refs/heads/{branch}"], check=False)


def verify_installed_system(target: Target, log: Logger) -> None:
    """Verify critical boot artifacts landed on /mnt (nixos-install can exit 0 despite boot failures)."""
    failures: list[str] = []
    # /mnt/nix/var/nix/profiles/system -> system-1-link -> /nix/store/... is dangling outside /mnt chroot,
    # so check the symlink itself and verify its target exists under /mnt.
    sys_ok = (
        target.run(
            'test -L /mnt/nix/var/nix/profiles/system && '
            'tgt=$(readlink -f /mnt/nix/var/nix/profiles/system 2>/dev/null || true) && '
            'test -n "$tgt" && (test -e "$tgt" || test -e "/mnt$tgt")',
            check=False,
        ).returncode
        == 0
    )
    if not sys_ok:
        failures.append("NixOS system profile missing at /mnt/nix/var/nix/profiles/system")
    if not target.exists("/mnt/boot/grub/grub.cfg"):
        failures.append("GRUB config missing at /mnt/boot/grub/grub.cfg")
    if target.is_efi():
        efi_bin = target.run("find /mnt/boot/EFI -name 'grubx64.efi' 2>/dev/null | head -1", check=False).stdout.strip()
        if not efi_bin:
            failures.append("grubx64.efi missing from /mnt/boot/EFI/")
        nvram = target.run("efibootmgr 2>/dev/null || true", check=False).stdout
        if "hydrix" not in nvram.lower():
            failures.append("No Hydrix entry found in EFI NVRAM (efibootmgr)")
    kcount = target.run("find /mnt/boot/kernels -name '*bzImage*' 2>/dev/null | wc -l", check=False).stdout.strip()
    if not kcount.isdigit() or int(kcount) == 0:
        failures.append("No kernel bzImage found in /mnt/boot/kernels/")

    if failures:
        log.err("INSTALLATION INCOMPLETE — machine may not boot:")
        for f in failures:
            log.err(f"  - {f}")
        raise InstallerError("Post-install boot verification failed")
    log.ok("Boot verification passed (system profile, GRUB, EFI binary, NVRAM, kernels)")


def apply_user_password(
    target: Target,
    config_dir: Path,
    unlocked_sops_key: Path | None,
    cfg: InstallConfig,
    log: Logger,
) -> None:
    """Ensure the host user has a working login password in /mnt/etc/shadow.

    Resolution order:
      1. Saved encrypted hash in secrets/passwords.yaml (if master key unlocked)
      2. Explicit hashedPassword in machines/<serial>.nix (handled by NixOS)
      3. In-memory password/hash collected during Phase 1 (or interactive prompt on resume)
    """
    machine_nix = config_dir / "machines" / f"{cfg.serial}.nix"
    pw_hash = cfg.user_password_hash

    if not pw_hash and unlocked_sops_key and unlocked_sops_key.is_file():
        pw_hash = load_user_password_secret(config_dir, cfg.serial, unlocked_sops_key, log)

    if not pw_hash and machine_has_plaintext_password(machine_nix):
        log.info("Machine config declares hashedPassword directly — skipping /etc/shadow override")
        return

    if not pw_hash and cfg.user_password:
        pw_hash = hash_password(cfg.user_password)

    if not pw_hash:
        print("")
        log.info(f"No saved password hash found for '{cfg.username}'. Set login password now:")
        pw = prompt_password_confirmed(f"Password for {cfg.username}")
        pw_hash = hash_password(pw)
        if unlocked_sops_key and unlocked_sops_key.is_file():
            pub_res = subprocess.run(["age-keygen", "-y", str(unlocked_sops_key)], capture_output=True, text=True, check=False)
            if pub_res.returncode == 0 and pub_res.stdout.strip():
                if prompt_confirm("Save this encrypted password hash to secrets/passwords.yaml for future reinstalls?", default=True):
                    save_user_password_secret(config_dir, cfg.serial, pw_hash, pub_res.stdout.strip(), unlocked_sops_key, log)

    cfg.user_password_hash = pw_hash
    res = target.run(
        "nixos-enter --root /mnt -c 'chpasswd -e'",
        input_text=f"{cfg.username}:{pw_hash}\n",
        check=False,
    )
    if res.returncode == 0:
        log.ok(f"Password applied to /mnt/etc/shadow for '{cfg.username}'")
    else:
        log.warn(f"Automatic chpasswd failed ({res.stderr.strip()}); launching interactive passwd...")
        target.run_tty(f"nixos-enter --root /mnt -c 'passwd {shlex.quote(cfg.username)}'", check=True)


def fix_target_home_ownership(target: Target, username: str) -> None:
    uid = target.run(f"nixos-enter --root /mnt -c 'id -u {shlex.quote(username)}' 2>/dev/null || echo 1000", check=False).stdout.strip() or "1000"
    gid = target.run(f"nixos-enter --root /mnt -c 'id -g {shlex.quote(username)}' 2>/dev/null || echo 100", check=False).stdout.strip() or "100"
    target.run(f"chown -R {uid}:{gid} {shlex.quote(f'/mnt/home/{username}')}", check=False)


def _restore_local_hydrix_url(config_dir: Path, cfg: InstallConfig) -> None:
    """Restore original `path:<target>` URL in flake.nix when developer kept a local Hydrix input."""
    if not cfg.hydrix_local_target:
        return
    flake = config_dir / "flake.nix"
    if not flake.is_file():
        return
    text = flake.read_text(encoding="utf-8")
    updated = re.sub(
        r'^([ \t]*)hydrix\.url\s*=\s*"[^"]*"\s*;',
        rf'\1hydrix.url = "path:{cfg.hydrix_local_target}";',
        text,
        count=1,
        flags=re.MULTILINE,
    )
    flake.write_text(updated, encoding="utf-8")
    subprocess.run(["git", "-C", str(config_dir), "add", "flake.nix"], check=False)
    subprocess.run(
        [
            "git", "-C", str(config_dir),
            "-c", "user.name=Hydrix Installer",
            "-c", "user.email=installer@hydrix",
            "commit", "--amend", "--no-edit",
        ],
        check=False,
        stdout=subprocess.DEVNULL,
    )


def _save_resume_state(cfg: InstallConfig, phase: int) -> None:
    RESUME_STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    RESUME_STATE_PATH.write_text(json.dumps(cfg.to_resume_dict(phase), indent=2) + "\n", encoding="utf-8")


def load_resume_state(cfg: InstallConfig, log: Logger) -> int | None:
    """Check if /mnt holds an interrupted local install state and prompt to resume."""
    if not RESUME_STATE_PATH.is_file():
        return None
    if subprocess.run(["mountpoint", "-q", "/mnt"], check=False).returncode != 0:
        return None
    try:
        data = json.loads(RESUME_STATE_PATH.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return None

    phase = int(data.get("phase", 0))
    if phase <= 0 or phase >= 7:
        return None

    print("")
    log.info("=== Interrupted Local Installation Detected ===")
    print(f"  Phase completed : {phase} / 6")
    print(f"  Username        : {data.get('username')}")
    print(f"  Machine         : {data.get('serial')}")
    print(f"  Device / Layout : {data.get('device')} ({data.get('layout')})")
    print("")
    if not prompt_confirm("Resume installation from next phase?", default=True):
        return None
    return cfg.apply_resume_dict(data)


# =============================================================================
# REMOTE DEPLOY ENGINE (nixos-anywhere over SSH)
# =============================================================================

def _escape_wpa(val: str) -> str:
    return val.replace("\\", "\\\\").replace('"', '\\"')


def _prepare_wifi_kexec(
    target: SshTarget,
    cfg: InstallConfig,
    log: Logger,
) -> list[str]:
    """If the target has no wired Ethernet link up, build & stage Hydrix's WiFi-capable kexec image.

    Returns extra CLI args for nixos-anywhere (either ["--kexec", "<tarball>"] or []).
    WiFi credentials are uploaded to /run/hydrix-kexec/wifi.conf (0600, on a tmpfs, refused otherwise)
    and never touch the target's disk, /nix/store or git. The kexec run script removes them.
    """
    # If target is already in a RAM NixOS installer (live ISO / kexec), nixos-anywhere skips kexec
    root_fs = target.run("findmnt -n -o FSTYPE / 2>/dev/null || true", check=False).stdout.strip()
    if root_fs in ("tmpfs", "overlay", "ramfs") and target.is_nixos():
        return []

    # Check if any wired Ethernet interface currently has link carrier
    wired_check = target.run(
        "for d in /sys/class/net/e*; do "
        "[ -e \"$d/carrier\" ] || continue; "
        "[ -d \"$d/wireless\" ] && continue; "
        "if [ \"$(cat \"$d/carrier\" 2>/dev/null)\" = \"1\" ]; then echo \"wired:$(basename \"$d\")\"; exit 0; fi; "
        "done; echo wireless",
        check=False,
    ).stdout.strip()
    if wired_check.startswith("wired:"):
        log.info(f"Wired Ethernet carrier detected on target ({wired_check.split(':', 1)[1]}, using standard kexec")
        return []

    log.info("No wired Ethernet carrier detected on target, preparing WiFi-capable Hydrix kexec image...")
    ssid = cfg.wifi_ssid
    pw = cfg.wifi_password
    if not ssid:
        print("")
        log.info("Enter WiFi credentials so the RAM kexec installer can reconnect over WiFi:")
        ssid = prompt("WiFi SSID")
        if not ssid:
            raise InstallerError("WiFi SSID is required for wireless remote kexec (or plug in Ethernet)")
        pw = prompt_secret("WiFi password (leave empty for open network)")

    log.info("Building WiFi-capable Hydrix kexec tarball on controller (cached in /nix/store after first build)...")
    res = subprocess.run(
        [
            "nix", "build", "--no-link", "--print-out-paths",
            f"path:{hydrix_src_dir()}#packages.x86_64-linux.kexec",
        ],
        env=nix_env(),
        stdout=subprocess.PIPE,
        text=True,
        check=False,
    )
    if res.returncode != 0 or not res.stdout.strip():
        raise InstallerError(f"Failed to build WiFi-capable Hydrix kexec image (exit {res.returncode})")
    out_dir = Path(res.stdout.strip().splitlines()[-1])
    tarball = out_dir / "hydrix-kexec-x86_64-linux.tar.gz"
    if not tarball.is_file():
        raise InstallerError(f"Built kexec package missing expected tarball: {tarball}")
    log.ok(f"WiFi kexec tarball ready: {tarball}")

    # Build wpa_supplicant.conf (supports WPA2-PSK, WPA2/WPA3 transition, WPA3-SAE, hidden SSID, or open)
    if pw:
        wpa_conf = (
            "ctrl_interface=/run/wpa_supplicant\n"
            "update_config=0\n"
            "network={\n"
            f'    ssid="{_escape_wpa(ssid)}"\n'
            f'    psk="{_escape_wpa(pw)}"\n'
            "    key_mgmt=WPA-PSK SAE\n"
            "    ieee80211w=1\n"
            "    scan_ssid=1\n"
            "}\n"
        )
    else:
        wpa_conf = (
            "ctrl_interface=/run/wpa_supplicant\n"
            "update_config=0\n"
            "network={\n"
            f'    ssid="{_escape_wpa(ssid)}"\n'
            "    key_mgmt=NONE\n"
            "    scan_ssid=1\n"
            "}\n"
        )

    # The PSK must never reach the disk of the OS being replaced (a dual-boot install keeps it)
    run_fs = target.run("findmnt -n -o FSTYPE -T /run 2>/dev/null || true", check=False).stdout.strip()
    if run_fs not in ("tmpfs", "ramfs"):
        raise InstallerError(
            f"/run on the target is not in RAM ({run_fs or 'unknown'}); refusing to stage WiFi "
            "credentials on its disk. Plug in Ethernet instead."
        )

    # Write /run/hydrix-kexec/wifi.conf (0600) on target (never enters /nix/store)
    upload_wifi_sh = (
        "umask 077\n"
        "mkdir -p -m 700 /run/hydrix-kexec\n"
        "cat > /run/hydrix-kexec/wifi.conf <<'__HYDRIX_WIFI_EOF__'\n"
        f"{wpa_conf}"
        "__HYDRIX_WIFI_EOF__\n"
        "chmod 600 /run/hydrix-kexec/wifi.conf\n"
    )
    target.run("bash -s", input_text=upload_wifi_sh)

    # Record pre-kexec IPv4 CIDR + gateway so kexec WiFi preserves exact target IP if DHCP differs
    host = target.spec.split("@", 1)[1] if "@" in target.spec else target.spec
    upload_ip_sh = (
        f"TARGET_HOST={shlex.quote(host)}\n"
        'IP_CIDR=$(ip -4 -o addr show 2>/dev/null | awk -v h="$TARGET_HOST" \'$4 ~ ("^" h "/") {print $4; exit}\')\n'
        'GW=$(ip -4 route show default 2>/dev/null | awk \'{print $3; exit}\')\n'
        'if [ -n "$IP_CIDR" ] || [ -n "$GW" ]; then\n'
        '  umask 077\n'
        '  {\n'
        '    [ -n "$IP_CIDR" ] && printf \'TARGET_IP_CIDR=%s\\n\' "$IP_CIDR"\n'
        '    [ -n "$GW" ] && printf \'TARGET_GW=%s\\n\' "$GW"\n'
        '  } > /run/hydrix-kexec/target-ip\n'
        '  chmod 600 /run/hydrix-kexec/target-ip\n'
        'fi\n'
    )
    target.run("bash -s", input_text=upload_ip_sh, check=False)
    log.ok(f"Staged ephemeral WiFi config for SSID '{ssid}' on target (will be injected into RAM kexec initrd)")
    return ["--kexec", str(tarball)]


def deploy_remote(
    target: SshTarget,
    temp_cfg: Path,
    disk: DiskInfo,
    cfg: InstallConfig,
    log: Logger,
    preserved: PreservedHardware | None = None,
) -> None:
    """Deploy Hydrix over SSH to any Linux/NixOS target using nixos-anywhere."""
    staging = Path(tempfile.mkdtemp(prefix="hydrix-extra-files-", dir=secret_dir()))
    luks_key_file: Path | None = None
    kexec_completed = False

    try:
        # Ensure passwordless key-based root@<host> SSH for nixos-anywhere (handles non-root sudo users seamlessly)
        target.bootstrap_ephemeral_root_ssh(log)

        # If target is wireless-only (no wired Ethernet carrier), prepare WiFi-capable Hydrix kexec tarball
        kexec_args = _prepare_wifi_kexec(target, cfg, log)

        # Step A: If target is non-NixOS and dual-boot is selected, kexec first so the disk is unmounted
        # and we can safely prepare dual-boot partitions + probe real nixos-generate-config hardware!
        already_kexecd = False
        if not target.is_nixos() and cfg.layout.startswith("dual-boot-"):
            log.info("Target is non-NixOS and dual-boot was selected — running nixos-anywhere kexec phase first...")
            subprocess.run(
                [
                    "nixos-anywhere",
                    "--phases", "kexec",
                    *kexec_args,
                    *target.nixos_anywhere_ssh_options(),
                    target.spec,
                ],
                env=nix_env(),
                check=True,
            )
            target.switch_to_root()
            target.connect()
            already_kexecd = True
            kexec_completed = True
            log.ok("Target kexec'd into RAM NixOS installer")

            # Now prepare dual-boot partitions safely while disk is unmounted
            if not cfg.nixos_partition_dev:
                prepare_dual_boot_space(target, disk, cfg, log)
                detect_existing_os_partitions(target, cfg, log)
            # Re-generate real hardware config inside kexec NixOS and re-lock
            generate_hardware_config(target, temp_cfg, cfg, log, preserved=preserved)

        # Step B: Initialize/unlock sops into staging/var/lib/sops-nix
        sops_stage = staging / "var" / "lib" / "sops-nix"
        unlocked_key = init_sops(temp_cfg, sops_stage, cfg, log)

        # Commit config changes (machines/, secrets/, flake.lock) inside temp_cfg before copying
        init_git_repo(temp_cfg, cfg, log)

        # Copy committed hydrix-config into staging/home/<user>/hydrix-config
        # Keep a pristine build copy at temp_cfg (with buildable hydrix.url) while staged copy gets restored path: if needed
        staged_cfg = staging / "home" / cfg.username / "hydrix-config"
        staged_cfg.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(temp_cfg, staged_cfg, symlinks=True)
        verify_fresh_secrets(staged_cfg, cfg, log)

        if cfg.hydrix_local_target:
            staged_hydrix = staging / cfg.hydrix_local_target.lstrip("/")
            staged_hydrix.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(hydrix_src_dir(), staged_hydrix, symlinks=True)
            make_tree_writable(staged_hydrix)
            _restore_local_hydrix_url(staged_cfg, cfg)
            log.info(f"Staged local Hydrix copy for {cfg.hydrix_local_target}")

        # Write LUKS passphrase temp file for --disk-encryption-keys
        luks_args: list[str] = []
        if "luks" in cfg.layout:
            fd, lk_path = tempfile.mkstemp(prefix="hydrix-luks-key-", dir=secret_dir())
            os.chmod(lk_path, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write(cfg.disk_password)
            luks_key_file = Path(lk_path)
            luks_args = ["--disk-encryption-keys", "/tmp/luks-password", str(luks_key_file)]

        # Step C: Dual-boot pre-format wiping & EFI mount handling vs Full-disk nixos-anywhere
        phases = "disko,install" if already_kexecd else "kexec,disko,install"
        if cfg.layout.startswith("dual-boot-"):
            # Wipe stale LUKS headers ONLY on nixosPartitionDev before disko runs
            wipe_target_before_disko(target, cfg, log)
            # Mount reused EFI at /mnt/boot right after disko and preserve prior OS entries
            # Run disko phase first, preserve dual-boot entries into temp_cfg & staged_cfg, then install!
            log.info("Running nixos-anywhere disko phase (dual-boot)...")
            subprocess.run(
                [
                    "nixos-anywhere",
                    "--phases", "disko",
                    "--disko-mode", "format,mount",
                    "--build-on", cfg.build_on,
                    "--flake", f"path:{temp_cfg}#{cfg.serial}",
                    *luks_args,
                    *target.nixos_anywhere_ssh_options(),
                    target.spec,
                ],
                env=nix_env(),
                check=True,
            )
            target.run(
                f"mkdir -p /mnt/boot && mount -t vfat -o defaults,umask=0077 '{cfg.efi_partition_dev}' /mnt/boot",
                check=True,
            )
            finalize_dual_boot_entries(target, cfg, log)
            generate_grub_entries_nix(temp_cfg, cfg)
            generate_grub_entries_nix(staged_cfg, cfg)
            init_git_repo(staged_cfg, cfg, log)
            phases = "install"

        # Run nixos-anywhere (building on controller by default -> ZERO target OOM!)
        while True:
            log.info(f"Running nixos-anywhere ({phases}, build-on={cfg.build_on})...")
            cmd = [
                "nixos-anywhere",
                "--phases", phases,
                "--build-on", cfg.build_on,
                "--flake", f"path:{temp_cfg}#{cfg.serial}",
                "--extra-files", str(staging),
                *(kexec_args if "kexec" in phases else []),
                *luks_args,
                *target.nixos_anywhere_ssh_options(),
                target.spec,
            ]
            # Pass binary caches + sane network options via NIX_CONFIG
            env = nix_env()
            env["NIX_CONFIG"] = (
                env.get("NIX_CONFIG", "")
                + f"\nextra-substituters = https://hyprland.cachix.org https://microvm.cachix.org https://nix-community.cachix.org"
                + f"\nextra-trusted-public-keys = hyprland.cachix.org-1:a7pgxzMz7+chwVL3/pzj6jIBMioiJM7ypFP8PwtkuGc= microvm.cachix.org-1:oXnBc6hRE3eX5rSYdRyMYXnfzcCxC7yB6c2OM6+G5hU= nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCUSeBc="
                + "\nconnect-timeout = 15\nstalled-download-timeout = 60\nhttp-connections = 25"
            )
            res = subprocess.run(cmd, env=env, check=False)
            if res.returncode == 0:
                kexec_completed = True
                break
            log.err(f"nixos-anywhere failed (exit {res.returncode})")
            if not prompt_confirm("Retry nixos-anywhere?", default=True):
                raise InstallerError("Remote deployment aborted")
            # After kexec succeeded, subsequent retries skip kexec (RAM NixOS runs / on tmpfs/overlay as root)
            if "kexec," in phases:
                target.reset_control_master()
                host = target.spec.split("@", 1)[1] if "@" in target.spec else target.spec
                probe_cmd = [
                    "ssh", "-p", str(target.post_kexec_port or target.port),
                    "-o", "BatchMode=yes",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "UserKnownHostsFile=/dev/null",
                    "-o", "ConnectTimeout=10",
                    *(["-i", target.identity] if target.identity else []),
                    *(["-o", "IdentitiesOnly=yes"] if target.identities_only else []),
                    f"root@{host}",
                    "findmnt -n -o FSTYPE / 2>/dev/null || true",
                ]
                root_fs = subprocess.run(probe_cmd, capture_output=True, text=True, check=False).stdout.strip()
                if root_fs in ("tmpfs", "overlay", "ramfs"):
                    kexec_completed = True
                    target.switch_to_root()
                    phases = phases.replace("kexec,", "")

        # Refresh SSH connection as root@<host> after kexec (RAM NixOS only has root)
        target.switch_to_root()
        target.connect()

        # Step D: Post-install while /mnt is still mounted in RAM NixOS
        verify_installed_system(target, log)
        if cfg.mode == "fresh":
            installed = f"/mnt/home/{cfg.username}/hydrix-config/secrets"
            chk = target.run(
                f"test -f {shlex.quote(installed)}/master-age-key.age && test -f {shlex.quote(installed)}/.sops.yaml",
                check=False,
            )
            if chk.returncode != 0:
                raise InstallerError(f"The installed config has no secrets: {installed} is missing the master key")
        apply_user_password(target, temp_cfg, unlocked_key, cfg, log)
        fix_target_home_ownership(target, cfg.username)
        prebuild_firstboot_vms(target, temp_cfg, cfg, log)
        prebuild_tier_router(target, temp_cfg, cfg, log)
        prebuild_breakglass_entry(target, temp_cfg, cfg, log)
        seed_offline_flake_inputs(target, temp_cfg, log)

        # Save install log onto target /mnt/var/log/hydrix/
        if log.log_path and log.log_path.is_file():
            target.run("mkdir -p /mnt/var/log/hydrix", check=False)
            subprocess.run(
                [
                    "scp", "-P", str(target.port),
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "UserKnownHostsFile=/dev/null",
                    *(["-i", target.identity] if target.identity else []),
                    *(["-o", "IdentitiesOnly=yes"] if target.identities_only else []),
                    str(log.log_path),
                    f"{target.spec}:/mnt/var/log/hydrix/{log.log_path.name}",
                ],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )

        log.ok("Remote Hydrix deployment complete!")
        if not cfg.no_reboot and prompt_confirm(f"Reboot target ({target.spec}) into Hydrix now?", default=True):
            target.run("umount -R /mnt 2>/dev/null || true; reboot", check=False)
            log.ok("Reboot command sent to target")
    finally:
        target.cleanup_ephemeral_root_ssh(kexec_completed=kexec_completed)
        shred_file(luks_key_file)
        shutil.rmtree(staging, ignore_errors=True)


# =============================================================================
# LOCAL DEPLOY ENGINE (Stock NixOS Live ISO — Phased & Resumable)
# =============================================================================

def _run_local_disko(target: LocalTarget, cfg: InstallConfig, log: Logger) -> None:
    disko_file = hydrix_src_dir() / "host" / "disko" / f"{cfg.layout}.nix"
    if not disko_file.is_file():
        raise InstallerError(f"Disko layout file not found: {disko_file}")

    luks_file = Path("/tmp/luks-password")
    try:
        if "luks" in cfg.layout:
            # The disko layouts read this fixed path: write it only when /tmp is RAM.
            if _fs_type("/tmp") not in ("tmpfs", "ramfs"):
                raise InstallerError(
                    "/tmp is on a disk here, so the LUKS password would be written to disk; "
                    "refusing (run from a live ISO, or mount a tmpfs on /tmp first)"
                )
            luks_file.write_text(cfg.disk_password, encoding="utf-8")
            os.chmod(luks_file, 0o600)

        disko_args = [
            "disko", "--mode", "disko",
            "--arg", "device", f'"{cfg.device}"',
            "--arg", "swapSize", f'"{cfg.swap_size}"',
        ]
        if cfg.layout.startswith("dual-boot-"):
            disko_args.extend(["--arg", "nixosPartition", f'"{cfg.nixos_partition_dev}"'])
        disko_args.append(str(disko_file))

        while True:
            wipe_target_before_disko(target, cfg, log)
            log.info(f"Running pinned disko ({cfg.layout})...")
            res = subprocess.run(disko_args, env=nix_env(), check=False)
            if res.returncode == 0:
                break
            log.err(f"disko exited with status {res.returncode}")
            if not prompt_confirm("Retry disko?", default=True):
                raise InstallerError("Disk partitioning aborted")

        if cfg.layout.startswith("dual-boot-"):
            Path("/mnt/boot").mkdir(parents=True, exist_ok=True)
            subprocess.run(
                ["mount", "-t", "vfat", "-o", "defaults,umask=0077", cfg.efi_partition_dev, "/mnt/boot"],
                check=True,
            )
            subprocess.run(["systemctl", "start", "udisks2.service"], check=False, stderr=subprocess.DEVNULL)
        log.ok("Disk partitioned and mounted at /mnt")
    finally:
        shred_file(luks_file)


def deploy_local(
    target: LocalTarget,
    temp_cfg: Path | None,
    cfg: InstallConfig,
    log: Logger,
    *,
    resume_phase: int = 0,
) -> None:
    """Phased, idempotent local live-ISO installation with non-zram swap, TMPDIR=/mnt, and retryable install."""
    _raise_nofile()
    os.chdir("/tmp")
    target_cfg_dir = Path(f"/mnt/home/{cfg.username}/hydrix-config")
    unlocked_key: Path | None = None
    phase = resume_phase

    try:
        # Phase 1: Partition & mount (plus dual-boot prior-OS extraction)
        if phase < 1:
            _run_local_disko(target, cfg, log)
            if cfg.layout.startswith("dual-boot-") and temp_cfg is not None:
                finalize_dual_boot_entries(target, cfg, log)
                generate_grub_entries_nix(temp_cfg, cfg)
            phase = 1
            _save_resume_state(cfg, phase)

        # Immediately activate on-disk swap (excluding zram!) and redirect TMPDIR off RAM tmpfs
        ensure_disk_swap(log)
        activate_mnt_tmpdir(log)

        # Phase 2: Copy validated config to /mnt/home/<user>/hydrix-config & git commit
        if phase < 2:
            if temp_cfg is None:
                raise InstallerError("Missing candidate config directory for Phase 2")
            target_cfg_dir.parent.mkdir(parents=True, exist_ok=True)
            if target_cfg_dir.exists():
                shutil.rmtree(target_cfg_dir)
            shutil.copytree(temp_cfg, target_cfg_dir, symlinks=True)
            init_git_repo(target_cfg_dir, cfg, log)
            phase = 2
            _save_resume_state(cfg, phase)

        # Phase 3: Sops master key + encrypted secrets (including passwords.yaml)
        sops_dir = Path("/mnt/var/lib/sops-nix")
        if phase < 3:
            unlocked_key = init_sops(target_cfg_dir, sops_dir, cfg, log)
            verify_fresh_secrets(target_cfg_dir, cfg, log)
            init_git_repo(target_cfg_dir, cfg, log)
            phase = 3
            _save_resume_state(cfg, phase)
        elif (sops_dir / "master-age-key.txt").is_file():
            unlocked_key = sops_dir / "master-age-key.txt"

        # Phase 4: Retryable nixos-install (with throttle step-down) + boot verification
        if phase < 4:
            while True:
                prefix = throttle_cmd_prefix(cfg.cpu_throttle)
                cmd = [
                    *prefix,
                    "nixos-install",
                    "--flake", f"path:{target_cfg_dir}#{cfg.serial}",
                    "--no-root-passwd",
                    *throttle_nix_args(cfg.cpu_throttle),
                    *extra_substituter_args(),
                ]
                log.info(f"Running nixos-install (throttle={cfg.cpu_throttle})...")
                res = subprocess.run(cmd, env=nix_env(), check=False)
                if res.returncode == 0:
                    break
                log.err(f"nixos-install failed (exit {res.returncode})")
                ans = prompt("  [r] Retry  [t] Lower CPU throttle & retry  [q] Quit", default="r").lower()
                if ans.startswith("q"):
                    raise InstallerError("nixos-install aborted; re-run with --resume to continue from Phase 4")
                if ans.startswith("t"):
                    cfg.cpu_throttle = "reduced" if cfg.cpu_throttle == "normal" else "minimal"
                    _save_resume_state(cfg, phase)
                    log.info(f"Lowered throttle to: {cfg.cpu_throttle}")

            verify_installed_system(target, log)
            phase = 4
            _save_resume_state(cfg, phase)

        # Phase 5: User password + optional local Hydrix copy + ownership
        if phase < 5:
            apply_user_password(target, target_cfg_dir, unlocked_key, cfg, log)
            if cfg.hydrix_local_target:
                mnt_hydrix = Path(f"/mnt{cfg.hydrix_local_target}")
                if not mnt_hydrix.exists():
                    mnt_hydrix.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copytree(hydrix_src_dir(), mnt_hydrix, symlinks=True)
                    make_tree_writable(mnt_hydrix)
                    log.ok(f"Copied Hydrix to {mnt_hydrix}")
                _restore_local_hydrix_url(target_cfg_dir, cfg)
                # Temporary symlink so prebuild_firstboot_vms resolves path:<target> on live ISO
                live_link = Path(cfg.hydrix_local_target)
                if not live_link.exists():
                    live_link.parent.mkdir(parents=True, exist_ok=True)
                    live_link.symlink_to(mnt_hydrix)
            fix_target_home_ownership(target, cfg.username)
            phase = 5
            _save_resume_state(cfg, phase)

        # Phase 6: Offline first-boot VM prebuild + linking + flake input seeding
        # (Disk swap & TMPDIR=/mnt/.hydrix-tmp intentionally stay active throughout Phase 6!)
        if phase < 6:
            prebuild_firstboot_vms(target, target_cfg_dir, cfg, log)
            prebuild_tier_router(target, target_cfg_dir, cfg, log)
            prebuild_breakglass_entry(target, target_cfg_dir, cfg, log)
            seed_offline_flake_inputs(target, target_cfg_dir, log)
            phase = 6
            _save_resume_state(cfg, phase)

        # Phase 7: Complete
        RESUME_STATE_PATH.unlink(missing_ok=True)
        if cfg.hydrix_local_target:
            live_link = Path(cfg.hydrix_local_target)
            if live_link.is_symlink():
                live_link.unlink(missing_ok=True)
        log.ok("Local Hydrix installation complete!")
    finally:
        teardown_local_install_resources(log)
        if log.log_path and log.log_path.is_file() and Path("/mnt/var/log").is_dir():
            dest_dir = Path("/mnt/var/log/hydrix")
            dest_dir.mkdir(parents=True, exist_ok=True)
            shutil.copy2(log.log_path, dest_dir / log.log_path.name)
