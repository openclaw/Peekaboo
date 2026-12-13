#!/bin/bash
set -e
set -o pipefail

# shellcheck source=scripts/build-output.sh
source "$(dirname "$0")/build-output.sh"

GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m'

echo -e "${BLUE}Building Peekaboo Swift CLI...${NC}"

cd "$(dirname "$0")/../Apps/CLI"

echo -e "${BLUE}Building release version...${NC}"
# shellcheck disable=SC2119 # No formatter arguments.
python3 ../../scripts/setup-swift-workspace.py run -- swift build -c release 2>&1 | pipe_build_output

BUILD_PATH=".build/release/peekaboo"

if [ -f "$BUILD_PATH" ]; then
    ../../scripts/strip-toolchain-rpaths.sh "$BUILD_PATH"
    codesign --force --sign - --timestamp=none "$BUILD_PATH"
    echo -e "${GREEN}✅ Build successful!${NC}"
    echo -e "${BLUE}Binary location: $(pwd)/$BUILD_PATH${NC}"
    
    ../../scripts/copy-swift-runtime-libraries.sh --standalone "$BUILD_PATH" "$(dirname "$BUILD_PATH")"

    echo -e "\n${BLUE}Binary info:${NC}"
    file "$BUILD_PATH"
    echo "Size: $(du -h "$BUILD_PATH" | cut -f1)"
    
    if [ "$1" == "--install" ]; then
        echo -e "\n${BLUE}Installing to /usr/local/bin...${NC}"
        sudo install -m 755 "$BUILD_PATH" /usr/local/bin/peekaboo
        for library in "$(dirname "$BUILD_PATH")"/libswiftCompatibility*.dylib; do
            [ -f "$library" ] || continue
            sudo install -m 755 "$library" /usr/local/bin/
        done
        echo -e "${GREEN}✅ Installed to /usr/local/bin/peekaboo${NC}"
    else
        echo -e "\n${BLUE}To install system-wide, run:${NC}"
        echo "  $0 --install"
        echo "Keep the binary and its compatibility libraries together when copying manually."
    fi
    
    echo -e "\n${BLUE}To see usage:${NC}"
    echo "  $BUILD_PATH --help"
else
    echo -e "${RED}❌ Build failed!${NC}"
    exit 1
fi
