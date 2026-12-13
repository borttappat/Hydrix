"""Uniform target transport: LocalTarget (live ISO) and SshTarget (remote over SSH)."""
from __future__ import annotations

import getpass
import os
import secrets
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
        post_kexec_port: int | None = None,
        identity: str | None = None,
        log: Logger | None = None,
    ) -> None:
        self.spec = spec
        self.port = port
        self.post_kexec_port = post_kexec_port
        self.identity = identity
        self.identities_only = False
        self.log = log
        self.use_sudo = False
        self._sudo_password: str | None = None
        self._ephemeral_key_dir: Path | None = None
        self._ephemeral_pub_key: str | None = None
        self._ephemeral_sshd_port: int | None = None
        self._ephemeral_fw_opened: bool = False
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
        if self.identities_only:
            args.extend(["-o", "IdentitiesOnly=yes"])
        return args

    def nixos_anywhere_ssh_options(self) -> list[str]:
        """SSH flags to pass through to nixos-anywhere (--ssh-option / --ssh-port)."""
        opts = [
            "--ssh-port", str(self.port),
            "--ssh-option", "StrictHostKeyChecking=accept-new",
            "--ssh-option", "UserKnownHostsFile=/dev/null",
        ]
        if self.post_kexec_port is not None:
            opts.extend(["--post-kexec-ssh-port", str(self.post_kexec_port)])
        if self.identity:
            opts.extend(["--ssh-option", f"IdentityFile={self.identity}"])
        if self.identities_only:
            opts.extend(["--ssh-option", "IdentitiesOnly=yes"])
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
        if self.post_kexec_port is not None:
            self.port = self.post_kexec_port
        self.use_sudo = False
        self._sudo_password = None

    @staticmethod
    def _frame_bash_script(script: str) -> tuple[str, str, str]:
        """Wrap a bash script with unique start/end markers so noisy login shells (e.g. fish/OSC) cannot pollute stdout."""
        nonce = secrets.token_hex(8)
        start_m = f"__HYDRIX_START_{nonce}__"
        end_m = f"__HYDRIX_END_{nonce}__"
        framed = (
            f"__hydrix_end() {{ printf '%s' '{end_m}'; }}\n"
            f"trap __hydrix_end EXIT\n"
            f"printf '%s\\n' '{start_m}'\n"
            f"{script}\n"
        )
        return framed, f"{start_m}\n", end_m

    @staticmethod
    def _unframe_stdout(stdout: str, start_m: str, end_m: str) -> str:
        s_idx = stdout.find(start_m)
        if s_idx == -1:
            return stdout
        body = stdout[s_idx + len(start_m):]
        e_idx = body.rfind(end_m)
        if e_idx != -1:
            body = body[:e_idx]
        return body

    def _run_framed_raw(
        self,
        remote_shell_cmd: str,
        script: str,
        *,
        sudo_password: str | None = None,
        capture: bool = True,
        timeout: int | None = None,
        env: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        if capture:
            framed, start_m, end_m = self._frame_bash_script(script)
        else:
            framed, start_m, end_m = f"{script}\n", "", ""
        effective_input = f"{sudo_password}\n{framed}" if sudo_password is not None else framed
        ssh_cmd = self.ssh_base_args() + [self.spec, remote_shell_cmd]
        res = subprocess.run(
            ssh_cmd,
            input=effective_input,
            text=True,
            capture_output=capture,
            timeout=timeout,
            env=env,
            check=False,
        )
        if capture and start_m and res.stdout:
            res = subprocess.CompletedProcess(
                res.args,
                res.returncode,
                self._unframe_stdout(res.stdout, start_m, end_m),
                res.stderr,
            )
        return res

    def connect(self, *, require_root: bool = True) -> None:
        """Establish initial SSH connection and verify root or sudo access when required."""
        res = self._run_framed_raw("bash -s", "id -u")
        if res.returncode != 0:
            raise InstallerError(f"Cannot connect to {self.spec} over SSH:\n{res.stderr.strip()}")
        uid = res.stdout.strip()
        if uid == "0":
            self.use_sudo = False
            self._sudo_password = None
            return

        # Try passwordless sudo first
        sudo_check = self._run_framed_raw("sudo -n bash -s", "id -u")
        if sudo_check.returncode == 0 and sudo_check.stdout.strip() == "0":
            self.use_sudo = True
            self._sudo_password = None
            return

        if not require_root:
            self.use_sudo = False
            self._sudo_password = None
            if self.log:
                self.log.info(
                    f"Connected as uid {uid} without passwordless sudo (running read-only probe unprivileged)"
                )
            return

        # Password-protected sudo: verify sudo exists, then prompt once and cache in memory
        has_sudo = self._run_framed_raw("bash -s", "command -v sudo")
        if has_sudo.returncode != 0:
            raise InstallerError(
                f"Target {self.spec} logged in as uid {uid} and `sudo` is not installed. "
                "Connect as root@<host> or install sudo on the target."
            )

        if self.log:
            self.log.info(f"Target {self.spec} requires a sudo password (will prompt once)...")
        for attempt in range(3):
            pw = getpass.getpass(f"[sudo] password for {self.spec}: ")
            chk = self._run_framed_raw('sudo -k -S -p "" bash -s', "id -u", sudo_password=pw)
            if chk.returncode == 0 and chk.stdout.strip() == "0":
                self.use_sudo = True
                self._sudo_password = pw
                if self.log:
                    self.log.ok(f"Authenticated sudo on {self.spec}")
                return
            err_msg = (chk.stderr or "").lower()
            if "not in the sudoers" in err_msg or "not allowed" in err_msg:
                raise InstallerError(
                    f"User {self.spec} does not have sudo privileges on the target:\n{chk.stderr.strip()}"
                )
            if attempt < 2:
                print("Sorry, try again.")

        raise InstallerError(f"Sudo authentication failed for {self.spec} after 3 attempts.")

    @staticmethod
    def _probe_root_key_login(host: str, port: int, key_path: Path) -> bool:
        res = subprocess.run(
            [
                "ssh", "-p", str(port),
                "-i", str(key_path),
                "-o", "IdentitiesOnly=yes",
                "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "UserKnownHostsFile=/dev/null",
                "-o", "ConnectTimeout=10",
                f"root@{host}", "bash -s",
            ],
            input='printf "__HYDRIX_UID__%s__\\n" "$(id -u)"\n',
            capture_output=True,
            text=True,
            check=False,
        )
        return res.returncode == 0 and "__HYDRIX_UID__0__" in res.stdout

    def bootstrap_ephemeral_root_ssh(self, log: Logger) -> None:
        """Ensure passwordless key-based root@<host> SSH for nixos-anywhere.

        nixos-anywhere requires either root SSH or NOPASSWD sudo. When the user connects
        as a non-root sudo user (or password-only root), we use our authenticated sudo
        session to install an ephemeral ed25519 key into /root/.ssh/authorized_keys (and
        start a temporary root sshd only if PermitRootLogin is disabled on port 22).
        Everything is cleaned up if deployment aborts before kexec.
        """
        host = self.spec.split("@", 1)[1] if "@" in self.spec else self.spec

        # If already root@ with working non-interactive key auth, nothing to bootstrap
        if self.spec.startswith("root@"):
            probe_args = [
                "ssh", "-p", str(self.port),
                "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "UserKnownHostsFile=/dev/null",
                "-o", "ConnectTimeout=10",
                *(["-i", self.identity] if self.identity else []),
                self.spec, "bash -s",
            ]
            chk = subprocess.run(
                probe_args,
                input='printf "__HYDRIX_UID__%s__\\n" "$(id -u)"\n',
                capture_output=True,
                text=True,
                check=False,
            )
            if chk.returncode == 0 and "__HYDRIX_UID__0__" in chk.stdout:
                return

        log.info("Bootstrapping ephemeral root SSH key for nixos-anywhere...")
        self._ephemeral_key_dir = Path(tempfile.mkdtemp(prefix="hydrix-ephemeral-key-"))
        os.chmod(self._ephemeral_key_dir, 0o700)
        key_path = self._ephemeral_key_dir / "id_ed25519"
        subprocess.run(
            ["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "hydrix-install-ephemeral", "-f", str(key_path)],
            check=True,
        )
        os.chmod(key_path, 0o600)
        pub_key = (self._ephemeral_key_dir / "id_ed25519.pub").read_text(encoding="utf-8").strip()

        # Install ephemeral public key into /root/.ssh/authorized_keys via authenticated sudo/root
        self.run(
            "install -d -m 700 /root/.ssh && "
            "touch /root/.ssh/authorized_keys && "
            "chmod 600 /root/.ssh/authorized_keys && "
            f"(grep -qxF {shlex.quote(pub_key)} /root/.ssh/authorized_keys "
            f"|| printf '%s\\n' {shlex.quote(pub_key)} >> /root/.ssh/authorized_keys)"
        )
        self._ephemeral_pub_key = pub_key

        # Case 1: Standard SSH port already accepts root key auth (NixOS default: prohibit-password)
        if self._probe_root_key_login(host, self.port, key_path):
            log.ok(f"Ephemeral root SSH key verified on port {self.port} (no manual target setup needed)")
            self.reset_control_master()
            self.spec = f"root@{host}"
            self.identity = str(key_path)
            self.identities_only = True
            self.use_sudo = False
            self._sudo_password = None
            return

        # Case 2: PermitRootLogin=no on main sshd -> launch temporary root sshd on high port
        temp_port = 22222
        log.info(f"Port {self.port} disallows root key login, starting temporary root sshd on port {temp_port}...")
        start_sshd_sh = (
            'SSHD=$(command -v sshd 2>/dev/null || true)\n'
            'if [ -z "$SSHD" ]; then\n'
            '  for p in /proc/[0-9]*/comm; do\n'
            '    if [ "$(cat "$p" 2>/dev/null)" = "sshd" ]; then\n'
            '      exe=$(readlink -f "${p%/comm}/exe" 2>/dev/null || true)\n'
            '      if [ -x "$exe" ]; then SSHD="$exe"; break; fi\n'
            '    fi\n'
            '  done\n'
            'fi\n'
            'if [ -z "$SSHD" ]; then\n'
            '  SSHD=$(ls /run/current-system/sw/bin/sshd /usr/sbin/sshd /sbin/sshd 2>/dev/null | head -1 || true)\n'
            'fi\n'
            '[ -n "$SSHD" ] || { echo "sshd binary not found on target" >&2; exit 1; }\n'
            'HOSTKEY=""\n'
            'for k in /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_rsa_key; do\n'
            '  [ -r "$k" ] && HOSTKEY="$k" && break\n'
            'done\n'
            'if [ -z "$HOSTKEY" ]; then\n'
            '  rm -f /tmp/hydrix-ephemeral-hostkey /tmp/hydrix-ephemeral-hostkey.pub\n'
            '  ssh-keygen -q -t ed25519 -N "" -f /tmp/hydrix-ephemeral-hostkey\n'
            '  HOSTKEY=/tmp/hydrix-ephemeral-hostkey\n'
            'fi\n'
            'mkdir -p /run/sshd 2>/dev/null || true\n'
            f'"$SSHD" -f /dev/null -p {temp_port} -h "$HOSTKEY" '
            '-o PermitRootLogin=prohibit-password '
            '-o PasswordAuthentication=no '
            '-o KbdInteractiveAuthentication=no '
            '-o PubkeyAuthentication=yes '
            '-o AuthorizedKeysFile=/root/.ssh/authorized_keys '
            '-o PidFile=/tmp/hydrix-ephemeral-sshd.pid '
            '-o UsePAM=no '
            '-o "Subsystem=sftp internal-sftp"\n'
        )
        self.run("bash -s", input_text=start_sshd_sh)
        self._ephemeral_sshd_port = temp_port

        if not self._probe_root_key_login(host, temp_port, key_path):
            # Target firewall likely blocks temp_port: temporarily allow it
            log.info(f"Opening temporary firewall rule for TCP port {temp_port} on target...")
            fw_open_sh = (
                f'if command -v iptables >/dev/null 2>&1; then iptables -I INPUT 1 -p tcp --dport {temp_port} -j ACCEPT 2>/dev/null || true; fi\n'
                f'if command -v nft >/dev/null 2>&1; then nft insert rule inet nixos-fw input-allow tcp dport {temp_port} accept 2>/dev/null || true; fi\n'
                f'if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qi active; then ufw allow {temp_port}/tcp >/dev/null 2>&1 || true; fi\n'
                f'if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then firewall-cmd --add-port={temp_port}/tcp >/dev/null 2>&1 || true; fi\n'
            )
            self.run("bash -s", input_text=fw_open_sh, check=False)
            self._ephemeral_fw_opened = True

        if not self._probe_root_key_login(host, temp_port, key_path):
            self.cleanup_ephemeral_root_ssh(kexec_completed=False)
            raise InstallerError(
                f"Could not connect to temporary root sshd on {host}:{temp_port}. "
                "Check that no external network firewall blocks port 22222, or enable PermitRootLogin=prohibit-password on port 22."
            )

        log.ok(f"Temporary root sshd ready on port {temp_port} (post-kexec handoff -> port {self.post_kexec_port or 22})")
        self.reset_control_master()
        self.spec = f"root@{host}"
        self.port = temp_port
        if self.post_kexec_port is None:
            self.post_kexec_port = 22
        self.identity = str(key_path)
        self.identities_only = True
        self.use_sudo = False
        self._sudo_password = None

    def cleanup_ephemeral_root_ssh(self, *, kexec_completed: bool) -> None:
        """Remove ephemeral root SSH key/sshd/firewall rule if kexec never replaced the OS, and delete local keypair."""
        if not kexec_completed and (self._ephemeral_pub_key or self._ephemeral_sshd_port):
            cleanup_parts: list[str] = [
                "rm -f /tmp/hydrix-kexec-wifi.conf /tmp/hydrix-kexec-target-ip"
            ]
            if self._ephemeral_pub_key:
                qkey = shlex.quote(self._ephemeral_pub_key)
                cleanup_parts.append(
                    f"if [ -f /root/.ssh/authorized_keys ]; then "
                    f"grep -vxF {qkey} /root/.ssh/authorized_keys > /tmp/hydrix-ak.tmp 2>/dev/null || true; "
                    f"mv /tmp/hydrix-ak.tmp /root/.ssh/authorized_keys && chmod 600 /root/.ssh/authorized_keys; fi"
                )
            if self._ephemeral_sshd_port:
                cleanup_parts.append(
                    "if [ -f /tmp/hydrix-ephemeral-sshd.pid ]; then "
                    "kill $(cat /tmp/hydrix-ephemeral-sshd.pid) 2>/dev/null || true; "
                    "rm -f /tmp/hydrix-ephemeral-sshd.pid /tmp/hydrix-ephemeral-hostkey /tmp/hydrix-ephemeral-hostkey.pub; fi"
                )
            if self._ephemeral_fw_opened and self._ephemeral_sshd_port:
                p = self._ephemeral_sshd_port
                cleanup_parts.append(
                    f"iptables -D INPUT -p tcp --dport {p} -j ACCEPT 2>/dev/null || true; "
                    f"ufw delete allow {p}/tcp >/dev/null 2>&1 || true; "
                    f"firewall-cmd --remove-port={p}/tcp >/dev/null 2>&1 || true"
                )
            try:
                self.run(" ; ".join(cleanup_parts), check=False, timeout=15)
            except Exception:
                pass
        self._ephemeral_pub_key = None
        self._ephemeral_sshd_port = None
        self._ephemeral_fw_opened = False
        if self._ephemeral_key_dir and self._ephemeral_key_dir.exists():
            shutil.rmtree(self._ephemeral_key_dir, ignore_errors=True)
        self._ephemeral_key_dir = None

    def _remote_cmd_str(self, cmd: list[str] | str, *, tty: bool = False) -> str:
        raw = cmd if isinstance(cmd, str) else " ".join(shlex.quote(arg) for arg in cmd)
        if self.use_sudo:
            if tty:
                return f"sudo bash -c {shlex.quote(raw)}"
            if self._sudo_password is not None:
                return f'sudo -k -S -p "" bash -c {shlex.quote(raw)}'
            return f"sudo -n bash -c {shlex.quote(raw)}"
        return raw

    def _bash_stdin_cmd(self) -> str:
        """Shell-agnostic invocation (works identically whether remote login shell is bash, zsh, fish, or sh)."""
        if self.use_sudo:
            if self._sudo_password is not None:
                return 'sudo -k -S -p "" bash -s'
            return "sudo -n bash -s"
        return "bash -s"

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
        raw = cmd if isinstance(cmd, str) else " ".join(shlex.quote(arg) for arg in cmd)
        sudo_pw = self._sudo_password if self.use_sudo else None
        if input_text is None:
            # Pipe command script into `bash -s` with start/end framing so noisy login shells (e.g. fish/OSC) cannot pollute stdout
            res = self._run_framed_raw(
                self._bash_stdin_cmd(),
                raw,
                sudo_password=sudo_pw,
                capture=capture,
                timeout=timeout,
                env=env,
            )
        elif raw == "bash -s":
            res = self._run_framed_raw(
                self._bash_stdin_cmd(),
                input_text,
                sudo_password=sudo_pw,
                capture=capture,
                timeout=timeout,
                env=env,
            )
        else:
            remote_str = self._remote_cmd_str(cmd, tty=False)
            effective_input = f"{sudo_pw}\n{input_text}" if sudo_pw is not None else input_text
            ssh_cmd = self.ssh_base_args() + [self.spec, remote_str]
            res = subprocess.run(
                ssh_cmd,
                input=effective_input,
                text=True,
                capture_output=capture,
                timeout=timeout,
                env=env,
                check=False,
            )

        if check and res.returncode != 0:
            detail = (res.stderr or res.stdout or "").strip()
            raise InstallerError(f"Remote command failed ({res.returncode}): {raw}\n{detail}")
        return res

    def run_tty(self, cmd: list[str] | str, *, check: bool = True) -> subprocess.CompletedProcess[str]:
        remote_str = self._remote_cmd_str(cmd, tty=True)
        ssh_cmd = self.ssh_base_args(tty=True) + [self.spec, remote_str]
        res = subprocess.run(ssh_cmd, text=True, check=False)
        if check and res.returncode != 0:
            raise InstallerError(f"Remote interactive command failed ({res.returncode}): {remote_str}")
        return res

    def close(self) -> None:
        self.reset_control_master()
        shutil.rmtree(self._ctrl_dir, ignore_errors=True)
        if self._ephemeral_key_dir and self._ephemeral_key_dir.exists():
            shutil.rmtree(self._ephemeral_key_dir, ignore_errors=True)
        self._ephemeral_key_dir = None
