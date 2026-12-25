# The host's scripts from scripts/: rebuild, new-profile, hydrix-breakglass, the colorscheme
# and secrets setup scripts, each run from ~/hydrix-config (a file of the same name in its
# scripts/ wins), plus hydrix wifi and hydrix-info. Imported by the host and break-glass.
# The command reference is DOCUMENTATION.md ("Scripts Reference"); `hydrix help` and
# `shard help` list the rest.
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;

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
    new-profile = "new-profile";
    hydrix-breakglass = "hydrix-breakglass";

    # ===== MICROVM MANAGEMENT =====
    # Note: 'shard' command is added in microvm-host.nix with path substitution
    # For interactive microVM management, use 'shard' CLI directly:
    #   shard list/status/build/start/stop/app
    # ===== COLORSCHEME & THEMING =====
    save-colorscheme = "save-colorscheme.sh";

    # ===== WIFI =====
    setup-wifi-secrets = "setup-wifi-secrets.sh";
    setup-mullvad-secrets = "setup-mullvad-secrets.sh";

    # ===== SECRETS =====
    hydrix-sops-setup = "hydrix-sops-setup.sh";
  };

  scriptPackages = lib.mapAttrsToList mkHydrixScript hydrixScripts;

  # hydrix wifi: networks the router knows, saved into hydrix-config (secrets/wifi.yaml). Break-glass
  # has no `hydrix` command, so there it stays wifi-sync (it captures the direct connection).
  wifi = mkHydrixScript "wifi-sync" "wifi-sync.sh";
  breakglass = lib.hasInfix "MODE=breakglass" (config.environment.etc."HYDRIX_MODE".text or "");

  # Old names for one release: each says the new command and runs it.
  renamed = name: new: run:
    pkgs.writeShellScriptBin name ''
      echo "${name} is now ${new}" >&2
      exec ${run} "$@"
    '';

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

    environment.systemPackages =
      scriptPackages
      ++ (
        if breakglass
        then [wifi]
        else [
          (renamed "wifi-sync" "hydrix wifi" "${wifi}/bin/wifi-sync")
          (renamed "vpn-status" "shard router vpn" "shard router vpn")
          (renamed "vpn-assign" "shard router vpn <network> on|off (on the host)" "shard router vpn")
        ]
      )
      ++ [
        hydrixInfo
        (pkgs.writeShellScriptBin "vm-sync-tui" ''
          echo "vm-sync-tui was removed: use hydrix package" >&2
          exit 1
        '')
        (pkgs.writeShellScriptBin "hydrix-tui" ''
          echo "hydrix-tui was removed: shard (VMs), hydrix package, rebuild, the VM panel (Mod+M)" >&2
          exit 1
        '')
      ];
  };
}
