<div align="center">
  <img src="Resources/modaZip.png" width="84" alt="modaZip app icon" />
  <h1>modaZip</h1>
  <p>
    <strong>A free, open-source BetterZip alternative for Mac</strong><br />
    Preview files inside archives, extract just what you need and edit ZIPs in place.
  </p>
  <p>Apple silicon · macOS 15 or later · English and Simplified Chinese</p>
  <p>
    <a href="#build-from-source"><strong>Build from source</strong></a> ·
    <a href="#archive-formats">Supported formats</a> ·
    <a href="https://github.com/ModaInnovation/modazip/issues">Issues</a> ·
    <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
  </p>
</div>

**modaZip** is a native macOS archive manager built with SwiftUI and AppKit. Open a project archive, search for a filename, press Space to check the contents, then drag that file to Finder. When you share a project, review exactly which files will go into the archive before you create it.

## Archive formats

| Format | What you can do | Limits |
| --- | --- | --- |
| ZIP | Browse, preview, extract, create and edit. Protect contents with AES-256. | Single volume. File names stay visible. |
| 7z | Browse, preview, extract and create. Encrypt contents and optionally file names. Split an archive into numbered volumes. | Editing is available for ZIP only. |
| RAR | Browse, preview and extract supported archives. | Read-only. Encrypted and split RAR archives are unsupported. |

Archives containing symlinks, unsafe paths or name collisions are rejected. The limits are 20,000 items, 2 GiB of uncompressed data and 2 GiB per archive.

## Browse and extract

Open a ZIP, 7z or RAR with ⌘O or drop it onto the window. Select a file in the list or search results and press Space for Quick Look. Use ↑ and ↓ to switch files and Space or Esc to close. Drag files or folders to Finder to copy them with paths relative to their common parent, or use ⌘Return to extract into a new folder with full archive paths.

Plain single-volume 7z and read-only RAR use macOS libarchive. Supported codecs depend on the OS version. Solid 7z and RAR5 may require decoding other entries even when extracting one file. Encrypted or split RAR, legacy solid RAR and RAR archives missing the end header are unsupported.

modaZip checks every RAR5 file for a CRC32 field before listing the archive. A missing CRC32 blocks the entire archive, including when a file has only a BLAKE2sp hash. Directory entries may omit CRC32.

## Edit a ZIP

Choose **Edit ZIP** (⇧⌘E) to add, rename, replace or delete files. Enter a relative path to move a file between folders. Review **Changes only** and use **Revert Selected** to undo an item. **Save** (⌘S) replaces the original after verification. **Save As** (⇧⌘S) requires a new name and opens the copy. Pack exclusions do not apply to edits.

Editing rewrites names in UTF-8 using the current decoding and rebuilds compression, timestamps, permissions and extra fields. AES archives keep AES-256 and the current password and require at least one file. Save rejects ZIP comments, extra data between records and unsupported layouts such as ZIP64.

### File names from Windows

For plain ZIPs with unmarked non-ASCII names, **Name encoding** applies to the current document. Automatic tries UTF-8 first, recognizes likely Chinese names using macOS GB18030, and falls back to CP437. If names look wrong, choose Chinese (GBK) for older Simplified Chinese Windows archives, UTF-8 or CP437. Explicit UTF-8 flags and valid Unicode path fields always take priority.

If automatic detection maps different names to the same file or folder, modaZip offers to open with GBK when the entire directory passes validation with that encoding. Cancel keeps the current document. Changing encoding clears the selection and preview. If a name cannot be decoded safely, the previous listing stays active.

## Create and share an archive

Use ⌘N to review files and folders before creating a ZIP or 7z archive. Selecting files directly or ticking individual paths overrides the preset and Git rules. Switching presets clears manual choices.

- **Share source** excludes dependencies, build output, Git history, system files, paths ignored by Git and files with sensitive names by default.
- **Back up project** keeps Git history, ignored paths and sensitive files while filtering dependencies, build output and system files.
- **Full archive** clears the preset filters.

Sensitive file detection uses names only. Review the included paths before sharing. Project ignore rules use `/usr/bin/git` with isolated configuration. Links and special files are excluded from packing.

For Windows, create a ZIP with **Exclude → System files** enabled. ZIP names are marked as UTF-8. The filter skips `.DS_Store`, `__MACOSX` folders, recognized AppleDouble sidecars, `Thumbs.db` and `desktop.ini`. Other dotfiles, including ordinary files starting with `._`, follow the remaining rules. Review the Excluded list and tick any paths you want to keep.

### Passwords and encryption

The default is an unencrypted ZIP. Turn on **Encrypt contents** independently of the developer preset and sensitive file selection. Enter and confirm a password (1–128 UTF-8 bytes, no NUL). File and folder names remain visible unless you choose 7z and turn on **Encrypt file names**. modaZip uses the password for the open archive and discards it on close or switch.

Encrypted ZIPs use WinZip AES-256. Bundled minizip-ng writes AE-1 and macOS libarchive verifies every file before saving. Opening an archive checks the password against the smallest file. Extraction, Quick Look and Finder exports verify all selected files before delivery. Use single-volume AE-1 or AE-2 archives with one password, UTF-8 paths, Store or Deflate, and ordinary directory entries. Mixed plaintext and encrypted files, ZipCrypto and split archives are unsupported.

7z creation uses non-solid LZMA2 and optional 7z AES-256. For archives containing only empty files or folders, enable name encryption to protect the header. Content encryption alone requires at least one nonempty file. Use one password for all nonempty files. Each needs a CRC32. Opening checks the header and the first nonempty file. Creation checks all files before publishing. Extraction, previews and Finder exports check the selected data before delivery.

### Split 7z volumes

For 7z, **Split into volumes** accepts a preset or a whole number of KiB or MiB (1 KiB to 2 GiB). Choose a new folder name. For example, choosing Project saves `Project/Project.7z.001`, `Project/Project.7z.002` and so on. Creation needs temporary space for both the complete archive and the split copy. The entire folder appears in one step after validation. Existing targets are protected.

Keep the numbered files together and open or drop any volume. modaZip reads across the volumes directly and checks all files before listing the archive. Split sets support the same three encryption options as single-volume 7z, with a maximum of 4,096 volumes and 2 GiB combined. If the last available volume is short, check both that file and the next number.

## Build from source

Use an Apple silicon Mac with Xcode 27 selected. Swift Package Manager fetches the pinned dependencies, including Sparkle. Run the tests and compile both Release executables with Swift Package Manager.

```sh
git clone https://github.com/ModaInnovation/modazip.git
cd modazip
swift test
swift build -c release --arch arm64
```

To build the runnable app and a versioned DMG, use a dedicated local signing identity. Run `./setup-signing.sh` once and keep the same signing settings for later builds. The packaging scripts fetch the shared build tools and embed Sparkle and the 7z helper.

```sh
export MODA_OUTPUT_DIR="$PWD/.build/local"
export MODA_SIGNING_DIR="$HOME/agent-output/secrets/modaZip/local"
export MODA_SIGNING_CERT_NAME="modaZip Local Signing"
./setup-signing.sh
./build.sh
```

Open `.build/local/modaZip.app`. The DMG is in the same directory. If you omit `MODA_OUTPUT_DIR`, the default is `~/agent-output/apps/modaZip`. Run `swift Scripts/GenerateIcon.swift` to regenerate the 1024-pixel source used to build the app icon.

## Updates and feedback

Archive operations run locally. You can manage daily Sparkle update checks in **Settings → Updates**. Installation waits while an archive operation is running or a ZIP has unsaved changes.

To report a problem, open **Settings → Feedback** or [file an issue](https://github.com/ModaInnovation/modazip/issues/new). Include the macOS version, archive format and steps to reproduce. Use a small, synthetic archive if a sample is needed.

## License and dependencies

The modaZip source is licensed under the [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0). Dependencies retain their own terms.

- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) and [ZipArchive](https://github.com/ZipArchive/ZipArchive) use the MIT license. ZipArchive includes minizip-ng under the zlib license.
- The `modaZipSeven` helper uses [PLzmaSDK](https://github.com/OlehKulykov/PLzmaSDK) 1.6.2 (MIT) and the public-domain LZMA SDK. It writes 7z and reads encrypted or split 7z. It receives passwords and open file descriptors over a private socket and exits after each operation, releasing the SDK cache. The app also uses the system libarchive library. All archive tools needed at runtime are included in the app or macOS.
- [ModaKit](https://github.com/ModaInnovation/ModaKit) provides shared UI, diagnostics and update integration. [Moda Innovation](https://github.com/ModaInnovation/.github) maintains the shared build scripts. [Package.resolved](Package.resolved) pins the Swift packages and [Scripts/infra.sh](Scripts/infra.sh) pins the build scripts.

The build verifies the helper’s ad hoc signature before the outer app signature seals its code hash. The app includes the archive library licenses in `Contents/Resources/ThirdParty`, the [Sparkle](https://github.com/sparkle-project/Sparkle) notices in `Contents/Resources/Sparkle-LICENSE.txt` and the Outfit font license (SIL OFL 1.1) in the ModaDesign resource bundle.
