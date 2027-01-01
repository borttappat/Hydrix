"""Offline isolated-host first-boot readiness: firstbootVms prebuild, linking, localInputs, and flake input roots."""
from __future__ import annotations

import datetime
import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path

from .models import (
    InstallConfig,
    Logger,
    extra_substituter_args,
    hydrix_src_dir,
    nix_env,
    prompt_confirm,
    throttle_nix_args,
)
from .transport import SshTarget, Target


def _vm_flake_attr(config_dir: Path, serial: str, vm_name: str, env: dict[str, str]) -> str:
    """Resolve VM flake attr: top-level nixosConfigurations.<vm> first, then config.hydrix.vmConfigs.<vm>.

    Forward-compatible with both current hydrix-config flakes and single-import hydrix.nixosModules.hydrix flakes.
    """
    top_ref = f"path:{config_dir}#nixosConfigurations.{vm_name}.config.microvm.declaredRunner"
    chk = subprocess.run(
        ["nix", "eval", f"path:{config_dir}#nixosConfigurations", "--apply", f'x: builtins.hasAttr "{vm_name}" x'],
        env=env, capture_output=True, text=True, check=False,
    )
    if chk.returncode == 0 and chk.stdout.strip() == "true":
        return top_ref
    return f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.vmConfigs.{vm_name}.config.microvm.declaredRunner"


def query_firstboot_plan(config_dir: Path, serial: str, log: Logger) -> tuple[list[str], list[str], list[str]]:
    """Query (critical_vms, optional_firstboot_vms, supply_local_inputs) from the flake."""
    env = nix_env()
    router_stable = f"microvm-router-stable-{serial}"
    rs_res = subprocess.run(
        ["nix", "eval", "--raw", f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.microvmHost.vmNames.routerStable"],
        env=env, capture_output=True, text=True, check=False,
    )
    if rs_res.returncode == 0 and rs_res.stdout.strip():
        router_stable = rs_res.stdout.strip()

    critical = [router_stable, "microvm-supply"]

    fb_res = subprocess.run(
        [
            "nix", "eval", "--json",
            f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.microvmHost.firstbootVms",
        ],
        env=env, capture_output=True, text=True, check=False,
    )
    optional: list[str] = []
    if fb_res.returncode == 0:
        try:
            for vm in json.loads(fb_res.stdout):
                if vm not in critical and vm not in optional:
                    optional.append(vm)
        except json.JSONDecodeError:
            log.warn("Could not parse firstbootVms JSON; building critical VMs only")
    else:
        log.warn("Could not evaluate firstbootVms; building critical VMs only")

    # Query microvm-supply's hydrix.supply.localInputs so virtiofsd mountpoints exist on /mnt
    local_inputs: list[str] = []
    for ref in (
        f"path:{config_dir}#nixosConfigurations.microvm-supply.config.hydrix.supply.localInputs",
        f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.vmConfigs.microvm-supply.config.hydrix.supply.localInputs",
    ):
        li_res = subprocess.run(["nix", "eval", "--json", ref], env=env, capture_output=True, text=True, check=False)
        if li_res.returncode == 0:
            try:
                parsed = json.loads(li_res.stdout)
                if isinstance(parsed, list):
                    local_inputs = [str(p) for p in parsed if isinstance(p, str) and p.startswith("/")]
                    break
            except json.JSONDecodeError:
                pass

    return critical, optional, local_inputs


def ensure_supply_local_inputs(target: Target, local_inputs: list[str], username: str, log: Logger) -> None:
    """Create any declared hydrix.supply.localInputs directories under /mnt so virtiofsd starts cleanly."""
    if not local_inputs:
        return
    uid = target.run(f"nixos-enter --root /mnt -c 'id -u {shlex.quote(username)}' 2>/dev/null || echo 1000", check=False).stdout.strip() or "1000"
    gid = target.run(f"nixos-enter --root /mnt -c 'id -g {shlex.quote(username)}' 2>/dev/null || echo 100", check=False).stdout.strip() or "100"
    for p in local_inputs:
        mnt_p = f"/mnt{p}"
        target.run(f"mkdir -p {shlex.quote(mnt_p)} && chown {uid}:{gid} {shlex.quote(mnt_p)}", check=False)
        log.info(f"Ensured supply localInputs dir on target: {mnt_p}")


def _link_vm_on_target(target: Target, vm_name: str, store_path: str, log: Logger) -> None:
    """Create /mnt/var/lib/microvms/<vm>/current + config/ + GC root with microvm:kvm ownership."""
    sh = (
        f"m_uid=$(awk -F: '$1==\"microvm\"{{print $3}}' /mnt/etc/passwd 2>/dev/null); "
        f"k_gid=$(awk -F: '$1==\"kvm\"{{print $3}}' /mnt/etc/group 2>/dev/null); "
        f"mkdir -p '/mnt/var/lib/microvms/{vm_name}/config' /mnt/nix/var/nix/gcroots/hydrix && "
        f"[ -n \"$m_uid\" ] && [ -n \"$k_gid\" ] && chown \"$m_uid:$k_gid\" '/mnt/var/lib/microvms/{vm_name}' || true; "
        f"chown 0:0 '/mnt/var/lib/microvms/{vm_name}/config' && "
        f"chmod 755 '/mnt/var/lib/microvms/{vm_name}' '/mnt/var/lib/microvms/{vm_name}/config' && "
        f"ln -sfn '{store_path}' '/mnt/var/lib/microvms/{vm_name}/current' && "
        f"ln -sfn '{store_path}' '/mnt/nix/var/nix/gcroots/hydrix/{vm_name}-current'"
    )
    target.run(sh, check=True)
    log.ok(f"Linked & GC-rooted {vm_name} -> {store_path}")


def _copy_paths_to_target_store(target: Target, store_paths: list[str], log: Logger) -> bool:
    """Copy built store paths from the controller/live store into /mnt/nix/store."""
    if not store_paths:
        return True
    env = nix_env()
    if isinstance(target, SshTarget):
        # Stream closures via nix-store --export | ssh ... nix-store --store /mnt --import
        # Works reliably regardless of SSH Nix daemon config or trust settings on kexec target!
        log.info(f"Copying {len(store_paths)} store closure(s) over SSH into /mnt/nix/store...")
        # Compute full closure first on controller
        q = subprocess.run(["nix-store", "-qR", *store_paths], capture_output=True, text=True, check=False)
        if q.returncode != 0:
            log.warn(f"nix-store -qR failed: {q.stderr.strip()}")
            return False
        closure = [p for p in q.stdout.splitlines() if p.strip()]
        # Skip paths already present on /mnt/nix/store
        existing_res = target.run("ls -1 /mnt/nix/store 2>/dev/null || true", check=False)
        existing = {f"/nix/store/{name}" for name in existing_res.stdout.splitlines() if name.strip()}
        missing = [p for p in closure if p not in existing]
        if not missing:
            log.info("All target store paths already present on /mnt")
            return True
        log.info(f"Streaming {len(missing)} missing store path(s) to target...")
        exp = subprocess.Popen(["nix-store", "--export", *missing], stdout=subprocess.PIPE, env=env)
        imp = subprocess.Popen(
            target.ssh_base_args() + [target.spec, "nix-store --store /mnt --import >/dev/null"],
            stdin=exp.stdout,
            env=env,
        )
        assert exp.stdout is not None
        exp.stdout.close()
        imp_rc = imp.wait()
        exp_rc = exp.wait()
        return imp_rc == 0 and exp_rc == 0
    else:
        # LocalTarget: copy from live ISO /nix/store to /mnt/nix/store
        res = subprocess.run(
            ["nix", "copy", "--to", "/mnt", "--no-check-sigs", *store_paths],
            env=env, capture_output=True, text=True, check=False,
        )
        if res.returncode == 0:
            return True
        # Fallback: export | import
        exp = subprocess.Popen(["nix-store", "--export", *store_paths], stdout=subprocess.PIPE, env=env)
        imp = subprocess.Popen(["nix-store", "--store", "/mnt", "--import"], stdin=exp.stdout, stdout=subprocess.DEVNULL, env=env)
        assert exp.stdout is not None
        exp.stdout.close()
        return imp.wait() == 0 and exp.wait() == 0


def prebuild_firstboot_vms(target: Target, build_config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """Build firstbootVms sequentially, copy to /mnt (if remote), and link + GC-root under /mnt/var/lib/microvms."""
    log.info("=== Pre-building First-Boot MicroVMs (Offline Isolated-Host Readiness) ===")
    critical, optional, local_inputs = query_firstboot_plan(build_config_dir, cfg.serial, log)
    ensure_supply_local_inputs(target, local_inputs, cfg.username, log)

    env = nix_env()
    all_vms = [(vm, True) for vm in critical] + [(vm, False) for vm in optional]
    built_paths: list[tuple[str, str]] = []
    failed_critical: list[str] = []

    for vm_name, is_critical in all_vms:
        tag = "REQUIRED" if is_critical else "optional"
        attr = _vm_flake_attr(build_config_dir, cfg.serial, vm_name, env)

        while True:
            log.info(f"Building {vm_name} [{tag}]...")
            link_dir = Path(tempfile.mkdtemp(prefix="hydrix-vm-out-"))
            out_link = link_dir / "result"
            cmd = [
                "nix", "build", attr,
                "--out-link", str(out_link),
                *throttle_nix_args(cfg.cpu_throttle),
                *extra_substituter_args(),
            ]
            if not target.is_remote:
                # Local live ISO: write directly to /mnt store, evaluate with live daemon
                cmd.extend(["--store", "/mnt", "--eval-store", "auto"])

            res = subprocess.run(cmd, env=env, check=False)
            store_path = ""
            if res.returncode == 0 and out_link.is_symlink():
                store_path = os.path.realpath(out_link)
                # Keep logical /nix/store/... path (strip /mnt prefix if nix resolved through /mnt)
                if store_path.startswith("/mnt/nix/store/"):
                    store_path = store_path.removeprefix("/mnt")
            shutil.rmtree(link_dir, ignore_errors=True)

            if store_path.startswith("/nix/store/"):
                log.ok(f"Built {vm_name}: {store_path}")
                built_paths.append((vm_name, store_path))
                break

            log.warn(f"Build failed for {vm_name}")
            if is_critical:
                if prompt_confirm(f"Retry building required VM {vm_name}?", default=True):
                    continue
                failed_critical.append(vm_name)
            break

    if target.is_remote and built_paths:
        paths_only = [sp for _, sp in built_paths]
        if not _copy_paths_to_target_store(target, paths_only, log):
            log.warn("Failed to copy some prebuilt VM closures to target /mnt/nix/store")

    for vm_name, store_path in built_paths:
        _link_vm_on_target(target, vm_name, store_path, log)

    if failed_critical:
        log.warn("Critical VMs failed to build: " + ", ".join(failed_critical))
        log.warn("Host will lack VM networking/builds until these are built.")


def _vm_config_ref(config_dir: Path, serial: str, vm_name: str, env: dict[str, str]) -> str:
    """nixosConfigurations.<vm>.config (top level when the flake has it, else the host's vmConfigs)."""
    chk = subprocess.run(
        ["nix", "eval", f"path:{config_dir}#nixosConfigurations", "--apply", f'x: builtins.hasAttr "{vm_name}" x'],
        env=env, capture_output=True, text=True, check=False,
    )
    if chk.returncode == 0 and chk.stdout.strip() == "true":
        return f"path:{config_dir}#nixosConfigurations.{vm_name}.config"
    return f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.vmConfigs.{vm_name}.config"


def prebuild_tier_router(target: Target, build_config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """Prebuild the router on its store tier, so first boot starts it and not router-stable.

    The host part (runner and kernel) goes into the host store and the system into the tier
    store (/var/lib/hydrix/stores/<tier>); /var/lib/microvms/<router>/tier-prebuilt names
    both, and hydrix-firstboot-vms finishes the build from it (shard tier-adopt) with no
    evaluation or network.
    """
    log.info("=== Pre-building the router (store tier) ===")
    env = nix_env()
    host_ref = f"path:{build_config_dir}#nixosConfigurations.{cfg.serial}.config"
    rn_res = subprocess.run(
        ["nix", "eval", "--raw", f"{host_ref}.hydrix.microvmHost.vmNames.router"],
        env=env, capture_output=True, text=True, check=False,
    )
    router = rn_res.stdout.strip()
    if rn_res.returncode != 0 or not re.fullmatch(r"[A-Za-z0-9._-]+", router):
        log.warn("Could not evaluate the router's name; it is built after first boot (shard -b router)")
        return
    apply = (
        f'r: let e = builtins.filter (v: (v.vmName or "") == "{router}") (builtins.attrValues r); '
        'in if e == [] then "" else let t = (builtins.head e).storeTier or null; in if t == null then "" else t'
    )
    tier_res = subprocess.run(
        ["nix", "eval", "--raw", f"{host_ref}.hydrix.networking.vmRegistry", "--apply", apply],
        env=env, capture_output=True, text=True, check=False,
    )
    tier = tier_res.stdout.strip()
    if tier_res.returncode != 0:
        log.warn(f"Could not evaluate the router's store tier: {tier_res.stderr.strip()[-300:]}")
        return
    if not tier:
        log.info(f"{router} is not on a store tier: built with the first-boot VMs")
        return
    if not re.fullmatch(r"[a-z0-9-]+", tier):
        log.warn(f"Unexpected store tier name for {router}: {tier!r}")
        return

    vm_ref = _vm_config_ref(build_config_dir, cfg.serial, router, env)
    while True:
        log.info(f"Building {router} (host part and {tier} tier system)...")
        cmd = [
            "nix", "build", "--no-link", "--print-out-paths",
            f"{vm_ref}.system.build.tierHost", f"{vm_ref}.system.build.tierSystem",
            *throttle_nix_args(cfg.cpu_throttle),
            *extra_substituter_args(),
        ]
        if not target.is_remote:
            # Live ISO: straight into the /mnt store, evaluating with the live daemon
            cmd.extend(["--store", "/mnt", "--eval-store", "auto"])
        res = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, text=True, check=False)
        outs = [line.strip() for line in res.stdout.splitlines() if line.strip()]
        if res.returncode == 0 and len(outs) == 2:
            host_part, tier_system = outs
            break
        log.warn(f"Build failed for {router}")
        if prompt_confirm(f"Retry building {router}?", default=True):
            continue
        log.warn("The router is built after first boot instead (shard -b router); router-stable runs until then")
        return

    if target.is_remote and not _copy_paths_to_target_store(target, [host_part, tier_system], log):
        log.warn(f"Copying {router} to the target failed; it is built after first boot (shard -b router)")
        return

    tier_root = f"/mnt/var/lib/hydrix/stores/{tier}"
    vm_dir = f"/mnt/var/lib/microvms/{router}"
    sh = (
        f"set -e; mkdir -p {shlex.quote(tier_root)}; "
        "nix --extra-experimental-features nix-command copy --no-check-sigs "
        f"--from 'local?root=/mnt' --to {shlex.quote(f'local?root={tier_root}')} {shlex.quote(tier_system)}; "
        f"test -d {shlex.quote(tier_root + tier_system)}; "
        f"m_uid=$(awk -F: '$1==\"microvm\"{{print $3}}' /mnt/etc/passwd 2>/dev/null); "
        f"k_gid=$(awk -F: '$1==\"kvm\"{{print $3}}' /mnt/etc/group 2>/dev/null); "
        f"mkdir -p {shlex.quote(vm_dir)}; "
        f"if [ -n \"$m_uid\" ] && [ -n \"$k_gid\" ]; then chown \"$m_uid:$k_gid\" {shlex.quote(vm_dir)}; fi; "
        f"chmod 755 {shlex.quote(vm_dir)}; "
        f"printf '%s %s\\n' {shlex.quote(host_part)} {shlex.quote(tier_system)} > {shlex.quote(vm_dir + '/tier-prebuilt')}"
    )
    res = target.run(sh, check=False)
    if res.returncode != 0:
        log.warn(f"Placing {router} in the {tier} store failed ({(res.stderr or '').strip()[-300:]}); "
                 "it is built after first boot (shard -b router)")
        return
    log.ok(f"{router} prebuilt: first boot starts it (host part {host_part}, {tier} system {tier_system})")


def _flake_nixpkgs_rev(config_dir: Path) -> str:
    """Resolve root flake's locked nixpkgs revision from flake.lock."""
    lock_path = config_dir / "flake.lock"
    if not lock_path.is_file():
        return ""
    try:
        data = json.loads(lock_path.read_text(encoding="utf-8"))
        root = data.get("root", "root")
        nodes = data.get("nodes", {})
        np_key = nodes.get(root, {}).get("inputs", {}).get("nixpkgs")
        if isinstance(np_key, str):
            return str(nodes.get(np_key, {}).get("locked", {}).get("rev", ""))
    except (OSError, json.JSONDecodeError, AttributeError):
        pass
    return ""


def prebuild_breakglass_entry(
    target: Target,
    build_config_dir: Path,
    cfg: InstallConfig,
    log: Logger,
) -> None:
    """Build and install the standalone break-glass recovery boot entry on /mnt."""
    env = nix_env()
    bg_name = f"breakglass-{cfg.serial}"

    # Skip cleanly if breakglass is explicitly disabled or not exposed by the flake
    en_res = subprocess.run(
        [
            "nix", "eval", "--json",
            f"path:{build_config_dir}#nixosConfigurations.{cfg.serial}.config.hydrix.breakglass.enable",
        ],
        env=env, capture_output=True, text=True, check=False,
    )
    if en_res.returncode == 0 and en_res.stdout.strip() == "false":
        log.info("hydrix.breakglass.enable is false; skipping break-glass prebuild")
        return

    has_res = subprocess.run(
        [
            "nix", "eval",
            f"path:{build_config_dir}#nixosConfigurations",
            "--apply", f'x: builtins.hasAttr "{bg_name}" x',
        ],
        env=env, capture_output=True, text=True, check=False,
    )
    if has_res.returncode != 0 or has_res.stdout.strip() != "true":
        log.warn(f"Flake does not declare nixosConfigurations.{bg_name}; skipping break-glass prebuild")
        return

    log.info(f"=== Building Standalone Break-Glass Recovery Entry ({bg_name}) ===")
    attr = f"path:{build_config_dir}#nixosConfigurations.{bg_name}.config.system.build.toplevel"
    store_path = ""

    while True:
        link_dir = Path(tempfile.mkdtemp(prefix="hydrix-bg-out-"))
        out_link = link_dir / "result"
        cmd = [
            "nix", "build", attr,
            "--out-link", str(out_link),
            *throttle_nix_args(cfg.cpu_throttle),
            *extra_substituter_args(),
        ]
        if not target.is_remote:
            cmd.extend(["--store", "/mnt", "--eval-store", "auto"])

        res = subprocess.run(cmd, env=env, check=False)
        if res.returncode == 0 and out_link.is_symlink():
            store_path = os.path.realpath(out_link)
            if store_path.startswith("/mnt/nix/store/"):
                store_path = store_path.removeprefix("/mnt")
        shutil.rmtree(link_dir, ignore_errors=True)

        if store_path.startswith("/nix/store/"):
            log.ok(f"Built {bg_name}: {store_path}")
            break

        log.warn(f"Break-glass build failed for {bg_name}")
        if prompt_confirm("Retry building break-glass recovery entry?", default=True):
            continue
        log.warn("Continuing without break-glass; install it post-boot with: hydrix-breakglass update")
        return

    if target.is_remote:
        if not _copy_paths_to_target_store(target, [store_path], log):
            log.warn("Failed to copy break-glass closure to target /mnt/nix/store; run `hydrix-breakglass update` after boot")
            return

    boot_is_mp = target.run("mountpoint -q /mnt/boot", check=False).returncode == 0
    grub_prefix = "/hydrix-breakglass" if boot_is_mp else "/boot/hydrix-breakglass"

    kver = _kernel_version(Path("/mnt" + store_path) if not target.is_remote else Path(store_path))

    # Install kernel, initrd, GRUB entry.cfg (and optional Limine UKI), plus GC root inside /mnt
    install_sh = (
        "set -euo pipefail\n"
        f"TOPLEVEL={shlex.quote(store_path)}\n"
        f"GRUB_PREFIX={shlex.quote(grub_prefix)}\n"
        'SLOT_DIR="/boot/hydrix-breakglass/current"\n'
        'mkdir -p /nix/var/nix/gcroots "$SLOT_DIR"\n'
        'ln -sfn "$TOPLEVEL" /nix/var/nix/gcroots/hydrix-breakglass-current\n'
        f"KVER={shlex.quote(kver)}\n"
        'KPARAMS=$(cat "$TOPLEVEL/kernel-params")\n'
        'NIXOS_VER=""; [ -f "$TOPLEVEL/nixos-version" ] && NIXOS_VER=$(cat "$TOPLEVEL/nixos-version")\n'
        'cp -L "$TOPLEVEL/kernel" "$SLOT_DIR/bzImage.tmp"\n'
        'cp -L "$TOPLEVEL/initrd" "$SLOT_DIR/initrd.tmp"\n'
        'mv "$SLOT_DIR/bzImage.tmp" "$SLOT_DIR/bzImage"\n'
        'mv "$SLOT_DIR/initrd.tmp" "$SLOT_DIR/initrd"\n'
        'cat > "$SLOT_DIR/entry.cfg.tmp" <<EOF\n'
        'menuentry "Hydrix Break-Glass (current - Linux ${KVER})" --class nixos {\n'
        '  linux ${GRUB_PREFIX}/current/bzImage init=${TOPLEVEL}/init ${KPARAMS}\n'
        '  initrd ${GRUB_PREFIX}/current/initrd\n'
        '}\n'
        'EOF\n'
        'mv "$SLOT_DIR/entry.cfg.tmp" "$SLOT_DIR/entry.cfg"\n'
        'if { [ -f /boot/limine.conf ] || [ -f /boot/EFI/limine/limine.conf ]; } && command -v ukify >/dev/null 2>&1; then\n'
        '  mkdir -p /boot/EFI/Linux\n'
        '  ukify build --linux="$(readlink -f "$TOPLEVEL/kernel")" --initrd="$(readlink -f "$TOPLEVEL/initrd")" '
        '--cmdline="init=${TOPLEVEL}/init ${KPARAMS}" --output="/boot/EFI/Linux/hydrix-breakglass-current.efi.tmp"\n'
        '  mv "/boot/EFI/Linux/hydrix-breakglass-current.efi.tmp" "/boot/EFI/Linux/hydrix-breakglass-current.efi"\n'
        'fi\n'
        'printf "KVER=%s\\nNIXOS_VER=%s\\n" "$KVER" "$NIXOS_VER"\n'
    )
    ins_res = target.run("nixos-enter --root /mnt -c 'bash -s'", input_text=install_sh, check=False)
    if ins_res.returncode != 0:
        log.warn(f"Could not install break-glass boot entry on /mnt ({ins_res.stderr.strip()}); run `hydrix-breakglass update` after boot")
        return

    nixos_ver = ""
    for line in ins_res.stdout.splitlines():
        if line.startswith("NIXOS_VER="):
            nixos_ver = line.split("=", 1)[1].strip()

    meta = {
        "machine": cfg.serial,
        "kernel": kver,
        "nixpkgsRev": _flake_nixpkgs_rev(build_config_dir),
        "nixosVersion": nixos_ver,
        "toplevel": store_path,
        "updatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    target.run(
        "mkdir -p /mnt/var/lib/hydrix && cat > /mnt/var/lib/hydrix/breakglass.meta",
        input_text=json.dumps(meta, indent=2) + "\n",
        check=False,
    )
    log.ok(f"Installed & GC-rooted standalone break-glass recovery entry (Linux {kver})")


def _kernel_version(toplevel: Path) -> str:
    """The kernel version of a built system: its module directory, else the kernel's package name."""
    try:
        names = sorted(p.name for p in (toplevel / "kernel-modules/lib/modules").iterdir() if p.is_dir())
    except OSError:
        names = []
    if names:
        return names[0]
    try:
        kernel = os.readlink(toplevel / "kernel")
    except OSError:
        return "unknown"
    m = re.search(r"-linux-([0-9][^/]*)/", kernel)
    return m.group(1) if m else "unknown"


def seed_offline_flake_inputs(target: Target, build_config_dir: Path, log: Logger) -> None:
    """Copy locked flake inputs into /mnt/nix/store and populate /mnt/nix/var/nix/gcroots/hydrix-inputs/."""
    lock_file = build_config_dir / "flake.lock"
    if not lock_file.is_file():
        return

    roots_py = hydrix_src_dir() / "scripts" / "lib" / "flake-input-roots.py"
    nix_bin = str(Path(shutil.which("nix") or "/run/current-system/sw/bin/nix").parent)
    if not roots_py.is_file():
        log.warn(f"flake-input-roots.py not found at {roots_py}; skipping offline input roots")
        return

    log.info("Seeding locked flake inputs into /mnt/nix/store for offline host evaluation...")
    # Evaluation need not leave an input's source in the store (a fetch cache can serve it),
    # and only sources in the store can be seeded: archive puts every locked input there.
    arch = subprocess.run(
        ["nix", "--extra-experimental-features", "nix-command flakes", "flake", "archive",
         "--no-write-lock-file", f"path:{build_config_dir}"],
        capture_output=True, text=True, check=False,
    )
    if arch.returncode != 0:
        log.warn(f"Could not fetch every flake input into the store: {arch.stderr.strip()[-400:]}")
    res = subprocess.run(
        ["python3", str(roots_py), "--print-paths", nix_bin, str(lock_file)],
        capture_output=True, text=True, check=False,
    )
    if res.returncode != 0:
        log.warn(f"Could not enumerate flake input paths: {res.stderr.strip()}")
        return

    pairs: list[tuple[str, str]] = []
    for line in res.stdout.splitlines():
        if "\t" in line:
            name, path = line.split("\t", 1)
            pairs.append((name.strip(), path.strip()))

    if not pairs:
        log.warn("No fetched flake input paths found to seed")
        return

    seeded = {name for name, _ in pairs}
    try:
        locked = json.loads(lock_file.read_text()).get("nodes", {})
        root = json.loads(lock_file.read_text()).get("root")
    except (OSError, ValueError):
        locked, root = {}, None
    missing = sorted(
        name for name, node in locked.items()
        if name != root and (node.get("locked") or {}).get("narHash") and name not in seeded
    )
    if missing:
        log.warn(
            "Not in the store, so not seeded (the installed host cannot evaluate offline "
            f"until the supply VM fetches them): {', '.join(missing)}"
        )

    paths_only = [p for _, p in pairs]
    if _copy_paths_to_target_store(target, paths_only, log):
        # Create GC root symlinks on target /mnt/nix/var/nix/gcroots/hydrix-inputs/<name>
        cmds = ["mkdir -p /mnt/nix/var/nix/gcroots/hydrix-inputs"]
        for name, path in pairs:
            cmds.append(
                f"[ -d '/mnt{path}' ] && ln -sfn '{path}' '/mnt/nix/var/nix/gcroots/hydrix-inputs/{name}' || true"
            )
        target.run(" && ".join(cmds), check=False)
        log.ok(f"Seeded & GC-rooted {len(pairs)} flake input(s) on target for offline host evaluation")
    else:
        log.warn("Could not copy all flake inputs to /mnt/nix/store; run `shard supply fetch host` after boot if needed")
