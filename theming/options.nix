# Hydrix Theming Options
#
# Graphical environment, Hyprland, fonts, scaling.
# Imported for any system with a graphical environment.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix;
in {
  imports =
    [
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "ui" "opacity" "alacritty"] "Use hydrix.graphical.ui.opacity.overlay (or overlayOverrides.alacritty).")
      (lib.mkRenamedOptionModule ["hydrix" "graphical" "ui" "rofiWidth"] ["hydrix" "graphical" "ui" "launcher" "width"])
      (lib.mkRenamedOptionModule ["hydrix" "graphical" "ui" "rofiHeight"] ["hydrix" "graphical" "ui" "launcher" "height"])
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "scaling" "computed"] "Read hydrix.graphical.ui.* directly; panelRadius and shadowFor moved there.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "font" "standaloneRelations"] "Unused option removed; use hydrix.graphical.font.relations or overrides.")
      (lib.mkRemovedOptionModule ["hydrix" "hyprland" "configFormat"] "Hyprland is Lua-only (0.57+).")
      (lib.mkRemovedOptionModule ["hydrix" "hyprland" "extraBinds"] "Hyprland is Lua-only; use hydrix.hyprland.binds or hydrix.hyprland.config.raw.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "bluelight"] "X11 blugon is gone; configure services.wlsunset in modules/hyprland.nix instead.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "keyboard" "xmodmap"] "X11 xmodmap is gone; use hydrix.graphical.keyboard.xkbFile / layout / xkbOptions.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "ui" "barPadding"] "Unused option removed; the QuickShell bar derives pill padding from hydrix.graphical.ui.gaps.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "ranger" "extraMappings"] "Unused option removed; configure ranger directly in modules/ranger.nix.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "ranger" "extraRifle"] "Unused option removed; configure ranger directly in modules/ranger.nix.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "lockscreen" "fontSize"] "Unused option removed; use hydrix.graphical.lockscreen.clockSize or hydrix.glitch.lock.{clockHeight,dateHeight}.")
      (lib.mkRemovedOptionModule ["hydrix" "graphical" "lockscreen" "verifyText"] "Unused option removed; not read by hyprlock or SDDM.")
    ]
    ++ map (o: lib.mkRemovedOptionModule ["hydrix" "graphical" "scaling" o] "X11 DPI scaling is gone; Hyprland uses scaling.hyprInternalScale.")
    ["auto" "applyOnLogin" "referenceDpi" "standaloneScaleFactor"]
    ++ map (o: lib.mkRemovedOptionModule ["hydrix" "graphical" "font" o] "Font profiles are gone: hydrix.graphical.font.size sets every size, font.package installs the family, and fonts.packages (it merges) adds more fonts.")
    ["profile" "profileMap" "packageMap" "packages" "vmPackages" "familySizes"];

  options.hydrix.graphical = {
    enable = lib.mkEnableOption "Hydrix graphical environment";

    walrgbExtraCommands = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = ''
        Extra shell commands appended to hydrix colors set and hydrix colors random (walrgb
        and randomwalrgb in VMs) after the core theming steps. Runs as bash in a subshell
        after wal has populated ~/.cache/wal/; a failure is reported and the rest carries on.

        Available variables:
          HEX_CODE   — accent color (color2 from wal palette), no leading #
          file_path  — path to the wallpaper that was applied

        Full wal palette (all 16 colors, background, foreground, special colors)
        is accessible at ~/.cache/wal/colors.json. Use jq to extract any entry
        and convert to any format your program needs — RGB, HSL, decimal, etc.

        Example — OpenRGB keyboard with a specific palette color:
          hydrix.graphical.walrgbExtraCommands = '''
            COLOR=$(jq -r '.colors.color4' ~/.cache/wal/colors.json | sed 's/#//')
            if command -v openrgb >/dev/null 2>&1; then
              openrgb --device 0 --mode static --color "$COLOR"
            fi
          ''';

        Example — convert to decimal RGB for a custom tool:
          hydrix.graphical.walrgbExtraCommands = '''
            C=$(jq -r '.colors.color2' ~/.cache/wal/colors.json | sed 's/#//')
            R=$((16#''${C:0:2})); G=$((16#''${C:2:2})); B=$((16#''${C:4:2}))
            my-rgb-tool --color "$R,$G,$B"
          ''';
      '';
    };

    colorHooks = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          command = lib.mkOption {
            type = lib.types.str;
            description = "Runs as the user, in a subshell, after the wal cache changed; a failure is reported and the rest carries on.";
          };
          order = lib.mkOption {
            type = lib.types.int;
            default = 500;
            description = "Lower runs first (the compositor is 100).";
          };
          init = lib.mkOption {
            type = lib.types.bool;
            default = false;
            description = ''
              Writes a file other programs read when they start: also runs at login
              (init-wal-cache) and, in a microVM, before the others when the host's colors
              arrive.
            '';
          };
        };
      });
      default = {};
      example = lib.literalExpression ''
        {
          myBar = { command = "pkill -USR1 my-bar"; };
        }
      '';
      description = ''
        What reloads each program's colors, by name. Each Hydrix program module adds its own
        (hyprland, gtk, alacritty, zathura, zellij, swaync, pywalfox, glitch); hydrix colors
        refresh runs them all, on the host and in VMs. Add one to recolor your own program, or
        set `<name>.command = "true";` to skip one. Unlike walrgbExtraCommands, these also run
        when colors are restored or pushed into a VM.
      '';
    };

    pywal.pin.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Use pywal 3.3.0 (dylanaraps/pywal), built against the system's Python,
        instead of the pywal16 fork current nixpkgs ships, which forces
        saturation onto near-black backgrounds and tints color0/color8. Also
        installs a faster `wal` backend for it with byte-identical palettes.
        Host only: VMs only load saved themes. Set false for upstream pywal.
      '';
    };

    pywal.precache.enable = lib.mkOption {
      type = lib.types.bool;
      default = cfg.graphical.pywal.pin.enable;
      defaultText = lib.literalExpression "config.hydrix.graphical.pywal.pin.enable";
      description = ''
        Pre-generate pywal's scheme cache for every wallpaper in
        `pywal.precache.directories` in the background (at login and when a
        directory changes), so hydrix colors set/random only apply colors.
        Requires `pywal.pin.enable`.
      '';
    };

    pywal.precache.directories = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["/home/${cfg.username}/wallpapers" "${cfg.paths.configDir}/wallpapers"];
      defaultText = lib.literalExpression ''["/home/''${username}/wallpapers" "''${config.hydrix.paths.configDir}/wallpapers"]'';
      description = "Wallpaper directories to pre-cache; missing ones are skipped. Defaults match hydrix colors random's.";
    };

    starship.enable =
      lib.mkEnableOption ''
        the starship prompt in fish. Its init script is generated at build time (no
        `starship init` per shell) and starship.config is written to
        ~/.config/starship.toml as a plain, editable file (rebuild restores it)''
      // {default = true;};

    starship.config = lib.mkOption {
      type = lib.types.lines;
      default = builtins.readFile ./programs/starship.toml;
      defaultText = lib.literalMD "Hydrix's prompt, `theming/programs/starship.toml`";
      description = "Contents of ~/.config/starship.toml (TOML); empty uses starship's defaults.";
    };

    firefox.hostEnable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install Firefox on the host system. Set to false to keep browsing in VMs only
        (the host is offline unless `hydrix isolate off`).
      '';
    };

    firefox.package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.firefox;
      defaultText = lib.literalExpression "pkgs.firefox";
      example = lib.literalExpression "pkgs.firefox-esr";
      description = ''
        Firefox package wrapped by the Hydrix launcher. Release builds enforce
        add-on signing; use firefox-esr or firefox-devedition to install
        unsigned local extensions.
      '';
    };

    firefox.userAgent = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Firefox user-agent string, set as a locked policy preference.
        Accepts a named preset or a raw UA string. null = Firefox real UA.
        Presets: "edge-windows", "chrome-windows", "chrome-mac",
                 "safari-mac", "firefox-windows"
      '';
      example = "edge-windows";
    };

    firefox.extensionRegistry = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          id = lib.mkOption {type = lib.types.str;};
          url = lib.mkOption {type = lib.types.str;};
          hash = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = ''
              Optional pinned content hash (SRI format, e.g. "sha256-...=") for
              this extension's .xpi. When set, the extension is fetched once at
              build time via pkgs.fetchurl and hash-verified instead of
              Firefox fetching url live at runtime. Opt-in per extension; users
              who don't need reproducible/audited fetches can leave this null
              and nothing changes. Deliberately not pkgs.fetchFirefoxAddon --
              that function unpacks the .xpi, rewrites manifest.json (injects
              a legacy "applications" key) and re-zips, but keeps the
              *original* META-INF/manifest.mf, so the digest it lists for
              manifest.json no longer matches; Firefox rejects the result as
              "not correctly signed". Plain fetchurl makes zero content
              changes, keeping the signature intact. Get a hash with:
                nix store prefetch-file <versioned-xpi-url>
              Use a specific versioned download URL for `url` when setting a
              hash, not an AMO "latest" redirect, since the pinned hash will
              stop matching once "latest" moves on to a new version.
            '';
          };
          description = lib.mkOption {
            type = lib.types.str;
            default = "";
          };
        };
      });
      default = {};
      description = ''
        Firefox extensions available to firefox.extensions, by name. Hydrix
        provides ublock-origin, pywalfox, vimium-ff and wappalyzer; entries a
        config sets add to these (same name: the config's entry wins).
        `firefox-extension-add <slug>` prints an entry for any AMO extension.
      '';
    };

    firefox.extensions = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = ["ublock-origin" "pywalfox" "vimium-ff"];
      description = ''
        Firefox extensions to force-install, by name from firefox.extensionRegistry.
        A profile's own list (profiles/<name>/default.nix) replaces this one.
      '';
      example = ["ublock-origin" "pywalfox" "vimium-ff"];
    };

    firefox.search.default = lib.mkOption {
      type = lib.types.str;
      default = "ddg";
      description = "Default search engine for Firefox. Use the engine short name (ddg, google, etc.).";
    };

    firefox.verticalTabs = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Enable vertical tabs sidebar. The horizontal tab bar is hidden and the
        sidebar collapses to an icon strip, expanding on hover.
      '';
    };

    firefox.iconFontAllowlist = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [];
      example = ["Anthropic Icons"];
      description = ''
        Extra icon font families pages may still load. Firefox renders all page
        text in the system font (browser.display.use_document_fonts = 0) and
        only lets fonts on its icon allowlist through; these are appended to
        Firefox's built-in list (Material Icons/Symbols, FontAwesome, ...).
      '';
    };

    firefox.uidensity = lib.mkOption {
      type = lib.types.int;
      default = 1;
      description = "Firefox UI density: 0 = normal, 1 = compact, 2 = touch.";
    };

    firefox.homepage = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        URL to use as Firefox's startup homepage. null = Firefox default (about:home).
        Applied as browser.startup.homepage with startup page set to show homepage.
      '';
      example = "https://example.com";
    };

    firefox.newTab = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = ''
        Controls the new tab page. null = Firefox default (activity stream).
        Set to "about:blank" for a blank new tab, or any URL to open that page
        on new tabs (requires the New Tab Override extension for custom URLs).
      '';
      example = "about:blank";
    };

    firefox.hideFirefoxViewButton = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Hide the Firefox View toolbar button (recently closed tabs, synced tabs, tab pickup).";
    };

    firefox.hideAllTabsButton = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''Hide the "List all tabs" dropdown button at the end of the tab bar.'';
    };

    firefox.hideSidebarLauncher = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Hide the entire sidebar area (history/bookmarks/synced-tabs icon row
        and the vertical tabs list panel both live inside it as one Shadow
        DOM component, so there's no way to remove the icon row alone).
        Tabs still work via Ctrl+Tab and keyboard shortcuts; verticalTabs'
        own tab list just isn't visible.
      '';
    };

    firefox.hideWindowControls = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Hide the minimize/maximize/close buttons Firefox draws in its own
        titlebar (shown at the end of the nav bar when the tab strip is
        hidden, as with verticalTabs).
      '';
    };

    firefox.hideExtensionIcons = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Hide individual pinned extension icons from the toolbar. Extensions
        stay reachable via the Extensions (puzzle-piece) button.
      '';
    };

    firefox.vimiumHints = let
      strOpt = default:
        lib.mkOption {
          type = lib.types.str;
          inherit default;
        };
    in {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Theme vimium-ff link hints from wal colors, reloaded live.";
      };
      colors = {
        bg = strOpt "color0";
        border = strOpt "color4";
        text = strOpt "foreground";
        match = strOpt "color4";
        active = strOpt "foreground";
      };
      opacity = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 100;
        description = "Hint background opacity in percent. Text stays opaque.";
      };
      borderRadius = strOpt "3px";
      borderWidth = strOpt "1px";
      padding = strOpt "1px 3px";
      fontSize = strOpt "11px";
      fontFamily = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Hint font. Null keeps the page's system font.";
      };
      shadow = lib.mkOption {
        type = lib.types.bool;
        default = true;
      };
    };

    firefox.vimiumUi = let
      strOpt = default:
        lib.mkOption {
          type = lib.types.str;
          inherit default;
        };
    in {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Theme the vimium-ff vomnibar, HUD and help dialog from wal colors, reloaded live.";
      };
      colors = {
        bg = strOpt "background";
        text = strOpt "foreground";
        border = strOpt "color8";
        inputBg = strOpt "color0";
        selectedBg = strOpt "color3";
        selectedText = strOpt "background";
        url = strOpt "color4";
        match = strOpt "color1";
        muted = strOpt "color8";
        key = strOpt "color3";
      };
    };

    firefox.walMenus = let
      strOpt = default:
        lib.mkOption {
          type = lib.types.str;
          inherit default;
        };
    in {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Theme Firefox menus, panels, and first-paint chrome background from wal colors, reloaded live.";
      };
      colors = {
        bg = strOpt "background";
        text = strOpt "foreground";
        border = strOpt "color8";
        disabled = strOpt "color8";
        hoverBg = strOpt "color3";
        hoverText = strOpt "background";
      };
    };

    firefox.defaultZoom = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 30 500);
      default = null;
      example = 110;
      description = ''
        Default page zoom in percent (Settings > General > Default zoom), set at
        every startup. Scales web content only, on top of the compositor scale;
        per-site zoom still works. Null leaves Firefox's own setting alone.
      '';
    };

    firefox.walDuckduckgo = let
      strOpt = default:
        lib.mkOption {
          type = lib.types.str;
          inherit default;
        };
    in {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Theme DuckDuckGo from wal colors through its own appearance settings
          (first-party cookies), set at startup and whenever wal colors change.
          Leave pywalfox's DuckDuckGo toggle off alongside this.
        '';
      };
      colors = {
        bg = strOpt "background";
        header = strOpt "background";
        title = strOpt "foreground";
        text = strOpt "color15";
        link = strOpt "color4";
        visited = strOpt "color5";
        hover = strOpt "background";
      };
      hoverMix = lib.mkOption {
        type = lib.types.ints.between 0 100;
        default = 10;
        description = "Percent of foreground mixed into the hover/module background, so it stands out from the page.";
      };
    };

    helix = {
      enable = lib.mkEnableOption "Helix editor with Hydrix wal theme integration" // {default = true;};
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.helix;
        defaultText = lib.literalExpression "pkgs.helix";
        description = "Helix package to install (e.g. pkgs.helix or pkgs.evil-helix).";
      };
      walTheme.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Generate base16_subtle.toml with a wal color0/color8 blended selection on hx launch and wal color changes.";
      };
      configText = lib.mkOption {
        type = lib.types.nullOr lib.types.lines;
        default = builtins.readFile ./programs/helix.toml;
        defaultText = lib.literalMD "Hydrix's config, `theming/programs/helix.toml`";
        description = "Writable ~/.config/helix/config.toml contents written on home-manager activation. Null leaves config.toml unmanaged.";
      };
    };

    vim = {
      enable = lib.mkEnableOption "vim with a wal-colored ~/.vimrc" // {default = true;};
      vimrc = lib.mkOption {
        type = lib.types.lines;
        default = builtins.readFile ./programs/vimrc;
        defaultText = lib.literalMD "Hydrix's vimrc, `theming/programs/vimrc`";
        description = "Contents of ~/.vimrc, written as a plain, editable file on activation (rebuild restores it).";
      };
    };

    zathura.recolor = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable document recoloring (dark mode).";
    };

    zathura.recolorReverseVideo = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Recolor images that use reverse video.";
    };

    zathura.recolorKeepHue = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Preserve original hue when recoloring.";
    };

    zathura.selectionClipboard = lib.mkOption {
      type = lib.types.str;
      default = "clipboard";
      description = "Clipboard target for text selection: clipboard or primary.";
    };

    zathura.scrollPageAware = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Stop scrolling at page boundaries.";
    };

    zathura.scrollFullOverlap = lib.mkOption {
      type = lib.types.str;
      default = "0.01";
      description = "Overlap fraction kept visible when scrolling a full page.";
    };

    zathura.scrollStep = lib.mkOption {
      type = lib.types.int;
      default = 100;
      description = "Scroll step size in pixels.";
    };

    zathura.zoomMin = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Minimum zoom level (percent).";
    };

    zathura.zoomMax = lib.mkOption {
      type = lib.types.int;
      default = 400;
      description = "Maximum zoom level (percent).";
    };

    zathura.zoomStep = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Zoom step size (percent).";
    };

    zathura.incrementalSearch = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Highlight matches while typing the search query.";
    };

    zathura.sandbox = lib.mkOption {
      type = lib.types.str;
      default = "none";
      description = "Sandbox level: none, normal, or strict.";
    };

    zathura.mappings = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {
        D = "toggle_page_mode";
        r = "reload";
        R = "rotate";
        K = "zoom in";
        J = "zoom out";
        i = "recolor";
        p = "print";
      };
      description = "Key mappings — attrset of key → command.";
    };

    zathura.extraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Additional lines appended to zathurarc verbatim.";
    };

    alacritty.cursor.shape = lib.mkOption {
      type = lib.types.str;
      default = "Underline";
      description = "Cursor shape: Block, Underline, or Beam.";
    };

    alacritty.cursor.blinking = lib.mkOption {
      type = lib.types.str;
      default = "Always";
      description = "Cursor blinking mode: Never, Off, On, Always.";
    };

    alacritty.cursor.thickness = lib.mkOption {
      type = lib.types.float;
      default = 0.35;
      description = "Cursor thickness (0.0–1.0). Applies to Underline and Beam styles.";
    };

    alacritty.cursor.unfocusedHollow = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Show a hollow cursor when the window is unfocused.";
    };

    alacritty.cursor.blinkTimeout = lib.mkOption {
      type = lib.types.int;
      default = 0;
      description = "Seconds of inactivity after which blinking stops. 0 = never stop.";
    };

    alacritty.cursor.blinkInterval = lib.mkOption {
      type = lib.types.int;
      default = 500;
      description = "Cursor blink interval in milliseconds.";
    };

    alacritty.selection.saveToClipboard = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Copy selected text to the system clipboard automatically.";
    };

    alacritty.vmCtrlVPaste = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        In VMs, Ctrl+V pastes through Alacritty (outside vi mode) instead of
        reaching the shell. fish binds Ctrl+V to wl-paste, which has no
        data-control in a VM and maps a blank window it cannot close.
        Programs in a VM terminal no longer receive Ctrl+V (vim's block select).
      '';
    };

    alacritty.keyboardNav = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Keyboard-only navigation in Alacritty: vi mode (Q leaves it), jump hints (S, Shift+S
          in vi mode), copy hints (Ctrl+Shift+L/P/H/I/U, Ctrl+Shift+O opens a URL), Ctrl+Shift
          font size keys for every window (alacritty-font-size), and the key list on `:` in vi
          mode or `hydrix keys` in a shell.
        '';
      };
      viModeKeys = lib.mkOption {
        type = lib.types.str;
        default = "Ctrl+Shift+Space  enter";
        example = "CapsLock / Ctrl+Shift+Space  toggle";
        description = "How vi mode is entered, as the key list shows it (bind extra keys in programs.alacritty.settings.keyboard.bindings).";
      };
      fontSizeKeys = lib.mkOption {
        type = lib.types.submodule {
          options = lib.genAttrs ["up" "down" "reset"] (_: lib.mkOption {type = lib.types.str;});
        };
        default = let
          shiftedQuestionMark = ["se" "fi" "no" "dk" "de" "at" "ch"];
        in
          if builtins.elem (config.hydrix.graphical.keyboard.layout or "us") shiftedQuestionMark
          then {
            up = "?";
            down = "_";
            reset = "=";
          }
          else {
            up = "+";
            down = "_";
            reset = ")";
          };
        defaultText = lib.literalMD "the characters Shift with +, - and 0 type on hydrix.graphical.keyboard.layout (`? _ =` on se/de/no/dk/fi, else `+ _ )`)";
        description = ''
          Characters for Ctrl+Shift font size up, down and reset. Alacritty matches the character
          the key types with Shift held, so they depend on the layout; `alacritty --print-events`
          shows them.
        '';
      };
    };

    fish.viKeyBindings = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable vi key bindings in fish shell.";
    };

    fish.abbreviations = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = let
        dir = cfg.paths.configDir;
      in
        {
          nf = "nix search nixpkgs";
          nfu = "nix flake update --flake ${dir}";
          nfuh = "nix flake update --flake ${dir} hydrix";
          ncg = "sudo nix-collect-garbage -d";
          hyd = "cd ${dir} && git status";
          s = "shard";
          sb = "shard builder";
          sbu = "shard builder update";
          hi = "hydrix isolate";
          hbg = "hydrix-breakglass";
          hf = "hydrix focus";
        }
        // lib.optionalAttrs cfg.isHost {rb = "rebuild";};
      defaultText = lib.literalMD "abbreviations for Hydrix's commands (`s` for shard, `rb` for rebuild, ...)";
      description = ''
        fish abbreviations Hydrix adds. Setting this replaces the whole set ({} for none);
        programs.fish.shellAbbrs in home-manager adds to it, and a name set there wins.
      '';
    };

    fish.theme = lib.mkOption {
      type = lib.types.lines;
      default = ''
        set -g fish_color_autosuggestion 555 brblack
        set -g fish_color_cancel -r
        set -g fish_color_command blue
        set -g fish_color_comment red
        set -g fish_color_cwd green
        set -g fish_color_cwd_root red
        set -g fish_color_end green
        set -g fish_color_error brred
        set -g fish_color_escape brcyan
        set -g fish_color_history_current --bold
        set -g fish_color_host normal
        set -g fish_color_host_remote yellow
        set -g fish_color_normal normal
        set -g fish_color_operator brcyan
        set -g fish_color_param cyan
        set -g fish_color_quote yellow
        set -g fish_color_redirection cyan --bold
        set -g fish_color_search_match --background=111
        set -g fish_color_selection white --bold --background=brblack
        set -g fish_color_status red
        set -g fish_color_user brgreen
        set -g fish_color_valid_path --underline
        set -g fish_pager_color_completion normal
        set -g fish_pager_color_description B3A06D yellow -i
        set -g fish_pager_color_prefix cyan --bold --underline
        set -g fish_pager_color_progress brwhite --background=cyan
        set -g fish_pager_color_selected_background -r

        set fish_cursor_default underscore blink
        set fish_cursor_insert underscore blink
        set fish_cursor_replace_one underscore blink
        set fish_cursor_visual underscore blink
      '';
      description = "fish syntax colors (terminal palette names, so wal colors them) and vi-mode cursor shapes; empty keeps fish's own.";
    };

    standalone = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Enable standalone graphical environment for libvirt VMs.
        When true (also requires hydrix.hyprland.enable = true), the VM gets
        its own Hyprland desktop for use with virt-manager. When false
        (default), the graphical stack stays off (headless mode).
      '';
    };

    # Theme
    colorscheme = lib.mkOption {
      type = lib.types.str;
      default = cfg.colorscheme;
      description = "Graphical colorscheme (defaults to hydrix.colorscheme)";
    };

    polarity = lib.mkOption {
      type = lib.types.enum ["dark" "light"];
      default = "dark";
      description = "Color scheme polarity";
    };

    stylix.autoTheme =
      (lib.mkEnableOption ''
        full Stylix auto-theming (stylix.autoEnable) instead of Hydrix's curated
        target whitelist. Only meaningful when the consuming flake supplies the
        `stylix` input at all -- otherwise Stylix isn't loaded and this is a
        no-op. Lets Stylix theme any program it recognizes, including ones
        Hydrix has no curated wiring for (a new terminal, a new browser, etc.).
        GTK, zathura, alacritty, and fish stay wal-owned regardless of this
        setting -- see hydrix.graphical.stylix.exclusive to hand those over too.
        Off by default: Stylix then themes only the targets Hydrix lists
      '')
      // {
        default = false;
      };

    stylix.exclusive = lib.mkEnableOption ''
      let Stylix theme GTK, zathura, alacritty, and fish too, instead of
      Hydrix's own wal-driven theming for those specific apps. Only
      meaningful when the consuming flake supplies the `stylix` input at all.
      This is an all-or-nothing switch for those four apps: it doesn't just
      lift Stylix's `mkForce false`, it also disables Hydrix's own delivery
      mechanisms for them (the gtk-wal.css @import, the zathura launch
      wrapper) which would otherwise keep overriding whatever Stylix sets.
      For users who want Stylix as their sole theming engine rather than
      Hydrix's wal-based per-app theming
    '';

    # Font
    font = {
      family = lib.mkOption {
        type = lib.types.str;
        default = "Iosevka";
        description = "System font family";
      };

      package = lib.mkOption {
        type = lib.types.nullOr lib.types.package;
        default = pkgs.iosevka-normal;
        defaultText = lib.literalExpression "pkgs.iosevka-normal";
        example = lib.literalExpression "pkgs.jetbrains-mono";
        description = ''
          Package providing font.family, installed on the host and in every VM.
          null when another package installs the family (fonts.packages).
        '';
      };

      size = lib.mkOption {
        type = lib.types.number;
        default = 11;
        description = ''
          The one font size setting. Alacritty and GTK use it in points; QuickShell (bar,
          dashboard, launcher, popups, notifications), swaync and Firefox use the same
          size in pixels (size * 4/3). GRUB and Plymouth derive their fontSize from it.
          Supports decimals (e.g., 10.5).
        '';
      };

      relations = lib.mkOption {
        type = lib.types.attrsOf lib.types.float;
        default = {};
        example = {notifications = 0.8;};
        description = ''
          Optional multipliers on font.size for one surface: quickshell (bar, dashboard,
          launcher, popups), notifications (QuickShell's and swaync) and firefox (page text).
          Unset ones are 1.0.
        '';
      };

      pxFor = lib.mkOption {
        type = lib.types.functionTo lib.types.int;
        internal = true;
        readOnly = true;
        default = name: builtins.floor (cfg.graphical.font.size * 4.0 / 3 * (cfg.graphical.font.relations.${name} or 1.0));
        description = "A surface's text size in pixels: font.size * 4/3 * relations.<name>.";
      };

      overrides = lib.mkOption {
        type = lib.types.attrsOf lib.types.number;
        default = {};
        example = {alacritty = 10.5;};
        description = ''
          Direct font size overrides per app (alacritty, firefox, firefoxHeader).
          Bypasses font.size and relations. Supports decimals for apps like alacritty
          that use 0.5 increments.
        '';
      };

      familyOverrides = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "Font family overrides per surface (launcher, glitch).";
      };

      extraPackages = lib.mkOption {
        type = lib.types.listOf lib.types.package;
        default = [];
        description = "More font packages for the host and every VM, next to font.package and the DejaVu and Noto Color Emoji fallbacks Hydrix always installs.";
      };
    };

    # Keyboard
    keyboard = {
      layout = lib.mkOption {
        type = lib.types.str;
        default = "us";
        description = "XKB keyboard layout for Hyprland. E.g. 'us', 'se', 'de'.";
        example = "se";
      };

      variant = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "XKB keyboard variant. Leave empty for the default variant.";
        example = "dvorak";
      };

      xkbOptions = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "XKB options string for Wayland compositors (e.g. 'caps:ctrl_modifier'). Comma-separated.";
        example = "caps:ctrl_modifier";
      };

      xkbFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Custom XKB keymap file for Wayland compositors. When set, takes precedence
          over layout, variant, and xkbOptions. Use pkgs.writeText to generate from
          inline content in your machine config:

            hydrix.graphical.keyboard.xkbFile = pkgs.writeText "my-keymap" '''
              xkb_keymap { xkb_symbols { include "pc+se+inet(evdev)" ... }; };
            ''';
        '';
      };
    };

    # UI
    ui = {
      gaps = lib.mkOption {
        type = lib.types.int;
        default = 10;
        description = "Hyprland gap size (px): screen-to-bar, bar-to-window, window-to-window";
      };

      gapsStandaloneRelation = lib.mkOption {
        type = lib.types.float;
        default = 1.0;
        description = "Gap multiplier in standalone mode";
      };

      border = lib.mkOption {
        type = lib.types.int;
        default = 2;
        description = "Window border width";
      };

      pillRadius = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "Border radius for the bar's island pills (px). null = derive from cornerRadius * pillRadiusScale";
      };

      pillRadiusScale = lib.mkOption {
        type = lib.types.float;
        default = 2.0;
        description = "Multiplier applied to cornerRadius to get the bar pill radius when pillRadius is null";
      };

      barGaps = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = null;
        description = "Bar floating margins (null = gaps/2)";
      };

      padding = lib.mkOption {
        type = lib.types.int;
        default = 8;
        description = "General padding";
      };

      paddingSmall = lib.mkOption {
        type = lib.types.int;
        default = 5;
        description = "Small padding";
      };

      cornerRadius = lib.mkOption {
        type = lib.types.int;
        default = 1;
        description = "Window corner radius";
      };

      shadow = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Drop shadows on windows (Hyprland), dashboard blocks, bar pills, the launcher and notifications";
        };

        strength = lib.mkOption {
          type = lib.types.numbers.nonnegative;
          default = 1.0;
          description = ''
            Multiplier on every shadow's opacity and size (1.0 = default look).
            Each program keeps its own baseline, since GTK and Hyprland draw
            shadows differently; this scales them together.
          '';
        };
      };

      # A Hyprland window's visible corner is its rounding plus the border
      # drawn outside it; GTK panels (eww blocks) sit one px under that
      # so their plain circular corners read the same as the squarer windows.
      panelRadius = lib.mkOption {
        type = lib.types.int;
        readOnly = true;
        default = lib.max 0 (cfg.graphical.ui.cornerRadius + cfg.graphical.ui.border - 1);
        description = "Corner radius for panels (dashboard, launcher, notifications), derived from cornerRadius and border.";
      };

      # GTK box-shadow for a surface, from that surface's baseline blur (px)
      # and alpha at strength 1.0. `room` is the space the shadow needs around
      # the surface (one px more at the bottom for the 1px drop), 0 when
      # shadows are off.
      shadowFor = lib.mkOption {
        type = lib.types.functionTo lib.types.attrs;
        readOnly = true;
        default = {
          blur,
          alpha,
        }: let
          sh = cfg.graphical.ui.shadow;
          b = builtins.floor (blur * sh.strength + 0.5);
        in
          if sh.enable && sh.strength > 0
          then {
            css = "0 1px ${toString b}px rgba(0, 0, 0, ${toString (lib.min 1.0 (alpha * sh.strength))})";
            room = b;
            roomBottom = b + 1;
          }
          else {
            css = "none";
            room = 0;
            roomBottom = 0;
          };
        description = "`{ blur, alpha }` to `{ css, room, roomBottom }`: a GTK box-shadow scaled by ui.shadow.";
      };

      workspaceLabels = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {
          "1" = "I";
          "2" = "II";
          "3" = "III";
          "4" = "IV";
          "5" = "V";
          "6" = "VI";
          "7" = "VII";
          "8" = "VIII";
          "9" = "IX";
          "10" = "X";
        };
        description = "Workspace display labels";
      };

      workspaceDescriptions = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = {};
        description = "Per-workspace descriptions";
      };

      opacity = {
        active = lib.mkOption {
          type = lib.types.float;
          default = 0.95;
          description = "Active window opacity (1.0 = no transparency)";
        };

        inactive = lib.mkOption {
          type = lib.types.float;
          default = 0.95;
          description = "Inactive window opacity (1.0 = no transparency)";
        };

        exclude = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = ["Alacritty" "imv" "mpv" "vlc"];
          description = "Windows excluded from opacity rules";
        };

        overlay = lib.mkOption {
          type = lib.types.float;
          default = 0.85;
          description = "Background opacity shared by alacritty, the bar, the launcher, the dashboard and notifications. Text stays opaque. Also sets the layer blur cutoff for the layer-shell surfaces.";
        };

        overlayOverrides = lib.mkOption {
          type = lib.types.attrsOf lib.types.float;
          default = {};
          description = "Per-app overrides for overlay opacity, keyed by app name (alacritty, bar, launcher, quickshell, notifications)";
        };
      };

      launcher.width = lib.mkOption {
        type = lib.types.int;
        default = 600;
        description = "Launcher (hydrix-menu) window width";
      };

      launcher.height = lib.mkOption {
        type = lib.types.int;
        default = 400;
        description = "Launcher (hydrix-menu) window height";
      };

      launcher.menu = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = ''
          Executable behind `hydrix-menu`, the menu every Hydrix launcher and picker uses
          (hydrix-apps, vm-launch, vm-select, hydrix focus menu, the encrypted VM unlock prompt).
          Set by hydrix.quickshell.launcher; null is an
          assertion error. A program taking
            `dmenu [--prompt P] [--lines N] [--width W] [--password]`: lines on stdin, the
              choice (or the typed text when nothing matches) on stdout
            `drun` / `run`: an application / a PATH program; the command to start on stdout
          exiting 0 with a choice and non-zero without one. hydrix-menu starts drun and run
          choices through `hyprctl dispatch exec`.
        '';
        example = lib.literalExpression ''"''${myLauncher}/bin/my-launcher"'';
      };

      notifications = {
        width = lib.mkOption {
          type = lib.types.int;
          default = 300;
          description = "Notification popup width (px)";
        };

        offset = lib.mkOption {
          type = lib.types.int;
          default = 5;
          description = "Notification clearance past a tiled window's edge, on both axes";
        };

        offsetCompensation = lib.mkOption {
          type = lib.types.submodule {
            options = {
              x = lib.mkOption {
                type = lib.types.int;
                default = 0;
                description = "Extra px added to the notification X offset";
              };
              y = lib.mkOption {
                type = lib.types.int;
                default = 0;
                description = "Extra px added to the notification Y offset";
              };
            };
          };
          default = {};
          description = ''
            Empirical per-machine fudge on top of notifications.offset. gaps and
            offset are logical-pixel values; at a fractional display scale the
            width-derived (X) and height-derived (Y) offsets don't necessarily
            round to the physical framebuffer the same way, since a non-square
            resolution has no reason to carry the same rounding remainder on both
            axes. It is tuned by eye once per machine: hand-edit the padding of
            `.notification-background` in `~/.config/swaync/style.css`, run
            `swaync-client -rs`, then set the confirmed value here.
          '';
        };

        popups = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Show notification popups. When off, notifications only land in the panel (swaync-client -t).";
        };

        sound = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Notification sound file (e.g., "bell.wav"), played with canberra-gtk-play.
            Empty string or null disables sound.
          '';
          example = "bell.wav";
        };

        daemon = lib.mkOption {
          type = lib.types.enum ["swaync" "none"];
          default = "swaync";
          description = ''
            The notification daemon: swaync (popups, panel, every option here), or none, for a
            daemon of your own that owns org.freedesktop.Notifications. Notifications from VMs
            reach either through the host relay.
          '';
        };

        command = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = ''
            Executable run for every notification (swaync script, SWAYNC_SUMMARY, SWAYNC_BODY,
            SWAYNC_APP_NAME, SWAYNC_URGENCY, SWAYNC_CATEGORY, ... in its environment), popups on
            or off, do not disturb included. Notifications forwarded from a VM carry category
            `hydrix-vm-<vm>` and untrusted text. null: none.
          '';
        };

        timeout = {
          low = lib.mkOption {
            type = lib.types.int;
            default = 5;
            description = "Seconds before low-urgency notifications expire. 0 = never.";
          };
          normal = lib.mkOption {
            type = lib.types.int;
            default = 10;
            description = "Seconds before normal-urgency notifications expire. 0 = never.";
          };
          critical = lib.mkOption {
            type = lib.types.int;
            default = 0;
            description = "Seconds before critical-urgency notifications expire. 0 = never.";
          };
        };
      };

      # Bar module layout overrides
      bar = {
        top = {
          left = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Top bar left modules. null = style default (workspaces + focus).";
            example = "xworkspaces focus-dynamic";
          };
          center = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Top bar center modules. null = style default (empty).";
          };
          right = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Top bar right modules. null = style default (metrics + date).";
            example = "volume-dynamic cpu-dynamic date-dynamic";
          };
        };
        bottom = {
          left = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Bottom bar left modules. null = style default (power + battery + host metrics).";
          };
          center = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Bottom bar center modules. null = style default (empty).";
          };
          right = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Bottom bar right modules. null = style default (VM metrics).";
          };
        };
      };
    };

    # Scaling
    scaling = {
      hyprInternalOutput = lib.mkOption {
        type = lib.types.str;
        default = "eDP-1";
        description = "Name of the internal display output in Hyprland (from `hyprctl monitors`).";
      };

      hyprInternalScale = lib.mkOption {
        type = lib.types.nullOr lib.types.float;
        default = null;
        example = 1.25;
        description = ''
          Scale factor for the internal display under Hyprland.
          Higher values → fewer logical pixels; everything appears larger.
          1.25 on 1920×1200 → 1536×960 logical. 1.5 → 1280×800 logical.
          Only the named output (hyprInternalOutput) is affected; external
          monitors fall back to scale 1 via the catch-all monitor rule.
        '';
      };
    };

    # Lockscreen
    lockscreen = {
      idleTimeout = lib.mkOption {
        type = lib.types.nullOr lib.types.int;
        default = 600;
        description = "Seconds before auto-lock (null to disable)";
      };

      font = lib.mkOption {
        type = lib.types.str;
        default = cfg.graphical.font.family;
        defaultText = lib.literalExpression "config.hydrix.graphical.font.family";
        description = "Lockscreen font.";
      };

      clockSize = lib.mkOption {
        type = lib.types.int;
        default = 104;
        description = "Lockscreen clock size";
      };

      text = lib.mkOption {
        type = lib.types.str;
        default = "PAPERS, PLEASE";
        description = "Lockscreen prompt text";
      };

      wrongText = lib.mkOption {
        type = lib.types.str;
        default = "AH AH AH! YOU DIDN'T SAY THE MAGIC WORD!!";
        description = "Wrong password text";
      };

      blur = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Blur the screen behind the lockscreen (hyprlock) and the login screen (SDDM)";
      };

      brightness = lib.mkOption {
        type = lib.types.numbers.between 0 1;
        default = 0.5;
        description = "Brightness of the screenshot behind the lockscreen (1 = unchanged)";
      };

      grace = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 5;
        description = "Seconds after locking in which any input unlocks without the password (0 = none)";
      };

      rounding = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = let
          scale = cfg.graphical.scaling.hyprInternalScale;
        in
          builtins.floor (cfg.graphical.ui.panelRadius
            * (
              if scale == null
              then 1.0
              else scale
            )
            + 0.5);
        defaultText = lib.literalExpression "ui.panelRadius * scaling.hyprInternalScale, rounded";
        description = ''
          Corner radius of the password field and lockscreen blocks, matching
          the eww panels by default. hyprlock draws at the output's native
          resolution, so this is in physical px.
        '';
      };

      dim = {
        timeout = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = 120;
          description = ''
            Seconds without input on the lockscreen before the internal
            panel's backlight dims, counted from the lock or the last input.
            Any input restores it, as does unlocking. null disables dimming.
          '';
        };

        brightness = lib.mkOption {
          type = lib.types.ints.between 1 100;
          default = 10;
          description = "Dimmed backlight level, in percent. A panel already below it is left alone.";
        };
      };

      battery.enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Battery block below the password field. Hidden on machines without a battery.";
      };
    };
  };

  # =========================================================================
  # MULTIPLEXER OPTIONS
  # =========================================================================

  options.hydrix.zellij.enable = lib.mkOption {
    type = lib.types.bool;
    default = config.hydrix.graphical.enable;
    description = ''
      zellij multiplexer, themed from wal colors. Defaults on for graphical
      systems; the implementation is also gated on graphical, so headless
      systems never pull it in.
    '';
  };

  options.hydrix.zellij.configText = lib.mkOption {
    type = lib.types.lines;
    default = ''
      show_startup_tips false
      pane_frames false
      mouse_mode true
      copy_on_select true
      copy_command "wl-copy"
      scroll_buffer_size 100000
      session_serialization true
      serialize_pane_viewport true
      scrollback_lines_to_serialize 10000
      default_layout "compact"
      theme "hydrix"
    '';
    description = ''
      ~/.config/zellij/config.kdl. The colors are not in it: `theme "hydrix"` is the theme
      zellij-apply-colors writes from wal to ~/.config/zellij/themes/hydrix.kdl.
    '';
  };

  # =========================================================================
  # WINDOW MANAGER OPTIONS
  # =========================================================================

  options.hydrix.hyprland = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.hydrix.isHost && config.hydrix.graphical.enable;
      defaultText = lib.literalExpression "config.hydrix.isHost && config.hydrix.graphical.enable";
      description = ''
        Enable the Hyprland/Wayland window manager stack.
        Activates: Hyprland, the QuickShell shell, hypridle, hyprlock, hypr-focus-daemon.
      '';
    };

    fromUnstable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Take Hyprland, its plugin set (hyprlandPlugins: hy3, mkHyprlandPlugin for
        hypr-clip-guard) and xdg-desktop-portal-hyprland from nixpkgs-unstable instead of
        the system nixpkgs, as one set so plugins always build against the running
        compositor. Applied as an overlay, so every `pkgs.hyprland` (hyprctl in scripts)
        follows. All from the binary cache. Defaults to true until the system nixpkgs
        channel ships Hyprland 0.57+ (Lua config).
      '';
    };

    hyprlockBlocks = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = {
          command = lib.mkOption {
            type = lib.types.str;
            description = "Prints the block's pango markup, run every 5s while locked. Empty output hides the block.";
          };
          x = lib.mkOption {
            type = lib.types.str;
            description = "hyprlock x position of the block's center, relative to the screen center (px or %). Every block's bottom edge sits on one line below the password field.";
          };
          group = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "Blocks in the same group are drawn at the size of the largest one shown.";
          };
          fontSize = lib.mkOption {
            type = lib.types.ints.positive;
            default = (config.hydrix.graphical.font.size or 10) * 3 / 2;
            defaultText = lib.literalExpression "hydrix.graphical.font.size * 3 / 2";
            description = "Font size in hyprlock's units (pt at 96 dpi on the output's native pixels).";
          };
          opacity = lib.mkOption {
            type = lib.types.numbers.between 0 1;
            default = 0;
            description = "Opacity of the optional rounded color0 background (0 = no background, floating text).";
          };
          glitch = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Glitch slowly with the lockscreen (hydrix.glitch.lock, blockIntervalMs).";
          };
          align = lib.mkOption {
            type = lib.types.enum ["stack" "center"];
            default = "center";
            description = "With hydrix.glitch.lock: hang below the password field in the centered stack, or center vertically on the screen (side blocks). The plain lockscreen puts every block on one line below the field.";
          };
        };
      });
      default = {};
      description = ''
        Lockscreen blocks: text panels with rounded backgrounds, for other modules
        to add lockscreen widgets. `battery` is added by Hydrix with
        hydrix.graphical.lockscreen.battery.enable.
      '';
    };

    hyprlock = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = {};
      internal = true;
      description = ''
        Set by theming/wm/hyprland/lockscreen.nix (not for user configs to set):
        `package` (hyprlock with Hydrix's fixes, glitch patch included with the
        glitch lock), `widgets` (hyprlock-widgets.conf: password field, clock,
        date, blocks, glitch title) and `run` (runs `package` with "$@" while
        rendering the images `widgets` reads).
      '';
    };

    hyprlockExtraConfig = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Extra hyprlock sections (widgets), appended to hyprlock-widgets.conf after the lockscreen's own.";
    };

    workspaceColors = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      example = {
        "1" = "7aa2f7ff";
        "2" = "ff749fff";
        "3" = "98c379ff";
      };
      description = ''
        Per-workspace active border color overrides for Hyprland windowrule.
        Keys are workspace numbers (as strings), values are RGBA hex color strings
        (8 characters, e.g. "7aa2f7ff"). When empty (the default), no workspace
        color rules are generated. Set in your hydrix-config to taste.
      '';
    };

    xwayland = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Enable optimizations for graphical apps that work better under XWayland
          (e.g. Steam, native Linux games, older toolkits). Adds to hydrix-generated.lua:
          - xwayland.force_zero_scaling = true: XWayland apps render at the physical display
            resolution instead of the lower logical resolution under fractional scaling.
            On a 1.5× scaled 1920×1200 display, this keeps XWayland apps at 1920×1200
            rather than the 1280×800 logical resolution.
          - Window rules that disable blur and restore opacity=1.0 for Steam game windows
            and fullscreen windows, letting the compositor skip unnecessary rendering
            overhead for those surfaces.
          Enable only in specialisations where such apps are available
          (e.g. administrative). When off, XWayland is disabled at runtime
          (`xwayland = { enabled = false }`, no X server started); the compositor
          package is the same XWayland-capable binary-cache build either way.
        '';
      };
    };

    hideBorderOnSingleWindow = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Hide the window border when a workspace has exactly one tiled window.
        Border returns automatically once a second window opens. Off by default
        to keep the border always visible; enable per-machine to taste.
      '';
    };

    config = let
      inherit (lib) mkOption types;
      list = description:
        mkOption {
          type = types.listOf types.attrs;
          default = [];
          inherit description;
        };
    in {
      preamble = mkOption {
        type = types.lines;
        default = "";
        description = "Raw Lua lines emitted at the top of hyprland.lua (requires, variables).";
      };
      raw = mkOption {
        type = types.lines;
        default = "";
        description = "Raw Lua lines emitted at the end of hyprland.lua.";
      };
      settings = mkOption {
        type = types.attrsOf types.anything;
        default = {};
        description = ''
          Hyprland options as nested attrs (`general.gaps_in = 5;`); dotted names
          (`"col.active_border"`) expand to nested Lua tables. Values: bool, int, float,
          string, list, attrset, or `hydrix.lib.hyprland.mkRaw`/`mkGradient`.
        '';
      };
      env = list "Environment variables, `{ name; value; }`.";
      monitors = list "Monitor rules, `{ output; mode ? \"preferred\"; position ? \"auto\"; scale ? \"1\"; }`.";
      curves = mkOption {
        type = types.attrsOf (types.listOf types.number);
        default = {};
        description = "Bezier curves by name, `[ x1 y1 x2 y2 ]`.";
      };
      animations = list "Animations, `{ leaf; speed; curve ? \"default\"; style ? null; enabled ? true; }`.";
      execOnce = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Commands run once when Hyprland starts.";
      };
      binds = list ''
        Superseded by hydrix.hyprland.binds (binds by name, over Hydrix's defaults). A list
        set here replaces every bind there, Hydrix's defaults included, with a warning.
        Binds, `{ mods ? []; key; dispatch; locked; repeating; mouse; release; replace; }`;
        `dispatch` is one dispatcher by its Lua name (theming/wm/hyprland/render.nix lists
        them) or `{ action = "<name>"; }` for a hydrix.hyprland.actions entry,
        `replace = true` drops every other bind on the same combo.
      '';
      submaps = mkOption {
        type = types.attrsOf (types.listOf types.attrs);
        default = {};
        description = "Submaps by name, each a list of binds.";
      };
      windowRules = list "Window rules, `{ match = { class = \"^(x)$\"; }; <effect> = value; }`.";
      layerRules = list "Layer rules, as window rules, matching on `namespace`.";
      plugins = mkOption {
        type = types.listOf types.str;
        default = [];
        description = "Plugin libraries to load (paths to `.so` files).";
      };
    };

    binds = lib.mkOption {
      type = lib.types.attrsOf (lib.types.submodule {
        options = let
          flag = desc:
            lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = desc;
            };
        in {
          enable = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Whether the bind is active; false drops it, a Hydrix default included.";
          };
          mods = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [];
            example = ["SUPER" "SHIFT"];
            description = "Modifier keys.";
          };
          key = lib.mkOption {
            type = lib.types.str;
            example = "Return";
            description = "The key (`mouse:272` for a mouse button).";
          };
          action = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "A hydrix.hyprland.actions name; used when exec and dispatch are null.";
          };
          exec = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            description = "A command to run; used when dispatch is null, so it overrides action.";
          };
          dispatch = lib.mkOption {
            type = lib.types.nullOr (lib.types.attrsOf lib.types.anything);
            default = null;
            example = lib.literalExpression ''{ "window.move".workspace = 3; }'';
            description = "One dispatcher by its Lua name (theming/wm/hyprland/render.nix lists them); overrides exec and action.";
          };
          description = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
            example = "NixOS option search";
            description = "What the bind does, for `hydrix binds` and the help popup (Mod+I).";
          };
          locked = flag "Also active while the screen is locked.";
          repeating = flag "Repeats while held.";
          mouse = flag "A mouse bind (drag or resize).";
          release = flag "Fires on release.";
        };
      });
      default = {};
      description = ''
        Hyprland binds by name. Hydrix sets its default set here
        (component hyprland-binds, theming/wm/hyprland/components/), each field with mkDefault, so a config
        changes one bind by name (`browser.key = "W";`), drops one (`todo.enable = false;`)
        or adds its own under a new name. A bind for a Hydrix function is named after its
        action. The dispatcher is `dispatch`, else `exec`, else `action`: setting `exec` on a
        default action bind replaces its action; to give a default exec bind an action, also
        set `exec = null;`. Ignored while hydrix.hyprland.config.binds is set.
      '';
      example = lib.literalExpression ''
        {
          nixSearch = { mods = [ "SUPER" ]; key = "N"; exec = "shard run firefox https://search.nixos.org"; };
          browser.key = "W";
          todo.enable = false;
        }
      '';
    };

    actions = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      description = ''
        Commands behind Hydrix's named actions (`terminal`, `vmMenu`, `vault`, `files`,
        ...), set by Hydrix to whatever currently implements each one. A bind uses an
        action with `dispatch = { action = "vault"; }`, so binds keep working when the
        script behind it is renamed or replaced. Override an entry to point an action at
        your own command, or add one to name your own. A bind naming an unknown action
        is an evaluation error.
      '';
      example = lib.literalExpression ''{ browser = "shard run qutebrowser"; }'';
    };

    bindList = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.anything);
      default = [];
      internal = true;
      description = ''
        Every active bind as `{ name, keys, does, cmd, description, submap }`, for
        `hydrix binds` and the help popup.
      '';
    };

    rendered = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = {};
      internal = true;
      description = ''
        The text of each config file Hydrix writes for Hyprland, by file name, so `nix eval`
        can compare renders without building them.
      '';
    };

    scripts = lib.mkOption {
      type = lib.types.lazyAttrsOf lib.types.str;
      default = {};
      internal = true;
      description = ''
        Hydrix's own Hyprland helpers by store path (`wsApp`, `vmSelect`, `apps`, `floatTerminal`), set
        by
        the modules that build them, so actions, other scripts and QuickShell call them
        without PATH.
      '';
    };
  };

  # Per-app keys are free-form attrs, so a renamed one would silently do nothing.
  config.warnings = let
    renamed = {
      wofi = "launcher";
      waybar = "bar";
    };
    font = cfg.graphical.font;
    sets = {
      "font.familyOverrides" = font.familyOverrides;
      "font.overrides" = font.overrides;
      "ui.opacity.overlayOverrides" = cfg.graphical.ui.opacity.overlayOverrides;
    };
  in
    lib.concatLists (lib.mapAttrsToList (path: set:
      lib.mapAttrsToList (old: new: "hydrix.graphical.${path}.${old} is no longer read; use hydrix.graphical.${path}.${new}.")
      (lib.filterAttrs (old: _: set ? ${old}) renamed))
    sets)
    ++ lib.mapAttrsToList (key: _: "hydrix.graphical.font.relations.${key} is not read (known: quickshell, notifications, firefox): bar, launcher, popups and the dashboard follow relations.quickshell; Alacritty and GTK use font.size itself.")
    (removeAttrs font.relations ["quickshell" "notifications" "firefox"]);
}
