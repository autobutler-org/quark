#! /usr/bin/env bash
# cspell:words msstore winget

set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: scripts/windows-publish.bash FILE.msix VERSION

Uploads a Microsoft Store package to a draft submission, which a person then submits in
Partner Center. The first submission of an app has to be made there by hand.

Environment:
  WINDOWS_STORE_PRODUCT_ID       the app's Store ID, in Partner Center > Product identity
  PARTNER_CENTER_TENANT_ID       the Microsoft Entra tenant linked to Partner Center
  PARTNER_CENTER_SELLER_ID       the account's seller ID
  PARTNER_CENTER_CLIENT_ID       the Entra application that uploads
  PARTNER_CENTER_CLIENT_SECRET   its secret

Normally run through 'make publish/frontend/windows'. See docs/windows-release.md.
USAGE
}

die() {
    echo "Error: $1" >&2
    shift
    for line in "$@"; do echo "  ${line}" >&2; done
    exit 1
}

if [[ "${1:-}" == -h || "${1:-}" == --help ]]; then usage; exit 0; fi
if [[ $# -ne 2 ]]; then usage >&2; exit 2; fi
for name in WINDOWS_STORE_PRODUCT_ID PARTNER_CENTER_TENANT_ID PARTNER_CENTER_SELLER_ID \
    PARTNER_CENTER_CLIENT_ID PARTNER_CENTER_CLIENT_SECRET; do
    [[ -n "${!name:-}" ]] || die "${name} is not set." "Fix: export it. See docs/windows-release.md."
done
[[ "$2" != 0.* ]] || die "the Microsoft Store refuses a version that starts with 0, and this is $2." \
    "Fix: publish 1.0.0 or later. Testers can use the installer until then."
command -v msstore >/dev/null || die "the Microsoft Store CLI is not installed." \
    "Fix: winget install \"Microsoft Store Developer CLI\""

msstore reconfigure --tenantId "${PARTNER_CENTER_TENANT_ID}" --sellerId "${PARTNER_CENTER_SELLER_ID}" \
    --clientId "${PARTNER_CENTER_CLIENT_ID}" --clientSecret "${PARTNER_CENTER_CLIENT_SECRET}"
# A committed submission goes live to everyone once it passes certification.
msstore publish "$1" --appId "${WINDOWS_STORE_PRODUCT_ID}" --replacePackages --noCommit --uploadTimeout 1800
echo "Uploaded $1 to a draft Microsoft Store submission."
echo "Next: submit it in Partner Center."
