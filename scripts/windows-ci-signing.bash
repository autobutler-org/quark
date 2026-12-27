#! /usr/bin/env bash
# cspell:words dlib nupkg

# Reads which of the two Windows packages a release can ship, from the secrets it was given:
#   - the Microsoft Store package: its identity and Partner Center credentials
#   - the signed installer: an Azure Artifact Signing account
# A package none of whose secrets are set is skipped, so a release without them stays green.
# One with only some of them set is a mistake, and fails.
#
# Reads its inputs from the environment so nothing sensitive lands in argv or the log.

set -euo pipefail

STORE=(WINDOWS_STORE_PRODUCT_ID WINDOWS_STORE_IDENTITY_NAME WINDOWS_STORE_PUBLISHER
    PARTNER_CENTER_TENANT_ID PARTNER_CENTER_SELLER_ID PARTNER_CENTER_CLIENT_ID PARTNER_CENTER_CLIENT_SECRET)
SIGNING=(WINDOWS_SIGNING_ENDPOINT WINDOWS_SIGNING_ACCOUNT WINDOWS_SIGNING_PROFILE
    WINDOWS_SIGNING_TENANT_ID WINDOWS_SIGNING_CLIENT_ID WINDOWS_SIGNING_CLIENT_SECRET)

usage() {
    cat <<USAGE
Usage: scripts/windows-ci-signing.bash

Prepares Microsoft Store publishing and installer signing on a CI runner.
Writes store=true|false and signing=true|false to \$GITHUB_OUTPUT, and for signing the
path of Azure's signing library, WINDOWS_SIGNING_DLIB, to \$GITHUB_ENV.

Microsoft Store, skipped when none of these are set:
$(printf '  %s\n' "${STORE[@]}")

Signed installer, skipped when none of these are set:
$(printf '  %s\n' "${SIGNING[@]}")

See docs/windows-release.md for how to obtain each one.
USAGE
}

case "${1:-}" in
    "") ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Error: unknown argument '$1'" >&2; usage >&2; exit 2 ;;
esac

# configured WHAT SECRET... is false when none of the secrets are set, and exits when only
# some are.
configured() {
    local what="$1" name
    shift
    local missing=()
    for name in "$@"; do
        [[ -n "${!name:-}" ]] || missing+=("${name}")
    done
    if [[ "${#missing[@]}" -eq $# ]]; then
        echo "No secrets are set for it, so skipping ${what}. See docs/windows-release.md to add them."
        return 1
    fi
    if [[ "${#missing[@]}" -gt 0 ]]; then
        for name in "${missing[@]}"; do echo "Error: ${name} is not set, and ${what} needs it." >&2; done
        echo "  Fix: add it as a GitHub Actions secret (docs/windows-release.md), or remove the others to skip it." >&2
        exit 1
    fi
}

store=false
signing=false
if configured "the Microsoft Store upload" "${STORE[@]}"; then store=true; fi
if configured "signing the installer" "${SIGNING[@]}"; then signing=true; fi

if [[ "${signing}" == true ]]; then
    # signtool, from the Windows SDK, loads this library to sign with Azure's key.
    client=1.0.151
    sha256=35375a4bc4e1102da729fc3d8d9925f774c3baae6b8b7ff6398d948ca9ab0d8a
    dir="${RUNNER_TEMP:?}/artifact-signing"
    mkdir -p "${dir}"
    curl -fsSL --retry 3 -o "${dir}/client.nupkg" \
        "https://api.nuget.org/v3-flatcontainer/microsoft.artifactsigning.client/${client}/microsoft.artifactsigning.client.${client}.nupkg"
    if [[ "$(sha256sum "${dir}/client.nupkg")" != *"${sha256}"* ]]; then
        echo "Error: Microsoft.ArtifactSigning.Client ${client} does not have the expected checksum." >&2
        exit 1
    fi
    unzip -q -o "${dir}/client.nupkg" 'bin/x64/*' -d "${dir}"
    echo "WINDOWS_SIGNING_DLIB=${dir}/bin/x64/Azure.CodeSigning.Dlib.dll" >>"${GITHUB_ENV:-/dev/stdout}"
fi
printf 'store=%s\nsigning=%s\n' "${store}" "${signing}" >>"${GITHUB_OUTPUT:-/dev/stdout}"
