# Transfer Agent - per-VM vsock service for `shard transfer` transfers
#
# Imported by every profile VM (microvm-profile-base.nix) and by infra VMs
# whose meta.nix sets `transferAgent = true`. Listens on vsock 14506 for host
# commands; the data itself moves over port 8888 on the VM's bridge, to or
# from the transfer VM (.2 on this subnet) only, as an age-encrypted stream
# (see dev/xfer.py, `hydrix.microvm.xfer`).
#
# Commands (paths and names base64, relative to hydrix.transfer.agent.root):
#   PING                               -> PONG
#   LIST                               -> relative file paths under root (one per line, max 4000)
#   SEND <age-recipient> <path>        listen on 8888, stream tar|zstd|age of
#                                      <path> to the transfer VM
#                                      -> LISTENING SIZE=<n>, then OK SHA256=<h> BYTES=<n>
#   RECV <id> <name> <dest>            second line: the age identity. Listen on
#     <identity>                       8888, decrypt and extract <name> into
#                                      staging -> LISTENING FREE=<n>, then OK SHA256=<h> ...
#   COMMIT <id> <sha256>               move the staged <name> to <dest>/<name>
#                                      if <sha256> matches what arrived -> OK
#   ABORT                              stop a running SEND/RECV, drop staging -> OK
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.transfer.agent;
  username = config.hydrix.username;
  userHome = "/home/${username}";
  vmType = config.hydrix.vmType;
  vmSubnet = config.hydrix.networking.vmSubnet;
  xfer = config.hydrix.microvm.xfer;
  state = "/run/hydrix-transfer-agent";

  # One command per vsock connection. Arguments go to the helper as
  # --opt=value, so nothing a field contains can become an option; the helper
  # validates every value.
  handlerScript = pkgs.writeShellScript "vm-transfer-handler" ''
    set -euo pipefail
    X() { ${xfer} --state ${state} "$@"; }
    read -r CMD A1 A2 A3 _ || exit 0
    CMD="''${CMD%$'\r'}"

    case "$CMD" in
      PING)
        echo "PONG"
        ;;
      LIST)
        cd ${lib.escapeShellArg cfg.root} 2>/dev/null || exit 0
        ${pkgs.findutils}/bin/find . -maxdepth 6 \
          \( -name .git -o -name .cache -o -name node_modules -o -name .mozilla -o -name .cargo -o -name .npm -o -path './.local/share/Trash' \) -prune \
          -o -type f -printf '%P\n' 2>/dev/null \
          | ${pkgs.coreutils}/bin/tr -d '\r' \
          | ${pkgs.coreutils}/bin/head -n 4000 \
          || true
        ;;
      SEND)
        X abort --root ${cfg.root} >/dev/null || true
        X send --root ${cfg.root} --recipient="$A1" --path-b64="$A2" \
          --listen 8888 --allow ${vmSubnet}.2
        ;;
      RECV)
        X abort --root ${cfg.root} >/dev/null || true
        # The identity follows on the next line of this connection (stdin).
        X recv --root ${cfg.root} --id="$A1" --name-b64="$A2" --dest-b64="$A3" \
          --listen 8888 --allow ${vmSubnet}.2
        ;;
      COMMIT)
        X commit --root ${cfg.root} --id="$A1" --sha256="$A2"
        ;;
      ABORT)
        X abort --root ${cfg.root}
        ;;
      *)
        echo "ERROR: unknown command: $CMD"
        ;;
    esac
  '';
in {
  options.hydrix.transfer.agent = {
    enable = lib.mkEnableOption "per-VM transfer agent (vsock 14506)";
    root = lib.mkOption {
      type = lib.types.str;
      default = userHome;
      description = "Directory that `shard transfer` paths for this VM are relative to.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      default = username;
      description = "User the agent runs as; it reads and writes files under root as this user.";
    };
    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Open port 8888 to the transfer VM (.2 on hydrix.networking.vmSubnet) in the
        iptables firewall. Turn off in VMs with their own nftables ruleset and
        allow that port there.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && vmType != "") {
    systemd.tmpfiles.rules =
      lib.optional (cfg.root == userHome) "d ${userHome}/shared 0750 ${username} users -";

    systemd.services.vm-transfer-agent = {
      description = "VM transfer agent (vsock 14506)";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target" "systemd-tmpfiles-setup.service"];
      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = "1s";
        User = cfg.user;
        RuntimeDirectory = "hydrix-transfer-agent";
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ReadWritePaths = [cfg.root];
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        CapabilityBoundingSet = "";
        RestrictAddressFamilies = ["AF_INET" "AF_VSOCK" "AF_UNIX"];
        ExecStart = "${pkgs.socat}/bin/socat -t30 VSOCK-LISTEN:14506,reuseaddr,fork EXEC:${handlerScript},nofork";
      };
    };

    networking.firewall.extraCommands = lib.mkIf (cfg.openFirewall && vmSubnet != "") ''
      iptables -A nixos-fw -p tcp --dport 8888 -s ${vmSubnet}.2 -j ACCEPT
    '';
  };
}
