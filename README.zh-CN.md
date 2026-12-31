<div align="center">
  <img src="Resources/modaZip.png" width="84" alt="modaZip 应用图标" />
  <h1>modaZip</h1>
  <p>
    <strong>Mac 上免费开源的 BetterZip 替代工具</strong><br />
    在压缩包里预览文件，只解压需要的内容，直接编辑 ZIP。
  </p>
  <p>Apple 芯片 · macOS 15 或更高版本 · 支持简体中文和英文</p>
  <p>
    <a href="#从源码构建"><strong>从源码构建</strong></a> ·
    <a href="#支持的格式">支持的格式</a> ·
    <a href="https://github.com/ModaInnovation/modazip/issues">问题反馈</a> ·
    <a href="README.md" lang="en">English</a>
  </p>
</div>

**modaZip** 是用 SwiftUI 和 AppKit 开发的原生 macOS 压缩工具。收到项目压缩包后，搜索文件名，按空格键预览，再把需要的文件拖到访达。分享项目时，可以先核对哪些文件会打进压缩包。

## 支持的格式

| 格式 | 可以做什么 | 限制 |
| --- | --- | --- |
| ZIP | 浏览、预览、解压、创建和编辑。可用 AES-256 加密内容。 | 仅支持单卷，文件名始终可见。 |
| 7z | 浏览、预览、解压和创建。可加密内容和文件名，也可分卷。 | 仅 ZIP 支持编辑。 |
| RAR | 浏览、预览和解压支持的压缩包。 | 只读，不支持加密或分卷 RAR。 |
| TAR / `.tar.gz` / `.tgz` | 一步直接浏览、预览、拖出与按需解压，并支持创建 `.tar.gz`；支持 ustar、PAX（`x`/`g`）UTF-8/中文及长路径和 GNU `L` 长文件名。 | 仅支持只读浏览/解压（创建 `.tar.gz` 为明文压缩，沿用开发者排除规则）。拒绝符号链接、硬链接、设备节点、FIFO、稀疏文件及不安全路径。 |
| Gzip | 预览、拖出和解压普通 `.gz`、`.gzip` 文件，例如将 `export.json.gz` 解为 `export.json`。 | 只读。连续的 Gzip 数据流合并为一个文件。`.tar.gz` 和 `.tgz` 直接作为 TAR 归档打开，无需先解出中间 `.tar`。 |

压缩包内有符号链接、不安全路径或名称冲突时，modaZip 会拒绝打开。每个压缩包最多包含 20,000 项，压缩包大小和解压后的数据总量各限 2 GiB。

## 浏览与解压

在「设置 → 通用 → 默认打开方式」中，勾选需要的后缀或点「全选」，再点一次「使用 modaZip」。按 macOS 提示逐项确认，未生效的选项会保留勾选，方便重试。

按 ⌘O 打开 ZIP、7z、RAR、TAR、`.tar.gz`、`.tgz` 或 Gzip，也可以把压缩包拖到窗口。选中列表或搜索结果中的文件，按空格键快速查看。用 ↑ 和 ↓ 切换文件，按空格键或 Esc 关闭预览。

在访达中选中 ZIP、7z、RAR、TAR、`.tar.gz`、`.tgz` 或 Gzip 文件后按空格键，即可通过随附的快速查看扩展只读预览压缩包信息与条目列表，不会向磁盘解压任何文件。加密压缩包会显示受保护摘要卡片。

把文件或文件夹拖到访达，会保留相对于共同父目录的路径。按 ⌘Return 会在新文件夹中按压缩包内的完整路径解压。

普通单卷 7z 和只读 RAR 使用 macOS 自带的 libarchive，支持的压缩算法随系统版本而异。对于固实压缩的 7z 和 RAR5，即便只解压一个文件，也可能需要先解码其他文件。旧版固实压缩 RAR 和缺少结束头的 RAR 也无法打开。

打开 RAR5 时，modaZip 会检查每个文件的 CRC32 字段。即便有 BLAKE2sp 哈希，只要一个文件缺少 CRC32，整个压缩包都会被拒绝。目录项可以省略 CRC32。

## 编辑 ZIP

选择「编辑 ZIP」（⇧⌘E），即可添加、重命名、替换或删除文件。输入相对路径可以在目录间移动文件。勾选「仅看更改」可复核修改，用「还原所选」撤销单项操作。

「保存」（⌘S）在校验通过后替换原件。「另存为」（⇧⌘S）需要指定新名称，保存后会打开副本。打包时的排除规则不适用于编辑。

保存会按当前解码结果将文件名写成 UTF-8，重新压缩并重建时间戳、权限和扩展字段。加密 ZIP 沿用 AES-256 和当前密码，至少要保留一个文件。含 ZIP 注释、记录间额外数据或 ZIP64 等不支持的结构时，无法保存。

### 来自 Windows 的文件名

普通 ZIP 中的非 ASCII 文件名如果没有编码标记，可以在「文件名编码」里为当前压缩包选择编码。「自动」优先尝试 UTF-8，借助 macOS 的 GB18030 识别可能的中文名称，最后回退到 CP437。旧版简体中文 Windows 创建的 ZIP 出现乱码时，可尝试「简体中文（GBK）」。也可手选 UTF-8 或 CP437。明确的 UTF-8 标志和有效的 Unicode 路径字段始终优先。

如果自动识别将不同名称映射到了同一文件或目录，且按 GBK 解码后整个目录通过校验，modaZip 会询问是否改用 GBK。取消后保留当前文档。切换编码会清空选择和预览，无法安全解码时会保留原来的列表。

## 创建与分享压缩包

按 ⌘N，先核对文件和文件夹，再创建 ZIP、7z 或 tar.gz。直接选中的文件和手动勾选的路径优先于预设和 Git 规则。切换预设会清空手动选择。

- **源码分享** 默认排除依赖、构建产物、Git 历史、系统文件、Git 忽略的路径和名称敏感的文件。
- **项目备份** 保留 Git 历史、Git 忽略的路径和敏感文件，仍会过滤依赖、构建产物和系统文件。
- **完整归档** 清除预设的排除规则。

敏感文件仅按名称识别，分享前请检查包含清单。项目忽略规则通过配置隔离的 `/usr/bin/git` 读取。链接和特殊文件会被排除。

发给 Windows 用户时，选择 ZIP 并勾选「排除 → 系统文件」。文件名会标记为 UTF-8。此选项会过滤 `.DS_Store`、`__MACOSX` 目录、识别出的 AppleDouble 附属文件、`Thumbs.db` 和 `desktop.ini`。其他点文件，包括以 `._` 开头的普通文件，遵循其余规则。可在「排除」清单中勾回需要的路径。

### 密码与加密

默认创建未加密的 ZIP。「加密内容」独立于开发者预设和敏感文件选项。输入并确认密码，长度为 1 至 128 个 UTF-8 字节，不能含 NUL。文件名和目录名默认可见，选择 7z 后可额外开启「加密文件名」。密码仅用于当前压缩包，关闭或切换时即丢弃。

加密 ZIP 使用 WinZip AES-256。随附的 minizip-ng 写入 AE-1，保存前由 macOS 的 libarchive 校验所有文件。打开时用最小文件检查密码。解压、快速查看和拖到访达前，会校验所有选中数据。支持单卷 AE-1 或 AE-2、统一密码、UTF-8 路径、存储或 Deflate 压缩和普通目录项。不支持明文与加密文件混用、ZipCrypto 或分卷 ZIP。

7z 使用非固实 LZMA2 压缩，可选 7z AES-256。压缩包中只有空文件或空文件夹时，请开启文件名加密来保护文件头。仅加密内容时至少需要一个非空文件。所有非空文件需使用同一密码，且各自带有 CRC32。打开时会检查文件头和首个非空文件，创建时会校验全部文件。解压、预览和拖到访达前，会校验选中数据。

### 7z 分卷

勾选「分卷」，可选择预设容量或输入整数 KiB、MiB，范围为 1 KiB 至 2 GiB。指定新的文件夹名称，例如选择 Project 后会生成 `Project/Project.7z.001`、`Project/Project.7z.002` 等。创建时需要临时空间来同时存放完整压缩包和分卷副本。校验通过后会一次性生成整个文件夹，并保护已有目标。

所有分卷应放在一起，打开或拖入任一分卷即可。modaZip 会直接跨卷读取，并在显示清单前校验所有文件。分卷与单卷 7z 支持相同的三种加密选项，最多 4,096 卷，合计不超过 2 GiB。如果最后一个可用分卷偏短，请同时检查该卷和下一编号的分卷。

## 从源码构建

使用 Apple 芯片 Mac，选择 Xcode 27 作为开发工具。以下命令会通过 Swift Package Manager 下载包括 Sparkle 在内的依赖，运行测试并编译主程序和辅助程序的 Release 版本。

```sh
git clone https://github.com/ModaInnovation/modazip.git
cd modazip
swift test
swift build -c release --arch arm64
```

要生成可运行的应用和带版本号的 DMG，请使用专用的本地签名身份。打包时会下载共享构建脚本，并嵌入 Sparkle 和 7z 辅助程序。`./setup-signing.sh` 只需运行一次，后续构建沿用相同的签名设置。

```sh
export MODA_OUTPUT_DIR="$PWD/.build/local"
export MODA_SIGNING_DIR="$HOME/agent-output/secrets/modaZip/local"
export MODA_SIGNING_CERT_NAME="modaZip Local Signing"
./setup-signing.sh
./build.sh
```

打开 `.build/local/modaZip.app`，DMG 也在同一目录。未设置 `MODA_OUTPUT_DIR` 时，默认输出目录为 `~/agent-output/apps/modaZip`。运行 `swift Scripts/GenerateIcon.swift` 可重新生成用于打包的 1024 像素图标源文件。

## 更新与反馈

压缩包操作在本机完成。可在「设置 → 更新」中管理 Sparkle 每日自动检查。读写压缩包或 ZIP 有未保存的修改时，会暂缓安装更新。

遇到问题，请打开「设置 → 反馈」或[提交 Issue](https://github.com/ModaInnovation/modazip/issues/new)，说明 macOS 版本、压缩包格式和复现步骤。如需提供样本，请使用小型虚构压缩包。

## 许可证与依赖

modaZip 源码采用 [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)。各项依赖沿用自己的许可条款。

- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) 和 [ZipArchive](https://github.com/ZipArchive/ZipArchive) 采用 MIT 许可证。ZipArchive 包含采用 zlib 许可证的 minizip-ng。
- 辅助程序 `modaZipSeven` 使用 [PLzmaSDK](https://github.com/OlehKulykov/PLzmaSDK) 1.6.2（MIT）和公有领域的 LZMA SDK，负责写入 7z 和读取加密或分卷 7z。它通过私有套接字接收密码和已打开的文件描述符，每次操作后退出并释放 SDK 缓存。应用也使用系统 libarchive。运行所需的压缩工具由应用和 macOS 提供。
- [ModaKit](https://github.com/ModaInnovation/ModaKit) 提供共享界面、诊断和更新集成。[Moda Innovation](https://github.com/ModaInnovation/.github) 维护共享构建脚本。Swift 依赖和构建脚本的版本分别固定在 [Package.resolved](Package.resolved) 和 [Scripts/infra.sh](Scripts/infra.sh) 中。

构建时先校验辅助程序的 ad hoc 签名，再由外层应用签名封存其代码哈希。压缩库许可证位于 `Contents/Resources/ThirdParty`，[Sparkle](https://github.com/sparkle-project/Sparkle) 许可声明位于 `Contents/Resources/Sparkle-LICENSE.txt`，Outfit 字体许可证（SIL OFL 1.1）位于 ModaDesign 资源包中。
