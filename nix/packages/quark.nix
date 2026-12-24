{
  lib,
  buildGoModule,
  go,
  webPublic ? null,
}:

buildGoModule (finalAttrs: {
  pname = "quark";
  version = "0-unstable";

  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../go.mod
      ../../go.sum
      ../../cmd/quark
      ../../internal
      ../../pkg
      ../../sql
      ../../data/lensfun
    ];
  };

  # Covers the third-party packages Quark imports, so a new import of a module go.mod
  # already requires changes it too. The nixos-go-modules CI job prints the new value.
  vendorHash = "sha256-77BLvd6Kie3oSpg0WnB4Q6Ro/t3N4f2OoMupcDOelC4=";

  subPackages = [ "cmd/quark" ];

  # Quark ships a pure-Go backend without CGO dependencies.
  env.CGO_ENABLED = 0;

  # Unit tests require a live PostgreSQL instance and run in CI test-backend.
  doCheck = false;

  # Avoid toolchain auto-download in the Nix sandbox when go.mod names a newer
  # patch release on the same Go 1.27 minor line than nixpkgs provides.
  postPatch = lib.optionalString (lib.versionOlder go.version "1.27.5") ''
    substituteInPlace go.mod --replace-fail "go 1.27.5" "go 1.27.0"
  '';

  preBuild = lib.optionalString (webPublic != null) ''
    rm -rf internal/server/public
    mkdir -p internal/server/public
    cp -r ${webPublic}/. internal/server/public/
  '';

  postInstall = ''
    mkdir -p "$out/share/quark/lensfun"
    cp -r data/lensfun/. "$out/share/quark/lensfun/"
  '';

  meta = {
    description = "Self-hosted personal cloud server";
    homepage = "https://github.com/autobutler-org/quark";
    license = lib.licenses.mit0;
    mainProgram = "quark";
    platforms = lib.platforms.linux;
  };
})
