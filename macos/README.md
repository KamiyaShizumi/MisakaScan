# MISAKA Scan for macOS (Apple Silicon)

面向 **Epson Perfection V550 Photo**（USB `04B8:013B`）的 macOS 14+ Apple Silicon (`arm64`) 原生隔离适配目录。

本目录仅包含原创自研代码与跨平台构建脚本，**不包含**任何 Windows DLL、原厂安装包、专有固件 `esfweb.bin` 或 Epson 原始背景位图。

## 目录结构

| 路径 | 用途 |
| --- | --- |
| `core/` | 零外部依赖纯 Rust 核心库 (`misaka-scan-core` `0.9.0`)：CRC-32 / Adler-32 / SHA-256、单趟复用 LUT DEFLATE/zlib、TIFF 6.0 LZW、流式 PNG、Classic TIFF / BigTIFF、BMP、11 套花卉轮换、反射专用预设清洗、边框检测（含轴对齐兜底）/留边/纠偏、Extra-Exposure 预计算亮度 NCC 与 MST `register_grid()`、`installer_plan` 单入口安装与安全卸载规划、V550 静态已验证线缆协议与 Virtual V550 模拟器、C99 FFI 与 CLI (`misaka-core-cli`，含 `bench`)。 |
| `app/` | macOS 14+ SwiftPM 工程：`CIOKitUSB`、`MisakaScannerKit`（含 `InstallerEngine`、`ICASessionCoordinator` 跨会话隔离与可关闭 `ImageCaptureBackend`）、`MisakaScanApp`（交互拖拽选框、连续编号、Tile 规划预览）、`MisakaScanInstaller`（单入口 `Install MISAKA Scan.app`）、`misaka-v550-probe`、`misaka-mac-selftest`（含 7 项安装器 mock 与跨会话测试）。 |
| `scripts/` | `stage-assets.py`、`fallback_source_icon.py`、`build-macos.sh`、`build-macos-installer.sh`（`public` / `private-local` 单入口安装 ZIP）、`verify-macos-on-mac.sh`、`package-source.py`。 |

## 快速验证

### Windows (ARRAY-V-ALPINE) 离线交叉验证

```powershell
cd macos/core
cargo test --offline
cd ../..
python -B -m unittest discover -s tests -p "test_*.py" -v
```

### macOS Apple Silicon 离线构建与验证

```bash
(cd macos/core && cargo test --offline --locked)
bash macos/scripts/build-macos.sh
.agent-work/macos-build/misaka-mac-selftest
bash macos/scripts/build-macos-installer.sh --mode public
```

详细设计与实机流程见：
- [Mac 构建与测试手册](../docs/macos/build-and-test-runbook.md)
- [0.9.0 版本说明](../docs/release-0.9.0.md)
