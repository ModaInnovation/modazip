#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/infra.sh

export MODA_BUILD_MODE=swiftpm
export MODA_COMPILE_SCRIPT=Scripts/compile.sh
export MODA_POST_BUNDLE_SCRIPT=Scripts/bundle.sh
exec bash "$MODA_INFRA_DIR/scripts/macos/build.sh" "$@"
