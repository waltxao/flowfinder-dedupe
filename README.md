# FlowFinder Dedupe

> 在 macOS 上使用的 **SMB 文件查重工具**，Swift 编写，基于 **BLAKE3** 哈希做内容级精确去重。
> （SwiftPM 包内部名为 `smb-dedup`，图形界面 App 名为 **FlowFinder Dedupe**。）

- 🔍 可直接连接 SMB 共享（`mount_smbfs`），也可扫描已挂载的本地路径。
- ⚡ **两阶段去重**：先按文件大小分组，再对大小冲突的文件做 BLAKE3 哈希，只有哈希相同才判定为重复。
- 📄 输出 `text` / `json` / `csv` 报告；支持仅报告、删除重复、硬链接去重三种动作。
- 🖥️ 附带可**双击运行**的 SwiftUI 图形界面（见下方「图形界面」章节）。
- 📦 **零远程依赖**：BLAKE3 的官方 C 实现被 vendored 进项目（`Sources/cblake3`），`swift build` 可完全离线编译。

源码仓库：<https://github.com/waltxao/flowfinder-dedupe>

## 系统要求

- **macOS 13 (Ventura)** 或更高版本（图形界面部署目标）。
- **Xcode 命令行工具**：`xcode-select --install`（至少需 CLT；`swift test` 完整用例需要完整 Xcode）。
- **Apple Silicon (arm64) 推荐**：vendored 的 BLAKE3 在 arm64 上自动启用 NEON 实现，性能最佳。Intel Mac 也能编译运行，但需额外启用 SSE/AVX 源文件（见「已知限制」）。

## 构建

```bash
cd smb-dedup
swift build -c release
# 产物: .build/release/smbdedup
```

## 运行（命令行）

```bash
# 扫描一个已挂载的 SMB 路径（目录），输出可读报告
.build/release/smbdedup scan --path /Volumes/MyShare

# 直接连接 SMB 并扫描（密码从环境变量读取，更安全）
SMB_PASS=xxxx .build/release/smbdedup scan \
  --smb-host 192.168.1.10 --smb-share docs \
  --smb-user alice --smb-pass-env SMB_PASS \
  --format json --out report.json

# 仅打印会删除什么（不真正删除）
.build/release/smbdedup scan --path /Volumes/MyShare --action delete --dry-run

# 真正删除重复（每组保留第一个）
.build/release/smbdedup scan --path /Volumes/MyShare --action delete

# 用硬链接替换重复（节省空间，保留路径）
.build/release/smbdedup scan --path /Volumes/MyShare --keep shortest --action link

# 手动挂载 / 卸载
.build/release/smbdedup mount  --smb-host 192.168.1.10 --smb-share docs --smb-user alice --smb-pass-env SMB_PASS
.build/release/smbdedup unmount --mount-point /tmp/smbdedup-xxxx
```

## 参数

| 参数 | 说明 |
| --- | --- |
| `--path <dir>` | 要扫描的本地目录或已挂载 SMB 路径 |
| `--min-size <bytes>` | 跳过小于该字节数的文件（默认 0） |
| `--format text\|json\|csv` | 报告格式（默认 text） |
| `--out <file>` | 把报告写入文件而非 stdout |
| `--keep first\|shortest\|newest` | 重复组中保留哪一份（默认 first） |
| `--action report\|delete\|link` | 对重复项的处理（默认 report） |
| `--dry-run` | 配合 delete/link，只打印将要执行的操作 |
| `--include-hidden` | 同时扫描隐藏文件（默认跳过，避免 .DS_Store 噪声） |
| `--verbose`, `-v` | 显示进度 |

SMB 直连：`--smb-host` `--smb-share` `--smb-user` `--smb-pass`（不安全）/ `--smb-pass-env <NAME>` / `--smb-pass-stdin` / `--mount-point` / `--keep-mount`。

## 测试

```bash
# 零依赖的自检（无需 Xcode 测试框架，CI / 无 GUI 环境也能跑）：
swift run -c release smoketest

# 完整 XCTest 用例（需要本机装有完整 Xcode）：
swift test
```

## 图形界面（.app）

除了命令行，本项目还附带一个可**双击运行**的 SwiftUI 图形界面：`FlowFinder Dedupe.app`。

### 构建 .app

```bash
cd smb-dedup
./build-app.sh
# 产物: dist/FlowFinder Dedupe.app
```

脚本会 `swift build -c release --product SMBDedup`，把可执行文件与 `Info.plist` 组装成标准 `.app` bundle，并做 **ad-hoc 代码签名**（`codesign --force --deep --sign -`）。

### 使用

在 Finder 中双击 `FlowFinder Dedupe.app`：

1. 顶部切换「本地路径」或「SMB 连接」。
2. 本地路径：点「选择…」挑目录；SMB：填主机 / 共享名 / 用户名 / 密码。
3. 设置「保留策略」（首份 / 路径最短 / 最新修改）、最小大小（MB）、是否含隐藏文件。
4. 点「开始扫描」，进度与重复组实时显示，支持流式结果。
5. 结果页支持「智能选择 / 路径最长 / 路径最短 / 时间最旧 / 时间最新」一键策略，以及全局反向、清除、删除。
6. 删除 / 硬链接前建议先预览 dry-run 结果，确认后再执行。

GUI 与 CLI 共用同一套 `SMBDedupCore` 去重引擎，结果一致。

### 关于签名

ad-hoc 签名仅供**本机自用**。若双击时 macOS 提示「无法验证开发者」：

- 右键（或 Control+点）app →「打开」；或
- 系统设置 → 隐私与安全性 → 允许该 app。

若要分发给他人的 Mac，请用 **Developer ID** 重新签名：

```bash
codesign --force --deep --sign "Developer ID Application: <你的身份>" "FlowFinder Dedupe.app"
```

> 💡 提示：从网络卷（如 `/Volumes/...`）直接双击 ad-hoc 签名的 app 常被 Gatekeeper 拦截。建议先复制到本机 `/Applications` 再打开；仍被拦时对 app 执行 `xattr -dr com.apple.quarantine "/Applications/FlowFinder Dedupe.app"`。

## 已知限制

- **主要面向 Apple Silicon（arm64）**：vendored 的 BLAKE3 在 arm64 上自动启用 NEON 实现。Intel Mac 上需要额外编译 `blake3_sse2.c`/`blake3_sse41.c`/`blake3_avx2.c`/`blake3_avx512.c` 并相应设置编译宏（见 `Sources/cblake3`）。
- **SMB 硬链接**：部分 SMB 服务器不支持硬链接，`--action link` 会捕获失败并跳过该文件。此时可用 `--action delete` 或先 `mount` 到本地再用本地文件系统去重。
- **凭据安全**：`--smb-pass` 会出现在进程列表中，建议优先使用 `--smb-pass-env` 或 `--smb-pass-stdin`。
- 当前为单线程扫描；超大文件集合的哈希阶段是 CPU 瓶颈，后续可并行化。

## 许可

本项目代码采用 **MIT 许可**，详见 [LICENSE](./LICENSE)。

被 vendored 的 `Sources/cblake3` 来自 [BLAKE3-team/BLAKE3](https://github.com/BLAKE3-team/BLAKE3) 官方 C 实现，遵循 **CC0 1.0 / Apache-2.0**（双许可）。
