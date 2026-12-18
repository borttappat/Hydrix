# Tor Hardening Implementation (options: vm/options.nix, hydrix.tor.hardening.*)
#
# Imported automatically by microvm-profile-base.nix; inactive unless
# hydrix.tor.hardening.enable = true.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.tor.hardening;

  fetchBridges = ''
    echo "To get Tor bridges:"
    echo "1. Send email to: getobfs4bridges@torproject.org"
    echo "2. Body should contain: obfs4"
    echo "3. You'll receive bridge lines like:"
    echo "   Bridge obfs4 IP:PORT CERT iat-mode=0"
    echo ""
    echo "For more options, see: https://bridges.torproject.org/"
  '';
in {
  config = lib.mkIf cfg.enable {
    # No-swap enforcement: sensitive Tor/browsing data should not live in compressed RAM,
    # and zram sizing at boot conflicts with elastic ballooning (hydrix.vmElastic).
    zramSwap.enable = lib.mkForce false;

    environment.systemPackages = with pkgs;
      [(writeShellScriptBin "fetch-tor-bridges" fetchBridges)]
      ++ lib.optionals (cfg.bridgeType != "none") (
        [torbridge]
        ++ lib.optionals (cfg.bridgeType == "obfs4") [obfs4proxy]
        ++ lib.optionals (cfg.bridgeType == "meek-azure") [meek]
        ++ lib.optionals (cfg.bridgeType == "snowflake") [snowflake]
      );

    environment.etc = lib.mkIf (cfg.bridgeType != "none" || cfg.customBridges != "") {
      "tor/bridgerc".source = pkgs.writeText "bridgerc" ''
        # Pluggable transport for censorship bypass
        ${
          if cfg.bridgeType == "obfs4"
          then ''
            ClientTransportPlugin obfs4 exec ${pkgs.obfs4proxy}/bin/obfs4proxy
          ''
          else if cfg.bridgeType == "meek-azure"
          then ''
            ClientTransportPlugin meek-azure exec ${pkgs.meek}/bin/meek-client
          ''
          else if cfg.bridgeType == "snowflake"
          then ''
            ClientTransportPlugin snowflake exec ${pkgs.snowflake}/bin/snowflake-client
          ''
          else ""
        }

        ${cfg.customBridges}
      '';
    };

    # Firefox hardening for anonymity (mkDefault merges with firefox.nix policies).
    programs.firefox = lib.mkIf config.programs.firefox.enable {
      policies = lib.mkDefault {
        DisableTelemetry = true;
        DisableFirefoxScreenshots = true;
        BlockAboutConfig = true;
      };
    };
  };
}
