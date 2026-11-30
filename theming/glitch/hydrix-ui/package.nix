# The hydrix-ui Cargo workspace: hydrix-glitch-title and hydrix-launcher, built
# together on the shared hydrix-ui library (glitch, text, panels, wal colors).
{
  lib,
  rustPlatform,
  pkg-config,
  libxkbcommon,
}:
rustPlatform.buildRustPackage {
  pname = "hydrix-ui";
  version = "0.1.0";
  src = lib.cleanSourceWith {
    src = ./.;
    filter = path: _: let
      base = baseNameOf path;
    in
      base != "target" && base != "package.nix";
  };
  cargoLock.lockFile = ./Cargo.lock;
  # hydrix-launcher's keyboard handling (smithay-client-toolkit's xkbcommon).
  nativeBuildInputs = [pkg-config];
  buildInputs = [libxkbcommon];
}
