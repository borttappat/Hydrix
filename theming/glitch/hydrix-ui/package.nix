# The hydrix-ui Cargo workspace: hydrix-glitch on the shared hydrix-ui library
# (glitch, text, panels, wal colors). Only hydrix-glitch is built; the launcher
# crate is still a workspace member until Cargo.lock is regenerated without it.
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
  cargoBuildFlags = ["-p" "hydrix-glitch"];
  cargoTestFlags = ["-p" "hydrix-glitch"];
  # hydrix-launcher's keyboard handling (smithay-client-toolkit's xkbcommon).
  nativeBuildInputs = [pkg-config];
  buildInputs = [libxkbcommon];
}
