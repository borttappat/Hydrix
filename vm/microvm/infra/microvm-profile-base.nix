# MicroVM Base Module - Shared configuration for all Hydrix microVMs
#
# This module provides the common foundation for microVM-based VMs:
# - QEMU hypervisor with vsock support
# - virtiofs for shared /nix/store
# - 9p vm-config share (live-switch store registration)
# - TAP networking for bridge attachment
# - waypipe for seamless app forwarding to host
# - Full graphical stack (Stylix theming, HM programs, fonts, colors)
#
# The graphical modules handle VM vs host differences internally via hydrix.isHost
# (mod key adjusted, xsession adapted for VMs).
# Graphical is enabled by default (opt-out with hydrix.graphical.enable = false).
#
{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}: let
  vmName = config.hydrix.vm.storeName;
  vmCollectInterval = config.hydrix.vmMetrics.vmCollectInterval;
  reclaim = config.hydrix.microvm.memoryReclaim;
  # Order free page reporting starts at (the kernel's own when not set).
  reportOrder =
    if reclaim.reportingOrder != null
    then reclaim.reportingOrder
    else 9;

  # Compiled metrics server, zero shell/binary execs at runtime.
  # Reads /proc directly; serves snapshot over vsock:14501.
  # Source lives alongside this file as vm-metrics.c.
  metricsServerBin =
    pkgs.runCommand "vm-metrics-server" {
      nativeBuildInputs = [pkgs.gcc];
    } ''
      mkdir -p $out/bin
      gcc -O2 -o $out/bin/vm-metrics-server ${./vm-metrics.c} -lpthread
    '';

  # Compiled staging server: one persistent process instead of a fork-per-
  # connection socat listener. `list`/`dev` (the commands the bar's periodic
  # sync poll actually hits) answer directly via opendir/stat, no process
  # ever forked for those. Source lives alongside this file as
  # vm-staging-server.c.
  stagingServerBin =
    pkgs.runCommand "vm-staging-server" {
      nativeBuildInputs = [pkgs.gcc];
    } ''
      mkdir -p $out/bin
      gcc -O2 -o $out/bin/vm-staging-server ${./vm-staging-server.c}
    '';
in {
  imports = [
    ../../options.nix
    # Whole-USB-device passthrough target (opt-in, meta.nix usbPassthrough)
    ../usb-passthrough.nix
    # Docker, opt-in (docker.enable), its data on a volume or inside the encrypted home
    ../docker.nix
    # Writable store layer: a cache until purge, or wiped each boot (persistence.storeCache)
    ../store-cache.nix
    # The store share (host or tier store): overlay lower, tierSystem, tierHost
    ../store.nix
    # Base system modules
    ../../common/users-vm.nix
    ../../../host/base/networking.nix

    # Core system (X11, fish shell, essential packages)
    ../../../shared/core

    # Graphical stack (Stylix theming, HM programs, fonts, colors)
    # Sub-modules handle VM differences internally (hydrix.isHost)
    ../../../theming/graphical

    # waypipe display mode handler (vsock:14509)
    ../../display/waypipe-vm.nix

    # vm-dev, vm-sync scripts (shared with libvirt VMs)
    ../../dev/vm-dev.nix

    # Auto-import packages from profiles/<vmType>/packages/
    ../auto-include.nix

    # Files transfer agent (vsock 14506) for host-orchestrated encrypted file ops
    ../../dev/files-agent.nix

    # Live NixOS switch via vsock:14504 (shard switch)
    ./vm-switch.nix

    # hydrix.microvm.* option declarations (also imported standalone by
    # hydrix.lib.mkVM for libvirt/disk-image builds, see that file's header).
    ./microvm-profile-options.nix
  ];

  # hydrix.vm.storeName and hydrix.vm.hostname are declared in vm/options.nix
  # (applies to all VMs via commonModules). Only microVM-specific options here.

  config = {
    # Drive networking.hostName from hydrix.vm.hostname so user profiles can override
    # with a plain assignment. Priority 500: beats lib.mkDefault (1000) from networking.nix
    # but loses to plain user assignments (priority 100).
    networking.hostName = lib.mkOverride 500 config.hydrix.vm.hostname;

    # MicroVMs get full graphical theming by default (opt-out with graphical.enable = false)
    hydrix.graphical.enable = lib.mkDefault true;

    # ===== sudo password (Part B, vm/common/users-vm.nix) =====
    # Login is autologin; sudo needs the user's password, first match wins:
    #   1. this machine's hydrix.microvmHost.byName.<vm>.sudoPassword (hash or followHost),
    #      delivered by the host at each start: /mnt/vm-secrets/sudo/hash (root-only here)
    #   2. this VM config's hydrix.user.hashedPassword (in the build: every process in the VM
    #      can read it from the store, so only a strong password holds against cracking)
    #   3. the machine's sudoPasswordDefault: /mnt/vm-secrets/sudo/default-hash
    #   none: the account stays locked, no sudo (autologin and the host's vsock control stay).
    # The VM's /etc is rebuilt every boot, so nothing from an earlier boot remains.
    hydrix.vm.sudoPasswordFromHost = lib.mkDefault true;
    systemd.services.hydrix-sudo-password = lib.mkIf config.hydrix.vm.sudoPasswordFromHost {
      description = "Set the VM user's sudo password (from the host or this VM's config)";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target"];
      unitConfig.RequiresMountsFor = "/mnt/vm-secrets";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [pkgs.shadow pkgs.getent];
      script = ''
        user=${config.hydrix.username}
        # A crypt(3) hash ($id$...) from a regular file; anything else counts as none.
        read_hash() {
          [ -f "$1" ] && [ ! -L "$1" ] || return 1
          local h
          h=$(head -c 512 "$1" | head -n 1)
          [[ "$h" =~ ^\$[0-9a-z]+\$[A-Za-z0-9./$=,-]+$ ]] || return 1
          printf '%s' "$h"
        }
        if hash=$(read_hash /mnt/vm-secrets/sudo/hash); then
          usermod -p "$hash" "$user"
          echo "sudo password for $user: this machine's (host-delivered)"
        elif [ "$(getent shadow "$user" | cut -d: -f2)" != "!" ]; then
          echo "sudo password for $user: this VM's config"
        elif hash=$(read_hash /mnt/vm-secrets/sudo/default-hash); then
          usermod -p "$hash" "$user"
          echo "sudo password for $user: the machine default (host-delivered)"
        else
          echo "No sudo password for $user: sudo is disabled (set hydrix.microvmHost.byName.<vm>.sudoPassword on the host)"
        fi
      '';
    };
    # Logs without root: the user reads the journal through its group, not sudo.
    users.users.${config.hydrix.username}.extraGroups = ["systemd-journal"];

    # ===== MicroVMs run headless =====
    # Disable X server and display manager to avoid pulling in GDM/lightdm
    services.xserver.enable = lib.mkForce false;
    services.displayManager.autoLogin.enable = lib.mkForce false;

    # Software rendering (mesa/llvmpipe) for GPU-accelerated apps like alacritty
    hardware.graphics.enable = true;

    # ===== Disable host-centric graphical services for microVMs =====
    # The graphical stack is imported for theming/fonts/alacritty config, but
    # xsession is host/libvirt-VM specific and wastes CPU in headless
    # waypipe-forwarded microVMs. (The notification daemon needs no override:
    # swaync is gated on hydrix.hyprland.enable, which microVMs leave off.)
    home-manager.users.${config.hydrix.username} = {
      xsession.enable = lib.mkForce false;
    };

    # ===== Audio stack follows hydrix.microvm.audio.enable =====
    # shared/core/audio.nix enables the full pipewire/wireplumber/rtkit stack
    # by default (mkDefault true) for every system. When this VM forwards no
    # audio at all, there's no hardware and nothing to forward to, so tie the
    # daemons themselves to the same option instead of leaving them running.
    services.pipewire.enable = lib.mkForce config.hydrix.microvm.audio.enable;
    services.pipewire.wireplumber.enable = lib.mkForce config.hydrix.microvm.audio.enable;
    services.pipewire.alsa.enable = lib.mkForce config.hydrix.microvm.audio.enable;
    services.pipewire.pulse.enable = lib.mkForce config.hydrix.microvm.audio.enable;
    security.rtkit.enable = lib.mkForce config.hydrix.microvm.audio.enable;

    # ===== MicroVM Configuration =====
    microvm = {
      # QEMU hypervisor - most feature-complete (vsock, graphics, virtiofs)
      hypervisor = "qemu";

      # Lighter than "pc" - verified booting clean on a stock kernel.
      qemu.machine = lib.mkDefault "microvm";

      # Use squashfs for store disk when not sharing host store
      # When shareStore is enabled, this is ignored (no store disk built)
      storeDiskType = "squashfs";

      # Enable writable store overlay for Home Manager activation
      # microvm.nix detects /nix/.ro-store share and creates the overlay automatically
      writableStoreOverlay = "/nix/.rw-store";

      # Resources (configurable via options)
      vcpu = config.hydrix.microvm.vcpu;
      mem = config.hydrix.microvm.mem;

      # ===== Memory ballooning =====
      # Allows host to reclaim unused guest memory dynamically
      balloon = true;
      deflateOnOOM = true; # Give memory back to guest if it's running low

      # ===== Virtiofs tuning =====
      # Default spawns `nproc` threads per share, wasteful when idle
      virtiofsd.threadPoolSize = 2;
      # Cache mode per share (microvm.shares.*.cache, default "auto": the guest revalidates
      # attributes with the host, keeping mutable shares such as the repo views coherent).
      # No global --cache here: virtiofsd takes the last one, which would override the store
      # share's hydrix.microvm.storeCache.

      # Disable graphics for headless operation (serial console only)
      graphics.enable = false;

      # Force headless mode - override any VGA/display settings
      qemu.extraArgs = [
        "-vga"
        "none"
        "-display"
        "none"
      ];

      # ===== Shared Filesystems =====
      shares =
        [
          # VM config directory: carries .switch-reg, the nix DB dump of a new
          # closure that vm-switch loads before a live switch (shard -r/-w).
          {
            tag = "vm-config";
            source = config.hydrix.microvm.configPath;
            mountPoint = "/mnt/vm-config";
            proto = "9p";
            readOnly = true;
          }
          # Host secrets directory, always mounted; host pre-creates for all enabled VMs.
          # Empty when no secrets are provisioned (vms.<name>.secrets = [] in machine config).
          # VM-side provisioning service checks for file existence before copying.
          {
            tag = "vm-secrets";
            source = "/run/hydrix-secrets/${vmName}";
            mountPoint = "/mnt/vm-secrets";
            proto = "virtiofs";
            readOnly = true;
          }
        ]
        ++ lib.mapAttrsToList (name: r: {
          tag = "repo-${name}";
          source = "/run/hydrix-repos/${vmName}/${name}";
          mountPoint = r.path;
          proto = "virtiofs";
          inherit (r) readOnly;
          extraArgs = lib.optionals (!r.readOnly) config.hydrix.microvm.writableShareArgs;
        })
        config.hydrix.microvm.hostRepos;

      # ===== Persistent Volumes =====
      # Home directory persistence (optional)
      # Store overlay for nix builds (always when shareStore enabled)
      volumes =
        lib.optionals config.hydrix.microvm.persistence.enable (
          let
            encEnabled = config.hydrix.microvm.encryption.enable;
            homeVolume =
              if encEnabled
              then {
                image = "/dev/mapper/vm-${vmName}-home";
                mountPoint = "/home";
                size = config.hydrix.microvm.persistence.homeSize;
                autoCreate = false;
              }
              else {
                image = config.hydrix.microvm.persistence.volumePath;
                mountPoint = "/home";
                size = config.hydrix.microvm.persistence.homeSize;
                autoCreate = true;
              };
          in
            [homeVolume]
            ++ map (vol: {
              image = "/var/lib/microvms/${config.hydrix.vm.storeName}/${vol.name}.qcow2";
              mountPoint = vol.mountPoint;
              size = vol.size;
              autoCreate = true;
            })
            config.hydrix.microvm.persistence.extraVolumes
        )
        # Persistent store overlay for nix builds (thin-provisioned, starts near 0)
        ++ lib.optionals config.hydrix.microvm.shareStore [
          {
            image = "/var/lib/microvms/${config.hydrix.vm.storeName}/nix-overlay.qcow2";
            mountPoint = "/nix/.rw-store";
            size = config.hydrix.microvm.persistence.storeOverlaySize;
            autoCreate = true;
          }
        ];

      # ===== Network Interface =====
      # TAP interface for bridge attachment (max 15 chars on Linux)
      interfaces = [
        {
          type = "tap";
          id = config.hydrix.microvm.tapId;
          # MAC generated from hostname for consistency
          mac = "02:00:00:00:00:${lib.substring 0 2 (builtins.hashString "md5" vmName)}";
        }
      ];

      # ===== Vsock for waypipe/host communication =====
      vsock = {
        cid = config.hydrix.microvm.vsockCid;
      };

      # ===== Kernel =====
      # Use the default kernel (from boot.kernelPackages)
      # Don't override - let it match the initrd modules
    };

    # ===== Nix store settings for microVMs =====
    # - auto-optimise-store is incompatible with writableStoreOverlay.
    # - nix.gc.automatic stays off so a weekly timer doesn't walk the read-only
    #   virtiofs lower layer; instead min-free/max-free trigger GC on demand when
    #   nix-overlay.qcow2 fills up, and a 256 MiB gc-reserved-space file ensures
    #   SQLite (/nix/var/nix/db) always has room to commit `nix-store --gc` even
    #   if a large build fills the overlay to 100%.
    nix.settings = let
      overlayBytes = config.hydrix.microvm.persistence.storeOverlaySize * 1024 * 1024;
    in {
      auto-optimise-store = lib.mkForce false;
      min-free = lib.mkDefault (lib.min (2 * 1024 * 1024 * 1024) (overlayBytes / 5));
      max-free = lib.mkDefault (lib.min (6 * 1024 * 1024 * 1024) (overlayBytes / 2));
      gc-reserved-space = lib.mkDefault (256 * 1024 * 1024);
    };
    nix.gc.automatic = lib.mkForce false;

    # ===== System switching =====
    # Keep system.switch.enable for potential future use
    microvm.optimize.enable = false;
    system.switch.enable = true;

    # ===== MicroVMs run headless =====
    # GUI apps are forwarded to host via waypipe
    # No local graphical environment needed

    # ===== VM Metrics Server for the Host Bar =====
    # Pre-collects metrics every vmCollectInterval seconds into a snapshot file.
    # The vsock handler (port 14501) serves the snapshot instantly for "all" queries.
    # Individual commands remain on-demand for hydrix-monitor compatibility.
    # Host reads snapshot via: echo "all" | socat - VSOCK-CONNECT:CID:14501
    systemd.services.vm-metrics = {
      description = "VM metrics server for the host bar";
      wantedBy = ["multi-user.target"];
      after = ["network.target"];

      serviceConfig = {
        Type = "simple";
        ExecStart = "${metricsServerBin}/bin/vm-metrics-server --serve ${toString vmCollectInterval}";
        Environment = ["HOME=/home/${config.hydrix.username}"];
        Restart = "always";
        RestartSec = 5;
      };
    };

    # ===== Returning idle memory to the host =====
    # Each pass reclaims part of the cold file cache (memory.reclaim on the root
    # cgroup; no swap here, so only cache and slab go). Free page reporting hands
    # the freed pages to QEMU, which releases them on the host.
    systemd.services.hydrix-memory-reclaim = lib.mkIf reclaim.enable {
      description = "Return cold page cache to the host";
      wantedBy = ["multi-user.target"];
      serviceConfig = {
        Type = "simple";
        Nice = 19;
        Restart = "always";
        RestartSec = 5;
        ExecStart = pkgs.writeShellScript "hydrix-memory-reclaim" ''
          # read -t on a pipe nobody writes to: a fork-free sleep.
          exec {tick}<> <(:)
          # Free memory (KB) in blocks below the reporting order, into $small.
          count_small() {
            small=0
            while read -r -a f; do
              for ((i = 0; i < ${toString reportOrder}; i++)); do
                small=$((small + ''${f[4 + i]:-0} * (4 << i)))
              done
            done < /proc/buddyinfo
          }
          last_compact=0
          compact_wait=0
          while true; do
            read -rt ${toString reclaim.intervalSec} -u "$tick" || true
            inactive=0
            while read -r key val _; do
              if [ "$key" = "Inactive(file):" ]; then inactive=$val; break; fi
            done < /proc/meminfo
            amount=$((inactive * ${toString reclaim.percent} / 100))
            # Under 64MB is not worth a pass. EAGAIN when it reclaimed less than
            # asked: fine, next pass.
            if [ "$amount" -ge 65536 ]; then
              { echo "''${amount}K" > /sys/fs/cgroup/memory.reclaim; } 2>/dev/null || true
            fi
            ${lib.optionalString (reclaim.compactMinMb != null) ''
            # Free memory in blocks below the reporting order never reaches the
            # host: freed program memory comes back in 4-64KB pieces (more so with
            # page_alloc.shuffle), measured 1.1GB of 6.9GB free in config.
            # Compaction merges them into reportable blocks.
            # A pass that leaves it over compactMinMb (a busy Firefox needed two,
            # 2453MB then 1377MB) is retried after compactRetrySec, not the full
            # compactIntervalSec.
            [ $((SECONDS - last_compact)) -ge "$compact_wait" ] || continue
            count_small
            if [ "$small" -ge $((${toString reclaim.compactMinMb} * 1024)) ]; then
              before=$small
              echo 1 > /proc/sys/vm/compact_memory 2>/dev/null || true
              last_compact=$SECONDS
              count_small
              if [ "$small" -ge $((${toString reclaim.compactMinMb} * 1024)) ]; then
                compact_wait=${toString reclaim.compactRetrySec}
              else
                compact_wait=${toString reclaim.compactIntervalSec}
              fi
              echo "compacted: $((before / 1024))MB -> $((small / 1024))MB free in blocks too small to report, next check in ''${compact_wait}s"
            fi
          ''}
          done
        '';
      };
    };
    # ===== VM Staging Server for Host Package Sync =====
    # Persistent no-fork vsock server (port 14502). Host queries via:
    #   echo "list" | socat - VSOCK-CONNECT:CID:14502
    #   echo "get <pkg>" | socat - VSOCK-CONNECT:CID:14502 | tar xf -
    # See vm-staging-server.c - one process instead of fork-per-connection,
    # since `list` is hit every 120s by the bar's sync poll across every
    # running VM (same fork/exec-avoidance rationale as router-stats-server).
    systemd.services.vm-staging = {
      description = "VM staging server for host package sync";
      wantedBy = ["multi-user.target"];
      after = ["network.target"];
      # `get` execs tar by name; the default unit PATH has coreutils but no tar
      path = [pkgs.gnutar];

      serviceConfig = {
        Type = "simple";
        ExecStart = "${stagingServerBin}/bin/vm-staging-server /home/${config.hydrix.username}/staging /home/${config.hydrix.username}/dev/packages ${vmName} ${config.hydrix.vmType}";
        Restart = "always";
        RestartSec = 5;
      };
    };

    # ===== VM Background Color Server =====
    # Receives host background hex via vsock. Generates a full alacritty TOML
    # (host bg + VM text colors from /etc/hydrix-colorscheme.json) to the single
    # import file colors-runtime.toml. Same format as write-alacritty-colors.
    systemd.services.vm-colorscheme = {
      description = "VM background color server (vsock)";
      wantedBy = ["multi-user.target"];
      after = ["network.target"];

      serviceConfig = {
        Type = "simple";
        ExecStart = let
          server = pkgs.writeShellScript "vm-bg-server" ''
            while true; do
              ${pkgs.socat}/bin/socat VSOCK-LISTEN:14503,reuseaddr,fork EXEC:"${handler}",nofork
            done
          '';
          handler = pkgs.writeShellScript "vm-bg-handler" ''
            USERNAME="${config.hydrix.username}"
            RUNTIME_TOML="/home/$USERNAME/.config/alacritty/colors-runtime.toml"
            VM_COLORS="/etc/hydrix-colorscheme.json"

            BG_HEX=$(${pkgs.coreutils}/bin/cat | ${pkgs.coreutils}/bin/tr -d '\n\r ')

            if ! echo "$BG_HEX" | ${pkgs.gnugrep}/bin/grep -qE '^#[0-9a-fA-F]{6}$'; then
              echo "ERROR: expected #RRGGBB, got: $BG_HEX"
              exit 1
            fi

            if [ ! -f "$VM_COLORS" ]; then
              echo "ERROR: no $VM_COLORS"
              exit 1
            fi

            # Generate full TOML: host background + VM text colors
            ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$RUNTIME_TOML")"
            ${pkgs.jq}/bin/jq -r --arg bg "$BG_HEX" '
              "[colors.primary]\n" +
              "background = \"" + $bg + "\"\n" +
              "foreground = \"" + (.special.foreground // .colors.color7) + "\"\n\n" +
              "[colors.normal]\n" +
              "black = \"" + .colors.color0 + "\"\n" +
              "red = \"" + .colors.color1 + "\"\n" +
              "green = \"" + .colors.color2 + "\"\n" +
              "yellow = \"" + .colors.color3 + "\"\n" +
              "blue = \"" + .colors.color4 + "\"\n" +
              "magenta = \"" + .colors.color5 + "\"\n" +
              "cyan = \"" + .colors.color6 + "\"\n" +
              "white = \"" + .colors.color7 + "\"\n\n" +
              "[colors.bright]\n" +
              "black = \"" + .colors.color8 + "\"\n" +
              "red = \"" + (.colors.color9 // .colors.color1) + "\"\n" +
              "green = \"" + (.colors.color10 // .colors.color2) + "\"\n" +
              "yellow = \"" + (.colors.color11 // .colors.color3) + "\"\n" +
              "blue = \"" + (.colors.color12 // .colors.color4) + "\"\n" +
              "magenta = \"" + (.colors.color13 // .colors.color5) + "\"\n" +
              "cyan = \"" + (.colors.color14 // .colors.color6) + "\"\n" +
              "white = \"" + (.colors.color15 // .colors.color7) + "\"" +
              ${import ../../../theming/programs/alacritty-runtime-colors.nix "$bg"}
            ' "$VM_COLORS" > "$RUNTIME_TOML.tmp"
            ${pkgs.coreutils}/bin/mv "$RUNTIME_TOML.tmp" "$RUNTIME_TOML"
            ${pkgs.coreutils}/bin/chown $USERNAME:users "$RUNTIME_TOML"

            # Signal running alacritty instances to reload
            ${pkgs.procps}/bin/pkill -USR1 alacritty 2>/dev/null || true

            # Refresh colors for other apps (GTK, alacritty, etc.)
            # refresh-colors reads ~/.cache/wal (written above from the pushed colors) and
            # reloads all color-aware apps.
            REFRESH="/run/current-system/sw/bin/refresh-colors"
            if [ -x "$REFRESH" ]; then
              UID_NUM=$(${pkgs.coreutils}/bin/id -u "$USERNAME" 2>/dev/null || echo 1000)
              ${pkgs.sudo}/bin/sudo -u "$USERNAME" \
                HOME="/home/$USERNAME" \
                DISPLAY=:100 \
                XDG_RUNTIME_DIR="/run/user/$UID_NUM" \
                DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$UID_NUM/bus" \
                PATH="/run/current-system/sw/bin:/etc/profiles/per-user/$USERNAME/bin:/nix/var/nix/profiles/default/bin" \
                "$REFRESH" 2>/dev/null &
            fi

            echo "OK: bg=$BG_HEX"
          '';
        in
          server;
        Restart = "always";
        RestartSec = 5;
      };
    };

    # ===== Kernel modules =====
    # Force virtio modules into initrd (required for store disk)
    boot.initrd.kernelModules = [
      "virtio_blk"
      "virtio_pci"
      "virtio_scsi" # Added for SCSI controller support on q35
      "virtio_mmio"
      "squashfs"
    ];
    # Also load in real system for udev detection after switch-root
    boot.kernelModules = [
      "virtio_blk"
      "virtio_pci"
      "virtio_rng"
      "vmw_vsock_virtio_transport" # vsock for waypipe/host communication
    ];

    # Entropy settings
    boot.kernelParams =
      [
        "random.trust_cpu=on"
        "rng_core.default_quality=1000"
      ]
      # Report smaller free blocks to the host (memoryReclaim above).
      ++ lib.optional (reclaim.enable && reclaim.reportingOrder != null)
      "page_reporting.page_reporting_order=${toString reclaim.reportingOrder}";

    # ===== Networking =====
    # Derive staticIp from vmSubnet + the VM's own CID if not explicitly set.
    # vmSubnet is always set from meta.nix via hydrix.networking.vmSubnet = meta.subnet.
    # Using the CID (already globally unique) as the last octet, rather than a flat
    # ".10", means VMs that intentionally share one subnet (pentest + its task slots)
    # each get a distinct address instead of colliding on the same static IP.
    hydrix.microvm.staticIp = lib.mkDefault (
      let
        subnet = config.hydrix.networking.vmSubnet;
      in
        if subnet != ""
        then "${subnet}.${toString config.hydrix.microvm.vsockCid}"
        else null
    );

    networking.useDHCP = lib.mkDefault (config.hydrix.microvm.staticIp == null);
    networking.networkmanager.enable = lib.mkForce false;

    # Static IP configuration (when staticIp is set)
    systemd.network = lib.mkIf (config.hydrix.microvm.staticIp != null) (let
      ip = config.hydrix.microvm.staticIp;
      gw = "${lib.concatStringsSep "." (lib.take 3 (lib.splitString "." ip))}.253";
    in {
      enable = true;
      networks."10-primary" = {
        matchConfig.MACAddress = (lib.head config.microvm.interfaces).mac;
        address = ["${ip}/24"];
        gateway = [gw];
        dns = [gw];
        linkConfig.RequiredForOnline = "routable";
      };
    });
    nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";

    # ===== Nix Store Overlay (for shareStore) =====
    # When shareStore is enabled, virtiofs mounts at /nix/.ro-store
    # microvm.nix detects this and automatically creates an overlay at /nix/store
    # using writableStoreOverlay for the upper layer. No manual config needed.

    # ===== Host store as binary cache =====
    # Disabled for initial testing - VM uses its own /nix/store from closure
    # TODO: Re-enable once 9p/virtiofs sharing is working
    # systemd.services.host-store-cache = { ... };

    # vm-dev, vm-sync, vm-dev-add-github, mvm-sync provided by ../vm/vm-dev.nix

    # ===== Home Manager mount dependency =====
    # When using persistent home, Home Manager must wait for /home to be mounted
    # Otherwise configs are written to tmpfs and lost when the qcow2 volume mounts
    systemd.services."home-manager-${config.hydrix.username}" = lib.mkIf config.hydrix.microvm.persistence.enable {
      after = ["home.mount"];
      requires = ["home.mount"];

      # CRITICAL: Don't restart/stop during switch-to-configuration
      # HM activation isn't idempotent - re-running on an already-activated home fails
      # The initial boot activation is sufficient; config changes don't need re-activation
      restartIfChanged = false;
      stopIfChanged = false;
    };

    # ===== Dev environment initialization =====
    # Creates ~/dev/packages/ and ~/staging/ directories with proper structure
    # Also creates legacy ~/dev/flake.nix for backward compatibility
    systemd.services.hydrix-dev-init = lib.mkIf config.hydrix.microvm.persistence.enable {
      description = "Initialize dev environment directories";
      wantedBy = ["multi-user.target"];
      after = ["home.mount"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        User = config.hydrix.username;
      };
      script = ''
                # Create dev and staging directories
                mkdir -p "$HOME/dev/packages"
                mkdir -p "$HOME/staging"

                # Legacy flake for backward compatibility
                DEV_DIR="$HOME/dev"

                # Only create legacy flake if not exists
                if [ ! -f "$DEV_DIR/flake.nix" ]; then
                  cat > "$DEV_DIR/flake.nix" << 'EOF'
        {
          description = "VM dev environment - test packages here";

          inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

          outputs = { self, nixpkgs }:
            let
              system = "x86_64-linux";
              pkgs = nixpkgs.legacyPackages.''${system};
            in {
              # Individual packages - run with: nix run .#<name>
              packages.''${system} = {
                # === ADD PACKAGES TO TEST BELOW ===
                # zellij = pkgs.zellij;
              };

              # Dev shell - enter with: nix develop
              devShells.''${system}.default = pkgs.mkShell {
                packages = builtins.attrValues self.packages.''${system};
                shellHook = '''
                  echo "Dev environment loaded"
                  echo "Packages available in this shell"
                ''';
              };
            };
        }
        EOF

                  # Initialize lock file
                  cd "$DEV_DIR" && ${pkgs.nix}/bin/nix flake update 2>/dev/null || true

                  echo "Created $DEV_DIR/flake.nix"
                fi

                echo "Dev directories initialized: ~/dev/packages/ ~/staging/"
      '';
    };

    # ===== GitHub SSH key provisioning =====
    # Always runs, checks for file existence before copying.
    # Keys are only present when vms.<name>.secrets includes "github" in machine config.
    systemd.services.hydrix-secrets-provision = {
      description = "Provision GitHub SSH key from host secrets";
      wantedBy = ["multi-user.target"];
      after = ["local-fs.target"] ++ lib.optionals config.hydrix.microvm.persistence.enable ["home.mount"];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      path = [pkgs.coreutils pkgs.openssh];
      script = ''
        USER_HOME="/home/${config.hydrix.username}"
        SSH_DIR="$USER_HOME/.ssh"
        SECRETS_DIR="/mnt/vm-secrets/ssh"

        MARKER="$SSH_DIR/.hydrix-provisioned"

        # The key is only kept while the host provides it: once "github" is gone from this
        # VM's secrets, remove what an earlier boot provisioned (never other keys).
        if [ ! -f "$SECRETS_DIR/id_ed25519" ]; then
          if [ -f "$MARKER" ]; then
            rm -f "$SSH_DIR/id_ed25519" "$SSH_DIR/id_ed25519.pub" "$MARKER"
            echo "GitHub key no longer provided, removed the provisioned copy"
          fi
          exit 0
        fi

        # Create .ssh directory with correct permissions
        mkdir -p "$SSH_DIR"
        chmod 700 "$SSH_DIR"
        chown ${config.hydrix.username}:users "$SSH_DIR"

        # Copy private key
        if [ -f "$SECRETS_DIR/id_ed25519" ]; then
          cp "$SECRETS_DIR/id_ed25519" "$SSH_DIR/id_ed25519"
          chmod 600 "$SSH_DIR/id_ed25519"
          chown ${config.hydrix.username}:users "$SSH_DIR/id_ed25519"
          : > "$MARKER"
          chown ${config.hydrix.username}:users "$MARKER"
          echo "GitHub private key provisioned"
        else
          echo "Warning: GitHub private key not found"
        fi

        # Copy public key
        if [ -f "$SECRETS_DIR/id_ed25519.pub" ]; then
          cp "$SECRETS_DIR/id_ed25519.pub" "$SSH_DIR/id_ed25519.pub"
          chmod 644 "$SSH_DIR/id_ed25519.pub"
          chown ${config.hydrix.username}:users "$SSH_DIR/id_ed25519.pub"
          echo "GitHub public key provisioned"
        fi

        # Add github.com to known_hosts if not already present
        KNOWN_HOSTS="$SSH_DIR/known_hosts"
        if [ ! -f "$KNOWN_HOSTS" ] || ! grep -q "github.com" "$KNOWN_HOSTS" 2>/dev/null; then
          # Fetch GitHub's SSH key fingerprints
          ssh-keyscan -t ed25519,rsa github.com >> "$KNOWN_HOSTS" 2>/dev/null || true
          chmod 644 "$KNOWN_HOSTS"
          chown ${config.hydrix.username}:users "$KNOWN_HOSTS"
          echo "Added github.com to known_hosts"
        fi
      '';
    };
  };
}
