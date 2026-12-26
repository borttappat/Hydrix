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

  currentExtensions = ffCfg.extensions;

  # Wal-themed by Hydrix (pywalfox, vimium-ff), ad blocking, and the pentest suggestion.
  builtinExtensions = {
    ublock-origin = {
      id = "uBlock0@raymondhill.net";
      url = "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi";
      description = "Ad and tracker blocking";
    };
    pywalfox = {
      id = "pywalfox@frewacom.org";
      url = "https://addons.mozilla.org/firefox/downloads/latest/pywalfox/latest.xpi";
      description = "Colorscheme sync with pywal";
    };
    vimium-ff = {
      id = "{d7742d87-e61d-4b78-b8a1-b469842139fa}";
      url = "https://addons.mozilla.org/firefox/downloads/latest/vimium-ff/latest.xpi";
      description = "Vim-like keyboard navigation";
    };
    wappalyzer = {
      id = "wappalyzer@crunchlabz.com";
      url = "https://addons.mozilla.org/firefox/downloads/latest/wappalyzer/latest.xpi";
      description = "Technology stack detection";
    };
  };

  # Removed from Hydrix's registry 2026-12-20. They still resolve, with a warning, until the
  # next release; a config keeps one by adding its own extensionRegistry entry.
  retiredExtensions = {
    detach-tab = {
      id = "claymont@mail.com_detach-tab";
      url = "https://addons.mozilla.org/firefox/downloads/latest/detach-tab/latest.xpi";
      description = "Detach tabs to new windows";
    };
    bitwarden = {
      id = "{446900e4-71c2-419f-a6a7-df9c091e268b}";
      url = "https://addons.mozilla.org/firefox/downloads/latest/bitwarden-password-manager/latest.xpi";
      description = "Password manager";
    };
    foxyproxy = {
      id = "foxyproxy@eric.h.jung";
      url = "https://addons.mozilla.org/firefox/downloads/latest/foxyproxy-standard/latest.xpi";
      description = "Proxy management for pentesting";
    };
    singlefile = {
      id = "{531906d3-e22f-4a6c-a102-8057b88a1a63}";
      url = "https://addons.mozilla.org/firefox/downloads/latest/single-file/latest.xpi";
      description = "Save complete web pages";
    };
    darkreader = {
      id = "addon@darkreader.org";
      url = "https://addons.mozilla.org/firefox/downloads/latest/darkreader/latest.xpi";
      description = "Dark mode for all websites";
    };
    styl-us = {
      id = "{7a7a4a92-a2a0-41d1-9fd7-1e92480d612d}";
      url = "https://addons.mozilla.org/firefox/downloads/latest/styl-us/latest.xpi";
      description = "User styles manager for custom website themes";
    };
  };

  # Extension registry: Hydrix's entries plus the config's own
  # (hydrix.graphical.firefox.extensionRegistry), the config's entry winning per name.
  allExtensions =
    lib.mapAttrs (_: e: {hash = null;} // e) (builtinExtensions // retiredExtensions)
    // ffCfg.extensionRegistry;
  # A retired name the config has no entry of its own for.
  usesRetired = name: retiredExtensions ? ${name} && !(ffCfg.extensionRegistry ? ${name});
  amoSlug = url: builtins.elemAt (lib.splitString "/" url) 6;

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
              name = "${name}.xpi";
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
      (builtins.filter (n: allExtensions ? ${n}) extNames));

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
  # px equivalent of Alacritty's pt size, unless overridden.
  fontSize = fontCfg.overrides.firefox or (fontCfg.pxFor "firefox");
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

      # True only when the profile lock symlink points to a live PID; VM
      # restarts / SIGKILL leave a stale lock symlink behind on disk.
      ff_locked() {
        [ -L "$FF_PROFILE/lock" ] || return 1
        local target pid
        target=$(${pkgs.coreutils}/bin/readlink "$FF_PROFILE/lock" 2>/dev/null || true)
        pid="''${target##*:+}"
        [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
      }

      # Scaling follows the compositor per monitor (Wayland preferred/fractional
      # buffer scale), so layout.css.devPixelsPerPx must stay unset: a fixed
      # value pins every window to one scale. Profiles from the launcher's
      # earlier pin-at-launch scaling carry the pref and a .dpi-scale marker;
      # strip both once, while Firefox is not running (it rewrites prefs.js
      # on exit, so editing it under a live instance would not stick).
      if [ -f "$FF_DPI_MARKER" ] && ! ff_locked; then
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
      if [ -d "$FF_PROFILE" ] && ! ff_locked \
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
      if [ -d "$FF_PROFILE" ] && ! ff_locked; then
          if [ ! -f "$FF_XULSTORE" ]; then
              printf '%s\n' '{"chrome://browser/content/browser.xhtml":{"main-window":{"screenX":"0","screenY":"0","width":"1900","height":"1140","sizemode":"normal"}}}' > "$FF_XULSTORE"
          elif ${pkgs.jq}/bin/jq -e '
            ."chrome://browser/content/browser.xhtml"."main-window" as $w
            | ($w == null)
              or (($w.width // "0" | tonumber? // 0) < 800)
              or (($w.height // "0" | tonumber? // 0) < 600)
              or ($w.sizemode == "maximized")
          ' "$FF_XULSTORE" >/dev/null 2>&1; then
              ${pkgs.jq}/bin/jq -c '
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

  # Wal-themed Firefox chrome, vimium, DuckDuckGo cookies, and optional defaultZoom.
  hints = ffCfg.vimiumHints;
  ui = ffCfg.vimiumUi;
  menus = ffCfg.walMenus;
  ddg = ffCfg.walDuckduckgo;
  zoom = ffCfg.defaultZoom;
  chromeDir = "/home/${username}/.mozilla/firefox/default/chrome";
  hintCssPath = "${chromeDir}/vimium-hints.css";
  uiCssPath = "${chromeDir}/vimium-ui.css";
  menuCssPath = "${chromeDir}/wal-menus.css";
  bgCssPath = "${chromeDir}/wal-bg.css";
  ddgJsonPath = "${chromeDir}/ddg-cookies.json";
  hintSel = "#vimium-hint-marker-container div.internal-vimium-hint-marker";

  walCssPaths =
    lib.optional hints.enable hintCssPath
    ++ lib.optional ui.enable uiCssPath
    ++ lib.optionals menus.enable [menuCssPath bgCssPath];
  walThemed = walCssPaths != [] || ddg.enable || zoom != null;

  walCssReload = pkgs.writeText "firefox-wal-css-reload.js" ''
    try {
      const { classes: Cc, interfaces: Ci } = Components;
      const sss = Cc["@mozilla.org/content/style-sheet-service;1"].getService(Ci.nsIStyleSheetService);
      const io = Cc["@mozilla.org/network/io-service;1"].getService(Ci.nsIIOService);
      const sheets = ${builtins.toJSON walCssPaths}.map(path => ({ path, mtime: 0, uri: null }));
      const zoom = ${builtins.toJSON (
      if zoom == null
      then null
      else zoom / 100.0
    )};
      const ddg = { path: ${builtins.toJSON (
      if ddg.enable
      then ddgJsonPath
      else null
    )}, mtime: 0 };
      const pollDdg = () => {
        if (!ddg.path) return;
        try {
          const f = Cc["@mozilla.org/file/local;1"].createInstance(Ci.nsIFile);
          f.initWithPath(ddg.path);
          const mtime = f.exists() ? f.lastModifiedTime : 0;
          if (!mtime || mtime === ddg.mtime) return;
          ddg.mtime = mtime;
          const fis = Cc["@mozilla.org/network/file-input-stream;1"].createInstance(Ci.nsIFileInputStream);
          fis.init(f, -1, 0, 0);
          const sis = Cc["@mozilla.org/scriptableinputstream;1"].createInstance(Ci.nsIScriptableInputStream);
          sis.init(fis);
          const cookies = JSON.parse(sis.read(sis.available()));
          sis.close();
          const cm = Cc["@mozilla.org/cookiemanager;1"].getService(Ci.nsICookieManager);
          const expiry = Date.now() + 365 * 86400000;
          for (const [name, value] of Object.entries(cookies)) {
            try {
              cm.add("duckduckgo.com", "/", name, value, true, false, false, expiry, {},
                Ci.nsICookie.SAMESITE_LAX, Ci.nsICookie.SCHEME_HTTPS, false);
            } catch (e) {}
          }
        } catch (e) {}
      };
      const poll = () => {
        pollDdg();
        for (const s of sheets) {
          try {
            const f = Cc["@mozilla.org/file/local;1"].createInstance(Ci.nsIFile);
            f.initWithPath(s.path);
            const mtime = f.exists() ? f.lastModifiedTime : 0;
            if (mtime === s.mtime) continue;
            const old = s.uri;
            s.uri = mtime ? io.newURI("file://" + s.path + "?" + mtime) : null;
            s.mtime = mtime;
            if (s.uri) sss.loadAndRegisterSheet(s.uri, sss.USER_SHEET);
            if (old) sss.unregisterSheet(old, sss.USER_SHEET);
          } catch (e) {}
        }
      };
      const timer = Cc["@mozilla.org/timer;1"].createInstance(Ci.nsITimer);
      Cc["@mozilla.org/observer-service;1"].getService(Ci.nsIObserverService).addObserver({
        observe() {
          if (zoom !== null) {
            try {
              Cc["@mozilla.org/content-pref/service;1"].getService(Ci.nsIContentPrefService2)
                .setGlobal("browser.content.full-zoom", zoom, null);
            } catch (e) {}
          }
          poll();
          timer.initWithCallback({ notify: poll }, 1000, Ci.nsITimer.TYPE_REPEATING_SLACK);
        },
      }, "final-ui-startup");
    } catch (e) {}
  '';

  generateWalCss = pkgs.writeShellScript "firefox-wal-css" ''
    set -eu
    colors="$HOME/.cache/wal/colors.json"
    [ -f "$colors" ] || exit 0
    mkdir -p "${chromeDir}"
    c() { ${pkgs.jq}/bin/jq -er --arg k "$1" '.colors[$k] // .special[$k]' "$colors"; }
    ${lib.optionalString hints.enable ''
      cat > "${hintCssPath}.tmp" <<EOF
      ${hintSel} {
        background: color-mix(in srgb, $(c ${hints.colors.bg}) ${toString hints.opacity}%, transparent) !important;
        border: ${hints.borderWidth} solid $(c ${hints.colors.border}) !important;
        border-radius: ${hints.borderRadius} !important;
        padding: ${hints.padding} !important;
        box-shadow: ${
        if hints.shadow
        then "0 1px 3px rgba(0, 0, 0, 0.4)"
        else "none"
      } !important;
      }
      ${hintSel} span {
        color: $(c ${hints.colors.text}) !important;
        font-size: ${hints.fontSize} !important;
        ${lib.optionalString (hints.fontFamily != null) ''font-family: "${hints.fontFamily}", monospace !important;''}
        text-shadow: none !important;
      }
      ${hintSel} > .matchingCharacter {
        color: $(c ${hints.colors.match}) !important;
      }
      #vimium-hint-marker-container div.vimiumActiveHintMarker span {
        color: $(c ${hints.colors.active}) !important;
      }
      EOF
      mv "${hintCssPath}.tmp" "${hintCssPath}"
    ''}
    ${lib.optionalString ui.enable ''
      cat > "${uiCssPath}.tmp" <<EOF
      @-moz-document url-prefix("moz-extension://") {
        #vomnibar, #hud-container {
          background: $(c ${ui.colors.bg}) !important;
          color: $(c ${ui.colors.text}) !important;
          border: 1px solid $(c ${ui.colors.border}) !important;
        }
        #vomnibar-search-area {
          border-bottom: 1px solid $(c ${ui.colors.border}) !important;
        }
        #vomnibar input {
          background: $(c ${ui.colors.inputBg}) !important;
          color: $(c ${ui.colors.text}) !important;
          border: none !important;
          box-shadow: none !important;
        }
        #search-area, #hud, #hud-body {
          background: transparent !important;
          color: $(c ${ui.colors.text}) !important;
          border: none !important;
        }
        #vomnibar input::selection {
          background: $(c ${ui.colors.selectedBg}) !important;
          color: $(c ${ui.colors.selectedText}) !important;
        }
        #vomnibar li {
          border-bottom: 1px solid color-mix(in srgb, $(c ${ui.colors.border}) 40%, transparent) !important;
        }
        #vomnibar li :is(.title, em) { color: $(c ${ui.colors.text}) !important; }
        #vomnibar li .url { color: $(c ${ui.colors.url}) !important; }
        #vomnibar li :is(.source, .relevancy), span#hud-match-count {
          color: $(c ${ui.colors.muted}) !important;
        }
        #vomnibar li .match { color: $(c ${ui.colors.match}) !important; }
        #vomnibar li.selected { background: $(c ${ui.colors.selectedBg}) !important; }
        #vomnibar li.selected :is(.title, em, .url, .source, .relevancy, .match) {
          color: $(c ${ui.colors.selectedText}) !important;
        }
      }
      @-moz-document regexp("moz-extension://[^/]+/pages/help_dialog_page.html.*") {
        #container {
          background: $(c ${ui.colors.bg}) !important;
          border-color: $(c ${ui.colors.border}) !important;
        }
        #dialog, h1, h2, .help-description {
          background: transparent !important;
          color: $(c ${ui.colors.text}) !important;
        }
        a, h1 .vim { color: $(c ${ui.colors.url}) !important; }
        a#close, .comma { color: $(c ${ui.colors.muted}) !important; }
        a#close:hover { color: $(c ${ui.colors.text}) !important; }
        div.divider { background-color: $(c ${ui.colors.border}) !important; }
        .key {
          background: $(c ${ui.colors.inputBg}) !important;
          color: $(c ${ui.colors.key}) !important;
          border-color: $(c ${ui.colors.border}) !important;
        }
      }
      EOF
      mv "${uiCssPath}.tmp" "${uiCssPath}"
    ''}
    ${lib.optionalString menus.enable ''
      cat > "${menuCssPath}.tmp" <<EOF
      @-moz-document url-prefix("chrome://") {
        :is(menupopup, panel) {
          --panel-background-color: $(c ${menus.colors.bg}) !important;
          --panel-text-color: $(c ${menus.colors.text}) !important;
          --panel-border-color: $(c ${menus.colors.border}) !important;
          --panel-separator-color: $(c ${menus.colors.border}) !important;
          --text-color-disabled: $(c ${menus.colors.disabled}) !important;
        }
        menupopup :is(menu, menuitem)[_moz-menuactive]:not([disabled]),
        panel .subviewbutton:not([disabled]):hover {
          color: $(c ${menus.colors.hoverText}) !important;
          background-color: $(c ${menus.colors.hoverBg}) !important;
        }
      }
      EOF
      mv "${menuCssPath}.tmp" "${menuCssPath}"
      cat > "${bgCssPath}.tmp" <<EOF
      @-moz-document url-prefix("chrome://") {
        :root, #main-window, #tabbrowser-tabbox, #tabbrowser-tabpanels, browser[type="content"] {
          background-color: $(c ${menus.colors.bg}) !important;
        }
      }
      @-moz-document url("about:blank"), url("about:newtab"), url("about:home") {
        html, body {
          background-color: $(c ${menus.colors.bg}) !important;
        }
      }
      EOF
      mv "${bgCssPath}.tmp" "${bgCssPath}"
    ''}
    ${lib.optionalString ddg.enable ''
      ${pkgs.jq}/bin/jq -c --argjson p ${toString ddg.hoverMix} '
        def key($k): (.colors[$k] // .special[$k]) | ltrimstr("#") | ascii_downcase;
        def dec: explode | map(if . >= 97 then . - 87 else . - 48 end) | .[0] * 16 + .[1];
        def hex: [(. / 16 | floor), (. % 16)] | map("0123456789abcdef"[.:. + 1]) | add;
        def mix($a; $b): [0, 2, 4] | map(. as $i
          | ($a[$i:$i + 2] | dec) as $x | ($b[$i:$i + 2] | dec) as $y
          | ($x + ($y - $x) * $p / 100 | round) | hex) | add;
        {
          "ae": "d",
          "7":  key("${ddg.colors.bg}"),
          "j":  key("${ddg.colors.header}"),
          "9":  key("${ddg.colors.title}"),
          "8":  key("${ddg.colors.text}"),
          "x":  key("${ddg.colors.link}"),
          "aa": key("${ddg.colors.visited}"),
          "21": mix(key("${ddg.colors.hover}"); key("foreground"))
        }' "$colors" > "${ddgJsonPath}.tmp"
      mv "${ddgJsonPath}.tmp" "${ddgJsonPath}"
    ''}
  '';

  firefoxBasePkg =
    if walThemed
    then ffCfg.package.override {extraPrefsFiles = [walCssReload];}
    else ffCfg.package;
  firefoxWrapped = mkFirefoxWrapped firefoxBasePkg;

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
    # Running Firefox windows, through the pywalfox extension.
    hydrix.graphical.colorHooks.pywalfox.command = "${pkgs.pywalfox-native}/bin/pywalfox update 2>/dev/null || true";
    warnings =
      map (n: "hydrix.graphical.firefox.extensions: \"${n}\" is leaving Hydrix's extension registry; to keep it, add its entry to hydrix.graphical.firefox.extensionRegistry in your config (firefox-extension-add ${amoSlug retiredExtensions.${n}.url}).")
      (lib.unique (builtins.filter usesRetired currentExtensions))
      ++ map (n: "hydrix.graphical.firefox.extensions: \"${n}\" is not in hydrix.graphical.firefox.extensionRegistry, so it is not installed.")
      (lib.unique (builtins.filter (n: !(allExtensions ? ${n})) currentExtensions));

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

        # Force-install extensions based on profile. mkDefault per extension, not on the
        # whole attrset: NixOS's own firefox module adds the language packs here at normal
        # priority, which would drop a defaulted attrset entirely. A config overrides one
        # extension's entry with a plain assignment.
        ExtensionSettings = lib.mapAttrs (_: lib.mkDefault) (buildExtensionSettings currentExtensions);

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
            "sidebar.main.tools" = lib.mkDefault {
              Value = "history";
              Status = "user";
            };
            "sidebar.installed.extensions" = lib.mkDefault {
              Value = lib.concatMapStringsSep "," (n: allExtensions.${n}.id) (builtins.filter (n: allExtensions ? ${n}) currentExtensions);
              Status = "user";
            };
            "media.webspeech.synth.dont_notify_on_error" = lib.mkDefault {
              Value = true;
              Status = "user";
            };
            "browser.translations.automaticallyPopup" = lib.mkDefault {
              Value = false;
              Status = "user";
            };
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
            "browser.proton.toolbar.version" = lib.mkDefault {
              Value = 3;
              Status = "user";
            };
            "browser.uiCustomization.state" = lib.mkDefault {
              Status = "user";
              Value = builtins.toJSON {
                placements = {
                  nav-bar = [
                    "sidebar-button"
                    "vertical-spacer"
                    "urlbar-container"
                    "back-button"
                    "forward-button"
                    "downloads-button"
                  ];
                  vertical-tabs = ["tabbrowser-tabs"];
                  TabsToolbar = [];
                  PersonalToolbar = ["personal-bookmarks"];
                  toolbar-menubar = ["menubar-items"];
                  widget-overflow-fixed-list = [];
                  unified-extensions-area = [];
                };
                seen = [];
                dirtyAreaCache = [];
                currentVersion = 24;
                newElementCount = 0;
              };
            };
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
      systemd.user.services.firefox-wal-css = lib.mkIf walThemed {
        Unit.Description = "Generate Firefox chrome/hint CSS from wal colors";
        Service = {
          Type = "oneshot";
          ExecStart = "${generateWalCss}";
        };
        Install.WantedBy = ["default.target"];
      };
      systemd.user.paths.firefox-wal-css = lib.mkIf walThemed {
        Unit.Description = "Regenerate Firefox wal CSS when wal colors change";
        Path.PathChanged = "%h/.cache/wal/colors.json";
        Install.WantedBy = ["default.target"];
      };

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
          _lock_pid=""
          if [ -L "$_ff_prof/lock" ]; then
            _lock_target=$(${pkgs.coreutils}/bin/readlink "$_ff_prof/lock" 2>/dev/null || true)
            _lock_pid="''${_lock_target##*:+}"
          fi
          if [ -n "$_prev" ] && [ "$_prev" != "${fontPrefHash}" ] && [[ "$_lock_pid" =~ ^[0-9]+$ ]] && kill -0 "$_lock_pid" 2>/dev/null; then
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
