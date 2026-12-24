#!/usr/bin/env bash
# Print the Nix (SRI) hash of a published release asset, read from the
# checksums file GoReleaser attaches to the release.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <version> <asset>   (for example: $0 1.2.3 quark_Linux_arm64.tar.gz)" >&2
  exit 2
fi
readonly version="${1#v}" asset="$2"
readonly url="https://github.com/autobutler-org/quark/releases/download/v${version}/quark_${version}_checksums.txt"

checksums="$(curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors "${url}")" || {
  echo "Could not download ${url}. Is v${version} a published release?" >&2
  exit 1
}
sha256="$(awk -v asset="${asset}" '$2 == asset { print $1 }' <<<"${checksums}")"
if [[ ! "${sha256}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "No SHA-256 for ${asset} in ${url}" >&2
  exit 1
fi
printf 'sha256-%s\n' "$(xxd -r -p <<<"${sha256}" | base64)"
