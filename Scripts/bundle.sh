#!/bin/bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$script_dir/.." && pwd)"
contents="$1/Contents"
helper="$contents/MacOS/modaZipSeven"
licenses="$contents/Resources/ThirdParty"
staged_ql="$contents/MacOS/modaZipQuickLook"

if [[ -n "${MODA_PREBUILT:-}" ]]; then
    stage=$(dirname "$MODA_PREBUILT")
    install -m 755 "$stage/modaZipSeven" "$helper"
    install -m 755 "$stage/modaZipQuickLook" "$staged_ql"
    ditto --noextattr --norsrc "$stage/ThirdParty" "$licenses"
fi

for name in ZIPFoundation ZipArchive minizip-ng PLzmaSDK; do
    test -s "$licenses/$name-LICENSE.txt"
done
[[ $(lipo -archs "$helper") == arm64 ]]
[[ $(lipo -archs "$staged_ql") == arm64 ]]

swift "$script_dir/GenerateDocIcons.swift" "$contents/Resources"
for icon in DocZIP Doc7Z DocRAR DocTAR DocGZ DocTGZ; do
    test -s "$contents/Resources/$icon.icns"
done

# 组装独立的 Finder Quick Look 预览扩展，不将扩展元数据或权限描述留在主包 Resources。
appex="$contents/PlugIns/modaZipQuickLook.appex"
appex_contents="$appex/Contents"
appex_bin="$appex_contents/MacOS/modaZipQuickLook"
appex_plist="$appex_contents/Info.plist"
entitlements="$repo_root/Resources/QuickLook.entitlements"
ql_info_src="$repo_root/Resources/QuickLook-Info.plist"

test -f "$ql_info_src"
test -f "$entitlements"

rm -rf -- "$appex"
mkdir -p "$appex_contents/MacOS" "$appex_contents/Resources/en.lproj" "$appex_contents/Resources/zh-Hans.lproj"
install -m 755 "$staged_ql" "$appex_bin"
rm -f -- "$staged_ql" "$contents/Resources/QuickLook-Info.plist" "$contents/Resources/QuickLook.entitlements"
cp -X "$ql_info_src" "$appex_plist"

short_version=$(plutil -extract CFBundleShortVersionString raw "$contents/Info.plist")
bundle_version=$(plutil -extract CFBundleVersion raw "$contents/Info.plist")
plutil -replace CFBundleShortVersionString -string "$short_version" "$appex_plist"
plutil -replace CFBundleVersion -string "$bundle_version" "$appex_plist"

printf '"CFBundleDisplayName" = "modaZip Quick Look";\n' > "$appex_contents/Resources/en.lproj/InfoPlist.strings"
printf '"CFBundleDisplayName" = "modaZip 快速查看";\n' > "$appex_contents/Resources/zh-Hans.lproj/InfoPlist.strings"

plutil -lint -s "$appex_plist"
plutil -lint -s "$appex_contents/Resources/en.lproj/InfoPlist.strings"
plutil -lint -s "$appex_contents/Resources/zh-Hans.lproj/InfoPlist.strings"
[[ $(lipo -archs "$appex_bin") == arm64 ]]

# 在无凭据的组装阶段固定辅助程序和 Quick Look 扩展的标识与最小沙盒权限，随后由外层应用签名封存。
identifier="${MODA_BUNDLE_ID}.seven"
codesign --force --sign - --identifier "$identifier" "$helper"
codesign --verify --strict -R="identifier \"$identifier\"" "$helper"

ql_identifier="${MODA_BUNDLE_ID}.quicklook"
codesign --force --sign - --identifier "$ql_identifier" --entitlements "$entitlements" "$appex"
codesign --verify --strict -R="identifier \"$ql_identifier\"" "$appex"
