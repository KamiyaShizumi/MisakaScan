# 64 位迁移与超大图像单次扫描

目标是在 Misaka Scan 中用一个连续采集任务保存一幅超大图像。数据可以按行带传输和编码，扫描选区只提交一次，无需 Extra-Exposure 的多次采集、重叠和拼接。

## 现有二进制

| 组件 | 本地证据 | 对迁移的影响 |
| --- | --- | --- |
| 应用与 UI | REA 确认 `Escndv.exe`、`Esui.dll` 为 x86。入口 `Escndv.exe!0x403f10` 动态装载 Esui，调用 `UIEntryFromExeW` 或 `UIEntryFromExe`。 | 如要让整个应用主进程改为 x64，需要重新编译或重建这些可执行模块及其进程内调用边界。修改 PE 头无法转换指令集或 ABI。 |
| TWAIN | `Esutwb.dll`、`PerV550.ds`、`EsDSCl.dll`、`EsTWPMG.dll` 均是 x86。REA 从 `PerV550.ds` 读到 `DS_Entry`，原版通过 `DAT_IMAGEMEMXFER` 接收像素。 | 64 位 TWAIN DSM 需要能作为 x64 DLL 装入的数据源。现有 V550 数据源可由 x86 进程调用，再把行数据传给 x64 进程。 |
| 保存插件 | `Eptif.dll`、`Epjpg.dll`、`EpPdf.dll` 均是 x86。Esui 枚举并在进程内加载 `FFmt` 下的插件，解析 `EPScanEntry`。 | 把主进程变成 x64 时，保存插件也需要重建或在独立进程中运行。超大 TIFF 需要支持 64 位文件偏移的编码器。 |
| WIA | `esxw2ud.dll` 是 AMD64，导出 `DllGetClassObject`。随包还有 x64 命令解释器及设备模块。 | 已安装的 WIA 服务允许 x64 应用连接。此能力与 Epson TWAIN 数据源的位数独立。 |

检查原安装包 66 个 CAB 的 492 个解包成员，识别到 380 个 x86、5 个 AMD64、3 个 ARM64 PE 文件，计入语言资源副本。识别出的 AMD64 组件都在 `ModUsd.cab` 或 `LIB/ESCSVC.cab`。美国 Epson 支持页的 Windows 11 下载项仍列出 V550 的 Epson Scan 3.9.2.4。结论适用于本地样本和核对到的下载项。[REA PE 证据](../../.agent-work/analysis/rea-x64-app-dependencies.json) [调用关系](reverse-engineering.md) [Windows 进程互操作](https://learn.microsoft.com/en-us/windows/win32/winprog64/process-interoperability) [TWAIN DSM](https://github.com/twain/twain-dsm/blob/master/TWAIN_DSM/README.txt) [Epson Windows 下载](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11)

原版 x86 可执行文件未设置 Large Address Aware。开启该标志可扩展 WOW64 地址空间，原有尺寸检查、32 位指针假设、分配连续内存的要求和经典 TIFF 文件偏移均须分别处理。REA 确认 `Esui.dll!0x1008c520` 和 `0x1008c850` 已以 64 位整数估算和累计图像字节数，这两处计算本身无需为 x64 重写。[尺寸检查与编解码](../epson-scan-customization.md#大图和高-dpi-限制) [Microsoft 4 GB 地址空间与指针限制](https://learn.microsoft.com/en-us/windows/win32/memory/4-gigabyte-tuning)

## 实机能力与文件测试

以 x64 构建的项目工具通过现有 WIA Automation 只读查询本机 V550 的反射平板。X 与 Y 分辨率属性报告 50–1200 DPI，位深列表是 1、8、24 位。公布的传输格式为 BMP、WIA RAW。这次查询未修改属性或发起采集。此前 x64 行带采集已完成 600 DPI、24 位全幅和小区域实测。48 位与 2400 DPI 当前只能在尚待验证的其他采集路径中评估。Epson 给出的硬件规格列有 48 位输出，并注明高分辨率可能缩小可扫描区域。[本机能力记录](../../.agent-work/analysis/v550-wia-x64-capabilities.json) [既有行带实测](preview-review.md) [Epson 规格](https://files.support.epson.com/docid/cpd3/cpd39283.pdf)

复测时按预览文档构建 `CaptureV550.exe`，运行 `.\.agent-work\output\CaptureV550.exe capabilities`。输出含进程位数、驱动公布的属性值与传输格式，不包含设备实例 ID。

按 8.5 × 11.7 英寸、全幅、100% 比例计算，1200 DPI RGB24 未压缩约 410 MiB，2400 DPI RGB48 约 3.20 GiB，3200 DPI RGB48 约 5.69 GiB。实际文件大小受压缩和元数据影响。经典 TIFF 的偏移是 32 位，超过范围须采用 BigTIFF。项目在 x64 Python 中构建稀疏 BigTIFF 夹具，将 32 个 16 位灰度样本放在字节偏移 4,311,744,512，读回全部样本和 2400 DPI 标签。该测试验证文件位置与样本读取，完整大图编码和扫描吞吐量需独立验证。[偏移测试记录](../../.agent-work/output/bigtiff-offset-validation.json) [BigTIFF 规范](https://libtiff.gitlab.io/libtiff/specification/bigtiff.html)

WIA 2.0 的 `IWiaTransfer::Download` 可以把数据输送到应用提供的 `IStream`。WIA RAW 头的 `RawDataSize` 仍是 DWORD，产品接入前须核对驱动实际发出的格式、位深、行顺序和长度上限。现有 WIA 1.0 预览路径使用 32 位行数据偏移和 BMP，只服务于受控的预览尺寸。[WIA 流传输](https://learn.microsoft.com/en-us/previous-versions/windows/desktop/wia/-wia-iwiatransfer-download) [WIA RAW 头](https://learn.microsoft.com/en-us/windows-hardware/drivers/image/wia-raw-data-header) [Microsoft WIA 样例](https://github.com/microsoft/Windows-classic-samples/blob/main/Samples/Win7Samples/multimedia/wia/datacancel/DataCancel.cpp)

## 接入顺序

1. 原生 TWAIN 已通过二进制管道把一次扫描送给 x64 TIFF 写入器。反射扫描验证 300 DPI 和 2400 DPI、24 位 RGB，后者小区域为 551 × 743，4 × 5 英寸区域为 9600 × 12000、11520 万像素。大例的 334 个 Deflate 条带约 128 MiB，采集到交付为 221.38 秒，解压条带的 SHA-256 与采集端一致。`TW_IMAGEMEMXFER` 提供每次传输的行位置和字节数，文件位置使用 64 位整数。[实机记录](../../.agent-work/output/native-twain/2400-rgb24-large.json) [TWAIN 头文件](https://github.com/twain/twain-dsm/blob/master/TWAIN_DSM/src/twain.h)
2. 原生源打开时 `ICAP_XRESOLUTION` 和 `ICAP_YRESOLUTION` 报告最大 1184，缩小物理选区后 2400 成功。当前 RGB `ICAP_BITDEPTH` 仅报告 24。REA 的 `EsTWPMG.dll!0x1000cce0` 存在处理 48 的分支，但无界面源会以 `TWCC=10` 拒绝当前 RGB 的 48 及 16 请求。48 位、高 DPI 全幅、透射和大于 4 GiB 的真实输出仍需实机验证。Linux SANE 的 V550 支持记录依赖型号专用插件。[原生能力记录](../../.agent-work/analysis/v550-native-twain-capabilities.json) [位深 REA 证据](../../.agent-work/analysis/rea-v550-twain-depth.json) [SANE V550 支持记录](https://gitlab.com/sane-project/backends/-/blob/master/doc/descriptions-external/epkowa.desc)
3. 优先完善 Extra-Exposure 原生界面和恢复。单次扫描进入实验菜单，调用当前 x86 采集和 x64 保存路线。待验收项包含取消、设备断开、磁盘写满、ICC 和半成品清理。完整 x64 应用可在获取可编译源代码或重建必要模块后评估。

原型复现命令，输出目录必须存在。坐标与尺寸单位为英寸，命令使用安装中的 Epson TWAIN 数据源并关闭数据源和管理器后发布文件。

```powershell
$v550Framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319'
& "$v550Framework\csc.exe" /nologo /platform:x86 /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll /out:.agent-work\output\TwainV550.exe .\scripts\TwainV550.cs .\scripts\TwainTransfer.cs
& .\.agent-work\output\TwainV550.exe capabilities
python -B .\scripts\scan_tiff.py .agent-work/output/native-twain/another.tif 2400 24 0 0 4 5 --bigtiff --deflate
```
