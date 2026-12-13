#!/bin/bash
set -e
set -o pipefail

PROJECT_ROOT=$(cd "$(dirname "$0")/.." && pwd)
SWIFT_PROJECT_PATH="$PROJECT_ROOT/Apps/CLI"
# shellcheck source=scripts/source-provenance.sh
source "$PROJECT_ROOT/scripts/source-provenance.sh"
FINAL_BINARY_NAME="peekaboo"
FINAL_BINARY_PATH="$PROJECT_ROOT/$FINAL_BINARY_NAME"
SIGN_IDENTITY="${MAC_RELEASE_CODESIGN_IDENTITY:-${SIGN_IDENTITY:-}}"
CODESIGN_BIN="${MAC_RELEASE_CODESIGN_BIN:-codesign}"
CODESIGN_TIMESTAMP="${CODESIGN_TIMESTAMP:-auto}"
CODESIGN_TIMESTAMP_URL="${CODESIGN_TIMESTAMP_URL:-http://timestamp.apple.com/ts01}"
CODESIGN_KEYCHAIN="${MAC_RELEASE_CODESIGN_KEYCHAIN:-${CODESIGN_KEYCHAIN:-}}"

# shellcheck source=scripts/build-output.sh
source "$PROJECT_ROOT/scripts/build-output.sh"

select_identity() {
    local preferred available first
    preferred="$(security find-identity -p codesigning -v 2>/dev/null \
        | awk -F'\"' '/Developer ID Application/ && !found { print $2; found=1 }')"
    if [ -n "$preferred" ]; then
        echo "$preferred"
        return
    fi
    available="$(security find-identity -p codesigning -v 2>/dev/null \
        | sed -n 's/.*\"\\(.*\\)\"/\\1/p')"
    if [ -n "$available" ]; then
        first="$(printf '%s\n' "$available" | sed -n '1p')"
        echo "$first"
        return
    fi
    return 1
}

resolve_signing_identity() {
    if [ -n "$SIGN_IDENTITY" ]; then
        return 0
    fi
    if ! SIGN_IDENTITY="$(select_identity)"; then
        echo "ERROR: No signing identity found. Set SIGN_IDENTITY to a valid codesigning certificate." >&2
        exit 1
    fi
}

resolve_timestamp_arg() {
    TIMESTAMP_ARG="--timestamp=none"
    case "$CODESIGN_TIMESTAMP" in
        1|on|yes|true)
            TIMESTAMP_ARG="--timestamp=$CODESIGN_TIMESTAMP_URL"
            ;;
        0|off|no|false)
            TIMESTAMP_ARG="--timestamp=none"
            ;;
        auto)
            if [[ "$SIGN_IDENTITY" == *"Developer ID Application"* ]]; then
                TIMESTAMP_ARG="--timestamp=$CODESIGN_TIMESTAMP_URL"
            fi
            ;;
        *)
            echo "ERROR: Unknown CODESIGN_TIMESTAMP value: $CODESIGN_TIMESTAMP (use auto|on|off)" >&2
            exit 1
            ;;
    esac
}

resolve_keychain_args() {
    CODESIGN_KEYCHAIN_ARGS=()
    if [ -n "$CODESIGN_KEYCHAIN" ]; then
        CODESIGN_KEYCHAIN_ARGS=(--keychain "$CODESIGN_KEYCHAIN")
    fi
}

# shellcheck source=scripts/cli-info-plist.sh
source "$PROJECT_ROOT/scripts/cli-info-plist.sh"

# shellcheck source=scripts/swift-release-build.sh
source "$PROJECT_ROOT/scripts/swift-release-build.sh"

echo "🧹 Cleaning previous build artifacts..."
python3 "$PROJECT_ROOT/scripts/setup-swift-workspace.py" setup
(cd "$SWIFT_PROJECT_PATH" && swift package reset) || echo "'swift package reset' encountered an issue, attempting rm -rf..."
rm -rf "$SWIFT_PROJECT_PATH/.build"
rm -f "$FINAL_BINARY_PATH.tmp"
prepare_cli_release

echo "🏗️ Building for arm64 (Apple Silicon) only..."
(
    cd "$SWIFT_PROJECT_PATH"
    # shellcheck disable=SC2086,SC2119 # Split optimization flags, not script arguments.
    python3 "$PROJECT_ROOT/scripts/setup-swift-workspace.py" run --release -- \
        swift build "${SWIFT_RESOLUTION_ARGS[@]}" --arch arm64 -c release $SWIFT_OPTIMIZATION_FLAGS 2>&1 | pipe_build_output
)
ARM64_BUILD_BINARY=$(bash "$PROJECT_ROOT/scripts/resolve-swift-binary-path.sh" \
    "$SWIFT_PROJECT_PATH" arm64 release "$FINAL_BINARY_NAME")
cp "$ARM64_BUILD_BINARY" "$FINAL_BINARY_PATH.tmp"
peekaboo_verify_source_commit "$PROJECT_ROOT" "$SOURCE_COMMIT"
echo "✅ arm64 build complete"

echo "🤏 Stripping symbols for further size reduction..."
# Preserve LC_UUID by linking without -no_uuid.
strip -Sxu "$FINAL_BINARY_PATH.tmp"
"$PROJECT_ROOT/scripts/strip-toolchain-rpaths.sh" "$FINAL_BINARY_PATH.tmp"

echo "🔏 Code signing the binary..."
resolve_signing_identity
resolve_timestamp_arg
resolve_keychain_args
# shellcheck disable=SC2086 # Preserve timestamp argument splitting.
MAC_RELEASE_CODESIGN_BIN="$CODESIGN_BIN" "$PROJECT_ROOT/scripts/codesign-with-retry.sh" --force --sign "$SIGN_IDENTITY" \
    "${CODESIGN_KEYCHAIN_ARGS[@]}" \
    --options runtime \
    $TIMESTAMP_ARG \
    --identifier "boo.peekaboo.peekaboo" \
    "$FINAL_BINARY_PATH.tmp"
echo "✅ Signed with identity: $SIGN_IDENTITY"

echo "🔍 Verifying code signature..."
"$CODESIGN_BIN" -dv "$FINAL_BINARY_PATH.tmp" 2>&1 | grep -E "Identifier=|Signature"

mv "$FINAL_BINARY_PATH.tmp" "$FINAL_BINARY_PATH"

echo "📚 Packaging Swift back-deployment libraries..."
"$PROJECT_ROOT/scripts/copy-swift-runtime-libraries.sh" "$FINAL_BINARY_PATH" "$PROJECT_ROOT"

echo "🔍 Verifying final binary..."
lipo -info "$FINAL_BINARY_PATH"
ls -lh "$FINAL_BINARY_PATH"

echo "🎉 ARM64 binary '$FINAL_BINARY_PATH' created and optimized successfully!"
