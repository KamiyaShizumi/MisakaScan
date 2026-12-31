<p align="center">
  <img src="assets/misaka-scan-setup-icon.png" width="96" height="96" alt="MISAKA Scan 图标">
</p>

<h1 align="center">MISAKA Scan</h1>

<p align="center">
  <strong>简体中文</strong> / <a href="README.en.md" lang="en">English</a>
</p>

<p align="center">
  <strong>面向 Epson Perfection V550 Photo 的 Windows 与 macOS 平板扫描工具</strong><br>
  macOS 原生应用通过 ImageCaptureCore 和官方 Epson ICA 驱动连接扫描仪。Windows 版基于 Epson Scan 3.9.2.4，提供用户界面和兼容性补丁，支持原生 PNG 无损导出。
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/tag/v0.9.0">
    <img src="https://img.shields.io/badge/Release-v0.9.0-171794?style=flat-square" alt="Release v0.9.0">
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS-0078D6?style=flat-square" alt="Windows and macOS">
  <img src="https://img.shields.io/badge/Scanner-Epson%20V550%20Photo-2B579A?style=flat-square" alt="Scanner Epson V550 Photo">
  <img src="https://img.shields.io/badge/Formats-TIFF%20%7C%20BMP%20%7C%20PNG%20%7C%20JPEG%20%7C%20PDF-0F766E?style=flat-square" alt="Formats TIFF BMP PNG JPEG PDF">
  <a href="NOTICE.md">
    <img src="https://img.shields.io/badge/License-Scoped%20MIT-4B5563?style=flat-square" alt="MIT 适用范围见 NOTICE">
  </a>
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/MISAKA-Scan-0.9.0-macOS-arm64-Installer.zip"><strong>macOS v0.9.0</strong></a>
  &nbsp;/&nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe"><strong>Windows v0.8.6</strong></a>
  &nbsp;/&nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases">全部版本</a>
  &nbsp;/&nbsp;
  <a href="#机型支持">机型支持</a>
  &nbsp;/&nbsp;
  <a href="#从源码构建">从源码构建</a>
  &nbsp;/&nbsp;
  <a href="#文档导航">文档导航</a>
</p>

<p align="center">
  <img src="assets/branding-review/2026-11-20/01-rose/splash-115.png" width="520" alt="MISAKA Scan 玫瑰开屏">
</p>

---

## 核心特性

| 特性 | 说明 |
| --- | --- |
| **macOS** | 原生 Apple Silicon 应用支持反射扫描、预览选框和连续编号保存，提供 TIFF、BMP、PNG、JPEG、PDF 五种格式。 |
| **Windows 原生 PNG 无损直出** | 深度集成至「文件保存设置」，顺序提供 **TIFF、BITMAP、PNG、JPEG、PDF** 五种格式。PNG 支持 1 位黑白、8/16 位灰度与 24/48 位 RGB，完整保留 DPI 与兼容 ICC 色彩配置。 |
| **专注平板反射扫描** | 面向照片、画册与文档反射原稿精简专业模式界面，去除胶片透射冗余选项，完整保留原生预览、自动曝光与选框操作流程。 |
| **Windows 启动与安装包体积** | 采用消息驱动的开屏等待（由约 2.0 秒缩至约 0.45 秒），并对重复 PE 资源去重（节省 648 KiB），单文件安装包仅 29.7 MiB。 |

## 下载与安装

### macOS 14 或更新版本，Apple Silicon

1. 下载 [macOS 0.9.0 安装包](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/MISAKA-Scan-0.9.0-macOS-arm64-Installer.zip)，解压后打开 `Install MISAKA Scan.app`。
2. 安装器会检查 Epson ICA 驱动。已安装并通过验证的 5.8.23 或更新版本可直接复用。需要安装时，请在 [Epson V550 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201) 选择对应的 macOS 版本，下载官方 ICA Scanner Driver 5.8.23，在安装器中选择 `ESICA_5.8.23.dmg`。
3. 按提示完成安装，从「应用程序」打开 MISAKA Scan。安装器采用本地临时签名。[SHA-256 校验清单](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.9.0/SHA256SUMS.txt)

### Windows

当前已验证的 Windows 安装版为 v0.8.6。v0.9.0 的 Windows 构建待原生环境验收。

1. 关闭正在运行的 Epson Scan 或 MISAKA Scan。
2. 下载并运行 **[MISAKA-Scan-0.8.6-Setup.exe](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe)**（29.7 MiB，Windows x64 安装器 / x86 扫描组件），可全新安装，也可从受支持的基线原地升级。
3. 从开始菜单打开 **MISAKA Scan**，在「文件保存设置」中选择所需格式即可开始扫描。

> **Windows 稳定安装版 v0.8.6** 修复了资源去重后的原生 DLL 加载问题，仍节省 648 KiB 并提供原生 PNG 编码。详细更新内容见 [0.8.6 版本说明](releases/0.8.6/README.md)，历史版本见 [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases)。

<details>
<summary>校验安装包 SHA-256</summary>

```powershell
Get-FileHash -LiteralPath .\MISAKA-Scan-0.8.6-Setup.exe -Algorithm SHA256
```

- `MISAKA-Scan-0.8.6-Setup.exe`：`24f0c85f6849afaa091cffb30aa8299357a15fc539a1e886c22e371f1c4c1205`
- 发布校验清单：[SHA256SUMS.txt](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/SHA256SUMS.txt)

</details>

## 机型支持

Windows 与 macOS 均面向 **Epson Perfection V550 Photo**（USB `04B8:013B`）。表中标为「预计支持」的机型依据 Epson 官方 Windows 驱动版本列出，仍需针对各机型驱动适配并进行实机验证。

| Epson 机型 | 支持状态 | 官方驱动基线与说明 |
| --- | --- | --- |
| **Perfection V550 Photo** | **已支持** | Windows 使用 Epson Scan 3.9.2.4，macOS 使用 Epson ICA 5.8.23。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11) |
| Perfection V600 Photo | 预计支持 | Epson Scan 3.9.3.3，同属 Perfection 照片平板系列，可先比较设备接口和保存组件。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V600-Photo/s/SPT_B11B198011?review-filter=Windows+10+64-bit) |
| Perfection V37 / V370 Photo | 预计支持 | Epson Scan 3.9.2.7，官方为两款机型提供同一 3.9.2 驱动，可先核对界面与保存组件。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V370/s/SPT_B11B207221?review-filter=Windows+8+64-bit) |
| Perfection V700 Photo / V750 Pro | 预计支持 | Epson Scan 3.9.2.2，高端照片平板系列。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V700-Photo/s/SPT_B11B178011?review-filter=Windows+10+32-bit) |
| Perfection V800 Photo / V850 Pro | 预计支持 | Epson Scan 3.9.3.7，旗舰照片平板系列。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V800-Photo/s/SPT_B11B223201?review-filter=Windows+11) |
| Perfection V500 Photo | 预计支持 | Epson Scan 3.7.7.0，早期 3.7 系列架构，需进一步评估界面与接口差异。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V500-Photo/s/SPT_B11B189011?review-filter=Windows+8+64-bit) |

## 从源码构建

### macOS

使用 Xcode 或 Command Line Tools、Rust 和 Python 3。在仓库根目录运行 `bash macos/scripts/build-macos.sh`，再运行 `bash macos/scripts/build-macos-installer.sh --mode public`。[构建与验收手册](docs/macos/build-and-test-runbook.md)

### Windows

#### 环境与输入准备

- **系统与工具**：Windows、Python 3 + Pillow、.NET Framework 4.x（x86 与 x64 编译器）、系统自带的 `expand` 与 `makecab`。
- **原厂构建输入**：将原版 `V550_EScan_3924_AM.exe` 置于仓库根目录，并将原版 Digital ICE 位图置于 `assets/digital-ice-original-badge.bmp`（文件校验值见 [docs/HANDOFF.md](docs/HANDOFF.md)）。

#### 本地构建 0.9.0（待 Windows 验收）

```powershell
New-Item -ItemType Directory -Force .agent-work/output | Out-Null
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-090
python -B scripts/build-installer.py 0.9.0 Misaka-Scan-3.9.2.4-compact-090 --release-dir 0.9.0-windows
python -B -m unittest discover -s tests -p "test_*.py"
```

## 文档导航

| 文档 | 内容 |
| --- | --- |
| [0.9.0 版本说明](docs/release-0.9.0.md) | macOS 验收记录与 Windows 构建状态 |
| [项目目录与索引](docs/README.md) | 源码布局、补丁模块、测试入口与维护交接文档 |
| [定制与构建记录](docs/epson-scan-customization.md) | 构建参数、各版本演进、原生 PNG 插件与二进制补丁说明 |
| [功能规划与进度](docs/epson-scan-requirements.md) | 核心需求列表、已完成功能与后续研究方向 |
| [TWAIN 传输与性能优化](docs/engineering/v550-transfer-audit.md) | 行带合并写入优化、故障恢复机制与实机测量数据 |
| [逆向工程笔记](docs/research/reverse-engineering.md) | Epson 驱动、TWAIN 数据源与主程序组件分析 |
| [预览实测](docs/research/preview-review.md) / [大图采集](docs/research/x64-large-scan.md) | 预览交互、自动裁切、Extra-Exposure 拼接与 64 位大图方案 |
| [版本归档](releases/) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases) | 历代版本说明、文件校验清单与安装包下载 |

## 许可与致谢

MISAKA Scan 由 **KamiyaShizumi (aka MisakaChey)** 维护。[MIT License](LICENSE) 适用于 [NOTICE.md](NOTICE.md) 所列 KamiyaShizumi 有权授权的原创内容。Epson 及其他第三方材料各自保留原有版权与许可。
