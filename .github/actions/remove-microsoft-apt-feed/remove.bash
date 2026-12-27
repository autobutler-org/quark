#! /usr/bin/env bash
# Removes every apt source file that names packages.microsoft.com. Finding none is fine.
# Usage: remove.bash [sources directory, default /etc/apt/sources.list.d]

set -euo pipefail

for file in "${1:-/etc/apt/sources.list.d}"/*; do
    if [[ -f "${file}" ]] && grep -q packages.microsoft.com "${file}"; then
        echo "Removing ${file}"
        sudo rm -f "${file}"
    fi
done
