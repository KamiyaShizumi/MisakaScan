<p align="center">
  <img src="assets/misaka-scan-setup-icon.png" width="88" height="88" alt="MISAKA Scan 安装图标">
</p>

<h1 align="center">MISAKA Scan</h1>

<p align="center">
  <strong>Epson Perfection V550 Photo 的 Windows 平板扫描工具</strong><br>
  基于 Epson Scan 3.9.2.4，提供原生 PNG 保存与配套花卉主题。
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe"><strong>下载 v0.8.6</strong></a>
  &nbsp; / &nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases">全部版本</a>
  &nbsp; / &nbsp;
  <a href="#机型兼容">机型兼容</a>
  &nbsp; / &nbsp;
  <a href="#开发与交接">开发与交接</a>
</p>

<p align="center">
  <a href="assets/branding-review/2026-11-20/README.md">
    <img src="assets/branding-review/2026-11-20/01-rose/splash-115.png" width="480" height="200" alt="玫瑰主题开屏，左侧为花卉和彩虹条纹，右下角为 Digital ICE 标志">
  </a>
</p>

## 扫描与保存

| 功能 | 当前版本 |
| --- | --- |
| **平板反射扫描** | 使用 V550 Photo 扫描照片、文档等反射原稿，保留原生预览和选框流程。 |
| **五种文件格式** | 保存菜单依次列出 TIFF、BITMAP、PNG、JPEG 和 PDF。PNG 可从扫描流程直接保存，保留适用的位深、DPI 和 ICC。 |
| **11 套花卉主题** | 每次启动按顺序轮换，同一次启动的开屏、主窗口头图和关于页采用同一套。 |

<details>
<summary>展开查看花卉开屏与头图</summary>

<img src="assets/branding-review/2026-11-20/overview.png" width="760" alt="11 套配套花卉开屏和头图与 0.8.1 原图的对照">

[素材与配对说明](assets/branding-review/2026-11-20/README.md)

</details>

## 下载安装

1. 关闭正在运行的 Epson Scan 或 MISAKA Scan。
2. 下载并运行 **MISAKA-Scan-0.8.6-Setup.exe**。安装器为 Windows x64，扫描组件沿用 x86。访问下载页时请使用已获私有仓库访问权限的 GitHub 账号。
3. 从开始菜单打开 **MISAKA Scan**，在文件保存设置中选取所需格式。

0.8.6 修正了 0.8.5 的 `EsciRes.dll` 启动回归。本机已完成原地升级并确认启动。较早版本的安装方式和回退步骤见各自的版本说明。[0.8.6 版本说明](releases/0.8.6/README.md)

<details>
<summary>校验下载文件</summary>

```powershell
Get-FileHash -LiteralPath .\MISAKA-Scan-0.8.6-Setup.exe -Algorithm SHA256
```

将输出与发布附件中的 `SHA256SUMS.txt` 比对。[校验文件](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/SHA256SUMS.txt)

</details>

## 机型兼容

**当前安装包适配 Epson Perfection V550 Photo。** 它校验 V550 的 Epson Scan 3.9.2.4 安装基线，并使用该机型的 `PerV550.ds` 和 USB 标识 `04B8:013B`。Windows 上已做 V550 实机采集和原生 PNG 回放。

以下判断根据 Epson 官方 Windows 驱动的版本与机型组合推断。候选机型需要使用各自的原厂驱动重新做适配与实机验收。

| Epson 机型 | MISAKA Scan 状态 | 依据 |
| --- | --- | --- |
| **Perfection V550 Photo** | **已适配，实机已验证** | 当前构建基线为 Epson Scan 3.9.2.4。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11) |
| Perfection V600 Photo | 优先移植候选 | 同属 Perfection 照片平板系列，官方仍提供 Epson Scan 3.9.3.3。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V600-Photo/s/SPT_B11B198011?review-filter=Windows+10+64-bit) |
| Perfection V37、V370 Photo | 移植候选 | 官方共用 Epson Scan 3.9.2.7，适合先比较 3.9.2 系列的界面与保存组件。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V370/s/SPT_B11B207221?review-filter=Windows+8+64-bit) |
| Perfection V700 Photo、V750 Pro | 移植候选 | 官方共用 Epson Scan 3.9.2.2，需单独验证设备接口与原稿来源设置。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V700-Photo/s/SPT_B11B178011?review-filter=Windows+10+32-bit) |
| Perfection V800 Photo、V850 Pro | 移植候选 | 官方共用 Epson Scan 3.9.3.7，可先核对保存组件与平板反射路径。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V800-Photo/s/SPT_B11B223201?review-filter=Windows+11) |
| Perfection V500 Photo | 较低置信度的候选 | 官方驱动为 Epson Scan 3.7.7.0，需先核对接口和资源差异。[Epson 支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V500-Photo/s/SPT_B11B189011?review-filter=Windows+8+64-bit) |

## 开发与交接

| 入口 | 内容 |
| --- | --- |
| [**Antigravity 交接**](docs/HANDOFF.md) | 基准提交、本机输入、验收证据和接手范围 |
| [项目目录](docs/README.md) | 源码、内部补丁、研究及归档的位置 |
| [构建与修改记录](docs/epson-scan-customization.md) | 构建参数、版本差异和二进制修改依据 |
| [V550 传输审计](docs/engineering/v550-transfer-audit.md) | 行带性能对照、故障回放和实机测试 |
| [需求与验收](docs/epson-scan-requirements.md) | 功能需求、已验证行为和待核验项 |
| [逆向记录](docs/research/reverse-engineering.md) | Epson 驱动、TWAIN 数据源与应用组件 |
| [预览实测](docs/research/preview-review.md) / [大图采集](docs/research/x64-large-scan.md) | 预览、选区、分辨率和扩展采集试验 |
| [版本清单](releases/) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases) | 版本说明、校验清单和历史安装包 |

### 重建 v0.8.6

准备 Windows、Python 与 Pillow、.NET Framework x86 和 x64 编译器，以及系统的 Expand 和 MakeCab。将 `V550_EScan_3924_AM.exe` 放在项目根目录，并将本机保留的 Digital ICE 位图放到 `assets/digital-ice-original-badge.bmp`。

```powershell
New-Item -ItemType Directory -Force .agent-work/output | Out-Null
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-086
python -B scripts/build-installer.py 0.8.6 Misaka-Scan-3.9.2.4-compact-086
```

发布脚本使用新的版本目录。仓库保留源码、测试、美术、版本说明和校验清单，安装附件保存在 Releases。接手者可在独立检出目录重建已有版本。原始输入的 SHA-256 及测试命令见[交接记录](docs/HANDOFF.md)。

---

MISAKA Scan 的修改与打包由 **MisakaChey** 维护。KamiyaShizumi 有权授权的原创修改按 MIT 许可。Epson 及其他第三方组件保留各自版权与许可。 [LICENSE](LICENSE) [NOTICE](NOTICE.md)
