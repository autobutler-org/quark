# Hardkernel ODROID-N2 / N2+ (Amlogic S922X / G12B) desktop kiosk profile for Quark OS images.
{ ... }:

{
  imports = [ ./odroidn2.nix ];

  services.quark-desktop = {
    enable = true;
    gpuProfile = "panfrost";
  };
}
