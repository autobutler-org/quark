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
        {
          boardModule,
          desktop ? false,
        }:
        let
          inherit (self) nixosModules;
          base = if desktop then nixosModules.quark-desktop else nixosModules.quark-appliance;
        in
        nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          specialArgs = { inherit self; };
          modules = [
            base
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
          sdImage = name: self.nixosConfigurations.${name}.config.system.build.sdImage;
        in
        {
          # No default: a checkout only has the source build, which has no web app.
          # People install the flake attached to each release (nix/release/flake.nix).
          inherit quark quark-desktop gxlimg;
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.hostPlatform.system == "aarch64-linux") {
          uboot-odroidn2 = pkgs.callPackage ./nix/packages/uboot-odroid-amlogic.nix {
            gxlimg = pkgs.buildPackages.callPackage ./nix/packages/gxlimg.nix { };
            defconfig = "odroid-n2_defconfig";
            fipDir = "odroid-n2";
            boardName = "ODROID-N2/N2+";
            # Try 24 MHz first for older eMMCs (#5203), then fall back to 100 MHz
            # ceiling (52 MHz HS) for Hardkernel red-PCB Kingston eMMCs (#2514).
            extraPatches = [
              ./nix/packages/patches/uboot-meson-gx-mmc-limit-f-max-24mhz-first-try.patch
              ./nix/packages/patches/uboot-meson-gx-mmc-restore-100mhz-f-max.patch
            ];
          };
          sd-image-rpi4b = sdImage "rpi4b";
          sd-image-rpi4b-desktop = sdImage "rpi4b-desktop";
          sd-image-odroidn2 = sdImage "odroidn2";
          sd-image-odroidn2-desktop = sdImage "odroidn2-desktop";
        }
      );

      nixosModules = rec {
        quark-appliance = import ./nix/modules/appliance.nix self;
        quark-desktop = import ./nix/modules/desktop.nix { inherit self quark-de; };
        # Quark beside a host's other services. A release's flake has it as its default.
        quark = import ./nix/modules/service.nix self;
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
        odroidn2 = mkOdroidSystem { boardModule = ./nix/boards/odroidn2.nix; };
        rpi4b-desktop = nixpkgs.lib.nixosSystem {
          system = "aarch64-linux";
          modules = [
            nixos-hardware.nixosModules.raspberry-pi-4
            "${nixpkgs}/nixos/modules/installer/sd-card/sd-image-aarch64.nix"
            self.nixosModules.quark-desktop
            ./nix/boards/rpi4b-desktop.nix
          ];
        };
        odroidn2-desktop = mkOdroidSystem {
          boardModule = ./nix/boards/odroidn2-desktop.nix;
          desktop = true;
        };
      };

      checks = forAllSystems (pkgs: {
        appliance-eval = import ./nix/checks/appliance-eval.nix {
          inherit self pkgs nixpkgs;
        };

        service-eval = import ./nix/checks/service-eval.nix {
          inherit self pkgs nixpkgs;
        };

        service-vm = import ./nix/checks/service-vm.nix {
          inherit self pkgs;
          quarkPkg = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
          # Flutter builds the web app outside Nix (make build/frontend/web).
          # `nix build --impure` with QUARK_WEB_PUBLIC naming that build embeds
          # it, and the check loads it. Without one it checks everything else.
          webPublic =
            let
              dir = builtins.getEnv "QUARK_WEB_PUBLIC";
            in
            if dir == "" then
              null
            else
              builtins.path {
                path = dir;
                name = "quark-web";
              };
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
