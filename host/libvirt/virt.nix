# Virtualization configuration (for hosts, not VMs)
{ config, pkgs, lib, ... }:
let
  consoleCfg = config.hydrix.libvirt.console;

  # hydrix.libvirt.console.chromeless: VM windows without decoration, menu bar or toolbar
  # until Left Alt is tapped (virt-manager-chromeless.patch, Python only, self-contained).
  virtManager =
    if consoleCfg.chromeless
    then
      pkgs.virt-manager.overrideAttrs (old: {
        patches = (old.patches or []) ++ [./virt-manager-chromeless.patch];
      })
    else pkgs.virt-manager;

  # The virtio-win ISO itself (the package unpacks it; its src is the ISO). Windows guests
  # install the virtio drivers and the SPICE guest tools (QXL driver, SPICE agent) from it.
  virtioWinIso = pkgs.virtio-win.src;
  # Attached through a link outside /nix/store: virt-install looks every disk path up in a
  # libvirt storage pool for its directory, and a pool over /nix/store has too many entries
  # (and would be left behind). relabel=no: libvirt must not chown the read-only store file;
  # it is world-readable already.
  virtioWinLink = "/var/lib/hydrix/libvirt/virtio-win.iso";
  virtioWinDisk = "path=${virtioWinLink},device=cdrom,bus=sata,readonly=on,source.seclabel.model=dac,source.seclabel.relabel=no";

  help = import ../../scripts/lib/help.nix {inherit pkgs;};

  # hydrix libvirt windows: a new Windows VM with the Hydrix display and USB defaults. The SPICE
  # guest tools come from the attached virtio-win CD after setup; then the guest resolution
  # follows the window.
  deployWindowsScript = pkgs.writeShellScriptBin "deploy-windows" ''
    set -euo pipefail
    usage() {
      ${help} <<EOF
    Usage: hydrix libvirt windows --name <name> --iso <windows.iso> [options]

    Options:
      --memory <MB>     RAM (default 8192)
      --vcpus <N>       vCPUs (default 4)
      --disk <GB>       disk size (default 80)
      --bridge <br>     network bridge (default: hydrix.libvirt.defaultBridge, else the
                        libvirt "default" network)
      --unattend <iso>  extra CD with autounattend.xml in its root; Windows Setup finds it
                        on its own and runs unattended
      --no-console      do not open the console window (it opens by default, in time for
                        the "Press any key to boot from CD" prompt)

    UEFI, TPM 2.0 and SATA disk (no driver needed during setup), e1000e NIC, QXL with a
    64 MB framebuffer, no SPICE USB redirection (use: hydrix usb attach), and the virtio-win CD.
    After Windows setup, run virtio-win-guest-tools.exe from that CD and reboot: the
    display then follows the window size.
    EOF
    }
    NAME="" ISO="" UNATTEND="" CONSOLE=1 MEM=8192 CPUS=4 DISK=80 BRIDGE=${lib.escapeShellArg (toString config.hydrix.libvirt.defaultBridge)}
    while [ $# -gt 0 ]; do
      case "$1" in
        --name) NAME=$2; shift 2 ;;
        --iso) ISO=$2; shift 2 ;;
        --unattend) UNATTEND=$2; shift 2 ;;
        --no-console) CONSOLE=0; shift ;;
        --memory) MEM=$2; shift 2 ;;
        --vcpus) CPUS=$2; shift 2 ;;
        --disk) DISK=$2; shift 2 ;;
        --bridge) BRIDGE=$2; shift 2 ;;
        -h | --help) usage; exit 0 ;;
        *) echo "hydrix libvirt windows: unknown argument $1" >&2; usage >&2; exit 1 ;;
      esac
    done
    [ -n "$NAME" ] && [ -n "$ISO" ] || { usage >&2; exit 1; }
    [ -f "$ISO" ] || { echo "hydrix libvirt windows: no such ISO: $ISO" >&2; exit 1; }
    extra=()
    if [ -n "$UNATTEND" ]; then
      [ -f "$UNATTEND" ] || { echo "hydrix libvirt windows: no such ISO: $UNATTEND" >&2; exit 1; }
      extra=(--disk "path=$(readlink -f "$UNATTEND"),device=cdrom,bus=sata,readonly=on")
    fi
    if [ -n "$BRIDGE" ]; then net="bridge=$BRIDGE,model=e1000e"; else net="network=default,model=e1000e"; fi
    virt-install --connect qemu:///system \
      --name "$NAME" --memory "$MEM" --vcpus "$CPUS" \
      --os-variant win11 --boot uefi \
      --tpm backend.type=emulator,backend.version=2.0,model=tpm-crb \
      --disk "size=$DISK,format=qcow2,bus=sata" \
      --cdrom "$(readlink -f "$ISO")" \
      --disk "${virtioWinDisk}" \
      "''${extra[@]}" \
      --network "$net" \
      --graphics spice,listen=none \
      --video model.type=qxl,model.vgamem=65536 \
      --channel spicevmc \
      --redirdev none \
      --noautoconsole
    echo
    # The VM boots as soon as it exists: open its console right away so the firmware's
    # "Press any key to boot from CD" prompt is still on screen.
    if [ "$CONSOLE" = 1 ] && [ -n "''${WAYLAND_DISPLAY:-''${DISPLAY:-}}" ]; then
      setsid virt-manager --connect qemu:///system --show-domain-console "$NAME" >/dev/null 2>&1 &
      echo "Created $NAME; its console is opening. Press a key there when it asks to boot from CD."
    else
      echo "Created $NAME. Open it: virt-manager --connect qemu:///system --show-domain-console $NAME"
    fi
    echo "After Windows setup: run virtio-win-guest-tools.exe from the virtio-win CD, then reboot."
  '';

  # hydrix libvirt tune <vm>: give an existing VM (e.g. one made in the virt-manager wizard) the same
  # defaults: 64 MB QXL framebuffer, no SPICE USB redirection, and the virtio-win CD for a
  # Windows guest that has none. Shows the changes and asks first; the VM must be shut off.
  libvirtTuneScript = pkgs.writeShellScriptBin "libvirt-tune" ''
    set -euo pipefail
    C=qemu:///system
    vm=''${1:-}
    case "$vm" in -h | --help | help) echo "usage: hydrix libvirt tune <vm> [-y]  (QXL 64 MB, no SPICE USB redirection; VM shut off)"; exit 0 ;; esac
    [ -n "$vm" ] || { echo "usage: hydrix libvirt tune <vm> [-y]" >&2; exit 1; }
    state=$(virsh --connect $C domstate "$vm" 2>/dev/null) || { echo "hydrix libvirt tune: no domain $vm" >&2; exit 1; }
    [ "$state" = "shut off" ] || { echo "hydrix libvirt tune: shut $vm down first (it is $state)" >&2; exit 1; }
    xml=$(virsh --connect $C dumpxml --inactive "$vm")
    todo=()
    if grep -q "<model type='qxl'" <<< "$xml" && ! grep -q "vgamem='65536'" <<< "$xml"; then
      todo+=("video: QXL framebuffer to 64 MB (vgamem 65536)")
    fi
    if grep -q "<redirdev " <<< "$xml"; then
      todo+=("redirdev: remove SPICE USB redirection (USB goes in through: hydrix usb attach)")
    fi
    windows=0
    grep -q 'microsoft.com/win' <<< "$xml" && windows=1
    if [ "$windows" = 1 ] && ! grep -q 'virtio-win' <<< "$xml"; then
      todo+=("cdrom: attach the virtio-win CD (guest tools: QXL driver, SPICE agent)")
    fi
    if [ ''${#todo[@]} -eq 0 ]; then echo "$vm already has the Hydrix defaults."; exit 0; fi
    echo "Changes for $vm:"
    printf '  - %s\n' "''${todo[@]}"
    if [ "''${2:-}" != -y ]; then
      read -rp "Apply? [y/N] " a
      case "$a" in y | Y | yes) ;; *) echo "Cancelled."; exit 1 ;; esac
    fi
    for t in "''${todo[@]}"; do
      case "$t" in
        video:*) virt-xml --connect $C "$vm" --edit --video model.vgamem=65536 >/dev/null ;;
        redirdev:*) virt-xml --connect $C "$vm" --remove-device --redirdev all >/dev/null ;;
        cdrom:*) virt-xml --connect $C "$vm" --add-device --disk "${virtioWinDisk}" >/dev/null ;;
      esac
    done
    echo "Done. In a Windows guest, run virtio-win-guest-tools.exe from the virtio-win CD once, then reboot."
  '';

  libvirtCmd = pkgs.writeShellScript "hydrix-libvirt" ''
    case "''${1:-}" in
      windows) shift; exec ${deployWindowsScript}/bin/deploy-windows "$@" ;;
      tune) shift; exec ${libvirtTuneScript}/bin/libvirt-tune "$@" ;;
      *) echo "usage: hydrix libvirt windows|tune ... (hydrix help)" >&2; exit 2 ;;
    esac
  '';

in

{
  options = {
    virtualisation = {
      mainUser = lib.mkOption {
        type = lib.types.str;
        default = config.hydrix.username;
        description = "Main user for virtualization permissions";
      };
      enableLookingGlass = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable Looking Glass for GPU passthrough";
      };
    };
  };

  config = lib.mkIf config.hydrix.libvirt.enable {
    # virtio-win ISO at a stable path outside the store (see virtioWinLink).
    systemd.tmpfiles.rules = [
      "d /var/lib/hydrix/libvirt 0755 root root -"
      "L+ ${virtioWinLink} - - - - ${virtioWinIso}"
    ];

    # Resolve mbedtls security warning
    nixpkgs.config.permittedInsecurePackages = [ "mbedtls-2.28.10" ];

    # SPICE agent
    services.spice-vdagentd.enable = lib.mkDefault true;

    # virtiofsd binary path - create /etc/libvirt/qemu.conf
    # (verbatimConfig alone doesn't work - libvirt reads from /etc/libvirt/qemu.conf)
    environment.etc."libvirt/qemu.conf".text = ''
      virtiofsd_binary = "/run/current-system/sw/bin/virtiofsd"
    '';

    # Core virtualization
    virtualisation = {
      libvirtd = {
        enable = true;
        qemu = {
          package = lib.mkDefault pkgs.qemu_kvm;
          swtpm.enable = lib.mkDefault true;
          runAsRoot = true;
        };
        onBoot = lib.mkDefault "start";
        onShutdown = lib.mkDefault "shutdown";
      };
    };

    # Networking for VMs
    networking = {
      firewall = {
        allowedTCPPorts = lib.optionals config.virtualisation.enableLookingGlass [
          9999  # Looking Glass SPICE
        ];
        checkReversePath = "loose";
        # No trustedInterfaces — virbr0 gets only the ports its dnsmasq needs.
        # Hydrix bridges are covered by the explicit DROP in host/networking.nix.
        extraInputRules = ''
          iifname "virbr0" udp dport { 53, 67 } accept
          iifname "virbr0" tcp dport 53 accept
          iifname "virbr0" drop
        '';
      };
    };

    # libvirt nftables backend — consistent with host firewall.
    # Without this, libvirt uses iptables-legacy which conflicts with nftables.
    environment.etc."libvirt/network.conf".text = ''
      firewall_backend = "nftables"
    '';

    # Kernel parameters for virtualization
    boot.kernel.sysctl = {
      "net.ipv4.conf.all.rp_filter" = 0;
      "net.ipv4.conf.default.rp_filter" = 0;
      "vm.max_map_count" = 2147483647;
      "kernel.unprivileged_userns_clone" = 1;
    };

    hydrix.cli.commands.libvirt = {
      run = "${libvirtCmd}";
      description = "Standalone libvirt VMs";
      usage = ''
        libvirt windows --name <name> --iso <windows.iso> [options]
                                  a new Windows VM with the Hydrix display and USB defaults
                                  (hydrix libvirt windows --help)
        libvirt tune <vm> [-y]    give an existing VM the same defaults (VM shut off)
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 libvirt' -a windows -d 'A new Windows VM'
        complete -c hydrix -n '__hydrix_at 1 libvirt' -a tune -d 'Hydrix defaults for an existing VM'
        complete -c hydrix -n '__hydrix_at 2 libvirt tune' -a '(virsh --connect qemu:///system list --all --name 2>/dev/null)'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l name -x -d 'VM name'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l iso -r -F -d 'Windows ISO'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l unattend -r -F -d 'autounattend.xml CD'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l memory -x -d 'RAM in MB'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l vcpus -x -d vCPUs
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l disk -x -d 'Disk in GB'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l bridge -x -d 'Network bridge'
        complete -c hydrix -n '__fish_seen_subcommand_from windows' -l no-console -d 'Do not open the console'
      '';
    };

    # Virtualization packages, and the old script names for one release
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "deploy-windows" ''
        echo "deploy-windows is now hydrix libvirt windows" >&2
        exec ${deployWindowsScript}/bin/deploy-windows "$@"
      '')
      (pkgs.writeShellScriptBin "libvirt-tune" ''
        echo "libvirt-tune is now hydrix libvirt tune" >&2
        exec ${libvirtTuneScript}/bin/libvirt-tune "$@"
      '')
    ] ++ (with pkgs; [
      qemu_kvm
      virtManager
      virt-viewer
      libvirt
      libosinfo
      spice-gtk
      spice-vdagent
      spice-protocol
      swtpm
      virtiofsd
      virtio-win
      win-spice
      bridge-utils
      iproute2
      bind.dnsutils
    ]) ++ lib.optional config.hydrix.libvirt.guestfs.enable pkgs.guestfs-tools
      ++ lib.optionals config.virtualisation.enableLookingGlass [
      pkgs.looking-glass-client
    ];

    # Add user to virtualization groups
    users.users.${config.virtualisation.mainUser}.extraGroups =
      [ "libvirtd" "kvm" "qemu" ];

    # Libvirt service setup
    systemd.services.libvirtd = {
      path = with pkgs; [ bridge-utils iproute2 ];
      preStart = ''
        mkdir -p /var/lib/libvirt/{qemu/networks/autostart,images,dnsmasq}
        chmod 755 /var/lib/libvirt/{qemu/networks{,/autostart},images,dnsmasq}
      '';
    };

    # libvirt's default network, isolated: guests on virbr0 get DHCP/DNS from
    # the host but no route anywhere, and libvirt never switches on host IP
    # forwarding (it does for any NAT or routed network). Standalone VMs get
    # internet from a router-served bridge instead (deploy-windows --bridge,
    # hydrix.libvirt.defaultBridge).
    # NixOS seeds /var/lib/libvirt with libvirt's stock NAT definition once,
    # so an existing one is redefined here.
    systemd.services.libvirt-default-network = let
      virsh = "${config.virtualisation.libvirtd.package}/bin/virsh -c qemu:///system";
      isolated = pkgs.writeText "libvirt-default-network.xml" ''
        <network>
          <name>default</name>
          <bridge name="virbr0" stp="on" delay="0"/>
          <ip address="192.168.122.1" netmask="255.255.255.0">
            <dhcp>
              <range start="192.168.122.10" end="192.168.122.200"/>
            </dhcp>
          </ip>
        </network>
      '';
    in {
      description = "Keep libvirt's default network isolated";
      after = [ "libvirtd.service" ];
      requires = [ "libvirtd.service" ];
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        if ${virsh} net-dumpxml default 2>/dev/null | grep -q "<forward"; then
          ${virsh} net-destroy default 2>/dev/null || true
          ${virsh} net-undefine default
          ${virsh} net-define ${isolated}
          ${virsh} net-autostart default
          ${virsh} net-start default
          echo "libvirt default network redefined as isolated"
        fi
      '';
    };

    # virt-manager grab/release key — set per-machine via hydrix.libvirt.grabKey
    home-manager.users.${config.hydrix.username}.dconf.settings = {
      "org/virt-manager/virt-manager/console" = {
        grab-keys = lib.mkDefault config.hydrix.libvirt.grabKey;
        # No SPICE USB auto-redirect: a device plugged in while a console is open must not go
        # to the guest by itself. USB reaches a VM only through `usb attach` (host/usb.nix).
        auto-redirect = lib.mkDefault false;
      };
    };
  };
}
