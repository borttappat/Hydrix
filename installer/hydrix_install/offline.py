"""Offline lockdown first-boot readiness: firstbootVms prebuild, linking, localInputs, and flake input roots."""
from __future__ import annotations

import json
import os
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
    """Query (critical_vms, optional_firstboot_vms, builder_local_inputs) from the flake."""
    env = nix_env()
    router_stable = f"microvm-router-stable-{serial}"
    rs_res = subprocess.run(
        ["nix", "eval", "--raw", f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.microvmHost.vmNames.routerStable"],
        env=env, capture_output=True, text=True, check=False,
    )
    if rs_res.returncode == 0 and rs_res.stdout.strip():
        router_stable = rs_res.stdout.strip()

    critical = [router_stable, "microvm-builder"]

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

    # Query microvm-builder's hydrix.builder.localInputs so virtiofsd mountpoints exist on /mnt
    local_inputs: list[str] = []
    for ref in (
        f"path:{config_dir}#nixosConfigurations.microvm-builder.config.hydrix.builder.localInputs",
        f"path:{config_dir}#nixosConfigurations.{serial}.config.hydrix.vmConfigs.microvm-builder.config.hydrix.builder.localInputs",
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


def ensure_builder_local_inputs(target: Target, local_inputs: list[str], username: str, log: Logger) -> None:
    """Create any declared hydrix.builder.localInputs directories under /mnt so virtiofsd starts cleanly."""
    if not local_inputs:
        return
    uid = target.run(f"nixos-enter --root /mnt -c 'id -u {shlex.quote(username)}' 2>/dev/null || echo 1000", check=False).stdout.strip() or "1000"
    gid = target.run(f"nixos-enter --root /mnt -c 'id -g {shlex.quote(username)}' 2>/dev/null || echo 100", check=False).stdout.strip() or "100"
    for p in local_inputs:
        mnt_p = f"/mnt{p}"
        target.run(f"mkdir -p {shlex.quote(mnt_p)} && chown {uid}:{gid} {shlex.quote(mnt_p)}", check=False)
        log.info(f"Ensured builder localInputs dir on target: {mnt_p}")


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
    log.info("=== Pre-building First-Boot MicroVMs (Offline Lockdown Readiness) ===")
    critical, optional, local_inputs = query_firstboot_plan(build_config_dir, cfg.serial, log)
    ensure_builder_local_inputs(target, local_inputs, cfg.username, log)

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
        log.warn("Lockdown mode will lack networking/builds until these are built.")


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

    log.info("Seeding locked flake inputs into /mnt/nix/store for offline lockdown evaluation...")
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

    paths_only = [p for _, p in pairs]
    if _copy_paths_to_target_store(target, paths_only, log):
        # Create GC root symlinks on target /mnt/nix/var/nix/gcroots/hydrix-inputs/<name>
        cmds = ["mkdir -p /mnt/nix/var/nix/gcroots/hydrix-inputs"]
        for name, path in pairs:
            cmds.append(
                f"[ -d '/mnt{path}' ] && ln -sfn '{path}' '/mnt/nix/var/nix/gcroots/hydrix-inputs/{name}' || true"
            )
        target.run(" && ".join(cmds), check=False)
        log.ok(f"Seeded & GC-rooted {len(pairs)} flake input(s) on target for offline lockdown evaluation")
    else:
        log.warn("Could not copy all flake inputs to /mnt/nix/store; run `shard builder fetch host` after boot if needed")
