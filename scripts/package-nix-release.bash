#!/usr/bin/env bash
# Write the quark-nix.tar.gz flake for a published release: nix/release/flake.nix
# with that release's version and hashes, on the nixpkgs revision flake.lock pins.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <version> <output.tar.gz>   (for example: $0 1.2.3 quark-nix.tar.gz)" >&2
  exit 2
fi
readonly version="${1#v}" output="$2"
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly root

x86_64="$("${root}/scripts/release-asset-sri.bash" "${version}" quark_Linux_x86_64.tar.gz)"
aarch64="$("${root}/scripts/release-asset-sri.bash" "${version}" quark_Linux_arm64.tar.gz)"

stage="$(mktemp -d)"
trap 'rm -rf "${stage}"' EXIT
mkdir "${stage}/quark-nix"
cp "${root}/nix/release/flake.nix" "${root}/nix/packages/quark-prebuilt.nix" \
  "${root}/nix/modules/service.nix" "${root}/nix/modules/runtime.nix" "${stage}/quark-nix/"
jq -n --arg version "${version}" --arg x86_64 "${x86_64}" --arg aarch64 "${aarch64}" \
  '{version: $version, hashes: {"x86_64-linux": $x86_64, "aarch64-linux": $aarch64}}' \
  >"${stage}/quark-nix/release.json"
jq '.nodes |= {nixpkgs, root: {inputs: {nixpkgs: .root.inputs.nixpkgs}}}' \
  "${root}/flake.lock" >"${stage}/quark-nix/flake.lock"
# macOS tar otherwise adds ._ files, and Nix then no longer finds flake.nix.
COPYFILE_DISABLE=1 tar -czf "${output}" -C "${stage}" quark-nix
echo "Wrote ${output} for Quark ${version}"
