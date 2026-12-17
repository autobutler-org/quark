#!/usr/bin/env bash
# Downloads the pinned lensfun lens database XML files and CC-BY-SA 3.0 license
# into data/lensfun/ (#4510).
#
# The XML files are licensed under CC-BY-SA 3.0 and ship beside the Quark
# binary — never embedded into Go source — so Quark's own code stays MIT.
#
# The source is pinned to a commit, so data/lensfun/ only changes when this
# script does. Run by hand (gmake generate/backend/lensfun), never by CI.
set -euo pipefail

commit=f6becae1fff2016dd4efeaef9373b4d43b995a4c
tarball_url="https://github.com/lensfun/lensfun/archive/${commit}.tar.gz"
out="$(cd "$(dirname "$0")/.." && pwd)/data/lensfun"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -sSfL -o "$tmp/lensfun.tar.gz" "$tarball_url"
tar -xzf "$tmp/lensfun.tar.gz" -C "$tmp"

src="$tmp/lensfun-${commit}"
rm -rf "$out"
mkdir -p "$out"

cp "$src"/data/db/*.xml "$out/"
cp "$src/data/db/timestamp.txt" "$out/timestamp.txt"
cp "$src/docs/cc-by-sa-3.0.txt" "$out/CC-BY-SA-3.0.txt"

count="$(find "$out" -maxdepth 1 -name '*.xml' | wc -l | tr -d ' ')"
echo "Installed ${count} lensfun XML files into ${out} (commit ${commit:0:12})."
