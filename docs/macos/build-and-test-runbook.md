# MISAKA Scan macOS (Apple Silicon) 构建与测试手册（0.9.0）

适用于 macOS 14 或更新版本的 Apple Silicon Mac。使用现有 Xcode 或 Command Line Tools、Rust 和 Python 3，构建无需 Pillow。

> **重要合规与安全约束**：
> - 不要重新安装完整 Xcode、iOS 模拟器或任何未经批准的新工具，不要降低 SIP。
> - **使用 Epson 官方签名的 ICA 5.8.23 驱动**；严禁反编译、反汇编、提取或修改任何 Epson 专有二进制或驱动。
> - 源码包构建过程**不依赖 Pillow**：缺失原素材且无 Pillow 时，`stage-assets.py` 会自动调用纯标准库 `fallback_source_icon.py` 生成钴蓝扫描仪 `AppIcon.icns`。
> - CLT 27.x 缺少 `SwiftUIMacros`，工程中所有视图状态（含 `MisakaScanApp` 与 `MisakaScanInstaller`）均须使用 `@MisakaViewState`（定义于 `LegacyViewState.swift`），不得使用裸 `@State`。
> - `0.9.0` 默认后端为 **ImageCaptureCore（系统 ICA / 默认真机）**，离线虚拟模拟须显式选择；扫描忙时禁用后端与传输模式切换；离线自测必须使用 `ScannerManager(automaticallyDiscoverDevices: false)`，避免启动真实 `ICDeviceBrowser`。

## 1. 校验并解压最小纯源码包

从仓库根目录开始，或将独立源码包与校验清单放在同一目录下：

```bash
shasum -a 256 -c SHA256SUMS.txt
tar -xzf misaka-scan-macos-source-0.9.0.tar.gz
cd misaka-scan-macos-source-0.9.0
```

## 2. 前置工具检查（不自动安装）

```bash
uname -m          # 预期: arm64
sw_vers           # 预期: macOS 14.0+
xcode-select -p   # 检查当前 Xcode 或 Command Line Tools 路径
swift --version
python3 --version # 无需 Pillow
cargo --version
rustc --version
```

## 3. 离线构建与自测

```bash
(cd macos/core && cargo test --offline --locked)
bash macos/scripts/build-macos.sh
.agent-work/macos-build/misaka-mac-selftest
```

如需额外检查 USB 设备描述符，可单独运行以下验证脚本。

```bash
chmod +x macos/scripts/build-macos.sh macos/scripts/verify-macos-on-mac.sh
./macos/scripts/verify-macos-on-mac.sh
```

脚本执行内容：
1. 记录系统、架构、`developer_dir` 与工具版本。
2. `cargo test --offline`（Rust 核心 **42 项**单测，含 `installer_plan`、`mosaic::register_grid`、混排多块 `deflate` 边界、`1275×1755` 虚拟边框检测与 `band_layout` 生命周期回放）。
3. `macos/scripts/build-macos.sh`（使用 `cargo build --lib --release --locked --offline` 与 `swift build -j 2` 限流编译，生成 `MISAKA Scan.app`、`MisakaScanInstaller`、`misaka-v550-probe` 和零 XCTest 依赖的 `misaka-mac-selftest`）。
4. 运行离线 `misaka-mac-selftest`（含离线禁用 `ICDeviceBrowser` 回归、确定性 `onScanDispatched` 取消/重试、2 项跨会话 `cancel→close→retry` 隔离及 7 项安装器 mock，零固定 timer 竞态）。
5. 运行只读 `misaka-v550-probe`（拒绝 `--firmware`/`--probe-after-boot` 参数，配置 0 时仅读取描述符）。

## 3.1 构建单入口安装器（`Install MISAKA Scan.app`）

```bash
# 公开安全模式（默认，不含任何 Epson 二进制）
chmod +x macos/scripts/build-macos-installer.sh
./macos/scripts/build-macos-installer.sh --mode public

# 仅私人本地验收模式（嵌入未修改、未重签名的官方 ESICA_5.8.23.dmg，严禁公开分发）
./macos/scripts/build-macos-installer.sh --mode private-local --vendor-ica-dmg /path/to/ESICA_5.8.23.dmg
```

脚本会校验生成的发布 ZIP 顶层仅含单一入口 `Install MISAKA Scan.app/`，并生成 `manifest.json` 与 `SHA256SUMS.txt`。详见 [单入口安装器与许可/再分发审计](installer-and-redistribution-audit.md)。

## 4. 真机官方 ICA 5.8.23 小范围自检（可复用入口）

**前提**：V550 (`04B8:013B`) 已连接，且用户本人已安装官方签名 ICA 5.8.23 驱动。该自检**不保留、不回传任何扫描图像内容**，校验完成后立即删除临时文件并显式关闭 ICA 会话。

### 4.1 推荐基线（`fileBased + ImageIO`，预览 → 正式扫描连续两次）

```bash
./.agent-work/macos-build/misaka-mac-selftest \
  --ica-live \
  --crop 0,0,0.75,0.75 \
  --preview-dpi 75 \
  --scan-dpi 75 \
  --mode file \
  --pixel-format rgb8 \
  --timeout-sec 45 \
  --json-out .agent-work/ica-live-file.json
```

### 4.2 双模式回归（依次测试 `fileBased` 与 `memoryBased`）

```bash
./.agent-work/macos-build/misaka-mac-selftest \
  --ica-live \
  --crop 0,0,0.75,0.75 \
  --preview-dpi 75 \
  --scan-dpi 75 \
  --mode both \
  --pixel-format rgb8 \
  --timeout-sec 60 \
  --json-out .agent-work/ica-live-both.json
```

JSON 报告仅包含时间戳、实际解码宽高/DPI/行步长/UTI/文件字节数、会话关闭与临时文件删除确认，不含像素数据。若任一步失败（含超时、空文件、`IC -9922` 或会话未关闭），进程返回非零退出码。

## 5. 回传记录要求

由于 **Laura 的 Dots / Sol 子代理不保留对话记录**，请务必保存并回传 `.agent-work/macos-verify-*/` 与 `ica-live-*.json`。

## 6. 清理

删除解压目录即可零残留清理；不要删除用户已安装的官方 ICA 基线驱动或无关设备 receipt。
