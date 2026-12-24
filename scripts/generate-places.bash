#!/usr/bin/env bash
# cspell:ignore placeutil
# Builds internal/photos/places.tsv.gz, the offline place table the Quark
# names a photo's GPS position from (#4334), out of Natural Earth's 10m
# populated places: public domain, about 7,300 cities and towns. Each line is
# latitude, longitude (two decimals, about a kilometer), name, region (the state
# or province, empty when the source has none) and country, tab-separated and
# sorted, so the output is the same on every run. Washington, D.C. gets no
# region, as its name already carries it, and doubled spaces are collapsed.
#
# The source is pinned to a commit, so the file only changes when this script
# does. It needs curl, jq and gzip, and is run by hand
# (make generate/backend/places), never by CI.
set -euo pipefail

commit=789c9904087846cc3361302857aa2e76b0ae71ff
url="https://raw.githubusercontent.com/nvkelso/natural-earth-vector/${commit}/geojson/ne_10m_populated_places_simple.geojson"
out="$(dirname "$0")/../internal/photos/places.tsv.gz"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -sSfL -o "$tmp/places.geojson" "$url"
jq -r '.features[].properties
  | [(.latitude * 100 | round / 100), (.longitude * 100 | round / 100), .name,
      (.adm1name // "" | if . == "District of Columbia" then "" else . end), .adm0name]
  | map(if type == "string" then gsub(" +"; " ") else . end)
  | @tsv' "$tmp/places.geojson" |
  LC_ALL=C sort -u |
  gzip -9n >"$out"
