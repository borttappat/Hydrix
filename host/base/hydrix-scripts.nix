# The host's scripts from scripts/: rebuild, run from ~/hydrix-config (a file of the same
# name in its scripts/ wins), plus hydrix wifi, secrets,
# breakglass, profile and info, and the old names of renamed commands.
# Imported by the host and break-glass.
# The command reference is DOCUMENTATION.md ("Scripts Reference"); `hydrix help` and
# `shard help` list the rest.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  help = import ../../scripts/lib/help.nix {inherit pkgs;};

  # Package all Hydrix scripts into a derivation
  # This ensures scripts are available even when Hydrix is imported from GitHub
  hydrixScriptsPackage = pkgs.stdenvNoCC.mkDerivation {
    name = "hydrix-scripts";
    src = ../../scripts;
    installPhase = ''
      mkdir -p $out/scripts
      cp -r $src/* $out/scripts/
      chmod +x $out/scripts/*
    '';
  };

  # Helper to create a script that runs from ~/hydrix-config, with an optional
  # user override: if ~/hydrix-config/scripts/<script> exists it takes priority
  # over the Nix store version.
  mkHydrixScript = name: script:
    pkgs.writeShellScriptBin name ''
      HYDRIX_FLAKE_DIR="$HOME/hydrix-config"
      export HYDRIX_FLAKE_DIR
      export HYDRIX_STAGING_PORT=${toString config.hydrix.networking.vsockPorts.staging}
      export HYDRIX_HELP=${help}
      cd "$HYDRIX_FLAKE_DIR"

      # User override: scripts placed in ~/hydrix-config/scripts/ take priority
      if [[ -x "$HYDRIX_FLAKE_DIR/scripts/${script}" ]]; then
        exec "$HYDRIX_FLAKE_DIR/scripts/${script}" "$@"
      else
        exec ${hydrixScriptsPackage}/scripts/${script} "$@"
      fi
    '';

  # Scripts that need to run from Hydrix directory
  hydrixScripts = {
    # ===== BUILD & SYSTEM =====
    rebuild = "rebuild";
  };

  scriptPackages = lib.mapAttrsToList mkHydrixScript hydrixScripts;

  # hydrix wifi: networks the router knows, saved into hydrix-config (secrets/wifi.yaml). Break-glass
  # has no `hydrix` command, so there it stays wifi-sync (it captures the direct connection).
  wifi = mkHydrixScript "wifi-sync" "wifi-sync.sh";
  breakglass = lib.hasInfix "MODE=breakglass" (config.environment.etc."HYDRIX_MODE".text or "");

  # hydrix breakglass: the pinned standalone recovery entry (break-glass keeps the old name).
  breakglassCmd = mkHydrixScript "hydrix-breakglass" "hydrix-breakglass";

  # hydrix secrets: the master key and the one-time migrations into secrets/.
  sopsSetup = mkHydrixScript "hydrix-sops-setup" "hydrix-sops-setup.sh";
  wifiMigrate = mkHydrixScript "setup-wifi-secrets" "setup-wifi-secrets.sh";
  mullvadMigrate = mkHydrixScript "setup-mullvad-secrets" "setup-mullvad-secrets.sh";
  secrets = pkgs.writeShellScript "hydrix-secrets" ''
    if [ "''${1:-}" = migrate ]; then
      case "''${2:-}" in
        wifi) shift 2; exec ${wifiMigrate}/bin/setup-wifi-secrets "$@" ;;
        mullvad) shift 2; exec ${mullvadMigrate}/bin/setup-mullvad-secrets "$@" ;;
        *) echo "usage: hydrix secrets migrate wifi | mullvad [file]" >&2; exit 2 ;;
      esac
    fi
    exec ${sopsSetup}/bin/hydrix-sops-setup "$@"
  '';

  # hydrix profile new: scaffold a profile from templates/profiles/_template.
  newProfile = mkHydrixScript "new-profile" "new-profile";
  profile = pkgs.writeShellScript "hydrix-profile" ''
    case "''${1:-}" in
      new) shift; exec ${newProfile}/bin/new-profile "$@" ;;
      *) echo "usage: hydrix profile new [<name>]" >&2; exit 2 ;;
    esac
  '';

  # Old names for one release: each says the new command and runs it.
  renamed = name: new: run:
    pkgs.writeShellScriptBin name ''
      echo "${name} is now ${new}" >&2
      exec ${run} "$@"
    '';
  cmds = config.hydrix.cli.commands;
  renamedCmd = name: sub: args:
    lib.optional (cmds ? ${sub}) (renamed name "hydrix ${sub}${lib.optionalString (args != "") " ${args}"}" "${cmds.${sub}.run} ${args}");
  # Helpers that left PATH (binds run them through named actions).
  hyprScripts = config.hydrix.hyprland.scripts or {};
  internal = name: action:
    lib.optional (hyprScripts ? ${action}) (pkgs.writeShellScriptBin name ''
      echo "${name} leaves PATH next release: bind the ${action} action" >&2
      exec ${hyprScripts.${action}} "$@"
    '');
  # Color helpers that left PATH: hydrix colors refresh runs them (hydrix.graphical.colorHooks).
  hooks = config.hydrix.graphical.colorHooks or {};
  colorHelper = name: run:
    lib.optional (run != null) (pkgs.writeShellScriptBin name ''
      echo "${name} leaves PATH next release: hydrix colors refresh runs it" >&2
      ${run}
    '');
  hookRun = hook:
    if hooks ? ${hook}
    then hooks.${hook}.command
    else null;
  # Helpers that moved to /etc/hydrix/libexec (shard and rebuild run them from there).
  libexec = config.environment.etc;
  leaving = name: new:
    lib.optional (libexec ? "hydrix/libexec/${name}") (pkgs.writeShellScriptBin name ''
      echo "${name} leaves PATH next release${lib.optionalString (new != "") ": ${new}"}" >&2
      exec /etc/hydrix/libexec/${name} "$@"
    '');

  # Extracted once at build time from DOCUMENTATION.md's own section order
  # (Keybindings -> Scripts Reference -> Quality of Life are contiguous in
  # the actual body, ending at Troubleshooting — NOT the order the table of
  # contents lists them in, which doesn't match) — not read from disk at
  # runtime, so this works the same whether Hydrix is a local checkout or a
  # fetched flake input.
  hydrixInfoDoc = pkgs.runCommand "hydrix-info.md" {} ''
    ${pkgs.gawk}/bin/awk '/^## Keybindings/{f=1} /^## Troubleshooting/{f=0} f' \
      ${../../DOCUMENTATION.md} > $out
  '';

  hydrixInfo = pkgs.writeShellScriptBin "hydrix-info" ''
    exec ${pkgs.glow}/bin/glow -p -- ${hydrixInfoDoc}
  '';
in {
  config = lib.mkIf (config.hydrix.isHost) {
    hydrix.cli.commands.wifi = {
      run = "${wifi}/bin/wifi-sync";
      description = "WiFi networks saved in hydrix-config";
      usage = ''
        wifi [add|pull|list|remove]
                                  WiFi networks saved in hydrix-config (secrets/wifi.yaml):
                                  status without arguments, pull saves the router's
                                  (connecting the router: shard router wifi)
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 wifi' -a add -d 'SSID PASSWORD: router and wifi.yaml'
        complete -c hydrix -n '__hydrix_at 1 wifi' -a pull -d 'Save router connections to wifi.yaml'
        complete -c hydrix -n '__hydrix_at 1 wifi' -a list -d 'Networks in wifi.yaml'
        complete -c hydrix -n '__hydrix_at 1 wifi' -a remove -d 'SSID: from wifi.yaml and the router'
      '';
    };

    hydrix.cli.commands.profile = {
      run = "${profile}";
      description = "Profile VMs";
      usage = ''
        profile new [<name>]      scaffold a profile VM from templates/profiles/_template
                                  (next free CID; offers the rebuild and the first build)
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 profile' -a new -d 'Scaffold a profile VM'
      '';
    };

    hydrix.cli.commands.breakglass = {
      run = "${breakglassCmd}/bin/hydrix-breakglass";
      description = "The break-glass recovery boot entry";
      usage = ''
        breakglass [status|update|confirm|gc]
                                  the pinned standalone recovery entry: status (the
                                  default), update (build and install, keeping the previous
                                  one), confirm (drop the previous one once it booted), gc
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 breakglass' -a status -d 'Installed slots and drift'
        complete -c hydrix -n '__hydrix_at 1 breakglass' -a update -d 'Build and install the current slot'
        complete -c hydrix -n '__hydrix_at 1 breakglass' -a confirm -d 'Drop the previous slot'
        complete -c hydrix -n '__hydrix_at 1 breakglass' -a gc -d 'Collect old break-glass builds'
      '';
    };

    hydrix.cli.commands.secrets = {
      run = "${secrets}";
      description = "The sops master key and secrets/";
      usage = ''
        secrets [command]         the sops master key: check or set up, key, unlock, rekey,
                                  vault-key, sync-password, migrate (hydrix secrets help)
      '';
      completion = ''
        complete -c hydrix -n '__hydrix_at 1 secrets' -a key -d "The master key's public key"
        complete -c hydrix -n '__hydrix_at 1 secrets' -a unlock -d 'Unlock the master key'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a new-key -d 'Create the master key'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a rekey -d 'Re-encrypt secrets for .sops.yaml'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a fido2 -d 'Enroll a FIDO2 key'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a vault-key -d "The vault database's key file"
        complete -c hydrix -n '__hydrix_at 1 secrets' -a sync-password -d 'Save your password hash'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a migrate -d 'One-time moves into secrets/'
        complete -c hydrix -n '__hydrix_at 1 secrets' -a help -d Usage
        complete -c hydrix -n '__hydrix_at 2 secrets migrate' -a 'wifi mullvad'
        complete -c hydrix -n '__hydrix_at 2 secrets vault-key' -l from -r -F -d 'Key file to store'
        complete -c hydrix -n '__hydrix_at 2 secrets vault-key' -l add-to -r -F -d 'Database to add it to'
      '';
    };

    hydrix.cli.commands.info = {
      run = "${hydrixInfo}/bin/hydrix-info";
      description = "Keybindings and commands";
      usage = ''
        info                      keybindings, commands and tips (DOCUMENTATION.md)
      '';
    };

    environment.systemPackages =
      scriptPackages
      ++ (
        if breakglass
        then [wifi newProfile hydrixInfo sopsSetup wifiMigrate mullvadMigrate breakglassCmd]
        else
          [
            (renamed "wifi-sync" "hydrix wifi" "${wifi}/bin/wifi-sync")
            (renamed "vpn-status" "shard router vpn" "shard router vpn")
            (renamed "vpn-assign" "shard router vpn <network> on|off (on the host)" "shard router vpn")
          ]
          ++ lib.optional config.hydrix.repos.enable (renamed "ensure-repos" "shard git ensure" "shard git ensure")
          ++ renamedCmd "hydrix-sops-setup" "secrets" ""
          ++ renamedCmd "setup-wifi-secrets" "secrets" "migrate wifi"
          ++ renamedCmd "setup-mullvad-secrets" "secrets" "migrate mullvad"
          ++ renamedCmd "hydrix-glitch" "glitch" ""
          ++ renamedCmd "hydrix-breakglass" "breakglass" ""
          ++ renamedCmd "hydrix-hypr-lock" "lock" ""
          ++ renamedCmd "lock-timeout" "lock" "timeout"
          ++ renamedCmd "monitor-layout" "display" "layout"
          ++ renamedCmd "hyprland-gaps-adjust" "display" "gaps"
          ++ renamedCmd "hydrix-toggle-mouse-focus" "display" "mouse-focus"
          ++ renamedCmd "focus" "focus" ""
          ++ renamedCmd "focus-menu" "focus" "menu"
          ++ renamedCmd "hydrix-focus" "borders" ""
          ++ renamedCmd "hypr-vm-borders" "borders" "static"
          ++ renamedCmd "walrgb" "colors" "set"
          ++ renamedCmd "randomwalrgb" "colors" "random"
          ++ renamedCmd "wallpaper" "colors" "wallpaper"
          ++ renamedCmd "apply-colorscheme" "colors" "apply"
          ++ renamedCmd "restore-colorscheme" "colors" "restore"
          ++ renamedCmd "save-colorscheme" "colors" "save"
          ++ renamedCmd "refresh-colors" "colors" "refresh"
          ++ renamedCmd "hydrix-news" "news" ""
          ++ renamedCmd "hydrix-info" "info" ""
          ++ renamedCmd "new-profile" "profile" "new"
          ++ renamedCmd "exit-wayland" "session" "exit"
          ++ renamedCmd "todo" "todo" ""
          ++ renamedCmd "audio" "audio" ""
          ++ renamedCmd "usb" "usb" ""
          ++ renamedCmd "hydrix-menu" "launcher" ""
          ++ lib.optional (hyprScripts ? wsApp) (renamed "hypr-ws-app" "shard run" "shard run")
          ++ internal "hydrix-apps" "apps"
          ++ internal "vm-select" "vmSelect"
          ++ internal "hypr-float-terminal" "floatTerminal"
          ++ colorHelper "generate-gtk-colors" (hookRun "gtk")
          ++ colorHelper "write-alacritty-colors" (hookRun "alacritty")
          ++ colorHelper "zathura-reload-colors" (hookRun "zathura")
          ++ colorHelper "zellij-apply-colors" (hookRun "zellij")
          ++ colorHelper "swaync-apply-colors" (hookRun "swaync")
          ++ colorHelper "hypr-apply-colors" (
            if hyprScripts ? applyColors
            then "exec ${hyprScripts.applyColors} \"$@\""
            else null
          )
          ++ colorHelper "hydrix-hyprimate-sync" (
            if hyprScripts ? hyprimateSync
            then "exec ${hyprScripts.hyprimateSync} \"$@\""
            else null
          )
          ++ colorHelper "hydrix-vm-label-rules" (
            if hyprScripts ? labelRules
            then "exec ${hyprScripts.labelRules} \"$@\""
            else null
          )
          ++ leaving "waypipe-connect" "shard display <vm>"
          ++ leaving "waypipe-connect-all" "shard display"
          ++ leaving "vm-push-display-mode" "shard display stop"
          ++ leaving "push-colors-to-vms" ""
          ++ leaving "microvm-tap-lookup" ""
      )
      ++ [
        (pkgs.writeShellScriptBin "vm-clip-bridge" ''
          echo "vm-clip-bridge was removed: a paste key (Ctrl+V, middle click) in the other VM pastes across" >&2
          exit 1
        '')
        (pkgs.writeShellScriptBin "hydrix-tui" ''
          echo "hydrix-tui was removed: shard (VMs), hydrix package, rebuild, the VM panel (Mod+M)" >&2
          exit 1
        '')
      ];
  };
}
