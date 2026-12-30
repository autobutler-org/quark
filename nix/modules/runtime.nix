# What quark.service needs from the host besides its own binary and the
# PostgreSQL client tools. The appliance (appliance.nix) and the plain service
# (service.nix) both read it, so a new helper is added once.
{ lib, pkgs }:
let
  # Quark only decodes HEIC, so the HEVC encoder stays out of the closure.
  libheif = pkgs.libheif.override { x265 = null; };
in
{
  # internal/photos/decode.go decodes RAW previews in pure Go with exiftool
  # fallback, omitting dcraw-9.28.0 (unmaintained upstream with 5 CVEs).
  tools = [
    pkgs.restic
    pkgs.exiftool
    # internal/voice runs livekit-server for chat's voice rooms (#5936).
    pkgs.livekit
  ];
  # internal/photos/heic.go opens libheif.so by name to decode HEIC (#4202).
  libraryPath = "${lib.getLib libheif}/lib";
}
