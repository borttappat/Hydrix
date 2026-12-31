"""Sops master key, WiFi/GitHub deploy key encryption, and encrypted user password management."""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from .models import InstallConfig, InstallerError, Logger, prompt_confirm, secret_dir, shred_file


def _wire_secrets_in_machine_nix(
    machine_nix: Path,
    *,
    wifi: bool = False,
    github: bool = False,
    passwords: bool = False,
) -> None:
    """Safely edit ONLY the `secrets = { ... };` block (and router byName) in a newly generated machine.nix."""
    if not machine_nix.is_file():
        return
    text = machine_nix.read_text(encoding="utf-8")

    # Find `secrets = { ... };` block bounds
    m = re.search(r"([ \t]*secrets\s*=\s*\{)([\s\S]*?)(\n[ \t]*\};)", text)
    if m:
        block = m.group(2)
        if wifi or github or passwords:
            block = re.sub(r"\benable\s*=\s*false\s*;", "enable = true;", block, count=1)
        if wifi:
            block = re.sub(
                r"#\s*wifiSecretsFile\s*=\s*\.\./secrets/wifi\.yaml\s*;",
                "wifiSecretsFile = ../secrets/wifi.yaml;",
                block,
            )
        if github:
            block = re.sub(
                r"#\s*githubSecretsFile\s*=\s*\.\./secrets/github\.yaml\s*;",
                "githubSecretsFile = ../secrets/github.yaml;",
                block,
            )
        if passwords:
            if "userPasswordFile" in block:
                block = re.sub(
                    r"#\s*userPasswordFile\s*=\s*\.\./secrets/passwords\.yaml\s*;",
                    "userPasswordFile = ../secrets/passwords.yaml;",
                    block,
                )
            else:
                block = block.rstrip() + "\n      userPasswordFile  = ../secrets/passwords.yaml;"
        text = text[:m.start(2)] + block + text[m.end(2):]

    if wifi:
        text = text.replace(
            "router = { autostart = true; };",
            'router = { autostart = true; secrets = [ "wifi" ]; };',
        )

    machine_nix.write_text(text, encoding="utf-8")


def _encrypt_yaml(plain_text: str, recipients: str, out_file: Path, log: Logger) -> bool:
    # The plaintext goes to sops on stdin: never a temp file or an argument.
    env = os.environ.copy()
    env["SOPS_AGE_RECIPIENTS"] = recipients
    res = subprocess.run(
        ["sops", "--encrypt", "--filename-override", out_file.name,
         "--input-type", "yaml", "--output-type", "yaml", "/dev/stdin"],
        input=plain_text,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        log.warn(f"sops encryption failed for {out_file.name}: {res.stderr.strip()}")
        return False
    out_file.write_text(res.stdout, encoding="utf-8")
    return True


def save_user_password_secret(
    config_dir: Path,
    serial: str,
    pw_hash: str,
    recipients: str,
    unlocked_key_file: Path | None,
    log: Logger,
) -> bool:
    """Encrypt host user password hash into secrets/passwords.yaml (preserving existing keys)."""
    pw_file = config_dir / "secrets" / "passwords.yaml"
    entries: dict[str, str] = {}

    if pw_file.is_file() and unlocked_key_file and unlocked_key_file.is_file():
        env = os.environ.copy()
        env["SOPS_AGE_KEY_FILE"] = str(unlocked_key_file)
        dec = subprocess.run(["sops", "--decrypt", str(pw_file)], env=env, capture_output=True, text=True, check=False)
        if dec.returncode == 0:
            for line in dec.stdout.splitlines():
                line = line.strip()
                if not line or line.startswith("#") or ":" not in line:
                    continue
                k, v = line.split(":", 1)
                v = v.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
                    v = v[1:-1]
                entries[k.strip()] = v

    entries[serial] = pw_hash
    entries["default"] = pw_hash
    plain_lines = []
    for k in sorted(entries):
        escaped = entries[k].replace("'", "''")
        plain_lines.append(f"{k}: '{escaped}'")
    plain_yaml = "\n".join(plain_lines) + "\n"

    if _encrypt_yaml(plain_yaml, recipients, pw_file, log):
        log.ok(f"Encrypted host user password hash to secrets/passwords.yaml ({serial} + default)")
        return True
    return False


def load_user_password_secret(
    config_dir: Path,
    serial: str,
    unlocked_key_file: Path,
    log: Logger,
) -> str:
    """Decrypt saved password hash from secrets/passwords.yaml (serial -> default fallback)."""
    pw_file = config_dir / "secrets" / "passwords.yaml"
    if not pw_file.is_file() or not unlocked_key_file.is_file():
        return ""
    env = os.environ.copy()
    env["SOPS_AGE_KEY_FILE"] = str(unlocked_key_file)
    dec = subprocess.run(["sops", "--decrypt", str(pw_file)], env=env, capture_output=True, text=True, check=False)
    if dec.returncode != 0:
        log.warn(f"Could not decrypt secrets/passwords.yaml: {dec.stderr.strip()}")
        return ""

    entries: dict[str, str] = {}
    for line in dec.stdout.splitlines():
        line = line.strip()
        if not line or line.startswith("#") or ":" not in line:
            continue
        k, v = line.split(":", 1)
        v = v.strip()
        if len(v) >= 2 and v[0] == v[-1] and v[0] in ("'", '"'):
            v = v[1:-1].replace("''", "'")
        entries[k.strip()] = v

    chosen = entries.get(serial) or entries.get("default") or ""
    if chosen.startswith("$"):
        log.ok(f"Loaded saved host password hash from secrets/passwords.yaml")
        return chosen
    return ""


def verify_fresh_secrets(config_dir: Path, cfg: InstallConfig, log: Logger) -> None:
    """A fresh install must carry its secrets: fail before installing instead of booting without them."""
    if cfg.mode != "fresh":
        return
    secrets_dir = config_dir / "secrets"
    expected = [".sops.yaml", "master-age-key.age"]
    if cfg.wifi_ssid and cfg.wifi_password:
        expected.append("wifi.yaml")
    if cfg.user_password_hash:
        expected.append("passwords.yaml")
    missing = [f for f in expected if not (secrets_dir / f).is_file()]
    if missing:
        raise InstallerError(f"secrets/ in {config_dir} is missing: {', '.join(missing)}")
    machine_nix = config_dir / "machines" / f"{cfg.serial}.nix"
    if "wifi.yaml" in expected:
        text = machine_nix.read_text(encoding="utf-8")
        if "wifiSecretsFile = ../secrets/wifi.yaml;" not in text or 'secrets = [ "wifi" ]' not in text:
            raise InstallerError(f"{machine_nix.name} does not deliver secrets/wifi.yaml to the router")
    log.ok(f"Secrets in place: {', '.join(expected)}")


def init_sops(config_dir: Path, sops_key_staging_dir: Path, cfg: InstallConfig, log: Logger) -> Path | None:
    """Initialize or unlock sops master age key into `sops_key_staging_dir`.

    - `sops_key_staging_dir`: receives `master-age-key.txt` and `age-key.txt` (0600),
      which is either `/mnt/var/lib/sops-nix` (local) or `<extra-files>/var/lib/sops-nix` (remote).
    - Returns Path to the unlocked master-age-key.txt if unlocked, else None.
    """
    log.info("Initializing sops secrets...")
    secrets_dir = config_dir / "secrets"
    secrets_dir.mkdir(parents=True, exist_ok=True)
    sops_yaml = secrets_dir / ".sops.yaml"
    master_enc = secrets_dir / "master-age-key.age"
    machine_nix = config_dir / "machines" / f"{cfg.serial}.nix"
    unlocked_key: Path | None = None

    if sops_yaml.is_file():
        # Existing repo: NEVER mutate machine_nix in use-existing mode; wire only in add mode.
        if cfg.mode == "add":
            has_wifi = (secrets_dir / "wifi.yaml").is_file()
            has_gh = (secrets_dir / "github.yaml").is_file()
            has_pw = (secrets_dir / "passwords.yaml").is_file()
            if has_wifi or has_gh or has_pw:
                _wire_secrets_in_machine_nix(machine_nix, wifi=has_wifi, github=has_gh, passwords=has_pw)
                log.ok(f"Wired existing repo secrets into {machine_nix.name}")

        if master_enc.is_file():
            print("")
            log.info("Found secrets/master-age-key.age in repo.")
            print("  Unlocking it now activates WiFi/Git/Mullvad/Vault secrets and restores")
            print("  your saved password hash (if present) on the very first boot.")
            if prompt_confirm("Unlock master key now?", default=True):
                fd, tmp_unlock = tempfile.mkstemp(prefix="hydrix-master-unlock-", dir=secret_dir())
                os.close(fd)
                os.chmod(tmp_unlock, 0o600)
                ok = False
                try:
                    for attempt in range(1, 4):
                        print("  (Enter the master key passphrase)")
                        res = subprocess.run(["age", "-d", "-o", tmp_unlock, str(master_enc)], check=False)
                        if res.returncode == 0:
                            ok = True
                            break
                        if attempt < 3:
                            log.warn(f"Incorrect passphrase, try again ({attempt}/3)")
                    if ok:
                        sops_key_staging_dir.mkdir(parents=True, exist_ok=True)
                        os.chmod(sops_key_staging_dir, 0o700)
                        for name in ("master-age-key.txt", "age-key.txt"):
                            dest = sops_key_staging_dir / name
                            shutil.copy2(tmp_unlock, dest)
                            os.chmod(dest, 0o600)
                        unlocked_key = sops_key_staging_dir / "master-age-key.txt"
                        log.ok("Master key unlocked and staged for first boot")
                    else:
                        log.warn("Master key decryption failed after 3 attempts; run `hydrix secrets unlock` after boot.")
                finally:
                    shred_file(tmp_unlock)
        else:
            log.warn("Repo has no secrets/master-age-key.age; secrets will stay locked until unlocked post-boot.")
    else:
        # Fresh repo: generate master age key + .sops.yaml
        print("")
        log.info("Generating sops master age key (one key for every secret on every machine)...")
        fd, master_tmp = tempfile.mkstemp(prefix="hydrix-master-gen-", dir=secret_dir())
        os.close(fd)
        Path(master_tmp).unlink(missing_ok=True)
        try:
            gen = subprocess.run(["age-keygen", "-o", master_tmp], capture_output=True, text=True, check=False)
            if gen.returncode != 0:
                raise InstallerError(f"age-keygen failed, no master key: {gen.stderr.strip()}")
            pub = subprocess.run(["age-keygen", "-y", master_tmp], capture_output=True, text=True, check=True).stdout.strip()

            print("")
            print("  Set a passphrase to protect secrets/master-age-key.age.")
            print("  You will use this passphrase on new machines, reinstalls, or hydrix secrets unlock.")
            print("")
            # Without the master key nothing else can be saved (WiFi, password hash, deploy
            # key), so the install never goes on without it.
            for attempt in range(1, 4):
                enc = subprocess.run(["age", "--passphrase", "-o", str(master_enc), master_tmp], check=False)
                if enc.returncode == 0 and master_enc.is_file():
                    break
                master_enc.unlink(missing_ok=True)
                if attempt < 3:
                    log.warn(f"Setting the master key passphrase failed (exit {enc.returncode}); try again ({attempt}/3)")
            else:
                raise InstallerError(
                    "No master key passphrase was set, so no secrets (WiFi, password hash) could be saved"
                )

            sops_key_staging_dir.mkdir(parents=True, exist_ok=True)
            os.chmod(sops_key_staging_dir, 0o700)
            for name in ("master-age-key.txt", "age-key.txt"):
                dest = sops_key_staging_dir / name
                shutil.copy2(master_tmp, dest)
                os.chmod(dest, 0o600)
            unlocked_key = sops_key_staging_dir / "master-age-key.txt"

            sops_yaml.write_text(
                f"creation_rules:\n  - path_regex: .*\\.(yaml|json|key)$\n    age:\n      - {pub}\n",
                encoding="utf-8",
            )
            cfg.sops_master_pubkey = pub
            log.ok(f"Master key created (pubkey: {pub})")
        finally:
            shred_file(master_tmp)

        wired_wifi = False
        wired_gh = False
        wired_pw = False

        # Encrypt WiFi credentials if provided
        if cfg.wifi_ssid and cfg.wifi_password:
            networks_json = json.dumps([{"ssid": cfg.wifi_ssid, "psk": cfg.wifi_password, "priority": 50}])
            escaped_json = networks_json.replace("\\", "\\\\").replace('"', '\\"')
            if not _encrypt_yaml(f'networks: "{escaped_json}"\n', cfg.sops_master_pubkey, secrets_dir / "wifi.yaml", log):
                raise InstallerError("Could not encrypt the WiFi network to secrets/wifi.yaml")
            log.ok("WiFi credentials encrypted to secrets/wifi.yaml")
            wired_wifi = True

        # Encrypt host password hash into secrets/passwords.yaml
        if cfg.user_password_hash:
            if not save_user_password_secret(config_dir, cfg.serial, cfg.user_password_hash, cfg.sops_master_pubkey, unlocked_key, log):
                raise InstallerError("Could not encrypt the login password hash to secrets/passwords.yaml")
            wired_pw = True

        # Offer dedicated SSH deploy key for microvm-git (a fresh install only if the git VM was chosen)
        wants_git_vm = cfg.mode != "fresh" or "git" in cfg.infra_vms
        if wants_git_vm:
            print("")
            log.info("A dedicated SSH deploy key lets microvm-git push/pull while the host is isolated.")
        if wants_git_vm and prompt_confirm("Generate an SSH deploy key for git now?", default=True):
            fd_k, key_tmp = tempfile.mkstemp(prefix="hydrix-deploy-key-", dir=secret_dir())
            os.close(fd_k)
            Path(key_tmp).unlink(missing_ok=True)
            try:
                kg = subprocess.run(
                    ["ssh-keygen", "-t", "ed25519", "-f", key_tmp, "-N", "", "-C", f"hydrix-git-{cfg.serial}", "-q"],
                    check=False,
                )
                if kg.returncode == 0:
                    priv = Path(key_tmp).read_text(encoding="utf-8")
                    pub_key = Path(f"{key_tmp}.pub").read_text(encoding="utf-8").strip()
                    indented = "\n".join(f"    {line}" for line in priv.splitlines())
                    plain_gh = f'id_ed25519: |\n{indented}\nid_ed25519_pub: "{pub_key}"\n'
                    if _encrypt_yaml(plain_gh, cfg.sops_master_pubkey, secrets_dir / "github.yaml", log):
                        cfg.git_deploy_pubkey = pub_key
                        wired_gh = True
                        log.ok("SSH deploy key encrypted to secrets/github.yaml")
            finally:
                shred_file(key_tmp)
                shred_file(f"{key_tmp}.pub")

        if wired_wifi or wired_gh or wired_pw:
            _wire_secrets_in_machine_nix(machine_nix, wifi=wired_wifi, github=wired_gh, passwords=wired_pw)

    return unlocked_key
