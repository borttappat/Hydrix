"""Uniform target transport: LocalTarget (live ISO) and SshTarget (remote over SSH)."""
from __future__ import annotations

import os
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path

from .models import InstallerError, Logger


class Target:
    """Common interface for running commands and reading state on the install target."""

    is_remote: bool = False

    def run(
        self,
        cmd: list[str] | str,
        *,
        check: bool = True,
        capture: bool = True,
        input_text: str | None = None,
        timeout: int | None = None,
        env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        raise NotImplementedError

    def run_tty(self, cmd: list[str] | str, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        raise NotImplementedError

    def read_text(self, path: str, default: str = "") -> str:
        res = self.run(["cat", path], check=False, capture=True)
        return res.stdout.strip() if res.returncode == 0 else default

    def exists(self, path: str) -> bool:
        return self.run(["test", "-e", path], check=False, capture=True).returncode == 0

    def is_efi(self) -> bool:
        return self.run(["test", "-d", "/sys/firmware/efi"], check=False, capture=True).returncode == 0

    def is_nixos(self) -> bool:
        return self.exists("/etc/NIXOS")

    def close(self) -> None:
        pass


class LocalTarget(Target):
    """Executes directly on the local live NixOS environment."""

    is_remote = False

    def run(
        self,
        cmd: list[str] | str,
        *,
        check: bool = True,
        capture: bool = True,
        input_text: str | None = None,
        timeout: int | None = None,
        env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        shell = isinstance(cmd, str)
        res = subprocess.run(
            cmd,
            shell=shell,
            input=input_text,
            text=True,
            capture_output=capture,
            timeout=timeout,
            env=env,
            check=False,
        )
        if check and res.returncode != 0:
            detail = (res.stderr or res.stdout or "").strip()
            raise InstallerError(f"Command failed ({res.returncode}): {cmd}\n{detail}")
        return res

    def run_tty(self, cmd: list[str] | str, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        shell = isinstance(cmd, str)
        res = subprocess.run(cmd, shell=shell, text=True, check=False)
        if check and res.returncode != 0:
            raise InstallerError(f"Interactive command failed ({res.returncode}): {cmd}")
        return res


class SshTarget(Target):
    """Executes on a remote target over SSH with ControlMaster connection multiplexing."""

    is_remote = True

    def __init__(
        self,
        spec: str,
        *,
        port: int = 22,
        identity: str | None = None,
        log: Logger | None = None,
    ) -> None:
        self.spec = spec
        self.port = port
        self.identity = identity
        self.log = log
        self.use_sudo = False
        self._ctrl_dir = Path(tempfile.mkdtemp(prefix="hydrix-ssh-"))
        os.chmod(self._ctrl_dir, 0o700)
        self._ctrl_sock = self._ctrl_dir / "ctrl.sock"

    def ssh_base_args(self, *, tty: bool = False) -> list[str]:
        args = [
            "ssh",
            "-p", str(self.port),
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "UserKnownHostsFile=/dev/null",
            "-o", f"ControlPath={self._ctrl_sock}",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=15m",
            "-o", "ConnectTimeout=15",
        ]
        if tty:
            args.append("-tt")
        if self.identity:
            args.extend(["-i", self.identity])
        return args

    def nixos_anywhere_ssh_options(self) -> list[str]:
        """SSH flags to pass through to nixos-anywhere (--ssh-option / --ssh-port)."""
        opts = [
            "--ssh-port", str(self.port),
            "--ssh-option", "StrictHostKeyChecking=accept-new",
            "--ssh-option", "UserKnownHostsFile=/dev/null",
        ]
        if self.identity:
            opts.extend(["--ssh-option", f"IdentityFile={self.identity}"])
        return opts

    def reset_control_master(self) -> None:
        """Close the multiplexed SSH socket (required after kexec changes target host key/session)."""
        if self._ctrl_sock.exists():
            subprocess.run(
                ["ssh", "-S", str(self._ctrl_sock), "-O", "exit", self.spec],
                check=False,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            try:
                self._ctrl_sock.unlink(missing_ok=True)
            except OSError:
                pass

    def switch_to_root(self) -> None:
        """Switch SSH user to root@<host> after nixos-anywhere kexecs into RAM NixOS."""
        self.reset_control_master()
        host = self.spec.split("@", 1)[1] if "@" in self.spec else self.spec
        self.spec = f"root@{host}"
        self.use_sudo = False

    def connect(self) -> None:
        """Establish initial SSH connection and verify root/sudo access."""
        res = self.run("id -u", check=False, capture=True)
        if res.returncode != 0:
            raise InstallerError(f"Cannot connect to {self.spec} over SSH:\n{res.stderr.strip()}")
        uid = res.stdout.strip()
        if uid == "0":
            self.use_sudo = False
        else:
            # Verify passwordless sudo if not root
            sudo_check = self.run("sudo -n id -u", check=False, capture=True)
            if sudo_check.returncode != 0 or sudo_check.stdout.strip() != "0":
                raise InstallerError(
                    f"Target {self.spec} logged in as uid {uid}, not root. "
                    "Connect as root@<host> or grant passwordless sudo on the target."
                )
            self.use_sudo = True

    def _remote_cmd_str(self, cmd: list[str] | str) -> str:
        raw = cmd if isinstance(cmd, str) else " ".join(shlex.quote(arg) for arg in cmd)
        if self.use_sudo:
            return f"sudo -n bash -c {shlex.quote(raw)}"
        return raw

    def run(
        self,
        cmd: list[str] | str,
        *,
        check: bool = True,
        capture: bool = True,
        input_text: str | None = None,
        timeout: int | None = None,
        env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        remote_str = self._remote_cmd_str(cmd)
        ssh_cmd = self.ssh_base_args() + [self.spec, remote_str]
        res = subprocess.run(
            ssh_cmd,
            input=input_text,
            text=True,
            capture_output=capture,
            timeout=timeout,
            env=env,
            check=False,
        )
        if check and res.returncode != 0:
            detail = (res.stderr or res.stdout or "").strip()
            raise InstallerError(f"Remote command failed ({res.returncode}): {remote_str}\n{detail}")
        return res

    def run_tty(self, cmd: list[str] | str, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        remote_str = self._remote_cmd_str(cmd)
        ssh_cmd = self.ssh_base_args(tty=True) + [self.spec, remote_str]
        res = subprocess.run(ssh_cmd, text=True, check=False)
        if check and res.returncode != 0:
            raise InstallerError(f"Remote interactive command failed ({res.returncode}): {remote_str}")
        return res

    def close(self) -> None:
        self.reset_control_master()
        shutil.rmtree(self._ctrl_dir, ignore_errors=True)
