# Hydrix Host Options
#
# Hardware, router, virtualisation, disko, power, builder, gitsync, microvmHost.
# Host machines import this.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
in {
  imports =
    map (o:
      lib.mkRemovedOptionModule ["hydrix" "router" "wifi" o]
      "WiFi credentials live in secrets/wifi.yaml (hydrix.secrets.wifiSecretsFile), not in the Nix store. Migrate an old modules/wifi.nix with setup-wifi-secrets, then delete the file and its imports.") ["networks" "ssid" "password"]
    ++ map (o:
      lib.mkRemovedOptionModule ["hydrix" "router" "vpn" "mullvad" o]
      "Mullvad WireGuard confs hold private keys and no longer go through the Nix store. Run setup-mullvad-secrets (Hydrix scripts/setup-mullvad-secrets.sh, which also runs before the rebuild) to create secrets/mullvad.yaml, then list the network names in hydrix.router.vpn.mullvad.networks, use processScript (a shell filter) instead of processConfig, and add \"mullvad\" to the router's secrets.") ["bridges" "processConfig"]
    ++ [
      (lib.mkRemovedOptionModule ["hydrix" "libvirt" "console" "menuKey"]
        "The chromeless virt-manager patch (host/libvirt/virt-manager-chromeless.patch) is self-contained and always toggles the menus with Left Alt. Change _HYDRIX_MENU_KEY in the patch to use another key.")
    ];

  options.hydrix = {
    # =========================================================================
    # OPTIONAL INFRA VMS
    # =========================================================================
    # Built-in infra VMs beyond the core set (router, router-stable, hostroute and the
    # builders, always present). hydrix.lib.mkFlake builds one when any machine turns it on;
    # a machine registers and runs only the ones it turns on. Settings for the VM itself go in
    # the hydrix-config's infra/<name>/default.nix.
    infra = let
      vm = description:
        lib.mkOption {
          type = lib.types.bool;
          default = false;
          inherit description;
        };
    in {
      files.enable = vm ''
        Files VM (CID 212): relays age-encrypted transfers between VMs (`shard files`),
        with an interface on every profile and task bridge. Holds no key, stores nothing.
      '';
      gitsync.enable = vm ''
        Git VM (CID 211): the only machine with the GitHub key; pushes and pulls the host's
        clones (`shard git push|pull <repo>`, hydrix.repos).
      '';
      hostsync.enable = vm ''
        Hostsync VM (CID 214): decrypts transfers from the files VM into ~/vm-inbox on the
        host. No internet.
      '';
      usb-sandbox.enable = vm ''
        USB sandbox VM (CID 209): an ephemeral VM USB storage is handed to
        (`usb attach <busid> usb-sandbox`), so the host never parses it.
      '';
      vault.enable = vm ''
        Vault VM (CID 213): the KeePassXC database (~/vault), decrypted only inside this
        offline VM; frontends `vault` and `vault-pick` (hydrix.passwords.backend = "vm").
      '';
    };

    # =========================================================================
    # ROUTER
    # =========================================================================

    router = {
      type = lib.mkOption {
        type = lib.types.enum ["microvm" "none"];
        default = "microvm";
        description = ''
          Router VM implementation:
          - microvm: Declarative microVM with VFIO passthrough (default, recommended)
          - none: No router VM (host handles networking directly)
        '';
      };

      autostart = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Start router VM automatically at boot";
      };

      lanControl.cli.enable = lib.mkOption {
        type = lib.types.bool;
        default = config.hydrix.router.type == "microvm";
        defaultText = lib.literalExpression ''config.hydrix.router.type == "microvm"'';
        description = ''
          The host's `pentest-lan` command: grant a VM network access to the router
          uplink's LAN, or forward uplink ports to a VM (router-lan-control, vsock 14516).
        '';
      };

      persistence = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Persist /var/lib/NetworkManager across router VM restarts, via a small
            qcow2 volume. By default the router's /var/lib is fully ephemeral
            (tmpfs) and the router reverts to its baseline on every boot: WiFi
            networks added at runtime via nmcli are lost on restart, while those
            in secrets/wifi.yaml (hydrix.secrets.wifiSecretsFile) are delivered
            on every boot. Save runtime networks with `wifi-sync pull`. Enable
            this only for a router that must keep state of its own.
          '';
        };

        size = lib.mkOption {
          type = lib.types.int;
          default = 256;
          description = "Size in MB for the persistent /var/lib/NetworkManager volume.";
        };
      };

      username = lib.mkOption {
        type = lib.types.str;
        default = cfg.username;
        description = "Router VM username (defaults to main username)";
      };

      hashedPassword = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Hashed password for the router VM user (mkpasswd -m sha-512). null
          means the literal password "router". The console logs in
          automatically and sudo needs no password, so this only matters for
          polkit prompts (plain systemctl) and anyone else with console access.
        '';
      };

      # WAN config for the microvm router
      wan = {
        mode = lib.mkOption {
          type = lib.types.enum ["auto" "pci-passthrough" "macvtap" "none"];
          default = "auto";
          description = ''
            How to provide WAN to router VM:
            - auto: Detect WiFi card for passthrough, fall back to macvtap on ethernet
            - pci-passthrough: Force PCI passthrough (fails if no suitable device)
            - macvtap: Use macvtap on physical ethernet (for desktops/VMs)
            - none: No WAN interface (router will have no internet uplink)
          '';
        };

        device = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Specific device to use. If null, auto-detect.
            For pci-passthrough: PCI address like "00:14.3"
            For macvtap: interface name like "enp3s0"
          '';
        };

        preferWireless = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "In auto mode, prefer wireless over ethernet";
        };
      };

      microvm = {
        infraLans = lib.mkOption {
          type = lib.types.listOf (lib.types.submodule {
            options = {
              tap = lib.mkOption {
                type = lib.types.str;
                description = "Router-side TAP interface name (e.g. mv-router-mgmt).";
              };
              subnet = lib.mkOption {
                type = lib.types.str;
                description = "Subnet prefix without last octet (e.g. 192.168.100).";
              };
            };
          });
          default = [
            {
              tap = "mv-router-mgmt";
              subnet = lib.concatStringsSep "." (lib.take 3 (lib.splitString "." config.hydrix.networking.hostIp));
            }
          ];
          description = ''
            Infrastructure LAN segments the router serves (management, builder, etc.).
            Defaults to just the management LAN, derived from hydrix.networking.hostIp,
            so the router is reachable from the host out of the box. hydrix-config's
            flake.nix extends this with additional entries from infra/*/meta.nix entries
            that declare routerTap + subnet (builder, etc.) - those are appended on top
            of this default, not a replacement for it.
            These subnets get static IPs, DHCP ranges, and firewall rules in the router VM.
          '';
        };

        extraPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [];
          description = "Additional packages installed in the router VM.";
        };

        dnsmasq = {
          servers = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = ["1.1.1.1" "8.8.8.8"];
            description = "Upstream DNS servers passed to dnsmasq.";
          };
          enableDhcpLogging = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = "Enable dnsmasq log-dhcp (verbose DHCP event logging).";
          };
        };

        firewall = {
          sharedSubnets = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = ''
              Subnets (CIDR) whose traffic is allowed to cross bridge boundaries.
              All other subnets are fully isolated from each other.
              Set in hydrix-config to allow inter-VM communication on specific subnets.
            '';
          };
          extraRules = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "Extra nftables rules appended to the forward chain.";
          };
          extraInputRules = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            description = "Extra nftables rules inserted in the input chain after VM DNS/ICMP rules.";
          };

          allowedAccessTo = lib.mkOption {
            type = lib.types.listOf (lib.types.submodule {
              options = {
                from = lib.mkOption {
                  type = lib.types.str;
                  description = "Source CIDR, e.g. \"192.168.103.0/24\".";
                };
                to = lib.mkOption {
                  type = lib.types.str;
                  description = "Destination IP, e.g. \"192.168.107.107\".";
                };
                ports = lib.mkOption {
                  type = lib.types.listOf lib.types.port;
                  description = "Destination ports to allow.";
                };
                proto = lib.mkOption {
                  type = lib.types.enum ["tcp" "udp"];
                  default = "tcp";
                  description = "Protocol to allow.";
                };
              };
            });
            default = [];
            description = ''
              Scoped exceptions to VM isolation: allow traffic from a source
              CIDR to a destination IP on specific ports, bypassing both the
              isolation drop and the destination's outbound VPN policy
              routing for return traffic. Plain IP/CIDR based, no name
              resolution. Set in machine config; re-threaded into the router
              VM build automatically.
            '';
          };
        };
      };

      vpn = {
        mullvad = {
          enable = lib.mkEnableOption "Mullvad VPN integration";

          networks = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            example = ["browse" "pentest"];
            description = ''
              Networks (router network names) that exit through their own Mullvad
              WireGuard tunnel, wg-<network>. Only the names live in Nix; the conf
              files hold private keys and come from secrets/mullvad.yaml
              (hydrix.secrets.mullvadSecretsFile, one key per network, the conf text
              as its value), decrypted on the host and delivered to the router at
              boot as /mnt/vm-secrets/mullvad/wg-<network>.conf. Add "mullvad" to the
              router's secrets (hydrix.microvmHost.byName.router.secrets). A network
              whose conf is missing stays blocked, never direct. setup-mullvad-secrets
              creates the file from old store-path confs.
            '';
          };

          processScript = lib.mkOption {
            type = lib.types.lines;
            default = ''
              sed -e '/^\[Interface\]/a Table = off' -e '/^Address/s/,.*$//' -e '/^DNS/d'
            '';
            description = ''
              Shell filter run on the router for each delivered conf before it is
              installed as /etc/wireguard/wg-<network>.conf: the conf on stdin, the
              result on stdout, the network name in $NETWORK. A "# Server: <name>" line in
              the conf names the exit node in the exit-nodes widget.
              Default: Table = off (the router routes per network itself), the IPv4
              address only (the router has no IPv6), no DNS (dnsmasq and the in-tunnel
              resolver answer instead). "cat" installs the conf unchanged.
            '';
            example = lib.literalExpression ''
              '''
                sed -e '/^\[Interface\]/a Table = off' -e '/^Address/s/,.*$//' -e '/^DNS/d'
              '''
            '';
          };

          dns = lib.mkOption {
            type = lib.types.str;
            default = "10.64.0.1";
            description = ''
              DNS server reached through the tunnel. The router DNATs DNS
              queries from every network assigned to a tunnel (or blocked) to
              this address, so lookups follow the same path as the traffic
              instead of leaving through the router's own WAN resolver.
              10.64.0.1 is Mullvad's in-tunnel resolver.
            '';
          };
        };
      };
    };

    # =========================================================================
    # HARDWARE
    # =========================================================================

    hardware = {
      platform = lib.mkOption {
        type = lib.types.enum ["intel" "amd" "generic"];
        default = "intel";
        description = "CPU platform (affects microcode, iommu settings)";
      };

      isAsus = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "ASUS system (enables asus-linux tools)";
      };

      asus = {
        acProfile = lib.mkOption {
          type = lib.types.enum ["Quiet" "Balanced" "Performance"];
          default = "Balanced";
          description = ''
            ASUS platform profile when on AC power. Controls fan curves and TDP limits.

            - Quiet: Conservative fan curves, lower performance, quietest operation
            - Balanced: Normal operation (default)
            - Performance: Aggressive cooling, highest performance, loudest fans

            Applied at boot and persisted in asusd configuration.
          '';
          example = "Balanced";
        };

        batteryProfile = lib.mkOption {
          type = lib.types.enum ["Quiet" "Balanced" "Performance"];
          default = "Quiet";
          description = ''
            ASUS platform profile when on battery power. Controls fan curves and TDP limits.

            - Quiet: Conservative fan curves, maximum battery life (default)
            - Balanced: Normal operation
            - Performance: Aggressive cooling, highest performance drain

            Applied at boot and persisted in asusd configuration.
          '';
          example = "Quiet";
        };
      };

      vfio = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable VFIO for PCI passthrough";
        };

        pciIds = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [];
          description = ''
            PCI vendor:device IDs to bind to vfio-pci (drives boot.kernelParams).
            Not derived from wifiPciAddress below - the two must be set together for
            VFIO WiFi passthrough to work: this identifies the device (find with
            `lspci -nn | grep -i network`), wifiPciAddress identifies its PCI slot
            (used to pass the device into the router VM). setup-hydrix's
            hardware-detection step fills in both from a live machine; a hand-written
            flake must supply both by hand.
          '';
          example = ["8086:a840" "10de:1b80"];
        };

        wifiPciAddress = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = ''
            PCI address of WiFi card for passthrough (without domain), e.g. from
            `lspci -D | grep -i wireless`. Paired with pciIds above (vendor:device for
            the same card) - both must be set for VFIO WiFi passthrough to work; this
            option alone does not bind the device to vfio-pci.
          '';
          example = "00:14.3";
        };
      };

      grub = {
        gfxmodeEfi = lib.mkOption {
          type = lib.types.str;
          default = "auto";
          description = "GRUB EFI graphics mode (auto = native resolution)";
        };
      };

      bluetooth = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable Bluetooth and Blueman applet";
        };
      };

      i2c = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable i2c bus for DDC/CI external monitor control";
        };
      };

      touchpad = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Enable libinput touchpad support";
        };
      };
    };

    # =========================================================================
    # LIBVIRT
    # =========================================================================

    libvirt = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable libvirt/QEMU/virt-manager virtualization stack, for building and
          running standalone VMs via virt-manager. Fully decoupled from
          hydrix.router.type and microvm infrastructure - has no effect on
          microVM builds. Leave false to avoid pulling in the full
          QEMU/virt-manager closure.
        '';
      };

      guestfs.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Install guestfs-tools (virt-customize, virt-sysprep, guestfish, ...) with the
          libvirt stack. Off by default: it carries a whole Linux appliance (several GB of
          closure), and no Hydrix script uses it.
        '';
      };

      grabKey = lib.mkOption {
        type = lib.types.str;
        default = "65507,65513";
        description = ''
          virt-manager console grab/release key, as a comma-separated list of
          X11 keysym decimal values. Default "65507,65513" = Left Ctrl + Left Alt.
          Find keysym values with `xev` or the X11 keysym table.
          Example: "65515" = Super_L.
        '';
      };

      console = {
        chromeless = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            virt-manager VM windows (console and details) without window decoration,
            menu bar or toolbar, so they look like any other tiled window. A lone tap of
            Left Alt shows or hides the menu bar and toolbar; the tap still reaches the
            guest, so a guest that reacts to a lone Alt tap (Windows, Firefox) sees it too.
            Patches virt-manager's vmwindow.py (pure Python, nothing to compile). Leaving
            the console's keyboard grab still uses grabKey.
          '';
        };
      };

      defaultBridge = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "br-libvirt";
        description = ''
          Bridge deploy-windows attaches new VMs to when --bridge is not given.
          Point it at a router-served network declared for standalone VMs (a
          standaloneNetworks entry), so they get DHCP, DNS and internet from the
          router like any microVM. The host itself never routes.
        '';
      };
    };

    # =========================================================================
    # DISKO - Disk Partitioning
    # =========================================================================

    disko = {
      enable = lib.mkEnableOption "disko disk management";

      device = lib.mkOption {
        type = lib.types.str;
        default = "/dev/nvme0n1";
        description = "Target disk device";
        example = "/dev/sda";
      };

      swapSize = lib.mkOption {
        type = lib.types.str;
        default = "16G";
        description = "Swap size";
      };

      layout = lib.mkOption {
        type = lib.types.enum ["full-disk-plain" "full-disk-luks" "dual-boot-luks" "dual-boot-plain"];
        default = "full-disk-plain";
        description = ''
          Disk layout:
          - full-disk-plain: BTRFS, no encryption
          - full-disk-luks: BTRFS with LUKS encryption
          - dual-boot-luks: Preserve existing EFI, LUKS for NixOS
          - dual-boot-plain: Preserve existing EFI, no encryption
        '';
      };

      nixosPartition = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Pre-created NixOS partition device path (dual-boot only, set by installer)";
        example = "/dev/nvme0n1p3";
      };

      efiPartition = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Existing EFI partition to reuse (dual-boot only)";
        example = "/dev/nvme0n1p1";
      };

      grubExtraEntries = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Extra GRUB menu entries for booting existing OS installs (set by installer for dual-boot)";
      };

      efiBootloaderId = lib.mkOption {
        type = lib.types.str;
        default = "nixos";
        description = ''
          EFI bootloader ID - sets the directory under /boot/EFI/ and the UEFI boot
          entry label. Use a unique value per install (e.g. "hydrix-<serial>") so that
          multiple Hydrix installs on the same EFI partition each get their own UEFI
          entry and EFI binary, and a second install cannot clobber the first.
        '';
        example = "hydrix-my-laptop";
      };

      # Note: LUKS password is prompted at install time and written to /tmp/luks-password
      # It is NEVER stored in the declarative config for security reasons.
    };

    # =========================================================================
    # POWER MANAGEMENT
    # =========================================================================

    power = {
      defaultProfile = lib.mkOption {
        type = lib.types.enum ["powersave" "balanced" "performance" "cooldown"];
        default = "balanced";
        description = ''
          Default power profile applied at boot.

          - powersave: Stops auto-cpufreq, sets powersave governor, disables turbo.
            Maximum battery life, reduced performance.
          - balanced (default): Auto-cpufreq manages CPU dynamically based on load
            and power source (battery vs AC).
          - performance: Stops auto-cpufreq, sets performance governor, enables turbo.
            Maximum performance, higher power consumption.
          - cooldown: Throttles CPU like powersave but runs fans at maximum.
            Actively reduces temperature when machine is running hot.

          Can be changed at runtime with: power-mode <powersave|balanced|performance|cooldown>
        '';
        example = "powersave";
      };

      chargeLimit = lib.mkOption {
        type = lib.types.nullOr (lib.types.ints.between 20 100);
        default = null;
        description = ''
          Battery charge limit percentage (20-100). Set to preserve battery longevity
          by stopping charge at this threshold. Applied at boot and on charger hotplug
          via sysfs (charge_control_end_threshold).

          Common values:
          - 60: Recommended for always-plugged-in laptops
          - 80: Good balance for mixed use
          - 100 or null: No limit (full charge)
        '';
        example = 60;
      };

      chargeStartLimit = lib.mkOption {
        type = lib.types.nullOr (lib.types.ints.between 1 99);
        default = null;
        description = ''
          Battery charge resume threshold percentage. Charging resumes when battery
          drops below this value. Must be less than chargeLimit.

          Applied via sysfs (charge_control_start_threshold) - only effective on
          hardware that exposes this node (check: ls /sys/class/power_supply/BAT0/).
          Silently ignored if the node is absent.

          Example: chargeLimit = 60; chargeStartLimit = 40; - charges 40-60% range.
        '';
        example = 40;
      };

      autoCpuFreq = lib.mkOption {
        type = lib.types.bool;
        default = false; # HWP (balance_power EPP) handles scaling - no polling daemon needed
        description = "Enable auto-cpufreq service for dynamic CPU frequency management";
      };
    };

    # =========================================================================
    # BREAK-GLASS RECOVERY & BOOT OPTIONS
    # =========================================================================

    breakglass = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Wire static bootloader entries (GRUB / Limine) for the standalone
          pinned break-glass recovery system (`hydrix-breakglass update`) and
          track verified host boots for kernel drift hints.
        '';
      };

      extraPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = [];
        description = "Additional packages installed in the standalone break-glass recovery system.";
      };
    };

    boot = {
      osProber = lib.mkOption {
        type = lib.types.bool;
        default = cfg.disko.enable && lib.hasPrefix "dual-boot" cfg.disko.layout;
        description = ''
          Run os-prober during GRUB installation to detect other operating systems.
          Defaults to true only on dual-boot disko layouts; disabled on single-OS
          machines to save 5-15s on every rebuild.
        '';
      };
    };

    hostroute = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Enable the rootless, ephemeral hostroute microVM that sits between the
          host (br-host) and the router VM (br-mgmt). When hostroute is down, the
          host has no L2/L3 path to the router; starting it (`hostnet on`) brings
          up host internet access without switching specialisations.
        '';
      };
    };

    # =========================================================================
    # BUILDER VM
    # =========================================================================

    builder = {
      enable = lib.mkEnableOption "Builder VM host integration for lockdown mode builds";
    };

    # =========================================================================
    # GIT-SYNC VM
    # =========================================================================

    gitsync = {
      enable = lib.mkEnableOption "Git-sync VM host integration for lockdown mode git operations";
    };

    # =========================================================================
    # MICROVM HOST
    # =========================================================================

    microvmHost = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable MicroVM host support.";
      };

      sudoPasswordDefault = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          sudo password hash for every profile and task VM that sets none of its own (neither
          vms.<vm>.sudoPassword here nor hydrix.user.hashedPassword in its config). The
          installer sets it from your user password; give VMs that run untrusted code their
          own (vms.<vm>.sudoPassword). "followHost": the host user's current hash (what
          setup-hydrix.sh sets, since it cannot read your hash). null: those VMs have no sudo.
        '';
      };

      statusCommand = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Executable `shard -s` runs at each stage of a VM start, with one line of text as
          its argument: `BOOTING <LABEL> VM`, `<LABEL> VM BOOTED` (`, INIT WAYPIPE` when a
          tunnel follows), `<LABEL> WAYPIPE ACTIVE`, or a failure line. Only when shard runs without a
          terminal (a launcher such as the hydrix-apps VM menu, a script); in a terminal its own output
          shows the stages. The VM's registry key is in `HYDRIX_STATUS_VM`. Run as the user
          calling shard, at most 2s each, failures ignored. null: none.
        '';
      };

      consoleCommand = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Executable `shard -s`/`-R` pipes a starting graphical VM's console into, line by line
          on stdin (its microvm@ unit's journal), with the VM's registry key as its argument,
          from the start until its waypipe tunnel is up (shard's waypipe steps and the
          waypipe-connect log join as `WAYPIPE:` lines); stdin then closes. Gated like
          statusCommand (no terminal only). Run as the user calling shard, at most 180s. The
          lines are mostly the VM's own output: untrusted. null: none.
        '';
      };

      keepGenerations = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 10;
        description = ''
          How many generations (`shard -g list`) each VM keeps, the current one included.
          Every `shard -b` that records a new one drops the oldest beyond this (their GC
          roots and records; `shard -g gc` or the host's own garbage collection frees the
          space). 0 keeps every generation.
        '';
      };

      coupleProfiles = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          When true, profile and task VMs are coupled to the host build:
          every `rebuild` builds them and relinks their `current` runner.
          When false (default), they are built only via `shard -b <name>`,
          keeping host rebuilds fast. Per-VM `vms.<name>.coupled` always
          overrides this.
        '';
      };

      defaultBridge = lib.mkOption {
        type = lib.types.str;
        default = "br-browse";
        description = "Default bridge for microVM TAP interfaces";
      };

      knownVms = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = map (name: "microvm-${name}") (builtins.attrNames cfg.microvm.defaultProfiles);
        description = ''
          All VM names managed by this flake. Defaults to Hydrix's built-in profile
          registry (hydrix.microvm.defaultProfiles: microvm-browsing, microvm-comms,
          microvm-lurking) so those are known to the host's VM management (autostart,
          secrets provisioning, vm-registry.json) with zero hydrix-config customization.
          hydrix-config's flake.nix normally populates this explicitly instead (plain
          assignment from profiles/*/meta.nix discovery), which fully supersedes this
          default whenever it applies - do not set manually if using that convention.
        '';
      };

      vmClasses = lib.mkOption {
        type = lib.types.attrsOf (lib.types.enum ["infra" "profile" "task"]);
        default = {};
        description = ''
          Maps each known VM name to its category (infra / profile / task).
          Populated automatically by the flake from profiles/*/meta.nix,
          infra/*/meta.nix, and tasks/task*/meta.nix discovery, do not set
          manually. Selects which VMs coupleProfiles applies to (profile/
          task) and which `rebuild -a` builds (infra, which also covers any
          name absent from this map: router/router-stable/builder, wired
          outside knownVms).
        '';
      };

      # Default VM names (can be overridden by user)
      vmNames = {
        browse = lib.mkOption {
          type = lib.types.str;
          default = "microvm-browsing";
          description = "Name for the browsing VM";
        };
        hack = lib.mkOption {
          type = lib.types.str;
          default = "microvm-pentest";
          description = "Name for the pentest/hacking VM";
        };
        dev = lib.mkOption {
          type = lib.types.str;
          default = "microvm-dev";
          description = "Name for the development VM";
        };
        comms = lib.mkOption {
          type = lib.types.str;
          default = "microvm-comms";
          description = "Name for the communications VM";
        };
        lurk = lib.mkOption {
          type = lib.types.str;
          default = "microvm-lurking";
          description = "Name for the lurking/research VM";
        };
        build = lib.mkOption {
          type = lib.types.str;
          default = "microvm-builder";
          description = "Name for the builder VM";
        };
        router = lib.mkOption {
          type = lib.types.str;
          default = "microvm-router";
          description = "Name for the router VM. Set per-machine in flake.nix to enable per-machine router configs with correct wifiPciAddress.";
        };
        routerStable = lib.mkOption {
          type = lib.types.str;
          default = "microvm-router-stable";
          description = "Name for the stable fallback router VM.";
        };
        gitsync = lib.mkOption {
          type = lib.types.str;
          default = "microvm-gitsync";
          description = "Name for the git-sync VM";
        };
      };

      profileOverrides = lib.mkOption {
        type = lib.types.attrsOf lib.types.deferredModule;
        default = {};
        description = ''
          Per-machine NixOS module overrides for profile VMs, keyed by profile name.
          Applied only to that VM's config on this machine - not on other machines in the flake.
          Useful for machine-specific VM tuning: USB passthrough, virtiofsd thread counts, etc.

          Example:
            hydrix.microvmHost.profileOverrides.browsing = { lib, ... }: {
              microvm.virtiofsd.threadPoolSize = lib.mkForce 1;
            };
        '';
      };

      balloonTrim = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = ''
            Periodically ask running microVMs to shrink via virtio-balloon.
            free-page-reporting (always on) only reports pages the guest buddy
            allocator considers genuinely free; it never touches reclaimable
            page cache, so network- or filesystem-heavy VMs (browsing, router)
            drift up to ~100% of their configured mem and stay there. This
            issues the same QMP balloon request `microvm-balloon` exposes,
            forcing the guest to reclaim cache under pressure. Safe with
            respect to guest OOM: deflate-on-oom grows the balloon back
            automatically if the guest genuinely needs the memory. NOT safe
            with respect to interactive latency: the timer has no concept of
            "in active use," so it can evict a GUI/browser VM's cache mid-
            session. Especially bad on high-latency-fetch VMs (e.g. Tor over
            the lurking profile): an evicted page has to be re-fetched over
            the VM's own network path instead of served from cache, which
            reads as a sudden stall. Confirmed causing noticeable interactive
            slowdown when enabled unconditionally across all VM classes
            (2026-09-08); default false until it's scoped to non-interactive
            (infra) VMs only, or made idle-aware.
          '';
        };
        intervalMinutes = lib.mkOption {
          type = lib.types.int;
          default = 20;
          description = "Minutes between balloon-trim passes.";
        };
        targetPercent = lib.mkOption {
          type = lib.types.int;
          default = 50;
          description = "Percent of a VM's configured mem to request via virtio-balloon on each trim pass.";
        };
      };

      firstbootVms = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        readOnly = true;
        description = ''
          VMs hydrix-firstboot-vms builds and links on a fresh install: every enabled infra
          VM, coupled VM and autostart VM, except VMs on a store tier (their tier builder
          builds them, shard -b). Set by the framework; the installer reads it to
          prebuild the same set while the live system is online, so an isolated first boot
          only links them from the store.
        '';
      };

      byName = lib.mkOption {
        type = lib.types.attrsOf lib.types.deferredModule;
        default = {};
        example = lib.literalExpression ''
          {
            dev.repos = { hydrix-config = "rw"; };
            pentest.encryption = lib.mkDefault true;
            router.secrets = [ "wifi" ];
          }
        '';
        description = ''
          Settings for vms.<vm>, keyed by the VM's registry name (dev, pentest, router,
          gitsync, pentest-task1, ...) instead of its full per-machine name. Each key resolves
          through hydrix.networking.vmRegistry to this machine's VM, so a shared module can
          configure VMs without knowing any machine's serial. Definitions from several
          modules merge like any NixOS option (shared modules use lib.mkDefault, a machine
          config overrides with a plain assignment).
        '';
      };

      vms = lib.mkOption {
        # A definition may be a module ({ imports = [ ... ]; }), which is how byName reaches it.
        type = lib.types.attrsOf (lib.types.submoduleWith {
          shorthandOnlyDefinesConfig = false;
          modules = [
            ({config, ...}: {
              options = {
                repos = lib.mkOption {
                  type = lib.types.attrsOf (lib.types.enum ["rw" "ro"]);
                  default = {};
                  example = {
                    notes = "rw";
                    tools = "ro";
                  };
                  description = ''
                    Repos from hydrix.repos.entries shared into this VM as host views, at the
                    same path as on the host, each with a mode. "rw": the working tree is
                    writable, hydrix.repos.readOnlyPaths (.git and secrets by default) are
                    read-only. "ro": the whole view is read-only. Both are enforced on the
                    host side, and hydrix.repos.hiddenPaths are blanked in either mode.
                    A change applies at the VM's next start.
                  '';
                };
                enable = lib.mkOption {
                  type = lib.types.bool;
                  default = true;
                  description = "Enable this VM on this host. Set false to explicitly exclude a VM.";
                };
                autostart = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = "Start this microVM at boot";
                };
                secrets = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [];
                  description = "Named secrets to provision into this VM (e.g. [ \"github\" ])";
                };
                encryption = lib.mkOption {
                  type = lib.types.bool;
                  default = false;
                  description = ''
                    Enable LUKS-encrypted home volume for this VM on this machine.
                    Run 'shard encrypt-setup <name>' once after setting this, then rebuild.
                  '';
                };
                sudoPassword = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  example = "followHost";
                  description = ''
                    Profile and task VMs: this machine's sudo password for the VM user (login
                    is autologin), delivered by the host at each VM start into the VM's
                    root-only /mnt/vm-secrets. A crypt(3) hash (mkpasswd -m yescrypt), or
                    "followHost" for the host user's current hash (a host password change
                    reaches the VM at its next start). Wins over the VM config's own
                    (hydrix.user.hashedPassword); null: the VM config's, else
                    hydrix.microvmHost.sudoPasswordDefault, else no sudo in that VM.
                    A change applies after rebuild and shard -R <vm>.
                  '';
                };
                coupled = lib.mkOption {
                  type = lib.types.nullOr lib.types.bool;
                  default = null;
                  description = ''
                    Force this VM's coupling to the host build closure.
                    true: built by every `rebuild` (host toplevel depends on this
                    VM's runner) and `current` relinked on activation.
                    false: never coupled, even with coupleProfiles.
                    null (default): decoupled, except profile/task VMs when
                    coupleProfiles is set. Decoupled VMs are built with
                    `shard -b <name>`, infra VMs also by `rebuild -a`.
                  '';
                };
                hostRepos = lib.mkOption {
                  type = lib.types.attrsOf (lib.types.submodule {
                    options = {
                      path = lib.mkOption {
                        type = lib.types.str;
                        description = "Absolute host path of the working tree. Mounted at the same path in the VM.";
                      };
                      mode = lib.mkOption {
                        type = lib.types.enum ["rw" "ro"];
                        description = "The repo's mode in repos.";
                      };
                    };
                  });
                  internal = true;
                  readOnly = true;
                  description = ''
                    repos resolved to host paths, keyed by repo name. The host serves each
                    as a per-VM view from /run/hydrix-repos/<vm>/<name>; the VM mounts it
                    through hydrix.microvm.hostRepos, which the flake sets from this value.
                  '';
                };
              };
              config.hostRepos =
                lib.mapAttrs (n: mode: {
                  path = (cfg.repos.entries.${n} or {path = "/nonexistent/${n}";}).path;
                  inherit mode;
                })
                config.repos;
            })
          ];
        });
        default = {};
        description = "MicroVMs to manage";
      };
    };
  };

  config = lib.mkMerge [
    # Apply GRUB settings
    (lib.mkIf (cfg.hardware.grub.gfxmodeEfi != "") {
      boot.loader.grub.gfxmodeEfi = lib.mkDefault cfg.hardware.grub.gfxmodeEfi;
    })

    # Boot loader defaults for non-disko installs (GRUB, matching stable behavior)
    # Disko installs set their own boot.loader in host/disko.nix
    (lib.mkIf (cfg.isHost && !cfg.disko.enable) {
      # Below mkDefault, so an existing system's systemd-boot (which sets grub.enable to
      # mkDefault false) or other loader wins instead of conflicting.
      boot.loader.grub.enable = lib.mkOptionDefault true;
    })
    (lib.mkIf (cfg.isHost && !cfg.disko.enable) {
      boot.loader = lib.mkDefault {
        grub = {
          device = "nodev";
          efiSupport = true;
          useOSProber = cfg.boot.osProber;
          # Small EFI System Partitions (often ~1G) fill up with kernel/initrd
          # copies once enough generations accumulate.
          configurationLimit = 10;
        };
        efi = {
          canTouchEfiVariables = true;
          efiSysMountPoint = "/boot";
        };
      };
    })
  ];
}
