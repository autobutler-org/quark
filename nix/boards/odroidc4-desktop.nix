# Hardkernel ODROID-C4 (Amlogic S905X3 / SM1) desktop kiosk profile for Quark OS images.
{ ... }:

{
  imports = [ ./odroidc4.nix ];

  services.quark-desktop = {
    enable = true;
    gpuProfile = "panfrost";
  };
}
