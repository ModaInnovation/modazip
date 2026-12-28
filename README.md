# modaZip

modaZip runs on Apple silicon with macOS 15 or later. Use Xcode 27 and run `swift test` from the repository root.

For a local signed build, use a dedicated test identity. Run `./setup-signing.sh` once, then `./build.sh` with the same settings.

```sh
export MODA_SIGNING_DIR="$HOME/agent-output/secrets/modaZip/local"
export MODA_SIGNING_CERT_NAME="modaZip Local Signing"
./setup-signing.sh
./build.sh
```

Open `~/agent-output/apps/modaZip/modaZip.app`. The versioned DMG is in the same directory. Set `MODA_OUTPUT_DIR` to change the destination. Run `swift Scripts/GenerateIcon.swift` to regenerate the 1024-pixel source used to build the app icon.

Open a ZIP, 7z or RAR with ⌘O or drop it onto the window. Select a file in the list or search results and press Space for Quick Look. Use ↑ and ↓ to switch files and Space or Esc to close. Drag files or folders to Finder to copy them with paths relative to their common parent, or use ⌘Return to extract into a new folder with full archive paths.

For plain ZIPs with unmarked non-ASCII names, **Name encoding** applies to the current document. Automatic tries UTF-8 first, recognizes likely Chinese names using macOS GB18030, and falls back to CP437. If names look wrong, choose Chinese (GBK) for older Simplified Chinese Windows archives, UTF-8 or CP437. Explicit UTF-8 flags and valid Unicode path fields always take priority.

If automatic detection maps different names to the same file or folder, modaZip offers to open with GBK when the entire directory passes validation with that encoding. Cancel keeps the current document. Changing encoding clears the selection and preview. If a name cannot be decoded safely, the previous listing stays active.

Choose **Edit ZIP** (⇧⌘E) to add, rename, replace or delete files. Enter a relative path to move a file between folders. Review **Changes only** and use **Revert Selected** to undo an item. **Save** (⌘S) replaces the original after verification. **Save As** (⇧⌘S) requires a new name and opens the copy. Pack exclusions do not apply to edits.

Editing rewrites names in UTF-8 using the current decoding and rebuilds compression, timestamps, permissions and extra fields. AES archives keep AES-256 and the current password and require at least one file. Save rejects ZIP comments, extra data between records and unsupported layouts such as ZIP64.

Plain single-volume 7z and read-only RAR use macOS libarchive. Supported codecs depend on the OS version. Solid 7z and RAR5 may require decoding other entries even when extracting one file. Encrypted or split RAR, legacy solid RAR and RAR archives missing the end header are unsupported.

modaZip checks every RAR5 file for a CRC32 field before listing the archive. A missing CRC32 blocks the entire archive, including when a file has only a BLAKE2sp hash. Directory entries may omit CRC32.

Use ⌘N to review files and folders before creating a ZIP or 7z archive. Selecting files directly or ticking individual paths overrides the preset and Git rules. Switching presets clears manual choices.

For Windows, create a ZIP with **Exclude → System files** enabled. ZIP names are marked as UTF-8. The filter skips .DS_Store, __MACOSX folders, recognized AppleDouble sidecars, Thumbs.db and desktop.ini. Other dotfiles, including ordinary files starting with `._`, follow the remaining rules. Review the Excluded list and tick any paths you want to keep.

The default is an unencrypted ZIP. Turn on **Encrypt contents** independently of the developer preset and sensitive file selection. Enter and confirm a password (1–128 UTF-8 bytes, no NUL). File and folder names remain visible unless you choose 7z and turn on **Encrypt file names**. modaZip uses the password for the open archive and discards it on close or switch.

7z creation uses non-solid LZMA2 and optional 7z AES-256. For archives containing only empty files or folders, enable name encryption to protect the header. Content encryption alone requires at least one nonempty file. Use one password for all nonempty files. Each needs a CRC32. Opening checks the header and the first nonempty file. Creation checks all files before publishing. Extraction, previews and Finder exports check the selected data before delivery.

For 7z, **Split into volumes** accepts a preset or a whole number of KiB or MiB (1 KiB to 2 GiB). Choose a new folder name. For example, choosing Project saves Project/Project.7z.001, Project/Project.7z.002 and so on. Creation needs temporary space for both the complete archive and the split copy. The entire folder appears in one step after validation. Existing targets are protected.

Keep the numbered files together and open or drop any volume. modaZip reads across the volumes directly and checks all files before listing the archive. Split sets support the same three encryption options as single-volume 7z, with a maximum of 4,096 volumes and 2 GiB combined. If the last available volume is short, check both that file and the next number.

The signed app includes a short-lived helper for writing 7z and reading encrypted or split 7z. It uses the LZMA SDK (public domain) bundled with PLzmaSDK 1.6.2 (MIT). SwiftPM pins the source revision. The helper receives passwords and open file descriptors over a private socket and exits after each operation, releasing the SDK cache. No external archiver is required.

The build verifies the ad hoc signature of `modaZipSeven` before the outer app signature seals its code hash. The app bundles the ZIPFoundation, ZipArchive, minizip-ng and PLzmaSDK licenses under `Contents/Resources/ThirdParty` and the Sparkle license in `Contents/Resources`.

Encrypted ZIPs use WinZip AES-256. Bundled minizip-ng writes AE-1 and macOS libarchive verifies every file before saving. Opening an archive checks the password against the smallest file. Extraction, Quick Look and Finder exports verify all selected files before delivery. Use single-volume AE-1 or AE-2 archives with one password, UTF-8 paths, Store or Deflate, and ordinary directory entries. Mixed plaintext and encrypted files, ZipCrypto and split archives are unsupported.

Sensitive file detection uses names only. Review the included paths before sharing. Project ignore rules use /usr/bin/git with isolated configuration. Links and special files are excluded from packing. Archives containing symlinks, unsafe paths or name collisions are rejected. The limits are 20,000 items, 2 GiB of uncompressed data and 2 GiB per archive.
