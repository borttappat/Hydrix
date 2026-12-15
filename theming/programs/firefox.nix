# Firefox Browser Configuration
#
# Home Manager module for Firefox.
# Policies and extensions installed via HM, colors via Stylix targets.
# Firefox is wrapped to auto-run pywalfox update on launch.
#
# Extension management:
# - All available extensions defined in `allExtensions` registry
# - Per-profile extension sets defined in `profileExtensions`
# - Extensions selected based on hydrix.vmType
# - Use `firefox-extension-add <slug>` to add new extensions
{
  config,
  lib,
  pkgs,
  ...
}: let
  username = config.hydrix.username;
  vmType = config.hydrix.vmType;

  # Lock helpers for policies
  lock-false = {
    Value = false;
    Status = "locked";
  };
  lock-true = {
    Value = true;
    Status = "locked";
  };

  # Extension registry — defined in options.nix, extensible from hydrix-config
  allExtensions = ffCfg.extensionRegistry;
  currentExtensions = ffCfg.extensions;

  # Build ExtensionSettings from extension list. When an extension has a
  # pinned hash, fetch and verify it once at build time instead of letting
  # Firefox fetch url live at runtime; extensions without a hash are
  # unaffected (opt-in per extension, see firefox.extensionRegistry.<name>.hash).
  #
  # Uses plain pkgs.fetchurl, not pkgs.fetchFirefoxAddon -- the latter
  # unpacks the .xpi, rewrites manifest.json (injects a legacy "applications"
  # key via jq) and re-zips, but reuses the *original* META-INF/manifest.mf,
  # which still lists the digest of the pre-rewrite manifest.json. That
  # mismatch makes Firefox reject the install as "not correctly signed"
  # (confirmed via Browser Console: addons.xpi-utils WARN Add-on <id> is not
  # correctly signed). fetchurl does zero content modification -- the hash
  # pins the exact untouched upstream bytes, signature intact.
  buildExtensionSettings = extNames:
    builtins.listToAttrs (map (
        name: let
          ext = allExtensions.${name};
          installUrl =
            if ext.hash != null
            then "file://${pkgs.fetchurl {
              inherit name;
              url = ext.url;
              hash = ext.hash;
            }}"
            else ext.url;
        in {
          name = ext.id;
          value = {
            install_url = installUrl;
            installation_mode = "force_installed";
          };
        }
      )
      extNames);

  # Get font configuration from unified options
  fontCfg = config.hydrix.graphical.font;
  fontName = fontCfg.family;
  # Firefox's built-in browser.display.use_document_fonts.icon_font_allowlist.
  defaultIconFonts = [
    "Material Icons"
    "Material Icons Extended"
    "Material Icons Outlined"
    "Material Icons Round"
    "Material Icons Sharp"
    "Material Icons Two Tone"
    "Google Material Icons"
    "Google Material Icons Filled"
    "Material Symbols Outlined"
    "Material Symbols Round"
    "Material Symbols Rounded"
    "Material Symbols Sharp"
    "Google Symbols"
    "FontAwesome"
  ];
  # Use override if set, otherwise scale base size by firefox relation
  fontSize = fontCfg.overrides.firefox or (builtins.floor (fontCfg.size * (fontCfg.relations.firefox or 1.2)));
  headerFontSize = fontCfg.overrides.firefoxHeader or (builtins.floor (fontCfg.size * 1.9));

  # Changes whenever the declared extension set does; see FF_EXT_MARKER below.
  extSettingsHash =
    builtins.hashString "sha256" (builtins.unsafeDiscardStringContext
      (builtins.toJSON (config.programs.firefox.policies.ExtensionSettings or {})));

  # Changes whenever Firefox's declared font settings change; Firefox only reads
  # user.js and userChrome.css at startup, so running instances need a restart.
  fontPrefHash = builtins.hashString "sha256" (builtins.toJSON {
    inherit fontName fontSize headerFontSize;
    allowlist = ffCfg.iconFontAllowlist;
  });

  # Firefox launcher: waits on home-manager, clears legacy fixed-scale prefs,
  # resets add-on state when the declared extensions change,
  # then runs pywalfox. Parameterized so it can wrap any Firefox derivation
  # (needed for HM .override support).
  mkFirefoxHydrix = firefoxPkg:
    pkgs.writeShellScriptBin "firefox-hydrix" ''
      FF_PROFILE="$HOME/.mozilla/firefox/default"
      FF_USER_JS="$FF_PROFILE/user.js"
      FF_DPI_MARKER="$FF_PROFILE/.dpi-scale"

      # Wait for home-manager to finish activating this user's profile (writes
      # the Firefox profile prefs and the pywalfox native-messaging manifest)
      # before launching Firefox. No-op if the unit is already active.
      hm_unit="home-manager-${username}.service"
      for _ in $(seq 1 120); do
        [ "$(${pkgs.systemd}/bin/systemctl is-active "$hm_unit" 2>/dev/null)" = "active" ] && break
        sleep 1
      done

      # Scaling follows the compositor per monitor (Wayland preferred/fractional
      # buffer scale), so layout.css.devPixelsPerPx must stay unset: a fixed
      # value pins every window to one scale. Profiles from the launcher's
      # earlier pin-at-launch scaling carry the pref and a .dpi-scale marker;
      # strip both once, while Firefox is not running (it rewrites prefs.js
      # on exit, so editing it under a live instance would not stick).
      if [ -f "$FF_DPI_MARKER" ] && [ ! -L "$FF_PROFILE/lock" ]; then
          for f in "$FF_USER_JS" "$FF_PROFILE/prefs.js"; do
              if [ -f "$f" ] && [ ! -L "$f" ] && [ -w "$f" ]; then
                  ${pkgs.gnused}/bin/sed -i '/layout\.css\.devPixelsPerPx/d' "$f"
              fi
          done
          rm -f "$FF_DPI_MARKER"
      fi

      # Firefox's add-on state in the profile (installed copies, registry,
      # granted permissions) is runtime state the policy never rewrites, so
      # it can drift from the declared ExtensionSettings and keep an
      # extension missing or without its host permissions. Whenever the
      # declared set changes, drop that state so Firefox reinstalls every
      # extension from the policy, as on a fresh profile. Extension data
      # (storage, settings) is keyed by UUIDs in prefs.js and survives.
      FF_EXT_MARKER="$FF_PROFILE/.hydrix-extensions"
      if [ -d "$FF_PROFILE" ] && [ ! -L "$FF_PROFILE/lock" ] \
          && [ "$(cat "$FF_EXT_MARKER" 2>/dev/null)" != "${extSettingsHash}" ]; then
          rm -rf "$FF_PROFILE/extensions" "$FF_PROFILE/extensions.json" \
              "$FF_PROFILE/addonStartup.json.lz4" "$FF_PROFILE/extension-preferences.json"
          echo "${extSettingsHash}" > "$FF_EXT_MARKER"
      fi

      # Under Wayland tiling with VM maximize suppression, Firefox can save a
      # degenerate fallback size (e.g. 252x304) with sizemode="maximized" into
      # xulstore.json, causing the next launch to flash a tiny unrendered box
      # in the top-left corner before Hyprland's tiled configure resize arrives.
      # Seed or repair main-window geometry before starting.
      FF_XULSTORE="$FF_PROFILE/xulstore.json"
      if [ -d "$FF_PROFILE" ] && [ ! -L "$FF_PROFILE/lock" ]; then
          if [ ! -f "$FF_XULSTORE" ]; then
              printf '%s\n' '{"chrome://browser/content/browser.xhtml":{"main-window":{"screenX":"0","screenY":"0","width":"1900","height":"1140","sizemode":"normal"}}}' > "$FF_XULSTORE"
          elif ${pkgs.jq}/bin/jq -e '
            ."chrome://browser/content/browser.xhtml"."main-window" as $w
            | ($w == null)
              or (($w.width // "0" | tonumber? // 0) < 800)
              or (($w.height // "0" | tonumber? // 0) < 600)
              or ($w.sizemode == "maximized")
          ' "$FF_XULSTORE" >/dev/null 2>&1; then
              ${pkgs.jq}/bin/jq '
                ."chrome://browser/content/browser.xhtml"."main-window" = (
                  (."chrome://browser/content/browser.xhtml"."main-window" // {})
                  | .screenX = (.screenX // "0")
                  | .screenY = (.screenY // "0")
                  | .width = (if ((.width // "0" | tonumber? // 0) < 800) then "1900" else .width end)
                  | .height = (if ((.height // "0" | tonumber? // 0) < 600) then "1140" else .height end)
                  | .sizemode = "normal"
                )
              ' "$FF_XULSTORE" > "$FF_XULSTORE.tmp" && mv -f "$FF_XULSTORE.tmp" "$FF_XULSTORE"
          fi
      fi

      # Launch Firefox in background, then run pywalfox update in parallel
      ${lib.getExe firefoxPkg} "$@" &
      FF_PID=$!

      # Wait for Firefox to be ready, then apply pywal colors.
      #
      # `pywalfox update` always exits 0 regardless of whether it reached the
      # daemon (see pywalfox's send_client_command), and checking for the
      # socket file's mere existence is not a reliable readiness signal either
      # -- a stale socket file from a previous Firefox session can still be on
      # disk for a moment after that session's daemon is gone, before the new
      # daemon deletes and rebinds it. So instead of trying to detect the exact
      # ready moment, just call it repeatedly for a bounded window; each call
      # is cheap and idempotent, and one of them will land after the daemon is
      # actually up.
      if [ -f "$HOME/.cache/wal/colors.json" ]; then
        for _ in $(seq 1 30); do
          kill -0 "$FF_PID" 2>/dev/null || break
          ${pkgs.pywalfox-native}/bin/pywalfox update 2>/dev/null
          sleep 1
        done
      fi

      wait "$FF_PID"
    '';

  # Wrapped Firefox with the Hydrix launcher as the default firefox
  # command. Supports .override for Home Manager compatibility (HM injects
  # policies/PKCS11).
  mkFirefoxWrapped = firefoxPkg: let
    hydrixWrapper = mkFirefoxHydrix firefoxPkg;
    base = pkgs.symlinkJoin {
      name = "firefox-hydrix";
      paths = [firefoxPkg];
      # ESR/devedition ship bin/firefox-esr etc.; keep that name and also
      # expose it as plain "firefox", both pointing at the Hydrix launcher.
      postBuild = ''
        rm -f $out/bin/${firefoxPkg.meta.mainProgram}
        ln -sf ${hydrixWrapper}/bin/firefox-hydrix $out/bin/${firefoxPkg.meta.mainProgram}
        ln -sf ${hydrixWrapper}/bin/firefox-hydrix $out/bin/firefox
      '';
    };
  in
    base
    // {
      override = f: mkFirefoxWrapped (firefoxPkg.override f);
      # symlinkJoin doesn't carry version/pname; the vanilla nixpkgs firefox
      # module needs cfg.package.version to build language-pack download URLs.
      inherit (firefoxPkg) version pname;
    };

  firefoxWrapped = mkFirefoxWrapped config.hydrix.graphical.firefox.package;
  # wrapFirefox keeps the real binaries (libxul.so, omni.ja, ...) in .unwrapped/lib/firefox;
  # the wrapped derivation only holds bin/ wrappers and policies.
  firefoxUnwrapped = config.hydrix.graphical.firefox.package.unwrapped or config.hydrix.graphical.firefox.package;

  # Helper script to add new Firefox extensions from AMO
  # Usage: firefox-extension-add <slug>
  # The slug is the last part of the AMO URL: addons.mozilla.org/firefox/addon/<slug>
  firefoxExtensionAdd = pkgs.writeShellScriptBin "firefox-extension-add" ''
    set -euo pipefail

    FIREFOX_NIX="$HOME/hydrix-config/modules/firefox.nix"

    usage() {
      echo "Usage: firefox-extension-add <slug> [profile1,profile2,...]"
      echo ""
      echo "Fetch extension info from AMO and output Nix entry for firefox.nix"
      echo ""
      echo "Arguments:"
      echo "  slug      The addon slug from AMO URL (e.g., 'darkreader' from"
      echo "            https://addons.mozilla.org/firefox/addon/darkreader/)"
      echo "  profiles  Optional: comma-separated profiles to add to"
      echo "            (pentest, browsing, comms, dev, lurking, host)"
      echo ""
      echo "Examples:"
      echo "  firefox-extension-add darkreader"
      echo "  firefox-extension-add privacy-badger browsing,comms"
      echo ""
      echo "The command outputs the Nix entry to add to firefox.extensionRegistry in:"
      echo "  $FIREFOX_NIX"
      exit 1
    }

    if [ $# -lt 1 ]; then
      usage
    fi

    SLUG="$1"
    PROFILES="''${2:-}"

    echo "Fetching extension info for: $SLUG"
    echo ""

    # Fetch from AMO API
    API_URL="https://addons.mozilla.org/api/v5/addons/addon/$SLUG/"
    RESPONSE=$(${pkgs.curl}/bin/curl -s "$API_URL")

    # Check if addon exists
    if echo "$RESPONSE" | ${pkgs.jq}/bin/jq -e '.detail' >/dev/null 2>&1; then
      echo "Error: Addon '$SLUG' not found on AMO"
      exit 1
    fi

    # Extract info
    NAME=$(echo "$RESPONSE" | ${pkgs.jq}/bin/jq -r '.name."en-US" // .name | if type == "object" then .[] else . end')
    GUID=$(echo "$RESPONSE" | ${pkgs.jq}/bin/jq -r '.guid')
    SUMMARY=$(echo "$RESPONSE" | ${pkgs.jq}/bin/jq -r '.summary."en-US" // .summary | if type == "object" then .[] else . end' | head -c 60)

    # Normalize slug for Nix attribute name (replace special chars with dashes)
    NIX_NAME=$(echo "$SLUG" | ${pkgs.gnused}/bin/sed 's/[^a-zA-Z0-9]/-/g' | ${pkgs.gnused}/bin/sed 's/--*/-/g' | ${pkgs.gnused}/bin/sed 's/^-//;s/-$//')

    echo "Extension found:"
    echo "  Name: $NAME"
    echo "  ID:   $GUID"
    echo "  Desc: $SUMMARY..."
    echo ""
    echo "Add this to firefox.extensionRegistry in $FIREFOX_NIX:"
    echo ""
    echo "    $NIX_NAME = {"
    echo "      id = \"$GUID\";"
    echo "      url = \"https://addons.mozilla.org/firefox/downloads/latest/$SLUG/latest.xpi\";"
    echo "      description = \"$SUMMARY\";"
    echo "    };"
    echo ""

    if [ -n "$PROFILES" ]; then
      echo "Then add \"$NIX_NAME\" to these profile lists:"
      IFS=',' read -ra PROFILE_ARRAY <<< "$PROFILES"
      for profile in "''${PROFILE_ARRAY[@]}"; do
        echo "  - $profile"
      done
    else
      echo "Then add \"$NIX_NAME\" to the desired profile extension lists."
    fi
    echo ""
    echo "After editing, rebuild the affected VMs:"
    echo "  shard build microvm-<profile>"
  '';

  # User-agent presets — named shortcuts to realistic UA strings
  # Chrome/Edge track: major version, update periodically (current: 136, May 2026)
  # Safari/Firefox track: version + WebKit/Gecko build, update less frequently
  uaPresets = {
    edge-windows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36 Edg/136.0.0.0";
    chrome-windows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36";
    chrome-mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.0.0 Safari/537.36";
    safari-mac = "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_7_6) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Safari/605.1.15";
    firefox-windows = "Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:138.0) Gecko/20100101 Firefox/138.0";
  };

  ffCfg = config.hydrix.graphical.firefox;

  uaRaw = ffCfg.userAgent;
  resolvedUA =
    if uaRaw == null
    then null
    else uaPresets.${uaRaw} or uaRaw;

  # On hosts, Firefox is only included when hostEnable is true.
  # VMs always get Firefox when graphical is enabled.
  isHost = config.hydrix.isHost;
  firefoxEnabled =
    config.hydrix.graphical.enable
    && (!isHost || ffCfg.hostEnable);
in {
  config = lib.mkIf firefoxEnabled {
    # System-level Firefox with policies (works better than HM for policies)
    programs.firefox = {
      enable = true;
      # Without this, the module installs its own plain pkgs.firefox into
      # environment.systemPackages regardless of anything set below.
      # firefoxWrapped supports .override, so this module's own
      # cfg.package.override(...) (native messaging hosts, autoConfig) still
      # applies on top of it correctly.
      package = firefoxWrapped;
      languagePacks = ["en-US"];

      policies = {
        DisableTelemetry = true;
        DisableFirefoxStudies = true;
        EnableTrackingProtection = {
          Value = true;
          Locked = true;
          Cryptomining = true;
          Fingerprinting = true;
        };
        DisablePocket = true;
        DisableFirefoxAccounts = true;
        DisableAccounts = true;
        DisableFirefoxScreenshots = true;
        OverrideFirstRunPage = "";
        OverridePostUpdatePage = "";
        DontCheckDefaultBrowser = true;
        DisplayBookmarksToolbar = "never";
        NoDefaultBookmarks = true;
        DisplayMenuBar = "default-off";
        SearchBar = "unified";

        # Force-install extensions based on profile. mkDefault is scoped to
        # just this leaf (not the whole policies attrset) so hydrix-config
        # can replace it wholesale with its own hash-pinned registry without
        # an eval conflict, while every sibling key here stays at normal
        # priority and survives that override intact.
        ExtensionSettings = lib.mkDefault (buildExtensionSettings currentExtensions);

        # Locked preferences
        Preferences =
          {
            "browser.contentblocking.category" = {
              Value = "strict";
              Status = "locked";
            };
            "extensions.pocket.enabled" = lock-false;
            "extensions.screenshots.disabled" = lock-true;
            # Suppress extension popups and welcome pages
            "extensions.getAddons.showPane" = {
              Value = false;
              Status = "default";
            };
            "extensions.htmlaboutaddons.recommendations.enabled" = {
              Value = false;
              Status = "default";
            };
            "browser.messaging-system.whatsNewPanel.enabled" = lock-false;
            "browser.uitour.enabled" = lock-false;
            "browser.newtabpage.activity-stream.asrouter.userprefs.cfr.addons" = lock-false;
            "browser.newtabpage.activity-stream.asrouter.userprefs.cfr.features" = lock-false;
            # Suppress Firefox's own upgrade/welcome dialogs
            "browser.startup.upgradeDialog.enabled" = lock-false;
            "browser.aboutwelcome.enabled" = lock-false;
            # Hidden pref, defaults true: makes a brand-new profile's very first
            # launch ignore browser.startup.homepage and show about:welcome/
            # about:home instead, even with OverrideFirstRunPage set. Only
            # matters once per profile (subsequent launches aren't "first run"),
            # but that first launch is exactly what a freshly purged VM hits.
            "browser.startup.firstrunSkipsHomepage" = lock-false;
            # Prevent extension update notifications
            "extensions.update.notifyUser" = lock-false;
            "browser.topsites.contile.enabled" = lock-false;
            "browser.formfill.enable" = lock-false;
            "browser.search.suggest.enabled" = lock-false;
            "browser.search.suggest.enabled.private" = lock-false;
            "browser.urlbar.suggest.searches" = lock-false;
            "browser.urlbar.showSearchSuggestionsFirst" = lock-false;
            "browser.newtabpage.activity-stream.feeds.section.topstories" = lock-false;
            "browser.newtabpage.activity-stream.feeds.snippets" = lock-false;
            "browser.newtabpage.activity-stream.section.highlights.includePocket" = lock-false;
            "browser.newtabpage.activity-stream.section.highlights.includeBookmarks" = lock-false;
            "browser.newtabpage.activity-stream.section.highlights.includeDownloads" = lock-false;
            "browser.newtabpage.activity-stream.section.highlights.includeVisited" = lock-false;
            "browser.newtabpage.activity-stream.showSponsored" = lock-false;
            "browser.newtabpage.activity-stream.system.showSponsored" = lock-false;
            "browser.newtabpage.activity-stream.showSponsoredTopSites" = lock-false;
          }
          // lib.optionalAttrs (ffCfg.newTab != null) {
            # Disable activity-stream new tab page when newTab option is set
            "browser.newtabpage.enabled" = lock-false;
          }
          // lib.optionalAttrs ffCfg.verticalTabs {
            "sidebar.revamp" = lock-true;
            "sidebar.verticalTabs" = lock-true;
            "sidebar.visibility" = {
              Value = "hide-sidebar";
              Status = "locked";
            };
            "sidebar.position_start" = lock-true;
          };
      };
    };

    # Home Manager Firefox profile configuration
    home-manager.users.${username} = {
      pkgs,
      config,
      lib,
      ...
    }: {
      # Pywalfox native-messaging manifest — declarative so it always points at
      # the current pywalfox-native store path. force = true overwrites any
      # stale manifest left behind by the old imperative systemd installer.
      home.file.".mozilla/native-messaging-hosts/pywalfox.json" = {
        force = true;
        text = builtins.toJSON {
          name = "pywalfox";
          description = "Automatically theme your browser using the colors generated by Pywal";
          path = "${pkgs.pywalfox-native}/bin/pywalfox";
          type = "stdio";
          allowed_extensions = ["pywalfox@frewacom.org"];
        };
      };

      # Notify (never kill tabs) when font preferences change under a running Firefox.
      # Firefox reads user.js and userChrome.css only at startup (unlike pywalfox colors).
      home.activation.firefoxFontNotice = lib.hm.dag.entryAfter ["writeBoundary"] ''
        _ff_prof="$HOME/.mozilla/firefox/default"
        _ff_marker="$_ff_prof/.hydrix-font-hash"
        if [ -d "$_ff_prof" ]; then
          _prev=$(cat "$_ff_marker" 2>/dev/null || true)
          if [ -n "$_prev" ] && [ "$_prev" != "${fontPrefHash}" ] && [ -L "$_ff_prof/lock" ]; then
            echo "Note: Firefox font settings changed (${fontName} ${toString fontSize}px); restart Firefox to apply."
            _uid=$(${pkgs.coreutils}/bin/id -u)
            if [ -S "/run/user/$_uid/bus" ] && [ -x "${pkgs.libnotify}/bin/notify-send" ]; then
              DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$_uid/bus" \
                ${pkgs.libnotify}/bin/notify-send -a firefox -t 6000 \
                "Firefox font updated" "Restart Firefox to apply ${fontName} (${toString fontSize}px)" 2>/dev/null || true
            fi
          fi
          printf '%s\n' "${fontPrefHash}" > "$_ff_marker"
        fi
      '';

      programs.firefox = {
        enable = lib.mkDefault true;
        # Keep legacy path to avoid needing to move existing profiles
        configPath = ".mozilla/firefox";
        # Must be firefoxWrapped, not pkgs.firefox: this profile sits earlier
        # in $PATH than environment.systemPackages, so whatever package is
        # named here is what "firefox" actually resolves to.
        package = lib.mkDefault firefoxWrapped;

        profiles.default = {
          id = 0;
          name = "default";
          isDefault = true;

          search = {
            default = ffCfg.search.default;
          };

          settings =
            {
              # Enable userChrome.css
              "toolkit.legacyUserProfileCustomizations.stylesheets" = true;

              # Privacy
              "privacy.trackingprotection.enabled" = true;
              "privacy.donottrackheader.enabled" = true;

              # Disable various telemetry
              "datareporting.healthreport.uploadEnabled" = false;
              "toolkit.telemetry.enabled" = false;
              "toolkit.telemetry.unified" = false;

              # UI customization
              "browser.uidensity" = ffCfg.uidensity;
              # Dark base theme so startup flash is dark (pywalfox overrides dynamically)
              "extensions.activeThemeID" = "firefox-compact-dark@mozilla.org";
              "browser.startup.blankWindow" = false;
              "browser.tabs.inTitlebar" = 1;

              # Ctrl+Tab cycles through tabs in recently used order (also
              # enables the tab preview thumbnails while cycling). Real pref is
              # sortByRecentlyUsed -- "recentlyUsedOrder" doesn't exist and was
              # silently doing nothing.
              "browser.ctrlTab.sortByRecentlyUsed" = true;

              # Suppress extension welcome pages and popups
              "extensions.webextensions.restrictedDomains" = "";
              "browser.messaging-system.whatsNewPanel.enabled" = false;
              "browser.uitour.enabled" = false;
              "browser.newtabpage.activity-stream.asrouter.userprefs.cfr.addons" = false;
              "browser.newtabpage.activity-stream.asrouter.userprefs.cfr.features" = false;

              # Use XDG desktop portal for file picker dialogs.
              # Without this, Firefox falls back to the GTK native file chooser
              # which queries GVfs for bookmarks and times out in minimal VM environments.
              # 0 = never, 1 = always, 2 = auto-detect (default); always-on is safe
              # since the portal works on both host and VMs.
              "widget.use-xdg-desktop-portal.file-picker" = 1;

              # Pages render all text in the system font: document fonts are
              # off except those on the icon allowlist, so icon fonts still load.
              # Setting the allowlist replaces Firefox's default, hence
              # defaultIconFonts is carried over.
              "browser.display.use_document_fonts" = lib.mkDefault 0;
              "browser.display.use_document_fonts.icon_font_allowlist" =
                lib.concatStringsSep ", " (defaultIconFonts ++ ffCfg.iconFontAllowlist);
            }
            // lib.genAttrs
            (lib.concatMap (group: map (type: "font.name.${type}.${group}") ["monospace" "sans-serif" "serif"])
              ["x-western" "x-unicode" "x-cyrillic" "el"])
            (_: lib.mkDefault fontName)
            // {
              "font.size.variable.x-western" = lib.mkDefault fontSize;
              "font.size.monospace.x-western" = lib.mkDefault fontSize;
            }
            // lib.optionalAttrs (ffCfg.homepage != null) {
              "browser.startup.homepage" = ffCfg.homepage;
              "browser.startup.page" = 1; # 0=blank, 1=homepage, 3=resume session
            }
            // lib.optionalAttrs ffCfg.verticalTabs {
              # Native Vertical Tabs - start collapsed, expand on hover
              "sidebar.revamp" = true;
              "sidebar.verticalTabs" = true;
              "sidebar.expandOnHover" = true;
              "sidebar.visibility" = "hide-sidebar"; # Start collapsed
              "sidebar.position_start" = true; # Sidebar on left
            }
            // lib.optionalAttrs (resolvedUA != null) {
              # user.js works for hidden prefs; policies.Preferences silently ignores them
              "general.useragent.override" = resolvedUA;
              # navigator.platform must match the spoofed UA or sites will still detect Linux
              "general.platform.override" =
                if lib.hasInfix "Windows" resolvedUA
                then "Win32"
                else if lib.hasInfix "Macintosh" resolvedUA
                then "MacIntel"
                else "Linux x86_64";
            }
            // lib.optionalAttrs (!isHost) {
              # No GPU/VA-API in headless microVMs - every codec falls back to
              # software decode. AV1 (YouTube's preferred codec when available)
              # is meaningfully more expensive to software-decode than VP9/H264,
              # so force sites to fall back to the cheaper codecs. Host keeps
              # AV1 enabled since it has real hardware decode.
              "media.av1.enabled" = false;
              # Skip DRM/EGL/VA-API probing and llvmpipe GL context setup on
              # every launch: go straight to Gecko's CPU software WebRender
              # (swgl) so the first full-size frame paints faster.
              "gfx.webrender.software" = lib.mkDefault true;
              "media.hardware-video-decoding.enabled" = lib.mkDefault false;
              "widget.dmabuf.force-enabled" = lib.mkDefault false;
              "browser.startup.preXulSkeletonUI" = lib.mkDefault false;
            };

          # Custom CSS for Firefox UI
          userChrome = ''
            @import url("wal-bg.css");

            /* Firefox UI styling with system font */

            /* Apply system font to all UI elements */
            * {
              font-family: "${fontName}", monospace !important;
            }

            /* Tab bar */
            .tabbrowser-tab {
              min-height: 28px !important;
              font-size: ${toString fontSize}px !important;
            }

            /* URL bar */
            #urlbar {
              font-family: "${fontName}", monospace !important;
              font-size: ${toString fontSize}px !important;
            }

            #urlbar-input {
              font-family: "${fontName}", monospace !important;
              font-size: ${toString fontSize}px !important;
            }

            /* Navigation bar */
            #nav-bar {
              padding: 0 !important;
              font-size: ${toString fontSize}px !important;
            }

            /* Bookmarks bar */
            #PlacesToolbarItems {
              font-size: ${toString fontSize}px !important;
            }

            /* Menu items */
            menuitem, menu {
              font-size: ${toString fontSize}px !important;
            }

            /* Sidebar */
            #sidebar-box {
              font-size: ${toString fontSize}px !important;
            }

            ${lib.optionalString ffCfg.verticalTabs ''
              /* Hide horizontal tab bar — vertical tabs are in the sidebar */
              #TabsToolbar {
                visibility: collapse !important;
              }

              /* A sidebar button placed first sits over the collapsed tab
                 strip: center its icon on the tab icons below it. */
              #nav-bar-customization-target > #sidebar-button:first-child {
                padding-inline-start: calc(var(--tab-collapsed-width) / 2 - var(--toolbarbutton-padding-outer) - var(--toolbarbutton-padding-inner) - 8px) !important;
              }
            ''}

            ${lib.optionalString ffCfg.hideFirefoxViewButton ''
              #firefox-view-button {
                display: none !important;
              }
            ''}

            ${lib.optionalString ffCfg.hideAllTabsButton ''
              #alltabs-button {
                display: none !important;
              }
            ''}

            ${lib.optionalString ffCfg.hideSidebarLauncher ''
              /* sidebar-main renders its icon row and the vertical tabs list
                 inside the same Shadow DOM, exposing only an overflow-button
                 ::part() -- no selector can reach the icon row without also
                 hiding the tabs list. Hides the whole light-DOM container
                 instead. */
              #sidebar-container, #sidebar-launcher-splitter {
                display: none !important;
              }
            ''}

            ${lib.optionalString ffCfg.hideWindowControls ''
              .titlebar-buttonbox-container {
                display: none !important;
              }
            ''}

            ${lib.optionalString ffCfg.hideExtensionIcons ''
              /* Pinned extension icons; the Extensions button itself still lists them.
                 Scoped to #nav-bar: CustomizableUI reuses the same widget node when an
                 extension isn't pinned, relocating it into the unified-extensions panel,
                 so an unscoped selector would hide it there too and leave dead rows. */
              #nav-bar .webextension-browser-action {
                display: none !important;
              }
            ''}
          '';

          userContent = ''
            @import url("wal-bg.css");

            /* Apply to internal pages (about:*, etc.) */
            @-moz-document url-prefix("about:") {
              body {
                font-size: ${toString fontSize}px !important;
              }
              h1, h2, h3 {
                font-size: ${toString headerFontSize}px !important;
              }
            }
          '';
        };
      };
    };

    # Pre-clean Firefox search config to prevent HM failures
    # Firefox sometimes recreates search.json.mozlz4 as a real file, blocking HM activation
    systemd.services."home-manager-${username}".preStart = lib.mkAfter ''
      # Backup Firefox search.json.mozlz4 if it's not a symlink
      FF_DIR="/home/${username}/.mozilla/firefox/default"
      if [ -f "$FF_DIR/search.json.mozlz4" ] && [ ! -L "$FF_DIR/search.json.mozlz4" ]; then
        echo "Backing up conflicting Firefox search configuration..."
        mv "$FF_DIR/search.json.mozlz4" "$FF_DIR/search.json.mozlz4.backup-$(date +%s)"
      fi
    '';

    # Pre-warm Firefox's largest read-only store files into guest RAM page cache
    # at idle priority on VMs where Firefox is enabled (no-op on the host).
    systemd.services.hydrix-firefox-prewarm = lib.mkIf (!isHost && ffCfg.prewarm.enable) (let
      hasWaypipe = config.systemd.services ? waypipe-vsock;
      anchor =
        if hasWaypipe
        then "waypipe-vsock.service"
        else "multi-user.target";
    in {
      description = "Pre-warm Firefox binaries into guest page cache";
      wantedBy = [anchor];
      after = [anchor];
      serviceConfig = {
        Type = "oneshot";
        Nice = 19;
        IOSchedulingClass = "idle";
      };
      path = [pkgs.coreutils];
      script = ''
        ff_dir=""
        for d in "${firefoxUnwrapped}/lib/firefox" "${firefoxUnwrapped}"/lib/firefox*; do
          if [ -d "$d" ] && [ -r "$d/libxul.so" ]; then
            ff_dir="$d"
            break
          fi
        done
        if [ -z "$ff_dir" ]; then
          echo "hydrix-firefox-prewarm: libxul.so not found under ${firefoxUnwrapped}/lib" >&2
          exit 0
        fi
        files=(
          "$ff_dir/firefox"
          "$ff_dir/firefox-bin"
          "$ff_dir/libxul.so"
          "$ff_dir/omni.ja"
          "$ff_dir/browser/omni.ja"
        )
        passes=${
          if ffCfg.prewarm.pinActive
          then "2"
          else "1"
        }
        count=0
        bytes=0
        for f in "''${files[@]}"; do
          if [ -r "$f" ]; then
            sz=$(stat -Lc %s "$f" 2>/dev/null || echo 0)
            bytes=$((bytes + sz))
            count=$((count + 1))
          fi
        done
        for _ in $(seq 1 "$passes"); do
          for f in "''${files[@]}"; do
            [ -r "$f" ] && cat "$f" > /dev/null 2>&1 || true
          done
        done
        echo "Pre-warmed $count file(s) ($((bytes / 1048576)) MiB) x $passes pass(es) from $ff_dir"
      '';
    });

    # programs.firefox.package above already gets this into
    # environment.systemPackages via the module's own cfg.package.override.
    # home-manager's per-user profile sits earlier in $PATH than this one,
    # so its package= (further up) must independently also be firefoxWrapped
    # for that to be what "firefox" actually resolves to.
    environment.systemPackages = [
      firefoxExtensionAdd
    ];
  };
}
