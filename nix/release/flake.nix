# The flake attached to each GitHub release as quark-nix.tar.gz, so a tagged
# version installs with Nix. scripts/package-nix-release.bash adds the files it
# reads: release.json, quark-prebuilt.nix, the services.quark module
# (nix/modules/service.nix and runtime.nix), and a flake.lock.
{
  description = "Quark: self-hosted personal cloud server";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs, ... }:
    let
      release = builtins.fromJSON (builtins.readFile ./release.json);
    in
    {
      packages = builtins.mapAttrs (system: hash: rec {
        quark = nixpkgs.legacyPackages.${system}.callPackage ./quark-prebuilt.nix {
          inherit (release) version;
          inherit hash;
        };
        default = quark;
      }) release.hashes;

      # services.quark, running this release's binary.
      nixosModules.default = import ./service.nix self;
    };
}
