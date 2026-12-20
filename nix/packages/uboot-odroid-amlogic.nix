{
  lib,
  stdenvNoCC,
  buildUBoot,
  fetchFromGitHub,
  buildPackages,
  gxlimg ? buildPackages.callPackage ./gxlimg.nix { },
  defconfig,
  fipDir,
  boardName ? fipDir,
  extraPatches ? [ ],
}:

let
  amlogicBootFip = stdenvNoCC.mkDerivation {
    pname = "amlogic-boot-fip";
    version = "0-unstable-2026-11-25";

    src = fetchFromGitHub {
      owner = "LibreELEC";
      repo = "amlogic-boot-fip";
      rev = "c592f26d9927719ec68096538dc19b1cf4d031c2";
      hash = "sha256-PNZhsr3ZPXCDihq+iVsigrN9rRD5Ad7c18n8Vv4jTyk=";
    };

    dontBuild = true;

    installPhase = ''
      mkdir -p "$out"
      cp -r "${fipDir}" "$out/"
    '';

    meta = {
      description = "Amlogic prebuilt bootloader FIP binaries for ${boardName}";
      homepage = "https://github.com/LibreELEC/amlogic-boot-fip";
      license = lib.licenses.unfree;
      platforms = lib.platforms.all;
    };
  };
in
buildUBoot {
  inherit defconfig extraPatches;

  extraConfig = ''
    CONFIG_CMD_BOOTEFI=y
  '';

  # Sign the compiled BL33 (u-boot.bin) with LibreELEC's board FIP blobs using
  # gxlimg following LibreELEC/amlogic-boot-fip/g12a.inc's GXLIMG_PATH steps.
  # gxlimg outputs a raw FIP starting with BL2 at byte 0 (u-boot.bin); prepend
  # a 512-byte zero sector to produce u-boot.bin.sd.bin matching aml_encrypt so
  # MBR-preserving dd (skip=1 seek=1) places BL2 at sector 1 (offset 512).
  postBuild = ''
    fip_tmp="$(mktemp -d)"
    cp -r "${amlogicBootFip}/${fipDir}/." "$fip_tmp/"
    chmod -R u+w "$fip_tmp"
    cp u-boot.bin "$fip_tmp/bl33.bin"
    (
      cd "$fip_tmp"
      bash -e ./blx_fix.sh bl30.bin zero_tmp bl30_zero.bin bl301.bin bl301_zero.bin bl30_new.bin bl30
      rm -f zero_tmp bl30_zero.bin bl301_zero.bin
      bash -e ./blx_fix.sh bl2.bin zero_tmp bl2_zero.bin acs.bin bl21_zero.bin bl2_new.bin bl2
      rm -f zero_tmp bl2_zero.bin bl21_zero.bin

      "${lib.getExe gxlimg}" -t bl30 -s bl30_new.bin bl30_new.bin.enc
      "${lib.getExe gxlimg}" -t bl3x -s bl31.img bl31.img.enc
      "${lib.getExe gxlimg}" -t bl3x -s bl33.bin bl33.bin.enc
      "${lib.getExe gxlimg}" -t bl2 -s bl2_new.bin bl2.n.bin.sig

      ddrfw_args=(
        --ddrfw ddr4_1d.fw
        --ddrfw ddr4_2d.fw
        --ddrfw ddr3_1d.fw
        --ddrfw piei.fw
        --ddrfw lpddr4_1d.fw
        --ddrfw lpddr4_2d.fw
        --ddrfw diag_lpddr4.fw
        --ddrfw aml_ddr.fw
      )
      if [ -e lpddr3_1d.fw ]; then
        ddrfw_args+=(--ddrfw lpddr3_1d.fw)
      fi

      "${lib.getExe gxlimg}" -t fip --rev v3 \
        --bl2 bl2.n.bin.sig \
        --bl30 bl30_new.bin.enc \
        --bl31 bl31.img.enc \
        --bl33 bl33.bin.enc \
        "''${ddrfw_args[@]}" \
        u-boot.bin.signed
    )
    mv "$fip_tmp/u-boot.bin.signed" u-boot.bin
    {
      dd if=/dev/zero bs=512 count=1 status=none
      cat u-boot.bin
    } > u-boot.bin.sd.bin
    rm -rf "$fip_tmp"
  '';

  filesToInstall = [
    "u-boot.bin"
    "u-boot.bin.sd.bin"
  ];

  extraMeta = {
    description = "Signed U-Boot FIP bootloader for ${boardName}";
    license = [
      lib.licenses.gpl2Plus
      lib.licenses.unfreeRedistributableFirmware
    ];
    platforms = [ "aarch64-linux" ];
  };
}
