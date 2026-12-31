"""Configuration source selection, git authentication, template provisioning, and Phase-1 pre-eval."""
from __future__ import annotations

import datetime
import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from .hw_merge import (
    PreservedHardware,
    build_hardware_nix,
    ensure_machine_import,
    inspect_existing_hardware,
)
from .models import (
    HYDRIX_MAIN_URL,
    HYDRIX_STABLE_URL,
    InstallConfig,
    InstallerError,
    Logger,
    check_flake_url,
    extra_substituter_args,
    hash_password,
    hydrix_src_dir,
    make_tree_writable,
    nix_env,
    prompt,
    prompt_confirm,
    prompt_secret,
    secret_dir,
    shred_file,
    throttle_nix_args,
)
from .transport import Target


def _convert_to_token_url(url: str, token: str) -> str:
    clean = url.strip()
    m = re.match(r"^git@github\.com:(.+)$", clean)
    if m:
        clean = f"https://github.com/{m.group(1)}"
    elif clean.startswith("github.com/"):
        clean = f"https://{clean}"
    clean = re.sub(r"^https?://", "", clean)
    if not clean.endswith(".git"):
        clean += ".git"
    return f"https://{token}@{clean}"


def _convert_to_ssh_url(url: str) -> str:
    clean = url.strip()
    if clean.startswith("git@github.com:"):
        return clean
    clean = re.sub(r"^https?://", "", clean)
    clean = clean.removeprefix("github.com/")
    if not clean.endswith(".git"):
        clean += ".git"
    return f"git@github.com:{clean}"


def _gh_cmd(args: list[str], config_dir: str = "") -> list[str]:
    """A gh command, as SUDO_USER under sudo, with GH_CONFIG_DIR when given."""
    env = [f"GH_CONFIG_DIR={config_dir}"] if config_dir else []
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user and sudo_user != "root":
        return ["sudo", "-u", sudo_user, "env", *env, "gh", *args]
    return ["env", *env, "gh", *args] if env else ["gh", *args]


def _gh_token(config_dir: str = "") -> str:
    """The GitHub CLI token (SUDO_USER's under sudo), from config_dir when given."""
    res = subprocess.run(_gh_cmd(["auth", "token"], config_dir), capture_output=True, text=True, check=False)
    if res.returncode == 0 and res.stdout.strip():
        return res.stdout.strip()
    return ""


def _gh_temp_login(log: Logger) -> tuple[str, str]:
    """gh auth login into a RAM-only GH_CONFIG_DIR: (token, dir). The caller removes dir."""
    config_dir = tempfile.mkdtemp(prefix="hydrix-gh-", dir=secret_dir())
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user and sudo_user != "root":
        # gh runs as the invoking user: it needs to reach its own directory
        shutil.chown(secret_dir(), user=sudo_user)
        shutil.chown(config_dir, user=sudo_user)
    os.chmod(config_dir, 0o700)
    log.info("Logging in to GitHub for this clone only; the login is removed afterwards")
    subprocess.run(
        _gh_cmd(["auth", "login", "--hostname", "github.com", "--git-protocol", "https",
                 "--insecure-storage"], config_dir),
        check=False,
    )
    return _gh_token(config_dir), config_dir


def _gh_temp_logout(config_dir: str, log: Logger) -> None:
    """Remove the installer's own gh login (local copy only; GitHub keeps the token)."""
    if not config_dir:
        return
    subprocess.run(
        _gh_cmd(["auth", "logout", "--hostname", "github.com"], config_dir),
        capture_output=True, check=False,
    )
    for f in Path(config_dir).rglob("*"):
        if f.is_file():
            shred_file(f)
    shutil.rmtree(config_dir, ignore_errors=True)
    log.ok("GitHub login removed from this machine")
    log.info("Revoke the token on GitHub too: Settings > Applications > Authorized OAuth Apps > GitHub CLI")


def clone_with_auth(repo_url: str, dest_dir: Path, log: Logger, branch: str = "") -> bool:
    """Clone a git repository with interactive auth options; always strips embedded tokens."""
    branch_args = ["--branch", branch] if branch else []

    print("")
    print("  Repository authentication:")
    print("    1) GitHub CLI (gh auth login) - recommended")
    print("    2) Personal Access Token (HTTPS)")
    print("    3) SSH key (existing file or paste)")
    print("    4) Read token from file (e.g. USB drive)")
    print("    5) Unauthenticated (public repo)")
    print("")
    choice = prompt("Select authentication method [1-5]", default="1")

    if choice == "1":
        # An existing gh login is the user's and stays; one the installer makes lives in a
        # RAM-only config dir and is removed after the clone.
        tok, temp_dir = _gh_token(), ""
        try:
            if not tok:
                tok, temp_dir = _gh_temp_login(log)
            if not tok:
                log.warn("No GitHub token obtained after gh auth login")
                return False
            token_url = _convert_to_token_url(repo_url, tok)
            res = subprocess.run(["git", "clone", *branch_args, token_url, str(dest_dir)], check=False)
            if res.returncode == 0:
                subprocess.run(["git", "-C", str(dest_dir), "remote", "set-url", "origin", repo_url], check=False)
                return True
            return False
        finally:
            _gh_temp_logout(temp_dir, log)

    if choice == "2":
        tok = prompt_secret("Enter GitHub Personal Access Token")
        if not tok:
            log.warn("No token provided")
            return False
        token_url = _convert_to_token_url(repo_url, tok)
        res = subprocess.run(["git", "clone", *branch_args, token_url, str(dest_dir)], check=False)
        if res.returncode == 0:
            subprocess.run(["git", "-C", str(dest_dir), "remote", "set-url", "origin", repo_url], check=False)
            return True
        return False

    if choice == "3":
        print("    1) Path to existing SSH private key")
        print("    2) Paste SSH private key")
        sub = prompt("Select [1-2]", default="1")
        tmp_key: Path | None = None
        if sub == "2":
            print("  Paste SSH private key, then enter a line containing only END:")
            lines: list[str] = []
            while True:
                line = input()
                if line.strip() == "END":
                    break
                lines.append(line)
            fd, tmp_path = tempfile.mkstemp(prefix="hydrix-ssh-key-", dir=secret_dir())
            os.chmod(tmp_path, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                fh.write("\n".join(lines) + "\n")
            tmp_key = Path(tmp_path)
            key_path = str(tmp_key)
        else:
            key_path = os.path.expanduser(prompt("Path to SSH private key", default="~/.ssh/id_ed25519"))
            if not Path(key_path).is_file():
                log.warn(f"Key file not found: {key_path}")
                return False
        env = os.environ.copy()
        env["GIT_SSH_COMMAND"] = f"ssh -i {key_path} -o StrictHostKeyChecking=accept-new"
        try:
            res = subprocess.run(
                ["git", "clone", *branch_args, _convert_to_ssh_url(repo_url), str(dest_dir)],
                env=env, check=False,
            )
            return res.returncode == 0
        finally:
            shred_file(tmp_key)

    if choice == "4":
        tok_file = Path(os.path.expanduser(prompt("Path to token file")))
        if not tok_file.is_file():
            log.warn(f"File not found: {tok_file}")
            return False
        tok = tok_file.read_text(encoding="utf-8").strip()
        if not tok:
            log.warn("Token file is empty")
            return False
        token_url = _convert_to_token_url(repo_url, tok)
        res = subprocess.run(["git", "clone", *branch_args, token_url, str(dest_dir)], check=False)
        if res.returncode == 0:
            subprocess.run(["git", "-C", str(dest_dir), "remote", "set-url", "origin", repo_url], check=False)
            return True
        return False

    res = subprocess.run(["git", "clone", *branch_args, repo_url, str(dest_dir)], check=False)
    return res.returncode == 0


def list_existing_machines(config_dir: Path) -> list[str]:
    machines_dir = config_dir / "machines"
    if not machines_dir.is_dir():
        return []
    names = []
    for f in sorted(machines_dir.glob("*.nix")):
        if f.name.endswith("-hardware.nix") or f.name.endswith("-grub-entries.nix"):
            continue
        names.append(f.stem)
    return names


def detect_existing_username(config_dir: Path) -> str:
    # flake.nix's hostUsername; configs from before the slim skeleton set it in modules/user.nix
    for rel, pattern in (
        ("flake.nix", r'hostUsername\s*=\s*"([^"]+)"'),
        ("modules/user.nix", r'hydrix\.username\s*=\s*(?:lib\.mkDefault\s+)?"([^"]+)"'),
    ):
        f = config_dir / rel
        if f.is_file():
            m = re.search(pattern, f.read_text(encoding="utf-8"))
            if m and not m.group(1).startswith("@"):
                return m.group(1)
    return ""


def _detect_local_config_candidates() -> list[Path]:
    candidates: list[Path] = []
    home = Path(os.path.expanduser("~"))
    sudo_user = os.environ.get("SUDO_USER")
    if sudo_user and sudo_user != "root":
        try:
            import pwd
            home = Path(pwd.getpwnam(sudo_user).pw_dir)
        except KeyError:
            pass
    default_cfg = home / "hydrix-config"
    if (default_cfg / "machines").is_dir():
        candidates.append(default_cfg)

    for root in (Path("/run/media"), Path("/media")):
        if root.is_dir():
            for p in root.rglob("machines"):
                if p.is_dir() and len(p.relative_to(root).parts) <= 4:
                    candidates.append(p.parent)

    seen: set[Path] = set()
    uniq: list[Path] = []
    for c in candidates:
        rc = c.resolve()
        if rc not in seen:
            seen.add(rc)
            uniq.append(rc)
    return uniq


def select_config_source(cfg: InstallConfig, log: Logger, preset: str | None = None) -> Path | None:
    """Resolve config source (fresh / cloned git repo / local directory). Returns cloned temp dir if not fresh."""
    if preset:
        p = Path(os.path.expanduser(preset))
        if p.is_dir():
            return _load_local_repo(p, cfg, log)
        return _clone_repo_url(preset, cfg, log)

    # This machine is enrolled already: its own config is the natural source, shipped as it
    # is committed here, with no GitHub login.
    own = next((c for c in _detect_local_config_candidates() if (c / "flake.nix").is_file()), None)

    print("")
    log.info("=== Configuration Source ===")
    if own is not None:
        print(f"  0) This machine's hydrix-config ({own}): ship it, no GitHub login [recommended]")
    print("  1) Fresh installation (new hydrix-config from Hydrix templates)")
    print("  2) Clone existing hydrix-config repo (from git remote)")
    print("  3) Use local hydrix-config directory (controller checkout or USB)")
    print("")
    if own is not None:
        choice = prompt("Select [0-3]", default="0")
        if choice == "0":
            return _load_local_repo(own, cfg, log)
    else:
        choice = prompt("Select [1-3]", default="1")

    if choice == "2":
        url = prompt("Git URL of your existing hydrix-config")
        if not url:
            log.warn("No URL provided — proceeding with fresh installation")
            cfg.mode = "fresh"
            return None
        branch = prompt("Branch (leave empty for default)")
        return _clone_repo_url(url, cfg, log, branch=branch)

    if choice == "3":
        cands = _detect_local_config_candidates()
        chosen: Path | None = None
        if cands:
            print("  Detected local hydrix-config directories:")
            for idx, c in enumerate(cands, 1):
                print(f"    {idx}) {c}")
            print(f"    {len(cands) + 1}) Enter path manually")
            sel = prompt(f"Select [1-{len(cands) + 1}]", default="1")
            if sel.isdigit() and 1 <= int(sel) <= len(cands):
                chosen = cands[int(sel) - 1]
        if chosen is None:
            raw = prompt("Full path to hydrix-config directory")
            if not raw:
                log.warn("No path provided — proceeding with fresh installation")
                cfg.mode = "fresh"
                return None
            chosen = Path(os.path.expanduser(raw))
        return _load_local_repo(chosen, cfg, log)

    cfg.mode = "fresh"
    return None


def _finalize_existing_repo(repo_dir: Path, cfg: InstallConfig, log: Logger) -> Path:
    machines = list_existing_machines(repo_dir)
    if machines:
        log.info("Existing machines in config: " + ", ".join(machines))
    cfg.cloned_repo_dir = str(repo_dir)

    if (repo_dir / "machines" / f"{cfg.serial}.nix").is_file():
        log.ok(f"Machine '{cfg.serial}' found in config")
        print("  1) Use existing machine config (reconcile hardware + migrate to BTRFS disko)")
        print("  2) Regenerate fresh machine config (overwrites customizations)")
        print("  3) Cancel")
        sel = prompt("Select [1-3]", default="1")
        if sel == "3":
            raise InstallerError("Cancelled by user")
        if sel == "2":
            cfg.mode = "add"
            log.warn("Existing machine config will be overwritten")
        else:
            cfg.mode = "use-existing"
            log.info("Will reuse existing machine config and reconcile hardware config losslessly")
    else:
        cfg.mode = "add"
        log.info(f"New machine '{cfg.serial}' will be added to this config")
    return repo_dir


def _clone_repo_url(url: str, cfg: InstallConfig, log: Logger, branch: str = "") -> Path | None:
    cfg.cloned_repo_url = url
    tmp = Path(tempfile.mkdtemp(prefix="hydrix-clone-"))
    dest = tmp / "hydrix-config"
    if not clone_with_auth(url, dest, log, branch=branch):
        shutil.rmtree(tmp, ignore_errors=True)
        raise InstallerError(f"Failed to clone {url}")
    if not (dest / "machines").is_dir():
        shutil.rmtree(tmp, ignore_errors=True)
        raise InstallerError("Cloned repository is not a valid hydrix-config (missing machines/)")
    return _finalize_existing_repo(dest, cfg, log)


def _load_local_repo(src: Path, cfg: InstallConfig, log: Logger) -> Path:
    if not (src / "machines").is_dir():
        raise InstallerError(f"Invalid hydrix-config at {src} (missing machines/)")
    tmp = Path(tempfile.mkdtemp(prefix="hydrix-local-cfg-"))
    dest = tmp / "hydrix-config"
    is_repo = subprocess.run(
        ["git", "-c", f"safe.directory={src}", "-C", str(src), "rev-parse", "--is-inside-work-tree"],
        capture_output=True, text=True, check=False,
    ).stdout.strip() == "true"
    if is_repo:
        # A git clone ships what is committed here (unpushed commits included) and never the
        # ignored files (build results, local investigation data, plaintext leftovers).
        res = subprocess.run(["git", "-c", f"safe.directory={src}", "-c", f"safe.directory={src}/.git", "clone", "--quiet", "--no-hardlinks", str(src), str(dest)], check=False)
        if res.returncode != 0:
            shutil.rmtree(tmp, ignore_errors=True)
            raise InstallerError(f"Could not clone {src}")
        origin = subprocess.run(
            ["git", "-c", f"safe.directory={src}", "-C", str(src), "remote", "get-url", "origin"], capture_output=True, text=True, check=False,
        ).stdout.strip()
        # The clone's origin is the local path: the target gets the real remote, or none.
        subprocess.run(["git", "-C", str(dest), "remote", "remove", "origin"], check=False)
        if origin:
            cfg.cloned_repo_url = origin
        dirty = subprocess.run(
            ["git", "-c", f"safe.directory={src}", "-C", str(src), "status", "--porcelain"], capture_output=True, text=True, check=False,
        ).stdout.splitlines()
        if dirty:
            log.warn(f"{len(dirty)} uncommitted change(s) in {src} are NOT shipped (commit them to include them):")
            for line in dirty[:15]:
                print(f"    {line}")
            if len(dirty) > 15:
                print(f"    ... and {len(dirty) - 15} more")
            if not prompt_confirm("Continue with the committed state?", default=True):
                shutil.rmtree(tmp, ignore_errors=True)
                raise InstallerError("Cancelled: commit the changes, then run the installer again")
        head = subprocess.run(
            ["git", "-C", str(dest), "log", "-1", "--format=%h %s"], capture_output=True, text=True, check=False,
        ).stdout.strip()
        log.ok(f"Shipping {src} at {head}")
    else:
        # Not a git repo (a plain copy on a USB stick): take it as it is.
        shutil.copytree(src, dest, symlinks=True)
        log.ok(f"Loaded local hydrix-config from {src}")
    return _finalize_existing_repo(dest, cfg, log)


def select_hydrix_source(cfg: InstallConfig, log: Logger) -> None:
    """Ask fresh-install users how flake.nix should reference Hydrix."""
    print("")
    log.info("=== Hydrix Framework Source ===")
    print(f"  1) stable ({HYDRIX_STABLE_URL}) [recommended]: tested releases")
    print(f"  2) main ({HYDRIX_MAIN_URL}): latest development")
    print("  3) Custom flake URL (branch, commit, or local path)")
    choice = prompt("Select [1-3]", default="1")
    if choice == "3":
        while True:
            url = prompt("Enter Hydrix flake URL", default=HYDRIX_STABLE_URL)
            err = check_flake_url(url)
            if err:
                log.warn(err)
                continue
            cfg.hydrix_url = url
            cfg.hydrix_source = "local" if url.startswith("path:") else "custom"
            if cfg.hydrix_source == "local":
                cfg.hydrix_local_target = url.removeprefix("path:")
            break
    else:
        cfg.hydrix_source = "github"
        cfg.hydrix_url = HYDRIX_MAIN_URL if choice == "2" else HYDRIX_STABLE_URL
    log.info(f"Hydrix source: {cfg.hydrix_url}")


def handle_local_hydrix_path(config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """Handle cloned flake.nix that declares `hydrix.url = "path:..."` (developer checkout).

    Supports BOTH typical remote setups (switch to GitHub URL) and developer setups
    (evaluate using the installer's HYDRIX_SRC and restore `path:` after cloning Hydrix on target).
    """
    flake = config_dir / "flake.nix"
    if not flake.is_file():
        return
    text = flake.read_text(encoding="utf-8")
    m = re.search(r'^([ \t]*)hydrix\.url\s*=\s*"([^"]+)"\s*;', text, re.MULTILINE)
    if not m:
        return
    indent, url = m.group(1), m.group(2)
    if not (url.startswith("path:") or url.startswith("git+file://")):
        return

    orig_path = url.removeprefix("path:").removeprefix("git+file://")
    print("")
    log.warn(f"flake.nix uses a local Hydrix input: {url}")
    print("  The new machine has no Hydrix checkout of its own, so it normally follows a remote.")
    print(f"  1) stable ({HYDRIX_STABLE_URL}) [recommended]: tested releases")
    print(f"  2) main ({HYDRIX_MAIN_URL}): latest development")
    print("  3) Another remote flake URL")
    print(f"  4) Keep the local path ({orig_path}): build with this installer's Hydrix and deploy a copy to the target")
    choice = prompt("Select [1-4]", default="1")

    if choice in ("1", "2"):
        new_url = HYDRIX_MAIN_URL if choice == "2" else HYDRIX_STABLE_URL
        new_text = text[:m.start()] + f'{indent}hydrix.url = "{new_url}";' + text[m.end():]
        flake.write_text(new_text, encoding="utf-8")
        cfg.hydrix_local_target = ""
        log.ok(f"Updated flake.nix hydrix.url -> {new_url} (on the new machine only)")
        return

    if choice == "4":
        local_src = str(hydrix_src_dir())
        new_text = text[:m.start()] + f'{indent}hydrix.url = "path:{local_src}";' + text[m.end():]
        flake.write_text(new_text, encoding="utf-8")
        cfg.hydrix_local_target = orig_path
        log.info(f"Temporarily pointed flake.nix at {local_src}; will deploy & restore path:{orig_path} on target")
    else:
        while True:
            new_url = prompt("Remote Hydrix flake URL", default=HYDRIX_STABLE_URL)
            err = check_flake_url(new_url)
            if err:
                log.warn(err)
                continue
            break
        new_text = text[:m.start()] + f'{indent}hydrix.url = "{new_url}";' + text[m.end():]
        flake.write_text(new_text, encoding="utf-8")
        cfg.hydrix_local_target = ""
        log.ok(f"Updated flake.nix hydrix.url -> {new_url}")


def provision_user_config_templates(config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """Write the config skeleton: flake.nix, layers/, the picked profiles, wallpapers."""
    src_root = hydrix_src_dir()
    tmpl_root = src_root / "templates" / "user-config"
    if not tmpl_root.is_dir():
        raise InstallerError(f"Hydrix templates directory missing: {tmpl_root}")

    # The skeleton: layers, the new-profile scaffold, the VPN example, and the profile VMs
    # picked during install. Everything else is Hydrix's default.
    for d in ("layers", "templates", "vpn"):
        src = tmpl_root / d
        if src.is_dir():
            shutil.copytree(src, config_dir / d, dirs_exist_ok=True, symlinks=True)
    for name in cfg.profiles:
        src = tmpl_root / "profiles" / name
        if src.is_dir():
            shutil.copytree(src, config_dir / "profiles" / name, dirs_exist_ok=True, symlinks=True)
    # Task slots build on the pentest profile
    if "pentest" in cfg.profiles:
        shutil.copytree(tmpl_root / "tasks", config_dir / "tasks", dirs_exist_ok=True, symlinks=True)

    (config_dir / "custom").mkdir(exist_ok=True)
    (config_dir / "secrets").mkdir(exist_ok=True)
    (config_dir / "machines").mkdir(exist_ok=True)

    for fname in (".gitignore", "README.md"):
        src_f = tmpl_root / fname
        if src_f.is_file():
            shutil.copy2(src_f, config_dir / fname)

    # Copy wallpapers before initial git commit so they are tracked cleanly
    wp_src = src_root / "theming" / "wallpapers"
    wp_dst = config_dir / "wallpapers"
    wp_dst.mkdir(exist_ok=True)
    if wp_src.is_dir():
        for ext in ("*.png", "*.jpg", "*.jpeg"):
            for img in wp_src.glob(ext):
                shutil.copy2(img, wp_dst / img.name)

    # Nix store copies preserve 0444/0555 read-only modes; make the working copy writable before substitutions & git
    make_tree_writable(config_dir)

    # Substitute flake.nix placeholders
    flake_tmpl = (tmpl_root / "flake.nix").read_text(encoding="utf-8")
    flake_rendered = (
        flake_tmpl
        .replace("@USERNAME@", cfg.username)
        .replace("@HYDRIX_URL@", cfg.hydrix_url)
    )
    (config_dir / "flake.nix").write_text(flake_rendered, encoding="utf-8")

    def fill(rel: str, edit) -> None:
        f = config_dir / rel
        if f.is_file():
            f.write_text(edit(f.read_text(encoding="utf-8")), encoding="utf-8")

    def base(text: str) -> str:
        for k, v in (
            ("@TIMEZONE@", cfg.timezone),
            ("@LOCALE@", cfg.locale),
            ("@CONSOLE_KEYMAP@", cfg.console_keymap),
            ("@XKB_LAYOUT@", cfg.xkb_layout),
            ("@XKB_VARIANT@", cfg.xkb_variant),
        ):
            text = text.replace(k, v)
        return text

    # The optional infra VMs chosen during install, and the dev VM's view of this config
    # (commented lines in layers/hosts.nix)
    def hosts(text: str) -> str:
        for name in cfg.infra_vms:
            text = re.sub(rf"^(\s*)# ({re.escape(name)}\.enable = lib\.mkDefault true;)", r"\1\2", text, count=1, flags=re.M)
        if "vault" in cfg.infra_vms:
            text = re.sub(r'^(\s*)# (hydrix\.passwords\.backend = lib\.mkDefault "vm";)', r"\1\2", text, count=1, flags=re.M)
        if "dev" in cfg.profiles:
            text = re.sub(r'^(\s*)# (dev\.repos = \{hydrix-config = "rw";\};)', r"\1\2", text, count=1, flags=re.M)
        return text

    fill("layers/base.nix", base)
    fill("layers/common.nix", lambda t: t.replace("@COLORSCHEME@", cfg.colorscheme))
    fill("layers/hosts.nix", hosts)

    log.ok(f"Provisioned the Hydrix config skeleton (profiles: {', '.join(cfg.profiles) or 'none'})")


def generate_grub_entries_nix(config_dir: Path, cfg: InstallConfig) -> Path:
    outfile = config_dir / "machines" / f"{cfg.serial}-grub-entries.nix"
    if not cfg.grub_extra_entries.strip():
        outfile.write_text("{ ... }: {}\n", encoding="utf-8")
    else:
        body = (
            "{ ... }:\n{\n"
            "  boot.loader.grub.extraEntries = ''\n"
            f"{cfg.grub_extra_entries.rstrip()}\n"
            "  '';\n"
            "}\n"
        )
        outfile.write_text(body, encoding="utf-8")
    return outfile


def generate_machine_nix(config_dir: Path, cfg: InstallConfig, log: Logger) -> Path:
    tmpl = hydrix_src_dir() / "templates" / "user-config" / "machines" / "installer.nix"
    if not tmpl.is_file():
        raise InstallerError(f"Machine template not found: {tmpl}")

    vm_sudo_hash = cfg.user_password_hash or (hash_password(cfg.user_password) if cfg.user_password else "followHost")
    gen_date = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")

    text = tmpl.read_text(encoding="utf-8")
    for k, v in (
        ("@SERIAL@", cfg.serial),
        ("@DATE@", gen_date),
        ("@VM_SUDO_HASH@", vm_sudo_hash),
        ("@ROUTER_TYPE@", cfg.router_type),
        ("@WAN_MODE@", cfg.wan_mode),
        ("@WAN_DEVICE@", cfg.wan_device),
        ("@STATE_VERSION@", cfg.state_version),
    ):
        text = text.replace(k, v)

    generate_grub_entries_nix(config_dir, cfg)
    if cfg.layout.startswith("full-disk-"):
        text = "\n".join(line for line in text.splitlines() if "grub-entries.nix" not in line) + "\n"

    out = config_dir / "machines" / f"{cfg.serial}.nix"
    out.write_text(text, encoding="utf-8")
    log.ok(f"Generated {out.name}")
    return out


def generate_hardware_config(
    target: Target,
    config_dir: Path,
    cfg: InstallConfig,
    log: Logger,
    preserved: PreservedHardware | None = None,
) -> Path:
    """Run nixos-generate-config on the target (when available) and merge with hydrix.hardware/disko."""
    hw_file = config_dir / "machines" / f"{cfg.serial}-hardware.nix"
    tmpl = hydrix_src_dir() / "templates" / "user-config" / "machines" / "installer-hardware.nix"

    raw_scan = ""
    if target.is_nixos():
        res = target.run("nixos-generate-config --show-hardware-config", check=False)
        if res.returncode == 0 and res.stdout.strip():
            raw_scan = res.stdout
    if not raw_scan:
        # Target is non-NixOS (pre-kexec remote deploy): synthesize a clean minimal hardware header
        # (for remote kexec, deploy.py can also re-scan after kexec if needed, or nixos-generate-config works cleanly)
        microcode = (
            "hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;"
            if cfg.platform == "intel"
            else "hardware.cpu.amd.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;"
            if cfg.platform == "amd"
            else ""
        )
        kvm_mod = '"kvm-intel"' if cfg.platform == "intel" else '"kvm-amd"' if cfg.platform == "amd" else ""
        raw_scan = (
            "{ config, lib, pkgs, modulesPath, ... }:\n{\n"
            '  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];\n\n'
            '  boot.initrd.availableKernelModules = [ "xhci_pci" "ahci" "nvme" "usbhid" "usb_storage" "sd_mod" "virtio_pci" "virtio_blk" ];\n'
            '  boot.initrd.kernelModules = [ ];\n'
            f'  boot.kernelModules = [ {kvm_mod} ];\n'
            '  boot.extraModulePackages = [ ];\n\n'
            '  networking.useDHCP = lib.mkDefault true;\n'
            '  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";\n'
            f"  {microcode}\n"
            "}\n"
        )

    merged = build_hardware_nix(raw_scan, tmpl, cfg, preserved=preserved, log=log)
    hw_file.write_text(merged, encoding="utf-8")
    log.ok(f"Wrote {hw_file.name}")
    return hw_file


def build_temp_config(
    target: Target,
    cfg: InstallConfig,
    log: Logger,
    preserved: PreservedHardware | None = None,
) -> Path:
    """Assemble the complete candidate hydrix-config in a temp directory BEFORE touching any disk."""
    temp_cfg = Path(tempfile.mkdtemp(prefix="hydrix-config-"))
    log.info(f"Building candidate configuration in {temp_cfg}...")

    if cfg.mode in ("use-existing", "add") and cfg.cloned_repo_dir:
        shutil.copytree(cfg.cloned_repo_dir, temp_cfg, dirs_exist_ok=True, symlinks=True)
        make_tree_writable(temp_cfg)
        handle_local_hydrix_path(temp_cfg, cfg, log)
        if cfg.mode == "add":
            generate_machine_nix(temp_cfg, cfg, log)
        elif cfg.layout.startswith("dual-boot-"):
            # Ensure setup-hydrix machines (e.g. <serial>.nix) import grub-entries.nix for dual-boot
            generate_grub_entries_nix(temp_cfg, cfg)
            machine_nix = temp_cfg / "machines" / f"{cfg.serial}.nix"
            if ensure_machine_import(machine_nix, f"./{cfg.serial}-grub-entries.nix"):
                log.info(f"Added ./{cfg.serial}-grub-entries.nix import to {machine_nix.name}")
        generate_hardware_config(target, temp_cfg, cfg, log, preserved=preserved)
    else:
        provision_user_config_templates(temp_cfg, cfg, log)
        generate_machine_nix(temp_cfg, cfg, log)
        generate_hardware_config(target, temp_cfg, cfg, log, preserved=None)

    # Ensure git tracks any newly created files so Nix flake evaluation sees them
    if (temp_cfg / ".git").is_dir():
        subprocess.run(["git", "-C", str(temp_cfg), "add", "-N", "machines/"], check=False, stderr=subprocess.DEVNULL)
    return temp_cfg


def validate_temp_config(temp_cfg: Path, cfg: InstallConfig, log: Logger) -> None:
    """Phase-1 validation BEFORE touching the disk: flake lock + fast lightweight host pre-eval."""
    env = nix_env()
    # Pass gh token to nix via access-tokens if available (for private Hydrix forks)
    tok = _gh_token()
    if tok:
        env["NIX_CONFIG"] = env.get("NIX_CONFIG", "") + f"\naccess-tokens = github.com={tok}"

    while True:
        log.info("Fetching & locking flake inputs...")
        res = subprocess.run(
            ["nix", "flake", "lock", str(temp_cfg), "--refresh", *throttle_nix_args(cfg.cpu_throttle)],
            env=env, capture_output=True, text=True, check=False,
        )
        if res.returncode == 0:
            log.ok("Flake inputs locked cleanly")
            break
        log.err("Failed to lock flake inputs:")
        for line in (res.stderr or res.stdout).splitlines()[:25]:
            print(f"  {line}")
        choice = prompt("  [r] Retry  [e] Edit flake.nix  [q] Quit", default="r").lower()
        if choice == "q":
            raise InstallerError("Aborted before modifying disk")
        if choice == "e":
            editor = os.environ.get("EDITOR", "vi")
            subprocess.run([editor, str(temp_cfg / "flake.nix")], check=False)

    # Fast lightweight Nix pre-eval (<1 GB RAM — does NOT force full package closure):
    # catches syntax errors, missing template imports (e.g. ./tasks), removed options, and hw_merge bugs!
    log.info("Running fast pre-evaluation check on host configuration...")
    expr = (
        f'c: {{ disko = c.hydrix.disko.enable; layout = c.hydrix.disko.layout; '
        f'user = c.hydrix.username; grub = c.boot.loader.grub.enable; state = c.system.stateVersion; }}'
    )
    updated_hydrix = False
    while True:
        eval_res = subprocess.run(
            [
                "nix", "eval", "--json",
                f"path:{temp_cfg}#nixosConfigurations.{cfg.serial}.config",
                "--apply", expr,
                *extra_substituter_args(),
            ],
            env=env, capture_output=True, text=True, check=False,
        )
        if eval_res.returncode == 0:
            break
        log.err("Host configuration failed pre-evaluation (disk has NOT been touched!):")
        for line in (eval_res.stderr or eval_res.stdout).splitlines()[:35]:
            print(f"  {line}")
        # An existing config can be newer than the Hydrix its committed flake.lock pins (an
        # option it sets does not exist yet there). Moving only the hydrix input to the newest
        # commit of its branch fixes that; the new machine gets the updated lock.
        if cfg.mode == "fresh" or updated_hydrix:
            raise InstallerError(f"Fix configuration errors in {temp_cfg} and retry")
        print("")
        print("  The committed flake.lock may pin a Hydrix older than this config needs.")
        if not prompt_confirm("Update the hydrix input to the newest commit of its branch and retry?", default=True):
            raise InstallerError(f"Fix configuration errors in {temp_cfg} and retry")
        upd = subprocess.run(
            ["nix", "flake", "update", "hydrix", "--flake", str(temp_cfg)],
            env=env, capture_output=True, text=True, check=False,
        )
        if upd.returncode != 0:
            log.err(f"Updating the hydrix input failed: {upd.stderr.strip()[-600:]}")
            raise InstallerError(f"Fix configuration errors in {temp_cfg} and retry")
        updated_hydrix = True
        log.ok("Updated the hydrix input; evaluating again")

    summary = json.loads(eval_res.stdout)
    if summary.get("user") != cfg.username:
        raise InstallerError(
            f"Pre-eval check failed: hydrix.username is {summary.get('user')!r}, expected {cfg.username!r}"
        )
    log.ok(
        f"Pre-eval OK: user={summary['user']}, disko={summary['disko']} ({summary['layout']}), "
        f"grub={summary['grub']}, stateVersion={summary['state']}"
    )
    if not summary.get("disko"):
        raise InstallerError("Pre-eval check failed: hydrix.disko.enable evaluated to false!")
