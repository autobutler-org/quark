{
  lib,
  stdenvNoCC,
  fetchurl,
  autoPatchelfHook,
  version,
  arch ? if stdenvNoCC.hostPlatform.isAarch64 then "arm64" else "x86_64",
  hash,
}:

stdenvNoCC.mkDerivation {
  pname = "quark";
  inherit version;

  src = fetchurl {
    url = "https://github.com/autobutler-org/quark/releases/download/v${version}/quark_Linux_${arch}.tar.gz";
    inherit hash;
  };

  sourceRoot = ".";

  nativeBuildInputs = [ autoPatchelfHook ];

  installPhase = ''
    runHook preInstall
    install -Dm755 quark "$out/bin/quark"
    if [ -d lensfun ]; then
      mkdir -p "$out/share/quark/lensfun"
      cp -r lensfun/. "$out/share/quark/lensfun/"
    fi
    runHook postInstall
  '';

  doInstallCheck = stdenvNoCC.buildPlatform.canExecute stdenvNoCC.hostPlatform;
  installCheckPhase = ''
    runHook preInstallCheck
    test "$("$out/bin/quark" version)" = "$version"
    # The web app is embedded: this tag is in its index.html (#5315).
    grep -aqF 'src="flutter_bootstrap.js"' "$out/bin/quark"
    runHook postInstallCheck
  '';

  meta = {
    description = "Self-hosted personal cloud server (prebuilt release binary)";
    homepage = "https://github.com/autobutler-org/quark";
    license = lib.licenses.mit0;
    mainProgram = "quark";
    platforms = [
      "aarch64-linux"
      "x86_64-linux"
    ];
  };
}
