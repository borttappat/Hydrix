# Hydrix Shared Options
#
# Identity, paths, colorscheme, services, networking, secrets.
# All machines (host and VMs) import this.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;

  # Resolve a colorscheme name to its JSON path
  # Checks user colorschemes dir first, falls back to framework colorschemes
  frameworkColorschemesDir = ../theming/colorschemes;
  resolveColorscheme = name: let
    userPath =
      if cfg.userColorschemesDir != null
      then cfg.userColorschemesDir + "/${name}.json"
      else null;
    frameworkPath = frameworkColorschemesDir + "/${name}.json";
  in
    if userPath != null && builtins.pathExists userPath
    then userPath
    else frameworkPath;

  colorschemeExists = name:
    builtins.pathExists (resolveColorscheme name);
in {
  imports = [
    (lib.mkRenamedOptionModule ["hydrix" "secrets" "mullvadSecretsFile"] ["hydrix" "secrets" "exitNodesFile"])
  ];

  options.hydrix = {
    # `hydrix package`: package software in a VM, review and pull it on the host.
    package = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = lib.any (v: v.packageSource) (lib.attrValues cfg.networking.vmRegistry);
        defaultText = lib.literalExpression "true when a VM's meta.nix sets packageSource = true";
        description = ''
          Host side of `hydrix package` (list, review, pull, status, remove) and the bar's SYNC
          pill. On by default once any VM's meta.nix sets
          `packageSource = true`.
        '';
      };
      source.enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          VM side of `hydrix package`: the `hydrix package` command (new, build, run, fix, update,
          stage, ...), ~/dev/packages and ~/staging, and the staging server the host reads
          (vsock:14502). Set from the profile's meta.nix (`packageSource = true`), which also
          tells the host to poll this VM. Needs hydrix.microvm.persistence.enable.
        '';
      };
    };

    # =========================================================================
    # IDENTITY
    # =========================================================================

    username = lib.mkOption {
      type = lib.types.str;
      default = "user";
      description = "Primary username for this system";
      example = "alice";
    };

    hostname = lib.mkOption {
      type = lib.types.str;
      default = "hydrix";
      description = "System hostname";
      example = "zen";
    };

    user = {
      hashedPassword = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Hashed password for the primary user (mkpasswd -m sha-512).
          If null, user will be prompted to set password on first login.
        '';
        example = "$6$rounds=...";
      };

      description = lib.mkOption {
        type = lib.types.str;
        default = cfg.username;
        description = "User account description/full name";
      };

      sshPublicKeys = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "SSH public keys for authorized_keys";
        example = ["ssh-rsa AAAA... user@host"];
      };

      extraGroups = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [];
        description = "Additional groups for the user (beyond defaults)";
        example = ["libvirtd" "kvm"];
      };

      autologin = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable automatic console login for the primary user";
      };
    };

    # =========================================================================
    # PATHS
    # =========================================================================

    paths = {
      configDir = lib.mkOption {
        type = lib.types.str;
        default = "/home/${cfg.username}/hydrix-config";
        description = ''
          Path to the user's Hydrix configuration directory.
          This is the source of truth for all machine configs, profiles, and secrets.
          All rebuilds happen from this directory.
        '';
        example = "/home/user/hydrix-config";
      };

      hydrixDir = lib.mkOption {
        type = lib.types.str;
        default = "/home/${cfg.username}/Hydrix";
        description = ''
          Path to local Hydrix framework clone (for development).
          Used as fallback when configDir doesn't exist, or for developers
          who want to modify the framework itself.
        '';
        example = "/home/user/Hydrix";
      };
    };

    colorscheme = lib.mkOption {
      type = lib.types.str;
      default = "hydrix";
      description = "Colorscheme name (from colorschemes/ directory)";
      example = "hydrix";
    };

    userColorschemesDir = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Path to user's colorschemes directory (e.g., ./colorschemes in hydrix-config).
        User colorschemes take priority over framework-provided ones.
      '';
    };

    resolveColorscheme = lib.mkOption {
      type = lib.types.functionTo lib.types.path;
      internal = true;
      readOnly = true;
      default = resolveColorscheme;
      description = "Resolve a colorscheme name to its JSON path (user first, then framework)";
    };

    # =========================================================================
    # DEFAULT APPLICATIONS
    # =========================================================================

    terminal = lib.mkOption {
      type = lib.types.str;
      default = "alacritty";
      description = "Terminal emulator command";
      example = "kitty";
    };

    shell = lib.mkOption {
      type = lib.types.enum ["fish" "bash" "zsh"];
      default = "fish";
      description = "Default user shell";
    };

    packages.defaults.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install Hydrix's default packages (shared/core/packages.nix): the shell tools fish
        uses, a host set (editors, network, disk and nix tools) and a lighter profile VM set,
        and set EDITOR/VISUAL. Your own environment.systemPackages adds to them; false starts
        from nothing.
      '';
    };

    editor = lib.mkOption {
      type = lib.types.str;
      default =
        if config.hydrix.graphical.enable && config.hydrix.graphical.helix.enable
        then "hx"
        else "vim";
      defaultText = lib.literalExpression ''if graphical.enable && graphical.helix.enable then "hx" else "vim"'';
      description = "Default text editor (sets EDITOR/VISUAL). Helix where Hydrix installs it, vim (installed everywhere) otherwise.";
    };

    fileManager = lib.mkOption {
      type = lib.types.str;
      default = "ranger";
      description = ''
        Terminal file manager command (Mod+Shift+F, the files popup). "ranger" gets Hydrix's
        themed ranger (theming/programs/ranger.nix); anything else, install it yourself.
      '';
      example = "yazi";
    };

    # =========================================================================
    # SERVICES
    # =========================================================================

    services = {
      tailscale = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Enable Tailscale VPN";
        };
      };
    };

    # =========================================================================
    # NETWORKING
    # =========================================================================

    networking = {
      bridges = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["br-host" "br-mgmt" "br-pentest" "br-comms" "br-surf" "br-dev" "br-supply" "br-tor" "br-transfer"];
        description = "Network bridges to create";
      };

      hostBridge = lib.mkOption {
        type = lib.types.str;
        default = "br-host";
        description = "Host-only bridge connecting the host to gate-vm (never shared with router-vm).";
      };

      hostBridgeIp = lib.mkOption {
        type = lib.types.str;
        default = "192.168.99.1";
        description = "Static host IP on br-host (routed via gate-vm when it is running).";
      };

      hostGatewayIp = lib.mkOption {
        type = lib.types.str;
        default = "192.168.99.253";
        description = "Downstream IP of gate-vm on br-host (host default gateway and DNS).";
      };

      gateUpstreamIp = lib.mkOption {
        type = lib.types.str;
        default = "192.168.100.2";
        description = "Upstream IP of gate-vm on br-mgmt (routes to router-vm at routerIp).";
      };

      hostIp = lib.mkOption {
        type = lib.types.str;
        default = "192.168.100.1";
        description = "Management bridge subnet anchor (br-mgmt, 192.168.100.0/24, connecting gate to router).";
      };

      routerIp = lib.mkOption {
        type = lib.types.str;
        default = "192.168.100.253";
        description = "Router VM IP (default gateway)";
      };

      subnets = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "Subnet prefixes per bridge (without last octet). Kept for compatibility; prefer vmSubnet.";
      };

      vmSubnet = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = ''
          This VM's own subnet prefix (e.g. "192.168.102"). Set in each
          profile's default.nix from its meta.nix. Used by transfer-agent to
          open port 8888 to the transfer VM (.2 on this subnet).
        '';
      };

      vsockPorts = lib.mkOption {
        type = lib.types.attrsOf lib.types.int;
        default = {
          metrics = 14501;
          staging = 14502;
          colorscheme = 14503;
          switch = 14504;
          pulse = 14505;
          waypipeLaunch = 14508;
          displayMode = 14509;
          supplyBuild = 14510;
          supplyStatus = 14511;
          git = 14512;
          gitStatus = 14513;
          vaultAgent = 14514;
          lanControl = 14516;
          # Router only: WiFi/net/WireGuard status + credential sync, one
          # persistent process, commands PING/POLL/STATUS/NET/WG/ALL/ADD/REMOVE.
          routerStats = 14506;
        };
        description = "vsock port assignments for Hydrix services. Override to avoid collisions with other software.";
      };

      extraNetworks = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Network name, e.g. \"office\". Bridge becomes br-<name>.";
            };
            subnet = lib.mkOption {
              type = lib.types.str;
              description = "Subnet prefix without last octet, e.g. \"192.168.109\".";
            };
            routerTap = lib.mkOption {
              type = lib.types.str;
              description = "Router-side TAP interface name (max 15 chars), e.g. \"mv-router-offi\".";
            };
          };
        });
        default = [];
        description = ''
          Extra VM networks beyond the built-in set. Each entry creates:
          a host bridge (br-<name>), udev TAP attachment rules, and a
          router subnet with DHCP. Declare once in flake.nix; injected
          into host and router VM configs automatically.
        '';
      };

      profileNetworks = lib.mkOption {
        type = lib.types.listOf (lib.types.submodule {
          options = {
            name = lib.mkOption {
              type = lib.types.str;
              description = "Profile name (e.g. \"surf\"). Used to derive the bash variable name IFACE_<NAME>.";
            };
            subnet = lib.mkOption {
              type = lib.types.str;
              description = "Subnet prefix without last octet, e.g. \"192.168.103\".";
            };
            routerTap = lib.mkOption {
              type = lib.types.str;
              description = "Router-side TAP interface name (max 15 chars), e.g. \"mv-router-surf\".";
            };
          };
        });
        default =
          lib.mapAttrsToList (name: p: {
            inherit name;
            inherit (p) subnet routerTap;
          })
          config.hydrix.microvm.defaultProfiles;
        description = ''
          All discovered profile networks, injected into the router VM at build time.
          Each entry configures an IP, DHCP range, and firewall subnet on the router.
          Defaults to hydrix.microvm.defaultProfiles (surf/comms/tor), so the
          router serves those out of the box. hydrix-config's flake.nix normally
          populates this explicitly from profiles/*/meta.nix instead (passed as the
          profileNetworks argument to mkMicrovmRouter, which only overrides this option
          when non-empty) -- that fully supersedes this default whenever it applies.
        '';
      };

      infraTapBridges = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = ''
          TAP interface → bridge name mappings for infra VMs that use built-in subnets
          (e.g. transfer VM with multiple bridge TAPs). Aggregated from infra meta.nix
          tapBridges fields by flake.nix and used by microvm-host.nix to generate
          udev rules and bridge attachment scripts.
        '';
      };

      vmRegistry = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            vmName = lib.mkOption {type = lib.types.str;};
            cid = lib.mkOption {type = lib.types.int;};
            bridge = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            subnet = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            workspace = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            label = lib.mkOption {
              type = lib.types.str;
              default = "";
              description = "Short display label (e.g. OFFICE) used in the bar's workspace pill";
            };
            hasDisplay = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether this VM runs a display-mode service (waypipe). False for headless infra VMs.";
            };
            focusBorder = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Focus border color for this VM's windows in Hyprland. Named color (red, yellow, ...) or hex RRGGBBAA. Set in meta.nix, read by Hyprland window rules via vm-registry.json.";
            };
            notifyForward = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether the host accepts notifications forwarded from this VM (vsock:14518). Set in meta.nix; the VM's hydrix.microvm.notifyForward.enable should read the same value.";
            };
            packageSource = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this VM packages software for `hydrix package` (staging server on vsock:14502). Set in meta.nix (`packageSource = true`); the VM's hydrix.package.source.enable reads the same value.";
            };
            audio = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this VM may use host audio over vsock:14505. Set in meta.nix (`audio = true`); the VM's hydrix.microvm.audio.enable reads the same value.";
            };
            usbPassthrough = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this VM accepts whole USB devices from the host (`usb attach <busid> <vm>`). Set in meta.nix; the VM's hydrix.microvm.usbPassthrough.enable reads the same value.";
            };
            usbDevices = lib.mkOption {
              type = lib.types.listOf (lib.types.strMatching "[0-9a-f]{4}:[0-9a-f]{4}");
              default = [];
              description = "USB devices (\"vendor:product\", lowercase hex from lsusb) attached to this VM whenever it runs. Set in meta.nix; the VM's hydrix.microvm.usbPassthrough.devices reads the same value, and the host grants the kvm group access to exactly these IDs.";
            };
            taskSlot = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Task slot name (e.g. \"task1\") for VMs that engagements are bound to at runtime via `shard pentest`. Null for every other VM.";
            };
            storeTier = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Store tier this VM runs from (/var/lib/hydrix/stores/<tier>), built by the VM whose buildsTier matches. Null: the host store. Set in meta.nix; the VM's hydrix.microvm.storeSource follows it.";
            };
            buildsTier = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
              description = "Store tier this supply VM owns (hydrix.supply.storeTier). Set in meta.nix.";
            };
            memCeilingMb = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: memory ceiling in MB, from this profile's meta.nix. Null for VMs not managed by hydrix.vmElastic.";
            };
            vcpuCeiling = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: vCPU ceiling, from this profile's meta.nix.";
            };
            memLowFloorMb = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: resting point when usage is low but a window is open.";
            };
            memFloorMb = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: absolute floor when no windows are open at all.";
            };
            cpuLowFloorPct = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: CPU floor (percent of one core) while RAM is still deflating.";
            };
            cpuFloorPct = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
              description = "Elastic CPU/RAM daemon: true CPU floor (percent of one core) once RAM has settled.";
            };
          };
        });
        default = {};
        description = ''
          Build-time VM registry, keyed by profile name. Written to
          /etc/hydrix/vm-registry.json at activation. All runtime
          tooling (scripts, the bar) reads from there instead of
          hardcoded CID maps.
        '';
      };

      infraVmRegistry = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            vmName = lib.mkOption {type = lib.types.str;};
            cid = lib.mkOption {type = lib.types.int;};
            bridge = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            subnet = lib.mkOption {
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            workspace = lib.mkOption {
              type = lib.types.nullOr lib.types.int;
              default = null;
            };
            label = lib.mkOption {
              type = lib.types.str;
              default = "";
            };
            hasDisplay = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Whether this VM runs a display-mode service. Defaults false for infra VMs.";
            };
          };
        });
        default = {};
        description = ''
          Registry entries for infrastructure VMs (router, supply, etc.).
          Merged into /etc/hydrix/vm-registry.json alongside profile VMs.
          Declared by infra VM modules; read by the same runtime tooling.
        '';
      };
    };

    # =========================================================================
    # SECRETS
    # =========================================================================

    secrets = {
      enable = lib.mkEnableOption "sops-nix secrets management";

      github = {
        enable = lib.mkEnableOption "GitHub SSH key provisioning";
        vms = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [config.hydrix.microvmHost.vmNames.git];
          defaultText = lib.literalExpression "[ config.hydrix.microvmHost.vmNames.git ]";
          description = ''
            MicroVMs that receive the GitHub key (secrets/github.yaml) when
            githubSecretsFile is set. Only the git VM by default: it pushes and pulls for
            the host, every other VM edits repos through host views without a credential.
            Listing "github" in a VM's own secrets is rejected; extend this list instead.
          '';
        };
      };

      githubSecretsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to the encrypted github.yaml file in your hydrix-config repo.
          Set this in your machine config: hydrix.secrets.githubSecretsFile = ../secrets/github.yaml;
        '';
      };

      vault.vms = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = ["microvm-vault"];
        description = ''
          MicroVMs that receive the vault key file (vaultKeyFile), as
          /mnt/vm-secrets/vault/vault.key. Only the vault VM by default.
        '';
      };

      vaultKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to the sops-encrypted vault key file in your hydrix-config repo, stored as a
          binary sops file named *.key (secrets/vault.key) so it decrypts to the exact bytes;
          .sops.yaml's creation rule and hydrix secrets rekey cover *.key. Delivered to the vault VM only; enable it there with
          hydrix.vault.agent.keyFile = "/mnt/vm-secrets/vault/vault.key".
        '';
      };

      files = lib.mkOption {
        type = lib.types.attrsOf (lib.types.submodule {
          options = {
            enable = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
            file = lib.mkOption {
              type = lib.types.nullOr lib.types.path;
              default = null;
            };
            keys = lib.mkOption {
              type = lib.types.attrsOf (lib.types.submodule {
                options = {
                  outFile = lib.mkOption {type = lib.types.str;};
                  mode = lib.mkOption {
                    type = lib.types.str;
                    default = "0600";
                  };
                };
              });
              default = {};
              description = ''
                Keys to extract from the sops file (per-key mode).
                Each entry extracts one YAML key to a separate output file.
                When empty (default), the entire file is decrypted as-is (whole-file mode).
              '';
            };
            outFile = lib.mkOption {
              type = lib.types.str;
              default = "";
              description = ''
                Whole-file mode only (keys = {}): output filename inside /run/secrets/<name>/.
                Defaults to the basename of file (e.g. "discord.yaml" for secrets/discord.yaml).
              '';
            };
            vmDir = lib.mkOption {
              type = lib.types.str;
              description = "Subdirectory name under /run/hydrix-secrets/<vm>/ for this secret type.";
            };
            split = lib.mkOption {
              type = lib.types.nullOr (lib.types.submodule {
                options = {
                  prefix = lib.mkOption {
                    type = lib.types.str;
                    default = "";
                  };
                  suffix = lib.mkOption {
                    type = lib.types.str;
                    default = "";
                  };
                  pattern = lib.mkOption {
                    type = lib.types.str;
                    default = "[a-z0-9-]+";
                    description = "Extended regex a key must match in full; other keys are skipped with a warning.";
                  };
                };
              });
              default = null;
              description = ''
                Split mode (keys = {}): every top-level key of the decrypted file becomes its own
                file, <prefix><key><suffix>, holding the key's value. Keys are read at runtime, so
                adding one needs no Nix change. Files of removed keys are deleted.
              '';
            };
          };
        });
        default = {};
        description = ''
          Declarative sops secret files. Each enabled entry with a non-null file becomes
          a hydrix-sops-decrypt-<name>.service and can be provisioned into VMs by listing
          the name in hydrix.microvmHost.vms.<vmname>.secrets.
        '';
      };

      wifi = {
        enable = lib.mkEnableOption "WiFi credential provisioning to router VM";
      };

      wifiSecretsFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to the encrypted wifi.yaml file in your hydrix-config repo.
          Set this in your machine config: hydrix.secrets.wifiSecretsFile = ../secrets/wifi.yaml;
          hydrix wifi creates it on its first save; hydrix secrets migrate wifi migrates an old
          modules/wifi.nix network list into it.
        '';
      };

      exitNodesFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to the encrypted exit-nodes.yaml in your hydrix-config repo: the WireGuard exit
          node pool, one key per node (its name, [a-z0-9-], at most 12 characters) with the
          conf text as its value. hydrix vpn import, add, remove and rename edit it; the router
          gets every node as /mnt/vm-secrets/exit-nodes/wg-<node>.conf and brings a node up
          while a network is routed through it (hydrix.router.vpn.mullvad.assign, or
          shard router vpn <network> <node>). Set it in your machine config:
          hydrix.secrets.exitNodesFile = ../secrets/exit-nodes.yaml; and add "exit-nodes" to
          the router's secrets (hydrix.microvmHost.byName.router.secrets).
        '';
      };

      userPasswordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Path to the sops-encrypted passwords.yaml file in your hydrix-config repo holding
          per-machine (<serial>) and default host user password hashes (never in plaintext in git
          or the Nix store). Used by hydrix-install on reinstalls to restore /etc/shadow
          automatically once the master key is unlocked. Update anytime with:
          hydrix secrets sync-password.
        '';
      };
    };

    # =========================================================================
    # COLORSCHEME INHERITANCE (VMs)
    # =========================================================================

    colorschemeInheritance = lib.mkOption {
      type = lib.types.enum ["full" "dynamic" "none"];
      default = "dynamic";
      description = ''
        VM color inheritance mode:
        - full: All colors from host
        - dynamic: Host background, VM text colors (default)
        - none: VM uses own colorscheme
      '';
    };

    vmColors = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable VM color inheritance mode";
      };

      hostColorscheme = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Build-time colorscheme name for VM inheritance. When vmColors.enable is true
          and this is non-null, VMs use this colorscheme for Stylix theming and the
          Alacritty background color instead of their own colorscheme. Set in flake.nix
          by extracting the host machine's hydrix.colorscheme.
          Consumed by: theming/programs/alacritty.nix,
                       theming/graphical/scripts.nix,
                       theming/graphical/stylix.nix.
        '';
      };
    };

    # =========================================================================
    # VM OPTIONS (for backwards compatibility)
    # =========================================================================

    vm = {
      user = lib.mkOption {
        type = lib.types.str;
        default = cfg.username;
        readOnly = true;
        description = "Alias for hydrix.username";
      };
    };
  };

  config = lib.mkMerge [
    # Assertions - validate configuration options
    {
      assertions = [
        # Username validation
        {
          assertion = cfg.username != "";
          message = "hydrix.username cannot be empty";
        }
        {
          assertion = builtins.match "[a-z_][a-z0-9_-]*" cfg.username != null;
          message = "hydrix.username '${cfg.username}' is invalid: must be lowercase alphanumeric with underscore/hyphen, starting with letter or underscore";
        }

        # Hostname validation (RFC 1123)
        {
          assertion = cfg.hostname != "";
          message = "hydrix.hostname cannot be empty";
        }
        {
          assertion = builtins.match "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?" cfg.hostname != null;
          message = "hydrix.hostname '${cfg.hostname}' is invalid: must be lowercase alphanumeric with hyphens, 1-63 chars, start/end with alphanumeric";
        }

        # Colorscheme validation (checks user dir first, then framework)
        {
          assertion = colorschemeExists cfg.colorscheme;
          message = "hydrix.colorscheme '${cfg.colorscheme}' not found (checked user and framework colorschemes/)";
        }

        # WiFi PCI address format (XX:XX.X)
        {
          assertion =
            cfg.hardware.vfio.wifiPciAddress
            == ""
            || builtins.match "[0-9a-fA-F]{2}:[0-9a-fA-F]{2}\\.[0-9a-fA-F]" cfg.hardware.vfio.wifiPciAddress != null;
          message = "hydrix.hardware.vfio.wifiPciAddress '${cfg.hardware.vfio.wifiPciAddress}' is invalid: must be in format XX:XX.X (e.g., 00:14.3)";
        }

        # Graphical colorscheme validation (if graphical enabled)
        {
          assertion = !cfg.graphical.enable || colorschemeExists cfg.graphical.colorscheme;
          message = "hydrix.graphical.colorscheme '${cfg.graphical.colorscheme}' not found (checked user and framework colorschemes/)";
        }
      ];
    }

    # Apply hostname
    {
      networking.hostName = lib.mkDefault cfg.hostname;
    }
  ];
}
