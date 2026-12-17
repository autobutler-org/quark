{
  lib,
  stdenv,
  fetchurl,
  appimageTools,
  autoPatchelfHook,
  wrapGAppsHook3,
  makeWrapper,
  patchelf,
  gtk3,
  glib,
  gdk-pixbuf,
  librsvg,
  cairo,
  pango,
  harfbuzz,
  at-spi2-core,
  fontconfig,
  libepoxy,
  libsecret,
  mpv-unwrapped,
  ffmpeg,
  ffmpeg_4,
  libjpeg8,
  libGL,
  libx11,
  libxkbcommon,
  libxmu,
  wayland,
  alsa-lib,
  libpulseaudio,
  zlib,
  version ? "0.70.0",
  hash ? null,
  bundleSrc ? null,
}:

let
  releaseAssets = {
    x86_64-linux = {
      arch = "x86_64";
      hash = "sha256-doYfNrmELQin3TtSO0YtgCaGmbskiPgewEut8Yw3bP8=";
    };
    aarch64-linux = {
      arch = "aarch64";
      hash = "sha256-K3jMyB29Rnsh43lnKgah8H9fVbjtaGGH64/xfD/IoVQ=";
    };
  };

  asset =
    releaseAssets.${stdenv.hostPlatform.system}
      or (throw "quark-desktop: unsupported system ${stdenv.hostPlatform.system}");

  assetHash = if hash != null then hash else asset.hash;

  bundle =
    if bundleSrc != null then
      bundleSrc
    else
      appimageTools.extract {
        pname = "quark-desktop";
        inherit version;
        src = fetchurl {
          url = "https://github.com/autobutler-org/quark/releases/download/v${version}/quark-v${version}-${asset.arch}.AppImage";
          hash = assetHash;
        };
      };

  # Native runtime dependencies matching linux/AppImageBuilder.yml plus
  # Flutter engine / Wayland / Mesa libraries resolved by autoPatchelfHook.
  runtimeLibs = [
    gtk3
    glib
    gdk-pixbuf
    librsvg
    cairo
    pango
    harfbuzz
    at-spi2-core
    fontconfig
    libepoxy
    libsecret
    mpv-unwrapped
    ffmpeg.lib
    ffmpeg_4.lib
    libjpeg8
    libGL
    libx11
    libxkbcommon
    libxmu
    wayland
    alsa-lib
    libpulseaudio
    zlib
    stdenv.cc.cc.lib
  ];

  dlopenLibPath = lib.makeLibraryPath [
    mpv-unwrapped
    libGL
    libxkbcommon
    wayland
  ];
in
stdenv.mkDerivation {
  pname = "quark-desktop";
  inherit version;

  src = bundle;

  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  # Preserve Flutter's AOT snapshot in libapp.so and Go's .gopclntab in libtsnetbridge.so.
  dontStrip = true;
  # Wrap $out/lib/quark-desktop/quark manually into $out/bin/quark with gappsWrapperArgs.
  dontWrapGApps = true;

  nativeBuildInputs = [
    autoPatchelfHook
    wrapGAppsHook3
    makeWrapper
    patchelf
  ];

  buildInputs = runtimeLibs;

  # libdartjni.so comes from the Flutter jni FFI plugin and is unused on Linux desktop;
  # its DT_NEEDED entry for libjvm.so is not present unless a JVM is installed.
  autoPatchelfIgnoreMissingDeps = [ "libjvm.so" ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/lib/quark-desktop/lib" "$out/bin"

    install -Dm755 "$src/quark" "$out/lib/quark-desktop/quark"
    cp -a "$src/data" "$out/lib/quark-desktop/data"
    chmod -R u+w "$out/lib/quark-desktop/data"

    # Copy only top-level Flutter bundle libraries; skip Ubuntu runtime subdirectories
    # and symlinks that point into Debian/Ubuntu multiarch directories.
    for lib_file in "$src"/lib/lib*.so*; do
      [ -e "$lib_file" ] || [ -L "$lib_file" ] || continue
      [ -d "$lib_file" ] && continue
      if [ -L "$lib_file" ]; then
        target="$(readlink "$lib_file")"
        case "$target" in
          */*) continue ;;
        esac
        cp -a "$lib_file" "$out/lib/quark-desktop/lib/$(basename "$lib_file")"
      else
        install -Dm755 "$lib_file" "$out/lib/quark-desktop/lib/$(basename "$lib_file")"
      fi
    done

    install -Dm644 ${../../linux/quark.desktop} "$out/share/applications/org.autobutler.quark.desktop"
    mkdir -p "$out/share/icons"
    cp -r ${../../linux/icons/hicolor} "$out/share/icons/hicolor"
    chmod -R u+w "$out/share/icons/hicolor"

    runHook postInstall
  '';

  preFixup = ''
    # Upstream Ubuntu 22.04 AppImage builds link libmpv.so.1; nixpkgs provides
    # libmpv.so.2 (ABI-compatible for all 7 mpv_* symbols media_kit_video calls).
    # Rewrite NEEDED so both media_kit_video and Dart FFI share one libmpv.so.2 instance.
    if [ -f "$out/lib/quark-desktop/lib/libmedia_kit_video_plugin.so" ]; then
      patchelf --replace-needed libmpv.so.1 libmpv.so.2 \
        "$out/lib/quark-desktop/lib/libmedia_kit_video_plugin.so"
    fi

    addAutoPatchelfSearchPath "$out/lib/quark-desktop/lib"
  '';

  postFixup = ''
    makeWrapper "$out/lib/quark-desktop/quark" "$out/bin/quark" \
      "''${gappsWrapperArgs[@]}" \
      --set-default LIBMPV_LIBRARY_PATH "${lib.makeLibraryPath [ mpv-unwrapped ]}/libmpv.so.2" \
      --prefix LD_LIBRARY_PATH : "$out/lib/quark-desktop/lib:${dlopenLibPath}"
  '';

  meta = {
    description = "Quark Flutter Linux desktop client";
    homepage = "https://github.com/autobutler-org/quark";
    license = lib.licenses.mit0;
    mainProgram = "quark";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
    ];
  };
}
