#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
bin=$(swift build -c release --show-bin-path)
app=.build/modaZip.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
install -m 755 "$bin/modaZip" "$app/MacOS/"
cp Resources/Info.plist "$app/"
install -m 644 .build/checkouts/ZIPFoundation/LICENSE "$app/Resources/ZIPFoundation-LICENSE.txt"
for bundle in "$bin"/*.bundle; do
    [[ "$bundle" == */modaZip_modaZipTests.bundle ]] && continue
    ditto "$bundle" "$app/Resources/$(basename "$bundle")"
done
codesign --force --sign - .build/modaZip.app
