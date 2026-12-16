{
  buildUBoot,
  rkbin,
}:

buildUBoot {
  defconfig = "odroid-m1s-rk3566_defconfig";

  env = {
    BL31 = rkbin.BL31_RK3568;
    ROCKCHIP_TPL = rkbin.TPL_RK3566;
  };

  # Prioritize microSD (mmc1) and removable media before soldered eMMC (mmc0)
  # so a recovery SD card always wins, and enable OTG mode on usb_host0_xhci
  # for UMS/RockUSB recovery of the soldered eMMC.
  prePatch = ''
    substituteInPlace include/configs/rockchip-common.h \
      --replace-fail \
        '#define BOOT_TARGETS	"mmc1 mmc0 nvme scsi usb pxe dhcp spi"' \
        '#define BOOT_TARGETS	"mmc1 nvme scsi usb mmc0 pxe dhcp spi"'

    cat >> arch/arm/dts/rk3566-odroid-m1s-u-boot.dtsi <<'EOF'

    &usb_host0_xhci {
      dr_mode = "otg";
    };
    EOF
  '';

  extraConfig = ''
    CONFIG_CMD_BOOTEFI=y
    CONFIG_CMD_USB_MASS_STORAGE=y
    CONFIG_USB_GADGET=y
    CONFIG_USB_FUNCTION_ROCKUSB=y
    CONFIG_CMD_ROCKUSB=y
  '';

  filesToInstall = [ "u-boot-rockchip.bin" ];

  extraMeta = {
    description = "U-Boot bootloader for the Hardkernel ODROID-M1S (RK3566)";
    platforms = [ "aarch64-linux" ];
  };
}
