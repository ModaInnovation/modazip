# modaZip

Run `swift test` and `./build.sh` with Xcode 27 on macOS, then open `.build/modaZip.app`. The app targets macOS 15 or later.

Open a ZIP with ⌘O or drop it onto the window. Select a file in the list or search results and press Space for Quick Look. Use ↑ and ↓ to switch files and Space or Esc to close. Drag files or folders to Finder to copy them with paths relative to their common parent, or use ⌘Return to extract into a new folder with full archive paths.

Use ⌘N to review files and folders before creating a ZIP. Selecting files directly or ticking individual paths overrides the preset and Git rules. Switching presets clears manual choices.

Sensitive file detection uses names only. Review the included paths before sharing. ZIPs are unencrypted. Project ignore rules use /usr/bin/git with isolated configuration. Links and special files are excluded from packing. Archives containing symlinks, unsafe paths or name collisions are rejected. The initial limits are 20,000 items, 2 GiB of uncompressed data and 2 GiB per ZIP.
