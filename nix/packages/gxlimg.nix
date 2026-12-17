{
  lib,
  stdenv,
  fetchFromGitHub,
  meson,
  ninja,
  pkg-config,
  openssl,
  lz4,
}:

stdenv.mkDerivation {
  pname = "gxlimg";
  version = "0-unstable-2026-10-22";

  src = fetchFromGitHub {
    owner = "repk";
    repo = "gxlimg";
    rev = "6d346b43444e139e7311c88b7d35d994c64a1e05";
    hash = "sha256-wDEl6G7zIfvwovbtqUYpd27uxKekAyDwUHMsF+qXcjI=";
  };

  nativeBuildInputs = [
    meson
    ninja
    pkg-config
  ];

  buildInputs = [
    openssl
    lz4
  ];

  mesonFlags = [
    (lib.mesonBool "reproducible" true)
  ];

  meta = {
    description = "Amlogic GXL/G12A/G12B boot image signing tool";
    homepage = "https://github.com/repk/gxlimg";
    license = lib.licenses.bsd2;
    mainProgram = "gxlimg";
    platforms = lib.platforms.linux;
  };
}
