# hyprimate: GPU window, workspace and wallpaper animations (github.com/JustinBacher/hyprimate),
# built like hypr-clip-guard against the running Hyprland (pkgs.hyprlandPlugins follows
# hydrix.hyprland.fromUnstable). Needs Hyprland 0.57+, so the Lua config.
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
  wasmtime = pkgs.unstable.wasmtime;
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
    };
  };
}
