#!/usr/bin/env bash
# Downloads the RAW camera samples of the photo format corpus (#4484) into
# internal/photos/testdata/formats/raw/, which git ignores. SOURCE.md in the
# corpus directory is the list: every row whose file is under raw/ is fetched
# and checked against its SHA-256.
#
# The samples come from our own package (#5791), which raw-samples.yml publishes
# with one uncompressed layer for each file, so a layer's digest is the SHA-256
# in SOURCE.md. Only a sample that is not there comes from the URL in its row.
#
# A sample already in place with the right checksum is kept, so a second run
# downloads nothing. A download that does not match is never put in place, and
# the script fails.
set -euo pipefail

corpus="$(cd "$(dirname "$0")/.." && pwd)/internal/photos/testdata/formats"
registry=ghcr.io
package=autobutler-org/quark/raw-samples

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
missing=()
while read -r path url want; do
  if [[ ! -f "$corpus/$path" || "$(sha256_of "$corpus/$path")" != "$want" ]]; then
    missing+=("$path $url $want")
  fi
done <<<"$rows"

# Downloads the URLs in the curl config $1, four at a time. A file that does not
# arrive is not an error here: the caller looks at what did.
# -g: the URLs hold characters curl would otherwise expand.
download() {
  curl -gsSfL --connect-timeout 30 --parallel --parallel-max 4 "${@:2}" --config "$1" || true
}

# Puts the download $1 in place as $2 when its SHA-256 is $3.
keep_if_correct() {
  [[ -f "$1" && "$(sha256_of "$1")" == "$3" ]] && mv "$1" "$corpus/$2"
}

if [[ "${#missing[@]}" -gt 0 ]]; then
  mkdir -p "$tmp/registry/raw" "$tmp/site/raw"
  echo "fetching ${#missing[@]} RAW samples from $registry/$package"
  # The registry wants a token even for a public package, and gives one to anybody.
  token="$(curl -sSfL --connect-timeout 30 --retry 2 "https://$registry/token?scope=repository:$package:pull" |
    sed -n 's/.*"token":"\([^"]*\)".*/\1/p' || true)"
  if [[ -n "$token" ]]; then
    while read -r path url want; do
      printf 'url = "%s"\noutput = "%s"\n' "https://$registry/v2/$package/blobs/sha256:$want" "$tmp/registry/$path"
    done < <(printf '%s\n' "${missing[@]}") >"$tmp/registry.conf"
    # No --retry-all-errors: a sample that is not published yet answers 404.
    download "$tmp/registry.conf" --retry 2 --header "Authorization: Bearer $token"
  fi

  elsewhere=()
  while read -r path url want; do
    if ! keep_if_correct "$tmp/registry/$path" "$path" "$want"; then
      echo "$path did not come from the package, fetching $url"
      printf 'url = "%s"\noutput = "%s"\n' "$url" "$tmp/site/$path" >>"$tmp/site.conf"
      elsewhere+=("$path $url $want")
    fi
  done < <(printf '%s\n' "${missing[@]}")

  if [[ "${#elsewhere[@]}" -gt 0 ]]; then
    download "$tmp/site.conf" --retry 4 --retry-all-errors
    failed=0
    while read -r path url want; do
      if keep_if_correct "$tmp/site/$path" "$path" "$want"; then
        continue
      fi
      failed=1
      if [[ -f "$tmp/site/$path" ]]; then
        echo "error: $path from $url has SHA-256 $(sha256_of "$tmp/site/$path"), SOURCE.md says $want; the file was not kept" >&2
      else
        echo "error: could not download $path from $url; run 'make setup/raw-samples' again when the site is reachable" >&2
      fi
    done < <(printf '%s\n' "${elsewhere[@]}")
    if [[ "$failed" -ne 0 ]]; then
      exit 1
    fi
  fi
fi
echo "$listed RAW samples in $corpus/raw"
