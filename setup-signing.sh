#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source Scripts/infra.sh
exec bash "$MODA_INFRA_DIR/scripts/macos/setup-signing.sh" "$@"
