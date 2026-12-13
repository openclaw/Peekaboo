#!/bin/bash
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=scripts/source-provenance.sh
source "$PROJECT_ROOT/scripts/source-provenance.sh"
if ! SOURCE_COMMIT="$(peekaboo_debug_source_commit "$PROJECT_ROOT")"; then
    exit 1
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
NC='\033[0m'

# shellcheck source=scripts/build-output.sh
source "$PROJECT_ROOT/scripts/build-output.sh" || exit 1

WORKSPACE="${WORKSPACE:-$PROJECT_ROOT/Apps/Peekaboo.xcworkspace}"
SCHEME="${SCHEME:-Peekaboo}"
CONFIGURATION="${CONFIGURATION:-Debug}"
APP_NAME="${APP_NAME:-$SCHEME}"
DERIVED_DATA_PATH="${DERIVED_DATA_PATH:-$PROJECT_ROOT/.build/DerivedData}"
DESTINATION="${DESTINATION:-platform=macOS,arch=arm64}"

if [ ! -d "$WORKSPACE" ]; then
    echo -e "${RED}Error: Workspace not found at $WORKSPACE${NC}" >&2
    exit 1
fi

echo -e "${CYAN}Building ${SCHEME} macOS app (${CONFIGURATION})...${NC}"

# A team signature keeps TCC grants stable across rebuilds; unsigned builds pin them to a changing cdhash.
DEBUG_CODE_SIGN_IDENTITY="${DEBUG_CODE_SIGN_IDENTITY:-Apple Development}"
if [[ "${PEEKABOO_BUILD_UNSIGNED:-0}" != "1" && -z "${DEBUG_DEVELOPMENT_TEAM:-}" ]]; then
    dev_cert_name=$(security find-identity -v -p codesigning 2>/dev/null \
        | sed -n 's/.*"\('"$DEBUG_CODE_SIGN_IDENTITY"'[^"]*\)".*/\1/p' | head -n 1)
    if [ -n "$dev_cert_name" ]; then
        # The team must be passed on the command line too so Swift package
        # targets (which have no team of their own) can satisfy the override.
        DEBUG_DEVELOPMENT_TEAM=$(security find-certificate -c "$dev_cert_name" -p 2>/dev/null \
            | openssl x509 -noout -subject 2>/dev/null \
            | sed -n 's/.*OU *= *\([A-Z0-9]\{6,\}\).*/\1/p' | head -n 1)
    fi
fi

if [[ "${PEEKABOO_BUILD_UNSIGNED:-0}" == "1" ]]; then
    echo -e "${CYAN}Building unsigned for explicit post-build signing${NC}"
    SIGNING_SETTINGS=(
        CODE_SIGN_IDENTITY=""
        CODE_SIGNING_REQUIRED=NO
        CODE_SIGN_ENTITLEMENTS=""
        CODE_SIGNING_ALLOWED=NO
    )
elif [ -n "${DEBUG_DEVELOPMENT_TEAM:-}" ]; then
    if [[ "$DEBUG_CODE_SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
        BUILD_CODE_SIGN_STYLE=Manual
    else
        BUILD_CODE_SIGN_STYLE=Automatic
    fi
    echo -e \
        "${CYAN}Signing with ${DEBUG_CODE_SIGN_IDENTITY} (${DEBUG_DEVELOPMENT_TEAM}) using ${BUILD_CODE_SIGN_STYLE} signing for stable TCC grants${NC}"
    SIGNING_SETTINGS=(
        CODE_SIGN_IDENTITY="$DEBUG_CODE_SIGN_IDENTITY"
        DEVELOPMENT_TEAM="$DEBUG_DEVELOPMENT_TEAM"
        CODE_SIGN_STYLE="$BUILD_CODE_SIGN_STYLE"
    )
else
    echo -e "${CYAN}No development certificate found; building unsigned (TCC grants reset on each rebuild)${NC}"
    SIGNING_SETTINGS=(
        CODE_SIGN_IDENTITY=""
        CODE_SIGNING_REQUIRED=NO
        CODE_SIGN_ENTITLEMENTS=""
        CODE_SIGNING_ALLOWED=NO
    )
fi

# shellcheck disable=SC2119 # No formatter arguments.
python3 "$PROJECT_ROOT/scripts/setup-swift-workspace.py" run -- xcodebuild \
    -workspace "$WORKSPACE" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    -destination "$DESTINATION" \
    build \
    ONLY_ACTIVE_ARCH=YES \
    PEEKABOO_SOURCE_COMMIT="$SOURCE_COMMIT" \
    "${SIGNING_SETTINGS[@]}" \
    2>&1 | pipe_build_output

BUILD_EXIT_CODE=${PIPESTATUS[0]}

if [ "$BUILD_EXIT_CODE" -eq 0 ]; then
    if peekaboo_is_exact_source_commit "$SOURCE_COMMIT" && \
       ! peekaboo_verify_source_commit "$PROJECT_ROOT" "$SOURCE_COMMIT"; then
        exit 1
    fi
    echo -e "${GREEN}✅ Build successful${NC}"
    
    APP_PATH=$(find "$DERIVED_DATA_PATH" -name "${APP_NAME}.app" -type d | grep -E "Build/Products/${CONFIGURATION}" | head -1)
    if [ -n "$APP_PATH" ]; then
        echo -e "${GREEN}📦 App built at: $APP_PATH${NC}"
    fi
else
    echo -e "${RED}❌ Build failed with exit code $BUILD_EXIT_CODE${NC}" >&2
    exit "$BUILD_EXIT_CODE"
fi
