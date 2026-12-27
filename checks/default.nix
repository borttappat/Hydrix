# Evaluation checks (`nix flake check`): each one evaluates systems to their derivations,
# never builds them, and fails when one stops evaluating.
#
#   template  the config skeleton as the installer fills it in: host, a profile VM, router;
#             its placeholders are exactly the ones the installer substitutes
#   minimal   an existing system brought in through mkFlake's hosts, without directories
#   layers    layers/<name>.nix reach the systems they are for, and only those
#   forked    a config's local/<component>/ replaces Hydrix's component
#   binds     the template sets no old-style bind list; no two default binds share keys
{
  self,
  inputs,
  pkgs,
}: let
  inherit (pkgs) lib;

  # The derivation paths, without depending on them: only evaluation is checked.
  evalCheck = name: systems:
    pkgs.writeText "hydrix-check-${name}"
    (lib.concatMapStringsSep "\n" (s: builtins.unsafeDiscardStringContext s.config.system.build.toplevel.drvPath) systems);

  # ── template ───────────────────────────────────────────────────────────────
  templateDir = ../templates/user-config;
  serial = "check";
  fill = subs: text: builtins.replaceStrings (builtins.attrNames subs) (builtins.attrValues subs) text;

  # machines/<serial>-hardware.nix: the installer appends the template block to the hardware
  # scan. Disko off: Hydrix has no disko input to evaluate it with.
  hardware = builtins.toFile "${serial}-hardware.nix" ''
    { config, lib, modulesPath, ... }: {
      imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];
      fileSystems."/" = { device = "/dev/disk/by-label/nixos"; fsType = "btrfs"; };
      fileSystems."/boot" = { device = "/dev/disk/by-label/boot"; fsType = "vfat"; };
      nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
    ${fill {
      "@DISKO_ENABLE@" = "false";
      "@DEVICE@" = "/dev/nvme0n1";
      "@SWAP_SIZE@" = "16G";
      "@LAYOUT@" = "full-disk-luks";
      "@EFI_PARTITION@" = "";
      "@NIXOS_PARTITION@" = "";
      "@VFIO_ENABLE@" = "true";
      "@WIFI_PCI_ID@" = "8086:0000";
      "@WIFI_DRIVERS@" = "";
      "@WIFI_PCI_ADDRESS@" = "00:14.3";
      "@GRUB_GFXMODE@" = "auto";
      "@EFI_BOOTLOADER_ID@" = "hydrix-${serial}";
    } (builtins.readFile (templateDir + "/machines/installer-hardware.nix"))}
    }
  '';

  # machines/<serial>.nix for a full-disk install, which drops the grub-entries import line
  machine = builtins.toFile "${serial}.nix" (fill {
      "./@SERIAL@-hardware.nix" = "${hardware}";
      "@SERIAL@" = serial;
      "@DATE@" = "2026-01-01 00:00";
      "@VM_SUDO_HASH@" = "followHost";
      "@ROUTER_TYPE@" = "microvm";
      "@WAN_MODE@" = "pci-passthrough";
      "@WAN_DEVICE@" = "";
      "@STATE_VERSION@" = "26.11";
    } (lib.concatStringsSep "\n" (builtins.filter (l: !(lib.hasInfix "grub-entries.nix" l))
        (lib.splitString "\n" (builtins.readFile (templateDir + "/machines/installer.nix"))))));

  # What the installer writes into layers/base.nix and layers/common.nix (all lib.mkDefault
  # there, so a plain assignment stands in for the substitution; the router keeps the
  # placeholders, which evaluate).
  identity = {
    hydrix.colorscheme = "hydrix";
    time.timeZone = "Europe/Stockholm";
    i18n.defaultLocale = "en_US.UTF-8";
    i18n.extraLocaleSettings = {LC_TIME = "en_US.UTF-8";};
    console.keyMap = "us";
    services.xserver.xkb = {
      layout = "us";
      variant = "";
    };
    hydrix.graphical.keyboard = {
      layout = "us";
      variant = "";
    };
  };

  # The template's own flake.nix, run with this Hydrix: its mkFlake call gets the machine
  # above and the identity values.
  templateHydrix =
    self
    // {
      lib =
        self.lib
        // {
          mkFlake = args:
            self.lib.mkFlake (args
              // {
                inputs = args.inputs // {hydrix = self;};
                hostUsername = "alice";
                sharedModules = (args.sharedModules or []) ++ [identity];
                hosts.${serial}.modules = [machine];
              });
        };
    };
  template = (import (templateDir + "/flake.nix")).outputs {
    self = {outPath = templateDir;};
    hydrix = templateHydrix;
  };
  templateHost = template.nixosConfigurations.${serial};

  # The placeholders installer/hydrix_install/repo.py substitutes in layers/
  installerPlaceholders = ["@TIMEZONE@" "@LOCALE@" "@CONSOLE_KEYMAP@" "@XKB_LAYOUT@" "@XKB_VARIANT@" "@COLORSCHEME@"];
  layerPlaceholders = lib.unique (lib.concatMap (f:
    lib.concatMap (m:
      if builtins.isList m
      then m
      else []) (builtins.split "(@[A-Z_]+@)" (builtins.readFile (templateDir + "/layers/${f}"))))
  (builtins.attrNames (builtins.readDir (templateDir + "/layers"))));
  unknownPlaceholders = lib.subtractLists installerPlaceholders layerPlaceholders;

  # ── minimal ────────────────────────────────────────────────────────────────
  minimal = self.lib.mkFlake {
    inputs = {
      hydrix = self;
    };
    hosts.box = {
      modules = [./minimal/configuration.nix];
      hardware = ./minimal/hardware-configuration.nix;
    };
  };

  # ── layers ─────────────────────────────────────────────────────────────────
  # Each layer file of checks/layers sets an /etc marker; every system must carry exactly the
  # markers of its layers.
  layered = self.lib.mkFlake {
    root = ./layers;
    inputs = {
      hydrix = self;
      inherit (inputs) nixpkgs;
    };
    hosts.box = {
      modules = [./minimal/configuration.nix];
      hardware = ./minimal/hardware-configuration.nix;
    };
  };
  expectedLayers = {
    box = ["base" "common" "hosts"];
    microvm-web-box = ["base" "common" "guests"];
    microvm-router-box = ["base"];
    microvm-builder = ["base"];
    microvm-hostroute = ["base"];
    breakglass-box = ["base"];
  };
  layersOf = s:
    builtins.filter (n: s.config.environment.etc ? "hydrix-check-layer-${n}") ["base" "common" "hosts" "guests"];
  wrongLayers = lib.filterAttrs (n: want: layersOf layered.nixosConfigurations.${n} != want) expectedLayers;

  # ── forked ─────────────────────────────────────────────────────────────────
  # checks/forked/local/hyprland-settings sets one blur value and nothing else: with
  # Hydrix's copy replaced, its other settings are gone. checks/forked/local/quickshell-bar
  # reaches the bar alone.
  forked = self.lib.mkFlake {
    root = ./forked;
    inputs = {
      hydrix = self;
      inherit (inputs) nixpkgs;
    };
    hosts.box = {
      modules = [./minimal/configuration.nix];
      hardware = ./minimal/hardware-configuration.nix;
    };
  };
  forkedSettings = forked.nixosConfigurations.box.config.hydrix.hyprland.config.settings;
  # checks/forked/local/quickshell-bar: the bar's overrideDir, and no other module's.
  forkedQs = forked.nixosConfigurations.box.config.hydrix.quickshell;
  qsModulesSet =
    lib.filter (m: forkedQs.${m}.overrideDir != null)
    (builtins.attrNames (import ../theming/quickshell/modules.nix));

  # ── binds ──────────────────────────────────────────────────────────────────
  # The template uses Hydrix's keyed binds (no old-style list), and no two default binds
  # share keys. The template check renders them, so each one's dispatcher resolves.
  defaultBinds = (import ../theming/wm/hyprland/components/hyprland-binds/binds.nix {inherit lib;}).binds;
  bindCombo = b: lib.concatStringsSep " + " ((b.mods or []) ++ [b.key]);
  sharedDefaultCombos = lib.filterAttrs (_: ns: builtins.length ns > 1) (
    lib.groupBy (n: bindCombo defaultBinds.${n}) (builtins.attrNames defaultBinds)
  );
  templateList = templateHost.config.hydrix.hyprland.config.binds;
in {
  template =
    if unknownPlaceholders != []
    then throw "checks.template: templates/user-config/layers has placeholders the installer does not fill: ${toString unknownPlaceholders}"
    # The installer writes the username only into flake.nix (hostUsername).
    else if templateHost.config.hydrix.username != "alice"
    then throw "checks.template: the host's hydrix.username is ${templateHost.config.hydrix.username}, not hostUsername (alice)"
    else if !(templateHost.pkgs ? unstable)
    then throw "checks.template: pkgs.unstable is missing on the host"
    else
      evalCheck "template" [
        templateHost
        template.nixosConfigurations."microvm-browsing-${serial}"
        template.nixosConfigurations."microvm-router-${serial}"
      ];

  minimal = evalCheck "minimal" (with minimal.nixosConfigurations; [box breakglass-box]);

  # Only which layers each system has: full evaluation is the template and minimal checks' job.
  layers =
    if wrongLayers != {}
    then throw "checks.layers: wrong layers in ${lib.concatStringsSep ", " (lib.mapAttrsToList (n: _: "${n} (${lib.concatStringsSep " " (layersOf layered.nixosConfigurations.${n})})") wrongLayers)}"
    else pkgs.writeText "hydrix-check-layers" (builtins.toJSON expectedLayers);

  forked =
    if forkedSettings.decoration.blur.size or null != 7 || forkedSettings ? input
    then throw "checks.forked: local/hyprland-settings did not replace Hydrix's component (blur ${builtins.toJSON (forkedSettings.decoration.blur or null)}, input set: ${lib.boolToString (forkedSettings ? input)})"
    else if qsModulesSet != ["bar"] || forkedQs.overrideDir != null
    then throw "checks.forked: local/quickshell-bar set the overrideDir of ${builtins.toJSON qsModulesSet} (suite-wide: ${lib.boolToString (forkedQs.overrideDir != null)}), not the bar's alone"
    else pkgs.writeText "hydrix-check-forked" "local/hyprland-settings replaces the component; local/quickshell-bar reaches the bar alone";

  binds =
    if templateList != []
    then throw "checks.binds: the template sets hydrix.hyprland.config.binds; use hydrix.hyprland.binds."
    else if sharedDefaultCombos != {}
    then throw "checks.binds: default binds on the same keys: ${builtins.toJSON sharedDefaultCombos}"
    else pkgs.writeText "hydrix-check-binds" "${toString (builtins.length (builtins.attrNames defaultBinds))} default binds, unique keys";
}
