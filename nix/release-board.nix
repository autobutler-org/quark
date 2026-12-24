# A board's NixOS configuration running a published Quark release. The SD images
# and the OTA bundles both build from it: a board on its own runs the source
# build, which has no web app and no version (#5315).
{
  flake,
  board,
  version,
  hash,
  modules ? [ ],
}:

let
  base = flake.nixosConfigurations.${board};
  inherit (base) pkgs;
in
base.extendModules {
  modules = [
    {
      services.quark-appliance.package = pkgs.lib.mkForce (
        pkgs.callPackage ./packages/quark-prebuilt.nix { inherit version hash; }
      );
    }
  ]
  ++ modules;
}
