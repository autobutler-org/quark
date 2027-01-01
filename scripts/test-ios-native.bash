#! /usr/bin/env bash
# cspell:ignore BNDL XCTEST Xlinker swiftc xctest

# Compiles and runs the native iOS Vault AutoFill XCTest suite
# (ios/RunnerTests/VaultAutofillReaderTests.swift) directly against the shared
# VaultAutofillReader and CredentialProvider Swift sources using Xcode's
# command-line toolchain, without booting an iOS Simulator.

set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: native iOS XCTest requires macOS (found $(uname -s))." >&2
    echo "  Fix: run this on a Mac, or let the build-ios CI job run it on a pull request." >&2
    exit 1
fi

if ! xcrun --find swiftc >/dev/null 2>&1 || ! xcrun --find xctest >/dev/null 2>&1; then
    echo "Error: native iOS XCTest needs full Xcode (swiftc and xctest)." >&2
    echo "  Fix: install Xcode and select it with 'sudo xcode-select -s /Applications/Xcode.app/Contents/Developer'." >&2
    exit 1
fi

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/quark-ios-xctest.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
PLATFORM_PATH="$(xcrun --sdk macosx --show-sdk-platform-path)"
FRAMEWORKS_DIR="${PLATFORM_PATH}/Developer/Library/Frameworks"
USR_LIB_DIR="${PLATFORM_PATH}/Developer/usr/lib"

BUNDLE_NAME="VaultAutofillTests"
BUNDLE_DIR="${WORK_DIR}/${BUNDLE_NAME}.xctest"
MACOS_DIR="${BUNDLE_DIR}/Contents/MacOS"
mkdir -p "${MACOS_DIR}"

cat >"${BUNDLE_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${BUNDLE_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>org.autobutler.quark.${BUNDLE_NAME}</string>
    <key>CFBundleName</key>
    <string>${BUNDLE_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>BNDL</string>
</dict>
</plist>
EOF

xcrun swiftc \
    -sdk "${SDK_PATH}" \
    -F "${FRAMEWORKS_DIR}" \
    -I "${USR_LIB_DIR}" \
    -L "${USR_LIB_DIR}" \
    -Xlinker -bundle \
    -Xlinker -rpath -Xlinker "${FRAMEWORKS_DIR}" \
    -Xlinker -rpath -Xlinker "${USR_LIB_DIR}" \
    -D QUARK_STANDALONE_XCTEST \
    -module-name "${BUNDLE_NAME}" \
    ios/Shared/VaultAutofillReader.swift \
    ios/CredentialProvider/CredentialProviderConfig.swift \
    ios/CredentialProvider/CredentialSearch.swift \
    ios/CredentialProvider/CredentialIdentityStoreHelper.swift \
    ios/CredentialProvider/CredentialVaultSession.swift \
    ios/RunnerTests/VaultAutofillReaderTests.swift \
    -o "${MACOS_DIR}/${BUNDLE_NAME}"

xcrun xctest "${BUNDLE_DIR}"
