# 版权与第三方声明

**简体中文** / [English](NOTICE.en.md)

## KamiyaShizumi 的原创修改

Copyright (c) 2026 KamiyaShizumi (aka MisakaChey)

项目维护者 KamiyaShizumi (aka MisakaChey) 仅对本人有权授权的原创修改、改进及相应文档主张著作权。以下范围适用 [MIT License](LICENSE)。历史版本中已有的署名和版权声明继续保留。

| 源码位置 | MIT 适用范围 |
| --- | --- |
| `scripts/TwainV550.cs`、`scripts/TwainTransfer.cs`、`scripts/scan_tiff.py` | 项目自行编写的 TWAIN 调用、行带传输与 TIFF 保存实现。 |
| `scripts/PngScanPlugin.cs`、`scripts/PngScanWriter.cs`、`scripts/EpPng.il`、`scripts/build-png-plugin.py` | 项目自行编写的 PNG 接口、编码器与构建代码。 |
| `scripts/build-epson-scan.py`、`scripts/build-installer.py`、`scripts/MisakaSetup.cs`、`scripts/publish-release.py`、`scripts/patches/compact-resources.py` | 项目自行编写的构建、安装、发布和资源去重逻辑。 |
| `tests/native/TwainTransferReplay.cs`、`tests/test_scan_recovery.py`、`tests/test_scan_tiff.py` | 项目自行编写的传输回放、故障及 TIFF 验证代码。 |
| `macos/core/`、`macos/app/`、`macos/scripts/`、`tests/test_macos_core.py`、`docs/macos/` | 本轮新增的 macOS Apple Silicon 零依赖 Rust 核心、Swift 原生应用、IOKit 只读探测辅助、构建验证脚本与文档（不含任何 Epson 专有二进制或原厂位图）。 |
| 本次新增的整理、审计与交接文档 | 项目原创说明文字。引用、复制的代码和外部素材仍按各自条款处理。 |

补丁脚本中的原版字节、逆向证据中的原厂代码、复合资源，以及由这些内容和原创代码共同组成的二进制文件，均按各部分各自的权利和许可处理。

## 精工爱普生株式会社

Epson 原厂组件的著作权全部归精工爱普生株式会社（Seiko Epson Corporation）所有，包括原厂 Epson Scan、V550 驱动、TWAIN 数据源、固件、安装组件及原有位图。原始资料来自本机留存的 `V550_EScan_3924_AM.exe`。修改构建保留原厂组件随附的许可证和版权声明。随附的第三方材料适用各自的权利和许可。[Epson V550 官方支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11)

## 其他第三方材料

下列位置以本机 `releases/0.2.0/MisakaScanTools/runtime/` 为起点。以随附的原始许可证、组件版权声明和适用条款为准。

| 材料 | 权利人或来源 | 保留的声明 |
| --- | --- | --- |
| CPython | Python Software Foundation 及许可证所列早期权利人 | `LICENSE.txt` |
| Tcl/Tk | 加州大学校董会、Sun Microsystems、Scriptics、ActiveState、Apple 及许可证所列各方 | `tcl/tk8.6/license.terms` 及运行时随附声明 |
| PIL / Pillow | Secret Labs AB、Fredrik Lundh 及贡献者，Jeffrey Alex Clark 及 Pillow 贡献者 | `Lib/site-packages/pillow-13.0.0.dist-info/licenses/LICENSE` |
| NumPy | NumPy Developers、NumPy 随附组件各自的权利人 | `Lib/site-packages/numpy-2.5.4.dist-info/licenses/`，含 NumPy 及各组件的许可文件 |
| Microsoft Visual C++ 运行库 | Microsoft Corporation | 历史包内的 `vcruntime140.dll`、`vcruntime140_1.dll` 属于原有运行时；后续分发先复核具体来源及 Microsoft 适用条款 |

## 公开分发建议

以下材料不建议公开分发。任何再分发均以适用许可证和权利人授予的权限为准。

- Epson 原厂组件及包含这些组件的历史安装包、运行包和资源包。
- 含原厂底稿、生成素材或后期合成的审阅图，以及来源或公开分发权待核实的安装图标、预览图、`slides/` 截图和 Digital ICE 等标志。
- 来源或授权范围待核实的历史脚本、导入片段及未能逐项追溯的修改。

声明采用许可证与第三方清单分开维护的方式。[OSI MIT License](https://opensource.org/license/mit) [Microsoft PowerToys NOTICE](https://github.com/microsoft/PowerToys/blob/main/NOTICE.md)
