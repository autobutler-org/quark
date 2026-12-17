# Hardkernel ODROID-M1S (Rockchip RK3566) desktop kiosk profile for Quark OS images.
{ ... }:

{
  imports = [ ./odroidm1s.nix ];

  services.quark-desktop = {
    enable = true;
    gpuProfile = "panfrost";
  };
}
