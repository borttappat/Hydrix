"""CLI entrypoint for hydrix-install (remote nixos-anywhere, local live ISO, probe)."""
from __future__ import annotations

import argparse
import datetime
import shutil
import sys
from pathlib import Path

from .deploy import deploy_local, deploy_remote, load_resume_state
from .disk import select_disk_and_layout
from .hw_merge import PreservedHardware, inspect_existing_hardware, machine_has_plaintext_password
from .models import (
    HardwareProbe,
    InstallConfig,
    InstallerError,
    Logger,
    check_serial,
    check_username,
    check_wifi_password,
    check_wifi_ssid,
    hash_password,
    human_gb,
    prompt,
    prompt_confirm,
    prompt_password_confirmed,
    prompt_secret,
)
from .preflight import (
    check_network,
    check_required_tools,
    ensure_early_zram,
    preflight_target,
)
from .probe import probe_target
from .repo import (
    build_temp_config,
    detect_existing_username,
    select_config_source,
    select_hydrix_source,
    validate_temp_config,
)
from .transport import LocalTarget, SshTarget, Target


def _confirm_serial(cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.info(f"Machine identifier: {cfg.serial}")
    print("  (Used for machines/<id>.nix so reinstalls on this hardware auto-detect it)")
    while True:
        ans = prompt("Press Enter to accept, or enter a custom identifier", default=cfg.serial)
        err = check_serial(ans)
        if err:
            log.warn(err)
            continue
        cfg.serial = ans
        return


def _gather_username(cfg: InstallConfig, log: Logger) -> None:
    while True:
        u = prompt("Username", default="user")
        err = check_username(u)
        if err:
            log.warn(err)
            continue
        cfg.username = u
        return


def _gather_locale(cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.info("=== Locale Configuration ===")
    presets = {
        "1": ("America/New_York", "en_US.UTF-8", "us", "us"),
        "2": ("Europe/Stockholm", "en_US.UTF-8", "sv-latin1", "se"),
        "3": ("Europe/Berlin", "de_DE.UTF-8", "de-latin1", "de"),
        "4": ("Europe/London", "en_GB.UTF-8", "uk", "gb"),
        "5": ("Europe/Paris", "fr_FR.UTF-8", "fr-latin1", "fr"),
    }
    print("  1) US English (us)       4) UK English (gb)")
    print("  2) Swedish (se)          5) French (fr)")
    print("  3) German (de)           6) Custom")
    choice = prompt("Select locale [1-6]", default="1")
    if choice in presets:
        cfg.timezone, cfg.locale, cfg.console_keymap, cfg.xkb_layout = presets[choice]
    else:
        cfg.timezone = prompt("Timezone", default="Europe/Stockholm")
        cfg.locale = prompt("Locale", default="en_US.UTF-8")
        cfg.console_keymap = prompt("Console keymap", default="us")
        cfg.xkb_layout = prompt("XKB layout", default="us")
        cfg.xkb_variant = prompt("XKB variant (optional)", default="")
    log.info(f"Locale: {cfg.xkb_layout} / {cfg.timezone}")


# Optional Hydrix infra VMs (hydrix.infra.<name>.enable), asked on a fresh install. The core
# VMs (router, router-stable, gate, supply VMs) are always there.
OPTIONAL_INFRA = (
    ("transfer", "Transfer VM: encrypted file transfers between VMs (shard transfer)"),
    ("inbox", "Inbox VM: files from other VMs land in ~/vm-inbox on the host (needs the transfer VM)"),
    ("usb", "USB VM: USB storage is handed to it, never parsed by the host"),
    ("vault", "Vault VM: offline KeePassXC password database (vault, Mod+P)"),
    ("git", "Git VM: pushes and pulls your repos with a GitHub key the host never holds"),
)


def _gather_infra(cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.info("=== Optional infra VMs (change later in layers/hosts.nix) ===")
    chosen: list[str] = []
    for name, desc in OPTIONAL_INFRA:
        if name == "inbox" and "transfer" not in chosen:
            continue
        if prompt_confirm(f"{desc}?", default=True):
            chosen.append(name)
    cfg.infra_vms = chosen


# Profile VMs Hydrix suggests, asked on a fresh install. Each picked one is copied into
# profiles/<name>/ and is yours from then on; new-profile adds more later.
SUGGESTED_PROFILES = (
    ("surf", "Surf VM: isolated web surf (workspace 3)"),
    ("comms", "Comms VM: messaging, ephemeral home (workspace 4)"),
    ("dev", "Dev VM: development; can be given a view of this config later, layers/hosts.nix (workspace 5)"),
    ("tor", "Tor VM: privacy-focused Tor surfing, wiped on every restart (workspace 6)"),
    ("pentest", "Pentest VM: security testing toolkit, plus engagement task slots (workspace 2)"),
)


def _gather_profiles(cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.info("=== Profile VMs (add more later with new-profile) ===")
    cfg.profiles = [name for name, desc in SUGGESTED_PROFILES if prompt_confirm(f"{desc}?", default=True)]


def _gather_wifi(cfg: InstallConfig, log: Logger) -> None:
    if cfg.wan_mode == "macvtap":
        log.info("Skipping WiFi configuration (macvtap/ethernet WAN mode)")
        cfg.wifi_ssid = ""
        cfg.wifi_password = ""
        return

    print("")
    log.info("=== WiFi Configuration (for Router VM) ===")
    if cfg.wifi_ssid and prompt_confirm(f"Use detected WiFi SSID '{cfg.wifi_ssid}'?", default=True):
        if check_wifi_ssid(cfg.wifi_ssid) is None:
            if not cfg.wifi_password:
                while True:
                    pw = prompt_secret(f"WiFi password for '{cfg.wifi_ssid}' (empty to skip)")
                    if not pw:
                        cfg.wifi_ssid = ""
                        return
                    err = check_wifi_password(pw)
                    if err:
                        log.warn(err)
                        continue
                    cfg.wifi_password = pw
                    return
            return

    while True:
        ssid = prompt("WiFi SSID (leave empty to configure post-boot with hydrix wifi)")
        if not ssid:
            cfg.wifi_ssid = ""
            cfg.wifi_password = ""
            return
        err = check_wifi_ssid(ssid)
        if err:
            log.warn(err)
            continue
        cfg.wifi_ssid = ssid
        break

    while True:
        pw = prompt_secret(f"WiFi password for '{cfg.wifi_ssid}'")
        err = check_wifi_password(pw)
        if err:
            log.warn(err)
            continue
        cfg.wifi_password = pw
        return


def _select_throttle(probe: HardwareProbe, cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.info(f"=== Build Concurrency (CPUs: {probe.cpu_count}) ===")
    print("  1) Normal  - Auto jobs, 25 HTTP connections [default]")
    print("  2) Reduced - 2 jobs, 2 cores, 16 HTTP connections (cooler / lower RAM)")
    print("  3) Minimal - 1 job, 1 core, 8 HTTP connections (most stable on low RAM)")
    c = prompt("Select mode [1-3]", default="1")
    cfg.cpu_throttle = {"2": "reduced", "3": "minimal"}.get(c, "normal")


def _print_final_summary(cfg: InstallConfig, log: Logger) -> None:
    print("")
    log.ok("==========================================")
    log.ok("  Hydrix Installation Complete!")
    log.ok("==========================================")
    print(f"  Config path : /home/{cfg.username}/hydrix-config/")
    print(f"  Machine ID  : {cfg.serial}")
    print(f"  Disk layout : {cfg.device} ({cfg.layout}, declarative BTRFS)")
    print("")
    print("  First boot starts isolated (gate stopped) on the regular router, with")
    print("  the WiFi saved during install. Prebuilt: router, supply, gate, the")
    print("  router-stable fallback and break-glass recovery; flake inputs are")
    print("  seeded for offline eval. Other VMs build on demand (shard -b <name>).")
    print("  Enable temporary host internet anytime with: hydrix isolate off  (and: hydrix isolate on)")
    if cfg.sops_master_pubkey:
        print("")
        print(f"  Sops master pubkey : {cfg.sops_master_pubkey}")
        print("  (Encrypted key committed to secrets/master-age-key.age)")
    if cfg.git_deploy_pubkey:
        print("")
        print("  Git VM SSH deploy key (add on GitHub settings/keys or repo deploy keys):")
        print(f"    {cfg.git_deploy_pubkey}")
    print("")


def _run_install_flow(
    target: Target,
    log: Logger,
    *,
    config_preset: str | None = None,
    build_on: str = "local",
    no_reboot: bool = False,
    try_resume: bool = False,
) -> None:
    cfg = InstallConfig(build_on=build_on, no_reboot=no_reboot)
    temp_cfg: Path | None = None
    cloned_parent: Path | None = None

    try:
        # Local live ISO: enable early zram & check for interrupted install first
        if isinstance(target, LocalTarget):
            ensure_early_zram(log)
            if try_resume:
                resumed = load_resume_state(cfg, log)
                if resumed is not None:
                    log.info(f"Resuming local installation from Phase {resumed + 1}...")
                    deploy_local(target, None, cfg, log, resume_phase=resumed)
                    _print_final_summary(cfg, log)
                    return

        # Preflight checks
        required = ["nix", "git", "age", "age-keygen", "sops", "mkpasswd", "ssh", "ssh-keygen"]
        required.append("nixos-anywhere" if target.is_remote else "disko")
        check_required_tools(required, log)
        preflight_target(target, log)
        check_network(log)

        # Probe target hardware & disks
        probe = probe_target(target, log)
        cfg.serial = probe.serial
        cfg.platform = probe.platform
        cfg.vfio_enable = probe.vfio_enable
        cfg.wan_mode = probe.wan_mode
        cfg.wan_device = probe.wan_device
        cfg.wifi_pci_address = probe.wifi_pci_address
        cfg.wifi_pci_id = probe.wifi_pci_id
        cfg.wifi_driver = probe.wifi_driver
        cfg.wifi_ssid = probe.wifi_ssid
        cfg.wifi_password = probe.wifi_password
        cfg.grub_gfxmode = probe.grub_gfxmode
        cfg.state_version = probe.state_version

        _confirm_serial(cfg, log)

        # Config source (fresh / clone / local)
        cloned_dir = select_config_source(cfg, log, preset=config_preset)
        if cloned_dir is not None:
            cloned_parent = cloned_dir.parent

        # Username
        existing_user = detect_existing_username(cloned_dir) if cloned_dir else ""
        if existing_user:
            cfg.username = existing_user
            log.info(f"Reusing repo username: {cfg.username}")
        else:
            _gather_username(cfg, log)

        # Inspect existing *-hardware.nix if use-existing (supports setup-hydrix -> BTRFS migration!)
        preserved: PreservedHardware | None = None
        if cfg.mode == "use-existing" and cloned_dir is not None:
            hw_path = cloned_dir / "machines" / f"{cfg.serial}-hardware.nix"
            preserved = inspect_existing_hardware(hw_path)
            if preserved.existing_wifi_pci and cfg.vfio_enable and preserved.existing_wifi_pci != cfg.wifi_pci_address:
                log.warn(f"WiFi PCI mismatch: config={preserved.existing_wifi_pci}, detected={cfg.wifi_pci_address}")

        # Password: fresh/add always gather now; use-existing checks secrets/passwords.yaml after unlock
        if cfg.mode != "use-existing":
            cfg.user_password = prompt_password_confirmed(f"Login password for {cfg.username}")
            cfg.user_password_hash = hash_password(cfg.user_password)
        elif cloned_dir is not None:
            has_pw_secret = (cloned_dir / "secrets" / "passwords.yaml").is_file()
            has_plain_pw = machine_has_plaintext_password(cloned_dir / "machines" / f"{cfg.serial}.nix")
            if has_pw_secret:
                log.info("Found secrets/passwords.yaml — password hash will be restored after master key unlock")
            elif has_plain_pw:
                log.info("Using declarative hashedPassword from existing machine config")
            else:
                cfg.user_password = prompt_password_confirmed(f"Login password for {cfg.username}")
                cfg.user_password_hash = hash_password(cfg.user_password)

        if cfg.mode == "add" and cloned_dir is not None and (cloned_dir / "secrets" / "wifi.yaml").is_file():
            # The config's saved networks reach the router on first boot; asking again would only
            # duplicate one. A WiFi-only target still asks for the network kexec needs.
            log.info("WiFi: the networks saved in secrets/wifi.yaml go to the router (add more after boot: hydrix wifi)")
            cfg.wifi_ssid = ""
            cfg.wifi_password = ""
        elif cfg.mode != "use-existing":
            _gather_wifi(cfg, log)

        # Only a fresh repo gets locale, infra and profile answers written (layers/, profiles/)
        if cfg.mode == "fresh":
            _gather_locale(cfg, log)
            _gather_infra(cfg, log)
            _gather_profiles(cfg, log)
            select_hydrix_source(cfg, log)

        disk = select_disk_and_layout(target, probe, cfg, log, preserved=preserved)
        if not target.is_remote:
            _select_throttle(probe, cfg, log)

        # Final summary before Phase 1
        print("")
        log.info("=== Installation Summary ===")
        print(f"  Target   : {target.spec if isinstance(target, SshTarget) else 'local live ISO'}")
        print(f"  Mode     : {cfg.mode}")
        print(f"  User     : {cfg.username}")
        print(f"  Machine  : {cfg.serial}")
        print(f"  Disk     : {cfg.device} ({cfg.layout}, declarative BTRFS)")
        if cfg.mode == "fresh":
            print(f"  Hydrix   : {cfg.hydrix_url}")
            print(f"  Infra VMs: {', '.join(cfg.infra_vms) or 'core only'}")
            print(f"  Profiles : {', '.join(cfg.profiles) or 'none'}")
        if preserved and preserved.was_non_disko:
            print("  Migration: setup-hydrix (non-disko) -> declarative BTRFS disko (hardware tweaks preserved)")
        print("")
        if not prompt_confirm("Proceed with Phase 1 validation and installation?", default=True):
            raise InstallerError("Installation cancelled by user")

        # Phase 1: Assemble & validate config BEFORE touching the disk
        log.info("=== Phase 1: Configuration Generation & Pre-Eval Validation ===")
        temp_cfg = build_temp_config(target, cfg, log, preserved=preserved)
        validate_temp_config(temp_cfg, cfg, log)

        # Phase 2+: Deploy
        log.info("=== Phase 2: Deployment ===")
        if isinstance(target, SshTarget):
            deploy_remote(target, temp_cfg, disk, cfg, log, preserved=preserved)
        else:
            assert isinstance(target, LocalTarget)
            deploy_local(target, temp_cfg, cfg, log, resume_phase=0)

        _print_final_summary(cfg, log)
    finally:
        if temp_cfg and temp_cfg.exists():
            shutil.rmtree(temp_cfg, ignore_errors=True)
        if cloned_parent and cloned_parent.exists():
            shutil.rmtree(cloned_parent, ignore_errors=True)


def _cmd_probe(args: argparse.Namespace, log: Logger) -> None:
    target: Target
    if args.target:
        ssh = SshTarget(args.target, port=args.port, identity=args.identity, log=log)
        ssh.connect(require_root=False)
        target = ssh
    else:
        target = LocalTarget()
    try:
        probe = probe_target(target, log)
        print("")
        print(f"Target       : {args.target or 'local'}")
        print(f"Firmware     : {'UEFI' if probe.is_efi else 'BIOS (unsupported)'}")
        print(f"OS           : {'NixOS ' + probe.state_version if probe.is_nixos else 'Non-NixOS Linux (kexec-capable)'}")
        print(f"Board ID     : {probe.serial}")
        print(f"Platform     : {probe.platform} ({probe.virt})")
        print(f"RAM / CPUs   : {probe.mem_total_mb / 1024:.1f} GB / {probe.cpu_count} threads")
        print(f"Display      : {probe.grub_gfxmode}")
        if probe.vfio_enable:
            print(f"WiFi PCI     : {probe.wifi_pci_address} ({probe.wifi_pci_id})")
        else:
            print(f"WAN NIC      : {probe.wan_device} ({probe.wan_mode})")
        print("Disks:")
        for d in probe.disks:
            flags = []
            if d.is_live_media:
                flags.append("LIVE MEDIA")
            if d.is_current_os:
                flags.append("CURRENT OS")
            flag_s = f" [{', '.join(flags)}]" if flags else ""
            print(f"  - {d.devpath} ({human_gb(d.size_bytes)} {d.model}){flag_s}")
            for p in d.partitions:
                print(f"      {p.devpath:<18} {human_gb(p.size_bytes):>7}  {p.fstype or '?':<12} {p.os_hint}")
    finally:
        target.close()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="hydrix-install",
        description="First-class Hydrix NixOS installer (nixos-anywhere remote + live-ISO local).",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_remote = sub.add_parser("remote", help="Deploy Hydrix over SSH to any Linux/NixOS target via nixos-anywhere")
    p_remote.add_argument("target", help="SSH target, e.g. user@192.168.1.50 or root@192.168.1.50")
    p_remote.add_argument("--port", type=int, default=22, help="SSH port (default: 22)")
    p_remote.add_argument("--post-kexec-port", type=int, default=None,
                          help="SSH port after kexec (set to 22 if using a temporary sshd on a non-22 port)")
    p_remote.add_argument("-i", "--identity", default=None, help="SSH private key path")
    p_remote.add_argument("--config", default=None, help="Existing hydrix-config path or git URL")
    p_remote.add_argument("--build-on", choices=("local", "remote", "auto"), default="local",
                          help="Where nixos-anywhere builds (default: local controller — avoids target OOM)")
    p_remote.add_argument("--no-reboot", action="store_true", help="Do not reboot target after install")

    p_local = sub.add_parser("local", help="Install locally from a stock NixOS live ISO")
    p_local.add_argument("--config", default=None, help="Existing hydrix-config path or git URL")
    p_local.add_argument("--no-resume", action="store_true", help="Ignore any interrupted install state on /mnt")

    p_probe = sub.add_parser("probe", help="Read-only hardware & disk probe of local or remote target")
    p_probe.add_argument("target", nargs="?", default=None, help="Optional SSH target (omit for local)")
    p_probe.add_argument("--port", type=int, default=22, help="SSH port (default: 22)")
    p_probe.add_argument("-i", "--identity", default=None, help="SSH private key path")

    args = parser.parse_args(argv)
    ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    log = Logger(Path(f"/tmp/hydrix-install-{ts}.log"))

    try:
        if args.command == "probe":
            _cmd_probe(args, log)
        elif args.command == "remote":
            ssh = SshTarget(
                args.target,
                port=args.port,
                post_kexec_port=args.post_kexec_port,
                identity=args.identity,
                log=log,
            )
            log.info(f"Connecting to {args.target} over SSH...")
            ssh.connect()
            try:
                _run_install_flow(
                    ssh, log,
                    config_preset=args.config,
                    build_on=args.build_on,
                    no_reboot=args.no_reboot,
                )
            finally:
                ssh.close()
        elif args.command == "local":
            local = LocalTarget()
            _run_install_flow(
                local, log,
                config_preset=args.config,
                try_resume=not args.no_resume,
            )
        return 0
    except KeyboardInterrupt:
        log.warn("Interrupted by user")
        return 130
    except InstallerError as exc:
        log.err(str(exc))
        if log.log_path:
            log.info(f"Full log: {log.log_path}")
        return 1
    finally:
        log.close()


if __name__ == "__main__":
    sys.exit(main())
