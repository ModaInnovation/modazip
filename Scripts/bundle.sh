#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
contents="$1/Contents"
helper="$contents/MacOS/modaZipSeven"
licenses="$contents/Resources/ThirdParty"
if [[ -n "${MODA_PREBUILT:-}" ]]; then
    stage=$(dirname "$MODA_PREBUILT")
    install -m 755 "$stage/modaZipSeven" "$helper"
    ditto --noextattr --norsrc "$stage/ThirdParty" "$licenses"
fi
for name in ZIPFoundation ZipArchive minizip-ng PLzmaSDK; do
    test -s "$licenses/$name-LICENSE.txt"
done
[[ $(lipo -archs "$helper") == arm64 ]]
swift "$script_dir/GenerateDocIcons.swift" "$contents/Resources"
for icon in DocZIP Doc7Z DocRAR DocTAR DocGZ DocTGZ; do
    test -s "$contents/Resources/$icon.icns"
done
# 在无凭据的组装阶段固定辅助程序的标识和代码哈希，随后由外层应用签名封存。
identifier="${MODA_BUNDLE_ID}.seven"
codesign --force --sign - --identifier "$identifier" "$helper"
codesign --verify --strict -R="identifier \"$identifier\"" "$helper"
