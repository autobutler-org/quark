{
  description = "Quark: self-hosted personal cloud appliance and NixOS images";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    nixos-hardware = {
      url = "github:NixOS/nixos-hardware/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    quark-de = {
      url = "github:autobutler-org/quark-de/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-hardware,
      quark-de,
    }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      allowUnfreeFirmware =
        pkg:
        builtins.elem (nixpkgs.lib.getName pkg) [
          "rkbin"
          "amlogic-boot-fip"
        ];
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs systems (
          system:
          f (
            import nixpkgs {
              inherit system;
              config.allowUnfreePredicate = allowUnfreeFirmware;
            }
          )
        );
      mkOdroidSystem =
        boardModule:
        nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit self; };
          modules = [
            self.nixosModules.quark-appliance
            boardModule
          ];
        };
    in
    {
      packages = forAllSystems (
        pkgs:
        let
          quark = pkgs.callPackage ./nix/packages/quark.nix { };
          quark-desktop = pkgs.callPackage ./nix/packages/quark-desktop.nix { };
          gxlimg = pkgs.callPackage ./nix/packages/gxlimg.nix { };
        in
        {
          inherit quark quark-desktop gxlimg;
          default = quark;
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-linux") {
          uboot-odroidn2 = pkgs.callPackage ./nix/packages/uboot-odroid-amlogic.nix {
            gxlimg = pkgs.buildPackages.callPackage ./nix/packages/gxlimg.nix { };
            defconfig = "odroid-n2_defconfig";
            fipDir = "odroid-n2";
            boardName = "ODROID-N2/N2+";
          };
          uboot-odroidc4 = pkgs.callPackage ./nix/packages/uboot-odroid-amlogic.nix {
            gxlimg = pkgs.buildPackages.callPackage ./nix/packages/gxlimg.nix { };
            defconfig = "odroid-c4_defconfig";
            fipDir = "odroid-c4";
            boardName = "ODROID-C4";
          };
          uboot-odroidm1s = pkgs.callPackage ./nix/packages/uboot-odroid-m1s.nix { };
          sd-image-rpi4b = self.nixosConfigurations.rpi4b.config.system.build.sdImage;
          sd-image-rpi4b-desktop = self.nixosConfigurations.rpi4b-desktop.config.system.build.sdImage;
          sd-image-odroidn2 = self.nixosConfigurations.odroidn2.config.system.build.sdImage;
          sd-image-odroidc4 = self.nixosConfigurations.odroidc4.config.system.build.sdImage;
          sd-image-odroidm1s = self.nixosConfigurations.odroidm1s.config.system.build.sdImage;
        }
      );

      nixosModules = rec {
        quark-appliance = import ./nix/modules/appliance.nix self;
        quark-desktop = import ./nix/modules/desktop.nix { inherit self quark-de; };
        default = quark-appliance;
      };

      nixosConfigurations = {
        rpi4b = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          modules = [
            nixos-hardware.nixosModules.raspberry-pi-4
            "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
            self.nixosModules.quark-appliance
            ./nix/boards/rpi4b.nix
          ];
        };
        odroidn2 = mkOdroidSystem ./nix/boards/odroidn2.nix;
        odroidc4 = mkOdroidSystem ./nix/boards/odroidc4.nix;
        odroidm1s = mkOdroidSystem ./nix/boards/odroidm1s.nix;
        rpi4b-desktop = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          modules = [
            nixos-hardware.nixosModules.raspberry-pi-4
            "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
            self.nixosModules.quark-desktop
            ./nix/boards/rpi4b-desktop.nix
          ];
        };
      };

      checks = forAllSystems (pkgs: {
        appliance-eval = import ./nix/checks/appliance-eval.nix {
          inherit self pkgs nixpkgs;
        };

        appliance-vm = import ./nix/checks/appliance-vm.nix {
          inherit self pkgs;
          quarkPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
        };

        appliance-ota-vm = import ./nix/checks/appliance-ota-vm.nix {
          inherit self pkgs;
          quarkPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
        };

        desktop-eval = import ./nix/checks/desktop-eval.nix {
          inherit self pkgs nixpkgs;
        };

        desktop-vm = import ./nix/checks/desktop-vm.nix {
          inherit self pkgs;
          quarkPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
          quarkDesktopPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark-desktop;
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
