#!/bin/bash
set -euo pipefail

# 共享编译器负责主程序和 SwiftPM 资源包。辅助程序、Quick Look 扩展和许可随同一份 main 产物缓存。
MODA_COMPILE_SCRIPT="" bash "$MODA_INFRA_DIR/scripts/macos/compile.sh" "$@"
scratch="${MODA_SWIFTPM_SCRATCH_PATH:-.build/release-spm}"
spm_cache_args=()
if [[ -n "${MODA_SWIFTPM_CACHE_PATH:-}" ]]; then
    spm_cache_args=(--cache-path "$MODA_SWIFTPM_CACHE_PATH")
fi
bin=$(swift build -c release --arch arm64 --scratch-path "$scratch" \
    ${spm_cache_args[@]+"${spm_cache_args[@]}"} --show-bin-path)
install -m 755 "$bin/modaZipSeven" "$(dirname "$2")/modaZipSeven"
install -m 755 "$bin/modaZipQuickLook" "$(dirname "$2")/modaZipQuickLook"
rm -rf -- "${3:?}/modaZip_modaZipTests.bundle"

licenses="$3/ThirdParty"
mkdir -p "$licenses"
install -m 644 "$scratch/checkouts/ZIPFoundation/LICENSE" "$licenses/ZIPFoundation-LICENSE.txt"
install -m 644 "$scratch/checkouts/ZipArchive/LICENSE.txt" "$licenses/ZipArchive-LICENSE.txt"
install -m 644 "$scratch/checkouts/ZipArchive/SSZipArchive/minizip/LICENSE" "$licenses/minizip-ng-LICENSE.txt"
install -m 644 "$scratch/checkouts/PLzmaSDK/LICENSE" "$licenses/PLzmaSDK-LICENSE.txt"
