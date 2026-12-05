<p align="center">
  <img src="assets/misaka-scan-setup-icon.png" width="96" height="96" alt="MISAKA Scan 图标">
</p>

<h1 align="center">MISAKA Scan</h1>

<p align="center">
  <strong>为 Epson Perfection V550 Photo 打造的现代化 Windows 平板扫描工具</strong><br>
  基于 Epson Scan 3.9.2.4，带来原生 PNG 无损直出、精简反射工作流与 11 套轮换花卉主题。
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/tag/v0.8.6">
    <img src="https://img.shields.io/badge/Release-v0.8.6-171794?style=flat-square" alt="Release v0.8.6">
  </a>
  <img src="https://img.shields.io/badge/Platform-Windows-0078D6?style=flat-square" alt="Platform Windows">
  <img src="https://img.shields.io/badge/Scanner-Epson%20V550%20Photo-2B579A?style=flat-square" alt="Scanner Epson V550 Photo">
  <img src="https://img.shields.io/badge/Formats-TIFF%20%7C%20BMP%20%7C%20PNG%20%7C%20JPEG%20%7C%20PDF-0F766E?style=flat-square" alt="Formats TIFF BMP PNG JPEG PDF">
  <a href="NOTICE.md">
    <img src="https://img.shields.io/badge/License-Scoped%20MIT-4B5563?style=flat-square" alt="MIT 适用范围见 NOTICE">
  </a>
</p>

<p align="center">
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe"><strong>下载 v0.8.6</strong></a>
  &nbsp;/&nbsp;
  <a href="https://github.com/KamiyaShizumi/MisakaScan/releases">全部版本</a>
  &nbsp;/&nbsp;
  <a href="#主题画廊">主题画廊</a>
  &nbsp;/&nbsp;
  <a href="#机型支持与移植候选">机型支持</a>
  &nbsp;/&nbsp;
  <a href="#从源码构建">从源码构建</a>
  &nbsp;/&nbsp;
  <a href="#文档导航">文档导航</a>
</p>

<p align="center">
  <a href="assets/branding-review/2026-11-20/README.md">
    <img src="assets/branding-review/2026-11-20/01-rose/splash-115.png" width="520" alt="MISAKA Scan 玫瑰主题开屏">
  </a>
</p>

---

## 核心特性

| 特性 | 说明 |
| --- | --- |
| **原生 PNG 无损直出** | 深度集成至「文件保存设置」，顺序提供 **TIFF、BITMAP、PNG、JPEG、PDF** 五种格式。PNG 支持 1 位黑白、8/16 位灰度与 24/48 位 RGB，完整保留 DPI 与兼容 ICC 色彩配置。 |
| **专注平板反射扫描** | 面向照片、画册与文档反射原稿精简专业模式界面，去除胶片透射冗余选项，完整保留原生预览、自动曝光与选框操作流程。 |
| **11 套配套花卉主题** | 每次启动按顺序轮换一套花卉视觉，同一次启动的开屏、主窗口头图与关于页保持统一主题，并保留原版 Digital ICE 标志。 |
| **轻快启动与精简体积** | 采用消息驱动的开屏等待（由约 2.0 秒缩至约 0.45 秒），并对重复 PE 资源去重（节省 648 KiB），单文件安装包仅 29.7 MiB。 |

## 主题画廊

内置 **11 套配套花卉主题**：玫瑰、百合、郁金香、向日葵、绣球、蝴蝶兰、荷花、虞美人、大丽花、铃兰、樱花，随每次启动顺序轮换。

<table>
  <tr>
    <td align="center">
      <img src="assets/branding-review/2026-11-20/01-rose/splash-115.png" width="260" alt="玫瑰主题开屏"><br>
      <sub><strong>01 / 玫瑰</strong></sub>
    </td>
    <td align="center">
      <img src="assets/branding-review/2026-11-20/05-hydrangea/splash-115.png" width="260" alt="绣球主题开屏"><br>
      <sub><strong>05 / 绣球</strong></sub>
    </td>
    <td align="center">
      <img src="assets/branding-review/2026-11-20/11-cherry-blossom/splash-115.png" width="260" alt="樱花主题开屏"><br>
      <sub><strong>11 / 樱花</strong></sub>
    </td>
  </tr>
</table>

<details>
<summary>展开查看全部 11 套花卉开屏与主窗口头图对照</summary>

<p align="center">
  <img src="assets/branding-review/2026-11-20/overview.png" width="820" alt="11 套配套花卉开屏与主窗口头图总览">
</p>

完整单图与配对说明见 [开屏与主页面头图审阅](assets/branding-review/2026-11-20/README.md)。

</details>

## 下载与安装

1. 关闭正在运行的 Epson Scan 或 MISAKA Scan。
2. 下载并运行 **[MISAKA-Scan-0.8.6-Setup.exe](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/MISAKA-Scan-0.8.6-Setup.exe)**（29.7 MiB，Windows x64 安装器 / x86 扫描组件），可全新安装，也可从受支持的基线原地升级。
3. 从开始菜单打开 **MISAKA Scan**，在「文件保存设置」中选择所需格式即可开始扫描。

> **稳定安装版 v0.8.6** 完善了资源去重后的原生 DLL 加载兼容性，完整保留 648 KiB 体积缩减、11 套花卉轮换与原生 PNG 编码能力。详细更新内容见 [0.8.6 版本说明](releases/0.8.6/README.md)，历史版本见 [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases)。

<details>
<summary>校验安装包 SHA-256</summary>

```powershell
Get-FileHash -LiteralPath .\MISAKA-Scan-0.8.6-Setup.exe -Algorithm SHA256
```

- `MISAKA-Scan-0.8.6-Setup.exe`：`24f0c85f6849afaa091cffb30aa8299357a15fc539a1e886c22e371f1c4c1205`
- 发布校验清单：[SHA256SUMS.txt](https://github.com/KamiyaShizumi/MisakaScan/releases/download/v0.8.6/SHA256SUMS.txt)

</details>

## 机型支持与移植候选

MISAKA Scan 当前面向 **Epson Perfection V550 Photo**（USB `04B8:013B`，Epson Scan 3.9.2.4）构建与发布。下表按 Epson 官方 Windows 驱动版本列出移植候选。候选机型需要使用各自驱动重新适配和实机验证。

| Epson 机型 | 支持状态 | 官方驱动基线与说明 |
| --- | --- | --- |
| **Perfection V550 Photo** | **已支持** | Epson Scan 3.9.2.4，当前主线构建与实机验证目标。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11) |
| Perfection V600 Photo | 优先移植候选 | Epson Scan 3.9.3.3，同属 Perfection 照片平板系列，可先比较设备接口和保存组件。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V600-Photo/s/SPT_B11B198011?review-filter=Windows+10+64-bit) |
| Perfection V37 / V370 Photo | 移植候选 | Epson Scan 3.9.2.7，官方为两款机型提供同一 3.9.2 驱动，可先核对界面与保存组件。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V370/s/SPT_B11B207221?review-filter=Windows+8+64-bit) |
| Perfection V700 Photo / V750 Pro | 移植候选 | Epson Scan 3.9.2.2，高端照片平板系列。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V700-Photo/s/SPT_B11B178011?review-filter=Windows+10+32-bit) |
| Perfection V800 Photo / V850 Pro | 移植候选 | Epson Scan 3.9.3.7，旗舰照片平板系列。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V800-Photo/s/SPT_B11B223201?review-filter=Windows+11) |
| Perfection V500 Photo | 后续评估 | Epson Scan 3.7.7.0，早期 3.7 系列架构，需进一步评估界面与接口差异。[支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V500-Photo/s/SPT_B11B189011?review-filter=Windows+8+64-bit) |

## 从源码构建

### 环境与输入准备

- **系统与工具**：Windows、Python 3 + Pillow、.NET Framework 4.x（x86 与 x64 编译器）、系统自带的 `expand` 与 `makecab`。
- **原厂构建输入**：将原版 `V550_EScan_3924_AM.exe` 置于仓库根目录，并将原版 Digital ICE 位图置于 `assets/digital-ice-original-badge.bmp`（文件校验值见 [docs/HANDOFF.md](docs/HANDOFF.md)）。

### 重建 v0.8.6

```powershell
New-Item -ItemType Directory -Force .agent-work/output | Out-Null
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-086
python -B scripts/build-installer.py 0.8.6 Misaka-Scan-3.9.2.4-compact-086
python -B -m unittest discover -s tests -p "test_*.py"
```

## 文档导航

| 文档 | 内容 |
| --- | --- |
| [项目目录与索引](docs/README.md) | 源码布局、补丁模块、测试入口与维护交接文档 |
| [定制与构建记录](docs/epson-scan-customization.md) | 构建参数、各版本演进、原生 PNG 插件与二进制补丁说明 |
| [功能规划与进度](docs/epson-scan-requirements.md) | 核心需求列表、已完成功能与后续研究方向 |
| [TWAIN 传输与性能优化](docs/engineering/v550-transfer-audit.md) | 行带合并写入优化、故障恢复机制与实机测量数据 |
| [逆向工程笔记](docs/research/reverse-engineering.md) | Epson 驱动、TWAIN 数据源与主程序组件分析 |
| [预览实测](docs/research/preview-review.md) / [大图采集](docs/research/x64-large-scan.md) | 预览交互、自动裁切、Extra-Exposure 拼接与 64 位大图方案 |
| [版本归档](releases/) / [GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases) | 历代版本说明、文件校验清单与安装包下载 |

## 许可与致谢

MISAKA Scan 由 **MisakaChey** 维护。[MIT License](LICENSE) 适用于 [NOTICE.md](NOTICE.md) 所列 KamiyaShizumi 有权授权的原创内容。Epson 及其他第三方材料各自保留原有版权与许可。
