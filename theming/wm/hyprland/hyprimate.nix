# hyprimate: GPU window, workspace and wallpaper animations (github.com/JustinBacher/hyprimate),
# built like hypr-clip-guard against the running Hyprland (pkgs.hyprlandPlugins, so it
# follows any overlay of hyprland). Needs Hyprland 0.57+, so the Lua config.
#
# Enabling only loads it: every built-in animation starts off, and effect packages
# (hydrix.glitch's window glitch, or any effect.json) switch on the events they drive.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.hydrix.hyprland.hyprimate;

  # The build compiles its Swarm guest to WebAssembly, so it always needs the WASI SDK
  # (prebuilt, as upstream's flake) and the Wasmtime 51 C API.
  wasiSdk = pkgs.stdenvNoCC.mkDerivation {
    pname = "wasi-sdk";
    version = "25.0";
    src = pkgs.fetchurl {
      url = "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-25/wasi-sdk-25.0-x86_64-linux.tar.gz";
      hash = "sha256-UmQN3hNZm/EnqVSZ5h1tZAJWEZRW0a+Il6tnJbzz2Jw=";
    };
    dontUnpack = true;
    dontBuild = true;
    dontStrip = true;
    nativeBuildInputs = [pkgs.autoPatchelfHook];
    buildInputs = with pkgs; [stdenv.cc.cc.lib zlib zstd libxml2 libffi ncurses libedit];
    installPhase = ''
      mkdir -p $out
      tar -xzf $src --strip-components=1 -C $out
    '';
  };
  # Upstream pins major 51 (builds against 51.0.0); the system channel's is cached.
  wasmtime = pkgs.wasmtime;
  wasmtimeCapi = pkgs.symlinkJoin {
    name = "wasmtime-c-api-${wasmtime.version}";
    paths = [wasmtime.dev wasmtime.lib];
  };

  package = pkgs.hyprlandPlugins.mkHyprlandPlugin {
    pluginName = "hyprimate";
    version = "0.1.0-unstable-2026-12-17";
    src = pkgs.fetchFromGitHub {
      owner = "JustinBacher";
      repo = "hyprimate";
      rev = "012201b842488e35f22d852d87f5307f7b71fb00";
      hash = "sha256-Jw6y9h3DxXUmGB4xaomDq0zOlopEBkH/kUbO9B6k0Pw=";
    };
    # python3 assembles the WASM packages; ldd and nm run the plugin's import check.
    nativeBuildInputs = [pkgs.cmake pkgs.ninja pkgs.pkg-config pkgs.python3 pkgs.binutils (lib.getBin pkgs.glibc) wasiSdk];
    buildInputs = with pkgs.unstable; [libpng nlohmann_json libGL lua5_5] ++ [wasmtimeCapi];
    WASI_SDK_PATH = wasiSdk;
    cmakeBuildType = "RelWithDebInfo";
    # As upstream's flake: Hyprland only, no build-time downloads (the WASI SDK and
    # Wasmtime come from here; the optional GLES2 sidecar that would fetch glslang stays
    # off), built-in Swarm sprites embedded in the plugin.
    cmakeFlags = [
      "-DBUILD_TESTING=OFF"
      "-DCMAKE_INSTALL_LIBDIR=lib"
      "-DHYPRIMATE_COMPOSITORS=hyprland"
      "-DHYPRIMATE_FETCH_WASM_SDKS=OFF"
      "-DFETCHCONTENT_FULLY_DISCONNECTED=ON"
      "-DWASMTIME_ROOT=${wasmtimeCapi}"
    ];
    ninjaFlags = ["hyprimate"];
    # The import check reads the compositor ELF, which nixpkgs may wrap.
    preConfigure = ''
      hl=${pkgs.hyprland}/bin/Hyprland
      [ -e ${pkgs.hyprland}/bin/.Hyprland-wrapped ] && hl=${pkgs.hyprland}/bin/.Hyprland-wrapped
      cmakeFlagsArray+=("-DHYPRLAND_EXECUTABLE=$hl")
    '';
    # As upstream's flake: the install rules put the plugin in lib/hyprimate.so and the
    # bundled shader packages (bundled:<name>) and sprites under share/hyprimate.
    installPhase = ''
      runHook preInstall
      cmake --install . --prefix $out
      runHook postInstall
    '';
    meta.description = "GPU window and workspace animations for Hyprland";
    meta.license = lib.licenses.asl20;
  };

  # Hyprland loads config plugins before monitors finish connecting and allocating
  # their render workbuffers. When hyprimate initializes in that early window, its
  # CAnimationCloseRenderer rejects every window close with "shader close snapshot
  # association denied" for the rest of the session until the plugin is unloaded
  # and reloaded. Upstream 012201b was expected to fix this but does not: every close
  # still fails on that build until a reload. Rearm it once per Hyprland instance
  # after monitors settle.
  rearmScript = pkgs.writeShellApplication {
    name = "hydrix-hyprimate-rearm";
    runtimeInputs = with pkgs; [coreutils jq hyprland];
    text = ''
      sig="''${HYPRLAND_INSTANCE_SIGNATURE:-}"
      if [ -z "$sig" ]; then
        sig=$(hyprctl instances -j 2>/dev/null | jq -r '.[0].instance // empty' 2>/dev/null || true)
      fi
      [ -n "$sig" ] || exit 0
      export HYPRLAND_INSTANCE_SIGNATURE="$sig"

      rt="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      marker="$rt/hypr/$sig/.hyprimate-rearmed"
      [ ! -e "$marker" ] || exit 0

      for _ in $(seq 1 40); do
        n=$(hyprctl monitors -j 2>/dev/null | jq 'length' 2>/dev/null || echo 0)
        [ "''${n:-0}" -gt 0 ] && break
        sleep 0.25
      done
      # Let secondary monitors finish destroyMonitorResources / workbuffer allocation.
      sleep 2

      # Unloading makes Hyprland re-read hyprland.lua while plugin.hyprimate.* is
      # unknown, which would flash the red config error bar; hyprland.lua suppresses
      # errors while this file exists. Loading re-reads hyprland.lua again (and with it
      # hyprimate-runtime.lua), so dropping the file first restores normal error
      # reporting and the plugin's settings without a separate reload.
      quiet="$rt/hypr/$sig/.hyprimate-rearming"
      trap 'rm -f "$quiet"' EXIT
      : > "$quiet"

      so="${package}/lib/hyprimate.so"
      res=$(hyprctl plugin unload "$so" 2>/dev/null || true)
      rm -f "$quiet"
      if [ "$res" = "ok" ]; then
        hyprctl plugin load "$so" >/dev/null 2>&1 || true
      fi
      : > "$marker"
    '';
  };
in {
  options.hydrix.hyprland.hyprimate = {
    enable = lib.mkEnableOption "the hyprimate animation plugin (Hyprland 0.57+, Lua config)";
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = package;
      description = "The hyprimate build for the running Hyprland.";
    };
  };

  config = lib.mkIf (config.hydrix.hyprland.enable && cfg.enable) {
    hydrix.hyprland.config = {
      plugins = ["${package}/lib/hyprimate.so"];
      # Hyprland's built-in wobble clashes with hyprimate (upstream refuses to run with it on).
      settings.decoration.wobble.enabled = lib.mkDefault false;
      # plugin.hyprimate.* is the plugin's own config tree (config/settings.json upstream).
      settings.plugin.hyprimate = {
        window = {
          open.enabled = lib.mkDefault false;
          close.enabled = lib.mkDefault false;
          movement.enabled = lib.mkDefault false;
        };
        workspace.enabled = lib.mkDefault false;
      };
      # Hide the config error bar while hydrix-hyprimate-rearm has the plugin unloaded.
      raw = ''
        do
          local rt, sig = os.getenv("XDG_RUNTIME_DIR"), os.getenv("HYPRLAND_INSTANCE_SIGNATURE")
          local f = rt and sig and io.open(rt .. "/hypr/" .. sig .. "/.hyprimate-rearming")
          if f then
            f:close()
            hl.config({ debug = { suppress_errors = true } })
          end
        end
      '';
    };

    home-manager.users.${config.hydrix.username} = {
      systemd.user.services.hydrix-hyprimate-rearm = {
        Unit = {
          Description = "Rearm hyprimate once per Hyprland session after monitors settle";
          After = ["hyprland-session.target"];
          PartOf = ["hyprland-session.target"];
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${rearmScript}/bin/hydrix-hyprimate-rearm";
        };
        Install.WantedBy = ["hyprland-session.target"];
      };
    };
  };
}
