<div align="center">
  <img src="Resources/modaZip.png" width="84" alt="modaZip app icon" />
  <h1>modaZip</h1>
  <p>
    <strong>Free, open-source BetterZip alternative for Mac</strong><br />
    Preview files inside ZIP, 7z, RAR, TAR, and Gzip archives with Quick Look, extract only what you need, edit ZIPs in place, and pack clean developer archives.
  </p>
  <p>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-Apache_2.0-blue.svg" alt="License: Apache 2.0" /></a>
    <a href="#requirements--installation"><img src="https://img.shields.io/badge/macOS-15%2B_Apple_Silicon-black.svg" alt="macOS 15+ Apple Silicon" /></a>
    <a href="https://github.com/ModaInnovation/modazip/releases/latest"><img src="https://img.shields.io/github/v/release/ModaInnovation/modazip" alt="Latest Release" /></a>
    <a href="https://github.com/ModaInnovation/modazip/actions/workflows/macos.yml"><img src="https://github.com/ModaInnovation/modazip/actions/workflows/macos.yml/badge.svg" alt="macOS CI Status" /></a>
  </p>
  <p>
    <a href="https://modainnovation.com/downloads/modazip"><strong>Download for Mac</strong></a> ·
    <a href="https://modainnovation.com/modazip/download">Direct DMG</a> ·
    <a href="https://modainnovation.com/downloads">Moda Hub</a> ·
    <a href="https://modainnovation.com/modazip">Website</a> ·
    <a href="https://github.com/ModaInnovation/modazip/releases/latest">Releases</a> ·
    <a href="README.zh-CN.md" lang="zh-CN">简体中文</a>
  </p>
  <p>
    <a href="#why-modazip">Why modaZip</a> ·
    <a href="#key-features">Key Features</a> ·
    <a href="#supported-formats--limits">Formats &amp; Limits</a> ·
    <a href="#keyboard-shortcuts">Shortcuts</a> ·
    <a href="#comparison">Comparison</a> ·
    <a href="#requirements--installation">Installation</a> ·
    <a href="#build-from-source">Build from Source</a> ·
    <a href="#part-of-the-moda-innovation-suite">Moda Suite</a>
  </p>
</div>

---

**modaZip** is a native Swift, SwiftUI, and AppKit archive manager for Apple silicon Macs. Open a ZIP, 7z, RAR, TAR, `.tar.gz`, `.tgz`, or Gzip archive, search by path, press `Space` to inspect files with Quick Look, drag just the files you need to Finder, or edit ZIP archives in place with full verification before saving. Every operation runs locally on your Mac under the **Apache License 2.0**—no subscription, no account, and no telemetry.

## Why modaZip

macOS Archive Utility unpacks an entire archive before you can see what is inside, while full-featured commercial archivers lock everyday inspection and ZIP editing behind paid licenses. modaZip addresses the four daily archive friction points on macOS:

- **Inspect before extracting**: Browse the folder tree, filter by path, press `Space` for native macOS Quick Look, and drag individual files or folders straight to Finder without unpacking a gigabyte of unrelated files.
- **Verified in-place ZIP editing**: Add, rename, move, replace, or delete files inside plain or AES-256 ZIP archives, review a **Changes only** diff, and save atomically only after the rewritten archive passes full verification.
- **Clean developer & cross-platform packaging**: Review an exact manifest before creating a ZIP or 7z, with presets that exclude dependencies, build output, `.git`, `.gitignore` matches, sensitive filenames (`.env`, keys, certificates), and macOS metadata (`.DS_Store`, `__MACOSX`, AppleDouble sidecars) for Windows recipients.
- **Safety-first validation & honest boundaries**: Rejects symlinks, hard links, file redirections, path traversal, and name collisions up front, enforces strict item and size caps, and automatically decodes legacy Windows Chinese (`GBK`/`GB18030`) ZIP filenames.

## Key Features

### Browse, Quick Look & Selective Extract

- In **Settings → General → Default App for Archives**, check the extensions you want or choose **Select All**, then click **Use modaZip** once. Confirm each change if macOS asks. Any extensions that still need attention stay selected for retry.
- Open a ZIP, 7z, RAR, TAR, `.tar.gz`, `.tgz`, Gzip, or any numbered `.7z.001` volume with `⌘O` or by dropping it onto the window. Browse by folder in the sidebar, sort by **Relative path** or **Size**, and filter live with **Search paths**.
- **Native Quick Look (`Space`)**: Select any file in the list or search results and press `Space` to preview it. Use `↑` and `↓` to step through files while the Quick Look panel stays open, and press `Space` or `Esc` to close.
- **Finder Quick Look extension**: Press `Space` on any ZIP, 7z, RAR, TAR, `.tar.gz`, `.tgz`, or Gzip file in Finder to inspect archive metadata, file/folder counts, and a read-only entry list without extracting anything to disk. Encrypted archives show a locked summary card instead of attempting decryption.
- **Drag to Finder & full-path extraction**: Drag selected files or folders to Finder to export them with paths relative to their common parent, or press `⌘Return` to extract selected (or currently shown) items into a new folder with full archive paths. All selected data is verified before delivery.

### In-Place ZIP Editing

- **Stage and review edits (`⇧⌘E`)**: Add (`⇧⌘I`), rename or move between folders with `/` relative paths (`⇧⌘R`), replace (`⌘R`), or delete (`⌘⌫`) files inside an open plain or AES-256 ZIP. Toggle **Changes only** to inspect pending edits and use **Revert Selected** to undo individual entries.
- **Verified Save (`⌘S`) & Save As (`⇧⌘S`)**: **Save** stages the rewritten ZIP on the same volume, flushes to disk, verifies every member against the edit plan, and atomically swaps over the original only when the source archive and inputs remain unchanged. **Save As** requires a new filename, protects existing files, and opens the saved copy.
- **Consistent encoding & encryption**: Rewrites entry names in UTF-8 using the active decoding and rebuilds compression, timestamps, permissions, and extra fields. AES-256 ZIPs retain AES-256 and the current password (and require at least one file). Packing exclusion rules do not apply to edits.

### Developer-Aware Archive Creation & Windows Sharing

Press `⌘N` (or drop files and folders onto the window) to inspect the **All / Included / Excluded** manifest before creating a **ZIP**, **7z**, or **tar.gz** archive:

- **Three built-in presets**:
  - **Share source** (default): Excludes **Dependencies** (`node_modules`, `Pods`, `vendor`, `.venv`, `venv`, `.yarn`), **Build output** (`.build`, `build`, `dist`, `out`, `target`, `DerivedData`, `.next`), **Git history** (`.git`), **System files**, **`.gitignore`** rules (evaluated via `/usr/bin/git` in an isolated configuration), and **sensitive files**.
  - **Back up project**: Keeps Git history, `.gitignore` paths, and sensitive files while excluding dependencies, build output, and system files.
  - **Full archive**: Clears preset exclusions and keeps sensitive files.
- **Sensitive filename warnings & manual overrides**: Flags common secret filenames by name (such as `.env`, `.env.*`, `.envrc`, `.npmrc`, `.netrc`, `.ssh`, `.aws`, `.gnupg`, `credentials.json`, `secrets.json`, `id_rsa*`/`id_ed25519*`, and `.key`/`.pem`/`.p12`/`.pfx`/`.p8`/`.cer`/`.crt`/`.jks`/`.keystore`/`.mobileprovision`/`.ppk`) before you pack. Explicitly selected items and manual checkboxes override presets and Git rules; switching presets resets manual choices. Symlinks and special files are always excluded from packing.
- **Windows-ready ZIPs**: With **Exclude → System files** enabled, ZIP filenames are marked UTF-8 and `.DS_Store`, `__MACOSX`, verified AppleDouble sidecars (header-checked so ordinary user files starting with `._` follow your normal rules), `Thumbs.db`, and `desktop.ini` are skipped.

### Legacy Windows Chinese Filenames (`GBK` / `GB18030`)

- **Automatic decoding & manual override**: For plain ZIPs with unmarked non-ASCII filenames, a **Name encoding** selector appears for the open document (**Automatic**, **Chinese (GBK)**, **UTF-8**, or **CP437**). **Automatic** tries UTF-8 per path segment first, detects likely Chinese names with macOS **GB18030**, and falls back to **CP437**. Explicit UTF-8 flags and valid Unicode Path extra fields always take priority.
- **Collision-safe GBK fallback**: If automatic detection maps distinct raw names to the same file or folder, modaZip tests **GBK** across the full directory and offers to open with GBK when validation passes. Canceling keeps the previous document, changing encoding clears selection and preview, and unsafe decodings preserve the last valid listing.

### AES-256 Encryption & Split 7z Volumes

- **Session-scoped passwords**: Enable **Encrypt contents** independently of presets and sensitive-file choices. Passwords are `1–128` UTF-8 bytes without NUL characters, confirmed on creation, used only for the open archive, and wiped from memory on close or switch.
- **WinZip AES-256 ZIP**: Bundled `minizip-ng` writes AE-1 and macOS `libarchive` verifies every file before saving. Opening checks the password against the smallest file; extraction, Quick Look, and Finder drag verify all selected files before delivery.
- **7z AES-256 & header encryption**: Creates non-solid LZMA2 7z archives with optional AES-256 content encryption and optional **Encrypt file names** so file and folder names require the password to view.
- **Split 7z volumes**: Choose a preset size (`10`, `25`, `100`, `500`, `1024` MiB) or a custom integer from **1 KiB to 2 GiB**, up to **4,096 volumes** and **2 GiB combined**. Volumes save together inside a new folder (for example, `Archive/Archive.7z.001`, `Archive/Archive.7z.002`) after full validation. Open or drop any volume in the set to read across all parts directly, with the same three encryption options as single-volume 7z.

## Supported Formats & Limits

| Format | Capabilities | Honest Limits |
| :--- | :--- | :--- |
| **ZIP** | Browse, Quick Look preview, selective extract, drag to Finder, create, edit in place (**Save** / **Save As**), WinZip AES-256 content encryption, `Automatic` / `GBK` / `UTF-8` / `CP437` name decoding. | Single volume only; filenames remain visible when encrypted. Encrypted ZIP supports single-volume AE-1/AE-2 with one password, UTF-8 paths, Store/Deflate, and ordinary directories (no mixed plaintext/encrypted entries, ZipCrypto, or split ZIPs). Editing rejects ZIP comments, extra data between records, and unsupported layouts such as ZIP64. |
| **7z** | Browse, Quick Look preview, selective extract, drag to Finder, create (non-solid LZMA2), AES-256 content encryption, optional **Encrypt file names**, split numbered volumes (`.7z.001`, `.7z.002`, …; up to 4,096 parts). | Editing is available for ZIP only. Plain single-volume 7z uses macOS `libarchive` (supported codecs depend on macOS version); encrypted/split 7z reads and all 7z writes use the bundled `modaZipSeven` helper. Solid 7z may decode earlier entries when extracting one file. Content-only encryption requires at least one nonempty file (enable **Encrypt file names** for empty-only archives); every nonempty file requires the same password and a CRC32. Split creation needs temporary space for both the complete archive and split copy. |
| **RAR** (RAR4 & RAR5) | Browse, Quick Look preview, selective extract, drag to Finder via macOS `libarchive` with header and checksum validation. | Read-only. Encrypted RAR, split/multi-volume RAR, legacy solid RAR (RAR4), RAR archives with redirections/links, and archives missing the end header are unsupported. Solid RAR5 may decode earlier entries when extracting one file. Every **RAR5** file entry must include a **CRC32** field; a missing CRC32 blocks the archive, including files that carry only a **BLAKE2sp** hash (directories may omit CRC32). |
| **TAR / `.tar.gz` / `.tgz`** | Direct one-step browse, Quick Look preview, drag to Finder, selective extraction, and `.tar.gz` creation with POSIX ustar, PAX (`x`/`g`) UTF-8/CJK and long paths, and GNU long names (`L`). | Read-only browsing/extraction (`.tar.gz` creation is unencrypted and respects developer exclusions). Symlinks, hard links, device nodes, FIFOs, sparse files, link paths, and unsafe paths are rejected. |
| **Gzip** | Preview, drag out, and extract plain `.gz` and `.gzip` files such as `export.json.gz`. | Read-only. Concatenated streams produce one file. `.tar.gz` and `.tgz` open directly as TAR archives instead of extracting an intermediate `.tar`. |

**Global safety limits (all formats):**

- Archives containing **symlinks**, **hard links**, **file redirections**, **unsafe paths** (such as `..`, `.`, `\`, `:`, control characters, paths over 900 UTF-8 bytes, or depth over 48 components), or **name collisions** are rejected.
- Hard caps: **20,000 items**, **2 GiB** of uncompressed data, and **2 GiB** per archive (or combined split 7z set).

## Keyboard Shortcuts

| Action | Shortcut | Context |
| :--- | :--- | :--- |
| Open archive | `⌘O` | Anywhere |
| New archive (review files to pack) | `⌘N` | Anywhere |
| Toggle Quick Look preview | `Space` | Archive browser |
| Move to previous / next file (updates Quick Look) | `↑` / `↓` | Archive browser & Quick Look |
| Close Quick Look preview / cancel sheet | `Esc` | Quick Look & dialogs |
| Extract selection (or shown items) / Create archive | `⌘Return` | Archive browser / New archive |
| Edit ZIP | `⇧⌘E` | Archive browser (ZIP open) |
| Add file to ZIP | `⇧⌘I` | ZIP editor |
| Rename or move file in ZIP | `⇧⌘R` | ZIP editor |
| Replace selected file in ZIP | `⌘R` | ZIP editor |
| Delete selected file from ZIP | `⌘⌫` | ZIP editor |
| Save edited ZIP in place | `⌘S` | ZIP editor |
| Save edited ZIP as a new copy | `⇧⌘S` | ZIP editor |
| Open Settings | `⌘,` | Anywhere |

## Comparison

Objective comparison of **modaZip** alongside **BetterZip**, **Keka**, and **macOS Archive Utility**:

| Feature | modaZip | BetterZip | Keka | macOS Archive Utility |
| :--- | :--- | :--- | :--- | :--- |
| **Pricing & License** | Free, open source (**Apache 2.0**) | Paid commercial license (also on Setapp); closed source | Free direct download / paid Mac App Store to support development; closed source | Built into macOS; proprietary |
| **Archive Browser & Quick Look** | Built-in folder tree, path search, and `Space` Quick Look preview | Built-in browser, preview sidebar, and Finder Quick Look extension | Focused on Dock/window compress & extract; no full macOS archive browser | None (extracts entire archive first) |
| **Selective Extract & Drag to Finder** | Yes (drag files/folders to Finder or `⌘Return` selective extract) | Yes (selective extract and drag-and-drop) | Extracts whole archives on macOS | No (full extraction only) |
| **In-Place Archive Editing** | Yes for ZIP (plain & AES-256) with **Changes only** review and verified atomic **Save** / **Save As** | Yes across multiple archive formats | No (extract and re-compress workflow) | No |
| **Format Coverage & Encryption** | ZIP, 7z (read/write, AES-256, optional filename encryption, split volumes), RAR and Gzip (read-only); strict 20,000-item / 2 GiB safety limits | 30+ formats (ZIP, 7z, RAR, TAR, DMG, ISO, etc.), AES-256, password manager, presets | Broad creation & extraction (7z, ZIP, TAR, GZIP, ZSTD, DMG, ISO, RAR extract, etc.), AES-256, volume splitting | ZIP, TAR, GZIP, CPIO, Apple Archive basics; no native 7z/RAR |
| **Developer & Windows Workflows** | Built-in `Share source` / `Back up project` presets, `.gitignore` & sensitive-name checks, Windows-clean ZIPs, automatic `GBK`/`GB18030` decoding | Custom presets, filter patterns, macOS Shortcuts & Automator actions | Exclude macOS resource forks (`.DS_Store` / `._*`) option | Standard Finder Compress only |
| **Platform** | macOS 15 (Sequoia)+, Apple Silicon (native Swift/SwiftUI/AppKit) | macOS (Apple Silicon & Intel; version depends on release) | macOS (Apple Silicon & Intel) + iOS | Built into macOS |

Need 30+ archive formats, editing for non-ZIP archives, a password manager, or Intel/older macOS support? **BetterZip** is built for that breadth. Want a fast drag-and-drop compressor/extractor supporting TAR, ZSTD, ISO, and older Macs? **Keka** covers that workflow well. Just need zero-install double-click unzipping for standard ZIPs? **macOS Archive Utility** is already built in. Want a free, Apache 2.0 native macOS app for inspecting ZIP/7z/RAR/Gzip archives with Quick Look, editing ZIPs safely in place, handling legacy Windows Chinese ZIP names, and packing clean developer archives on Apple silicon Macs? **modaZip** is built for that workflow.

## Requirements & Installation

### System Requirements

- **Apple Silicon Mac** (M1 or newer)
- **macOS 15 (Sequoia) or later**
- UI available in **English** and **简体中文** (Follow System or switch in **Settings → General**)

### Direct Download

1. Download the latest release from the [modaZip Download Page](https://modainnovation.com/downloads/modazip), [direct DMG](https://modainnovation.com/modazip/download), or [GitHub Releases](https://github.com/ModaInnovation/modazip/releases/latest).
2. Open the `.dmg` and drag **modaZip** into **Applications**.
3. Launch **modaZip** from **Applications**.

### Install via Moda Hub

Prefer one place to install and update all Moda apps? Download **Moda Hub** and browse all releases at [modainnovation.com/downloads](https://modainnovation.com/downloads).

## Privacy, Updates & Feedback

- **100% local archive processing**: All browsing, previewing, extraction, editing, encryption, and `.gitignore` checks run locally on your Mac. No accounts, no cloud uploads, and no analytics.
- **Optional Sparkle updates**: The only network activity is daily **Sparkle** update checking (`SUEnableSystemProfiling` disabled), which you can manage in **Settings → Updates**. Update installation waits automatically while an archive task is running or a ZIP has unsaved changes.
- **Feedback & bug reports**: Open **Settings → Feedback** in the app or [file a GitHub issue](https://github.com/ModaInnovation/modazip/issues/new) with your macOS version, archive format, and steps to reproduce (use a small synthetic sample archive if needed).

## Build from Source

Requires an **Apple Silicon Mac** running **macOS 15 or later** with **Xcode / Swift 6.0+** developer tools installed. Swift Package Manager fetches the pinned dependencies declared in [`Package.swift`](Package.swift) and [`Package.resolved`](Package.resolved).

```sh
git clone https://github.com/ModaInnovation/modazip.git
cd modazip
swift test
swift build -c release
```

## License & Dependencies

The modaZip source code is licensed under the [Apache License 2.0](LICENSE). Third-party dependencies retain their own licenses:

- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) (MIT) and [ZipArchive](https://github.com/ZipArchive/ZipArchive) (MIT; includes `minizip-ng` under the zlib license).
- The `modaZipSeven` helper uses [PLzmaSDK](https://github.com/OlehKulykov/PLzmaSDK) 1.6.2 (MIT) and the public-domain LZMA SDK to write 7z archives and read encrypted or split 7z sets. It communicates with the app over a private socket using app-owned file descriptors and exits after each operation.
- System `libarchive` handles plain single-volume 7z, read-only RAR, and AES-256 ZIP verification/extraction.
- [ModaKit](https://github.com/ModaInnovation/ModaKit) provides shared UI, diagnostics, and [Sparkle](https://github.com/sparkle-project/Sparkle) update integration.

## Part of the Moda Innovation Suite

**modaZip** is part of [Moda Innovation](https://modainnovation.com) — a free, open-source suite of seven native Apple Silicon macOS utilities, installable individually or together via **Moda Hub** at [modainnovation.com/downloads](https://modainnovation.com/downloads).

| App | What it does | Links |
| :--- | :--- | :--- |
| **modaZip** | Native archive manager for ZIP, 7z, and RAR with Quick Look preview, in-place ZIP editing, and developer packing | [Website](https://modainnovation.com/modazip) · [GitHub](https://github.com/ModaInnovation/modazip) |
| **modaBar** | Menu bar icon manager with search, notch support, and multi-display handling | [Website](https://modainnovation.com/modabar) · [GitHub](https://github.com/ModaInnovation/modabar) |
| **modaShot** | Native screenshot, scrolling capture, annotation, OCR, GIF, and screen recording tool | [Website](https://modainnovation.com/modashot) · [GitHub](https://github.com/ModaInnovation/modashot) |
| **modaTile** | Window manager with drag snapping, keyboard shortcuts, custom layouts, and window groups | [Website](https://modainnovation.com/modatile) · [GitHub](https://github.com/ModaInnovation/modatile) |
| **modaPaste** | Local-first clipboard manager with fuzzy search, pinned items, Paste Stack, and quick paste | [Website](https://modainnovation.com/modapaste) · [GitHub](https://github.com/ModaInnovation/modapaste) |
| **modaNitor** | Mac system monitor that explains why your Mac is slow, won't sleep, or lacks power | [Website](https://modainnovation.com/modanitor) · [GitHub](https://github.com/ModaInnovation/modanitor) |
| **modaClean** | Developer & AI coding disk cleaner, folder size map, and related-file app uninstaller | [Website](https://modainnovation.com/modaclean) · [GitHub](https://github.com/ModaInnovation/modaclean) |
| **Moda Hub** | Unified installer and updater for the Moda suite | [Downloads](https://modainnovation.com/downloads) |

---

<sub>Other product names are trademarks of their respective owners. Moda Innovation is not affiliated with them.</sub>
