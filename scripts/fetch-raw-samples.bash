#!/usr/bin/env bash
# Downloads the RAW camera samples of the photo format corpus (#4484) into
# internal/photos/testdata/formats/raw/, which git ignores. SOURCE.md in the
# corpus directory is the list: every row whose file is under raw/ is fetched
# from the URL in its source cell and checked against its SHA-256.
#
# A sample already in place with the right checksum is kept, so a second run
# downloads nothing. A download that does not match is never put in place, and
# the script fails.
set -euo pipefail

corpus="$(cd "$(dirname "$0")/.." && pwd)/internal/photos/testdata/formats"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

sha256_of() {
  if command -v sha256sum >/dev/null; then
    sha256sum <"$1"
  else
    shasum -a 256 <"$1"
  fi | cut -d ' ' -f 1
}

rows="$(sed -n 's/^| `\(raw\/[^`]*\)` |[^|]*| <\([^|]*\)> |[^|]*|[^|]*| `\([0-9a-f]*\)` |$/\1 \2 \3/p' "$corpus/SOURCE.md")"
listed="$(grep -c '^| `raw/' "$corpus/SOURCE.md" || true)"
if [[ "$listed" -eq 0 || "$(wc -l <<<"$rows")" -ne "$listed" ]]; then
  echo "error: could not read every raw/ row of $corpus/SOURCE.md; each needs a <URL> source and a SHA-256 in backticks" >&2
  exit 1
fi

mkdir -p "$corpus/raw"
while read -r path url want; do
  dest="$corpus/$path"
  if [[ -f "$dest" && "$(sha256_of "$dest")" == "$want" ]]; then
    continue
  fi
  echo "fetching $path"
  # -g: the URLs hold characters curl would otherwise expand.
  if ! curl -gsSfL --connect-timeout 30 --retry 4 --retry-all-errors -o "$tmp/sample" "$url"; then
    echo "error: could not download $path from $url; run 'make setup/raw-samples' again when the site is reachable" >&2
    exit 1
  fi
  got="$(sha256_of "$tmp/sample")"
  if [[ "$got" != "$want" ]]; then
    echo "error: $path from $url has SHA-256 $got, SOURCE.md says $want; the file was not kept" >&2
    exit 1
  fi
  mv "$tmp/sample" "$dest"
done <<<"$rows"
echo "$listed RAW samples in $corpus/raw"
