# modaZip

Run `swift test` and `./build.sh` with Xcode 27 on macOS, then open `.build/modaZip.app`. The app targets macOS 15 or later.

Open a ZIP, 7z or RAR with ⌘O or drop it onto the window. Select a file in the list or search results and press Space for Quick Look. Use ↑ and ↓ to switch files and Space or Esc to close. Drag files or folders to Finder to copy them with paths relative to their common parent, or use ⌘Return to extract into a new folder with full archive paths.

7z and RAR are read-only and use the macOS system libarchive. Supported codecs depend on the OS version. Use single-volume, unencrypted archives. Solid 7z and RAR5 may require decoding other entries even when extracting one file. Legacy solid RAR and RAR archives missing the end header are unsupported.

modaZip checks every RAR5 file for a CRC32 field before listing the archive. A missing CRC32 blocks the entire archive, including when a file has only a BLAKE2sp hash. Directory entries may omit CRC32.

Use ⌘N to review files and folders before creating a ZIP. Selecting files directly or ticking individual paths overrides the preset and Git rules. Switching presets clears manual choices.

ZIPs are unencrypted by default. Turn on **Encrypt ZIP** independently of the developer preset and sensitive file selection. Enter and confirm a password (1–128 UTF-8 bytes, no NUL). File and folder names remain visible. modaZip uses the password for the open archive and discards it on close or switch.

Encrypted ZIPs use WinZip AES-256. Bundled minizip-ng writes AE-1 and macOS libarchive verifies every file before saving. Opening an archive checks the password against the smallest file. Extraction, Quick Look and Finder exports verify all selected files before delivery. Use single-volume AE-1 or AE-2 archives with one password, UTF-8 paths, Store or Deflate, and ordinary directory entries. Mixed plaintext and encrypted files, ZipCrypto and split archives are unsupported.

Sensitive file detection uses names only. Review the included paths before sharing. Project ignore rules use /usr/bin/git with isolated configuration. Links and special files are excluded from packing. Archives containing symlinks, unsafe paths or name collisions are rejected. The limits are 20,000 items, 2 GiB of uncompressed data and 2 GiB per archive.
