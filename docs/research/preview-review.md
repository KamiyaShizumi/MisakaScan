# Epson Scan 预览专项

## 离线预览

从项目根目录使用本机 Python 3、Tk、Pillow 与 NumPy 运行。可在窗口内打开已有单页 TIFF、PNG 或 JPEG，也可以直接传入图像路径。

```powershell
python -B .\scripts\preview-review.py
python -B .\scripts\preview-review.py .\preview.png
```

- 「适合窗口」查看全幅，「原尺寸」以 100% 查看。「缩小」和「放大」分档调整，最高 400%。按住 Ctrl 滚动以光标为中心缩放，普通滚轮垂直滚动，Shift 加滚轮水平滚动。
- 「建议边框」检测一个物体的外接矩形和倾斜角度。勾选「查看校正结果」可查看自动旋转校正后的裁切，也可回到原图手动框选。留边默认 3 mm，可在 1–30 mm 调整，图像缺少 DPI 时可查看校正结果。四边留边受扫描范围限制时，状态显示实际保留距离。
- 预览按窗口可见区域重采样。异常文件会显示反馈，并保留当前图像和选框。窗口关闭时取消尚未执行的绘制回调。布局参照 Apple HIG 的缩放范围、滚动和键盘操作建议。[Apple HIG Scroll views](https://developer.apple.com/design/human-interface-guidelines/scroll-views?changes=la)

检测以扫描区域外围颜色为参考，结合连通区域的最小外接矩形和四边内外的局部对比，也保留原有水平边缘检测用于低对比原稿。合成样本验证了 17° 斜放物体、1 mm 和 30 mm 留边、不同 X/Y DPI 和接近扫描边缘的行为。空台、纯色和横向线条样本均未生成建议。物体贴边、多框胶片和透射样本仍待验证。

默认启动方式只读取已有图像，并在内存中显示选框。使用 `--wia` 可运行下面的实机验证。

回归命令为 `python -B -m unittest discover -s tests -v`。窗口测试覆盖适合窗口、原尺寸、400% 缩放、滚动、改变尺寸、手动选框、无效图像和关闭后重开。传输测试覆盖拆开的 DIB 头和像素行、两种行序及异常片段。

## V550 空台实测

2026-11-14 使用已安装的 WIA 驱动 `eseb.inf` 1.1.0.0 和系统 `usbscan` 服务。V550 玻璃为空，测试使用反射平板和 24 位 RGB。下表为 WIA 整图 API 的单次计时，采集包含设备工作和驱动传输。连接时间另计。三份图均未返回建议边框。

| 预扫描 | 像素尺寸 | 采集耗时 | BMP 写盘 |
| --- | ---: | ---: | ---: |
| 75 DPI 全幅 | 637 × 877 | 15.878 秒 | 5 毫秒 |
| 150 DPI 全幅 | 1275 × 1755 | 19.625 秒 | 13 毫秒 |
| 150 DPI 区域，起点 150、225 | 750 × 900 | 10.705 秒 | 6 毫秒 |

分段 WIA 测试在原型窗口选择 150 DPI。第一批 34 行在约 9.3 秒时可见，窗口未接收的区域保持空白。取消后恢复上一张图。再次预扫描约 21.2 秒完成，共收到 52 批像素，窗口内最终 RGB 和保存的 BMP 逐像素一致。逐行显示缩短首次看到图像的等待时间，整幅图的耗时独立计量。[原型窗口测试记录](../../.agent-work/output/wia-empty-bed-2026-11-14/live-window-validation.json) [WIA 分段回调](https://learn.microsoft.com/en-us/windows/desktop/wia/-wia-transferring-image-data)

安装文件和 V550 数据源、WIA 模块、USB 驱动的六份 SHA-256 在空台测试前后相同，设备仍使用 `oem119.inf`，WIA 项返回 100 DPI、850 × 1170、24 位 RGB。

随后按用户提供的物品采集了 150 DPI 反射全幅。算法在实物图中测得倾斜 2.29°。把 3 mm 留边结果重新检测，角度为 0°。同一次采集验证了 1、3、30 mm 三个设置，均保留物体完整边缘。实物为单件，尚无原版选框对比或透射结果。[实物边框验证记录](../../.agent-work/output/wia-document-2026-11-14/border-validation.json) [3 mm 留边校正图](../../.agent-work/output/wia-document-2026-11-14/deskew-3mm.png)

WIA 分段采集已覆盖 75、150、300、600 DPI。实物全幅的 300 DPI 样本为 2550 × 3510，单次 16.3 秒，600 DPI 样本为 5100 × 7020，单次 53.6 秒。不同轮次的设备连接和预热时间可能不同。采集完成后已恢复会话设置，并核对原安装六项哈希和设备驱动状态。离线预览可打开所有四档图像并独立缩放。[300 DPI 采集记录](../../.agent-work/output/wia-document-2026-11-14/document-300.ndjson) [600 DPI 采集记录](../../.agent-work/output/wia-document-2026-11-14/document-600.ndjson)

从项目根目录编译并启动原型。默认输出仍在项目内。

```powershell
$v550Framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
& "$v550Framework\csc.exe" /nologo /optimize+ /platform:x64 /out:.agent-work\output\CaptureV550.exe `
    /reference:Microsoft.CSharp.dll /reference:System.Web.Extensions.dll `
    .\scripts\CaptureV550.cs .\scripts\BandedWia.cs
python -B .\scripts\preview-review.py --wia
```

## 原版静态证据

| 位置 | 本轮定位 |
| --- | --- |
| `Esui.dll!0x1001d860` | 调用 `0x1006bb80` 加载设置，为 `UI_CONFIG_PREVIEW` 注册对话框回调地址 `0x1001c100`。在对应英文资源中能看到 `Quality Preview` 控件。 |
| `Esui.dll!0x100661a0 / 0x1006bb80` | 将 `Fast Preview` 写入或读出为 DWORD，和 `Rotation Preview` 等选项相邻。其值到预览采集参数的传递仍待验证。 |
| `Esui.dll!0x100554d0` | 调用 `0x10066bf0` 读入预览模式、分辨率和 `Thumbnail Zoom` 等配置。调用者包括 `0x10011b10`、`0x100277f0` 与 `0x10076ba0`。 |
| `Esui.dll!0x100874f0` | 通过 `CreateDialogParamA` 创建 `UI_THUMBNAIL_ZOOM`。已定位创建路径，是否触发采集需跟踪后续处理。 |
| `Esui.dll!0x100646e0 / 0x10064830` | 在 `Environment` 保存及恢复预览窗口 X、Y、宽和高。写入端读取 `GetWindowRect`。窗口约束与跨屏幕恢复需要核对调用者和运行表现。 |
| `Esui.dll!0x1005b790` → `Esutwb.dll!0x10006bb0` | 提交预览窗口及回调 `0x10059f00`。桥接层用 `DG_CONTROL / DAT_USERINTERFACE / MSG_ENABLEDS` 启用数据源，将回调存入对象 `+0x154`。 |
| `Esutwb.dll!0x10011910 / 0x1000edc0` | `DG_IMAGE / DAT_IMAGEMEMXFER / MSG_GET` 在 `0x10011a7e` 调用，接受中间状态 `TWRC_SUCCESS` 和结束状态 `TWRC_XFERDONE`。逐批以事件 1 转交像素和行信息。 |
| `Esui.dll!0x10059f00 / 0x100567a0 / 0x100520d0` | 事件 0 初始化预览 DIB。事件 1 根据行数和 Y 偏移填充位图，并在 24 位图中进行 RGB 到 BGR 的转换。此函数返回前未调用重绘。事件 2 和 3 分别转入 `0x100521a0` 与 `0x100521c0`，需在集成时验证其与正常完成、取消和清理的时序。 |
| `Esui.dll!0x1005dcd0 / 0x1005c2c0 / 0x1004afd0` | 创建 `UI_PREVIEW`，其中 `0x401` 是预览区域。全幅和缩略图由不同对象管理，全幅绘制通过 `StretchDIBits`。接入时应优先验证全幅图像，自动裁切仍由原版完成路径处理。 |

原生集成需要在像素行复制后请求主线程重绘，将已到达的行映射到同一个预览区域。需验证位图的所有权和回调线程，结束、取消或切换模式时清除临时绘制状态，随后进入原版完成处理。通过完成前首批像素、窗口遮挡后的重绘、取消后可再扫，以及原图和选框对应关系来验收。

原生测试包给 `Esui.dll!0x10059f3f` 的行复制调用增加全幅预览控件失效请求。窗口的 `WM_DRAWITEM` 在原版窗口禁用且有效 24 位 DIB 仍在时显示行数据，缩略预览、普通完成后的绘制和无临时位图的情况走原入口。用最终 CAB 展开的 DLL 以 stdcall 重放首批像素及五种回退，随后通过窗口位置测试。应用进程中的消息循环时序和完整实机扫描仍待隔离运行。[绘制 REA 证据](../../.agent-work/analysis/rea-v550-progressive-draw.json) [原生组件结果](../../.agent-work/output/native-progressive-verification-r2/result.txt) [测试包清单](../../.agent-work/output/Misaka-Scan-3.9.2.4-progressive-test-r2/manifest.json)

0.5.0 原生全幅预览更新了 `0x10059f3f` 的回调。同一窗口线程收到新像素时调用 `UpdateWindow`，其他线程仍通过失效请求排队，避免跨线程等待。最终 CAB 的 x86 回放覆盖这两种情况、配置页三个按钮以及原有消息转发。Win32 对话框测试直接使用打包资源创建英、中简体和繁体配置页，并验证每个按钮的点击消息。右侧原生「普通／缩略图」页签行为保留，宿主机仍需复验首批图像的出现时机。[0.5.0 说明](../../releases/0.5.0/README.md)

[窗口逆向证据](../../.agent-work/analysis/rea-epson-scan-preview-window.json)、[预览事件和绘制证据](../../.agent-work/analysis/rea-epson-scan-native-preview.json)、[TWAIN 分段桥接证据](../../.agent-work/analysis/rea-epson-scan-native-bands.json)和 [TWAIN 数据源分派证据](../../.agent-work/analysis/rea-epson-scan-image-transfer.json)。整体状态见 [改进需求](../epson-scan-requirements.md)。

用 `tests/NativePreviewRows.cs` 可在 32 位测试进程重放 `Esui.dll!0x100520d0`。它核对 DLL 哈希，仅执行该函数的副本，并在测试进程内用受控复制函数替代外部调用。24 位 RGB 及 8 位灰度均通过，验证了行顺序、RGB/BGR 切换、未到达区域和缓冲区边界。原生窗口重绘由后续隔离环境测试覆盖。

## 0.7.3 原版预览和 64 个选框

主窗口的「预览」继续走 `Esui.dll!0x1000ece0`，预览和扫描使用原版区域模型。拖放由 `0x1004a600` 与 `0x1004a730` 进入同一个模型；附加区域为链表节点。正式扫描从区域模型生成参数，轮转到下一个选中区域。底部估算由 `0x100529a0` 用当前区域的输出像素和扫描位深计算，压缩设置会影响最终文件大小。

普通预览的绘制上限、鼠标释放检查和复制按钮上限分别位于 `0x10049091`、`0x100491a4` 和 `0x1005082b`，三个上限都由 50 提高到 64。用户设置和目标尺寸预设各自有数量限制。x86 组件回放验证了区域插入、激活第 51 框、全选、按序遍历 64 框及各框保存的不同参数。项目副本与现有 0.7.2 在自动启动时都在开屏后返回退出码 1，整套应用的实机鼠标操作与正式输出待验收。

## Extra-Exposure 分块拼接

V550 对同一件原稿在反射平板采集相邻块。左块 300 DPI，350 × 570 像素，右块 600 DPI，920 × 1140 像素。换算到 600 DPI 后的名义重叠宽度为 280 像素，约 11.9 mm。按扫描台坐标定位后，在重叠区使用归一化相关自动校正右块，偏移为 X +6、Y +1 像素，得分 0.9964。线性融合输出为 1346 × 1139，裁切至两块共同覆盖的垂直范围。600 DPI 输出中的低分辨率块是重采样结果，其光学采集仍为 300 DPI。[采集和拼接记录](../../.agent-work/output/extra-exposure-v550/stitch-validation.json) [实物拼接输出](../../.agent-work/output/extra-exposure-v550/stitched-600.png)

`scripts/scan_mosaic.py` 支持横向或纵向两块、各块独立 DPI、手动偏移、按扫描台坐标拼接，以及线性融合、重叠中线切换和优先高 DPI 三种融合方式。低纹理或匹配不可靠时，要求上层改用实测坐标或重新采集。已验证合成样本的对齐及像素重建。多块网格、每块质量控制、色彩匹配、16 位通道和超过内存限制的分段写入待接入原生产品。

离线规划按给定的每块尺寸、两轴重叠和扫描区域生成坐标。以 48 位、2400 DPI 的 V550 全幅为例，20,400 × 28,080 可以规划成两个 10,320 × 28,080 的块，横向重叠 240 像素，对应约 2.54 mm。两块均满足应用的单轴检查。可用更小的块尺寸来控制内存。此例只验证了坐标与覆盖，采集、处理和保存可用的上限还需测试。

四块网格将各块换算到共同输出 DPI，按可信重叠的相关性传播校正。严格模式要求低纹理块有可靠邻接或指定偏移，并拒绝相互矛盾的匹配。实际覆盖检查在任何缺像素处拒绝发布。支持线性融合、按块内部距离选取和优先高 DPI 三种方法。拼接结果逐条带写出，支持经典 TIFF、BigTIFF、无压缩、Deflate 和相同 ICC 的保留。队列逐块转换后用磁盘缓存按需读取。单块最多 3600 万像素，当前融合为每通道 8 位 RGB。[Fiji 网格参考](https://imagej.net/plugins/grid-collection-stitching) [Hugin 平面扫描参考](https://hugin.sourceforge.io/tutorials/scans/en.shtml)

V550 反射实测四块混合 300 和 600 DPI，输出为 1235 × 1149、600 DPI。三块自动配准偏移分别为 `(4,2)`、`(4,2)`、`(-1,1)`，所有重叠都通过一致性检查。重新扫描第 1 块后复用另外三块，再生成可读且逐条带哈希一致的 TIFF。36,333,000 像素的合成网格也通过逐条带 BigTIFF 写入复核。每块记录有几何、SHA-256 和日志，队列可在同一任务目录复用已完成块。[四块实机记录](../../.agent-work/output/extra-exposure-grid-v550/grid-validation.json) [实机 TIFF 与大图验证](../../.agent-work/output/extra-exposure-grid-v550/stream-validation.json)

Extra-Exposure 队列也通过原生 TWAIN 采集了两个 2400 DPI 反射块并拼出 919 × 743 的 BigTIFF。此例的重叠纹理不足，记录为扫描台坐标回退。原型默认严格校验，只有显式允许回退时才保存此类任务。[2400 DPI 分块记录](../../.agent-work/output/extra-exposure-twain-v550/extra-exposure.json)

实机重扫时主动取消，约 9.5 秒后恢复。原任务的 `captures.json` 字节一致，未留下目标 TIFF 或未完成的 BMP，驱动回报原会话属性已恢复。[实机取消记录](../../.agent-work/output/extra-exposure-grid-v550/cancellation-validation.json)

磁盘缓存路径以 16 个合成块验证了 13,500 × 12,600、约 1.70 亿像素的连续 BigTIFF。341 个条带全部读回，哈希一致，写入完成后清除临时缓存。测试用色块验证了覆盖、写入及清理，拼接耗时不作为真实原稿速度指标。[磁盘缓存大图测试](../../.agent-work/output/extra-exposure-grid-v550/disk-cache-large-validation.json)

0.2.0 的原生预览窗口系统菜单可启动随包采集面板。面板从实机全幅预览选区规划网格，支持输出 DPI、重叠和融合方式，按完成块数更新进度。逐块设置支持更改各块的物理选区和采集 DPI。继续任务时可指定重扫、输入手动偏移，或允许低纹理块按扫描台坐标拼接。菜单分发、面板、逐块设置、计划及取消均已验证，完整应用安装及设备释放时序仍待隔离运行。[版本说明](../../releases/0.2.0/README.md) [Apple HIG Menus](https://developer.apple.com/design/human-interface-guidelines/menus) [Apple HIG Progress Indicators](https://developer.apple.com/design/human-interface-guidelines/progress-indicators)

```powershell
python -B .\scripts\extra_exposure.py .agent-work/output/extra-exposure-grid-v550/capture-plan.json .agent-work/output/extra-exposure-grid-v550 --reuse-only --output another.tif
```
