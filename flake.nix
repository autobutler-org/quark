{
  description = "Quark: self-hosted personal cloud appliance and NixOS images";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-hardware,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          quark = pkgs.callPackage ./nix/packages/quark.nix { };
        in
        {
          inherit quark;
          default = quark;
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-linux") {
          sd-image-rpi4b = self.nixosConfigurations.rpi4b.config.system.build.sdImage;
        }
      );

      nixosModules = rec {
        quark-appliance = import ./nix/modules/appliance.nix self;
        default = quark-appliance;
      };

      nixosConfigurations.rpi4b = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        modules = [
          nixos-hardware.nixosModules.raspberry-pi-4
          "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
          self.nixosModules.quark-appliance
          ./nix/boards/rpi4b.nix
        ];
      };

      checks = forAllSystems (pkgs: {
        appliance-eval = import ./nix/checks/appliance-eval.nix {
          inherit self pkgs nixpkgs;
        };

        appliance-vm = import ./nix/checks/appliance-vm.nix {
          inherit self pkgs;
          quarkPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
        };

        formatting =
          let
            nixSrc = nixpkgs.lib.fileset.toSource {
              root = ./.;
              fileset = nixpkgs.lib.fileset.unions [
                ./flake.nix
                ./nix
              ];
            };
          in
          pkgs.runCommand "nix-formatting-check"
            {
              nativeBuildInputs = [
                pkgs.findutils
                pkgs.nixfmt
              ];
            }
            ''
              find ${nixSrc} -name '*.nix' -exec nixfmt --check {} +
              touch "$out"
            '';
      });

      formatter = forAllSystems (pkgs: pkgs.nixfmt);
    };
}
