#!/bin/bash
# shellcheck disable=SC2034 # The builders and plist generator read these globals.

# SwiftPM controls WMO; Swift 6.3.2 can hang or crash release builds here.
SWIFT_OPTIMIZATION_FLAGS="${SWIFT_OPTIMIZATION_FLAGS:--Xswiftc -Osize -Xlinker -dead_strip}"
SWIFT_RESOLUTION_ARGS=()
case "${PEEKABOO_USE_RESOLVED_VERSIONS:-0}" in
    1|true|yes|on)
        SWIFT_RESOLUTION_ARGS=(--only-use-versions-from-resolved-file)
        ;;
    0|false|no|off|'') ;;
    *)
        echo "ERROR: Invalid PEEKABOO_USE_RESOLVED_VERSIONS value: ${PEEKABOO_USE_RESOLVED_VERSIONS}" >&2
        exit 1
        ;;
esac

prepare_cli_release() {
    for existing_library in "$PROJECT_ROOT"/libswiftCompatibility*.dylib; do
        [ -e "$existing_library" ] || continue
        rm -f -- "$existing_library"
    done

    echo "📦 Reading version from version.json..."
    VERSION=$(node -p "require('$PROJECT_ROOT/version.json').version")
    echo "Version: $VERSION"

    # The short display hash is not the immutable source identity.
    SOURCE_COMMIT=$(peekaboo_require_source_commit "$PROJECT_ROOT")
    GIT_COMMIT_SHORT=$(peekaboo_short_source_commit "$SOURCE_COMMIT")
    GIT_COMMIT_DATE=$(git show -s --format=%ci HEAD 2>/dev/null || echo "unknown")
    GIT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")
    GIT_DIRTY=$(git diff --quiet && git diff --cached --quiet || echo "-dirty")
    BUILD_DATE=$(date -Iseconds)

    echo "🧾 Embedding version metadata in Info.plist..."
    generate_info_plist
}
