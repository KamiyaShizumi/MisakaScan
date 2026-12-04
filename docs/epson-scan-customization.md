# Epson Scan 3.9.2.4 逆向与离线修改

样本来自本项目解包副本，二进制地址均为 REA/Ghidra 虚拟地址。使用本机已安装的 WIA 驱动做过 V550 空台采集。Epson Scan 的原版与修改版应用均未在宿主机启动。

持续需求及验收状态见 [Epson Scan 改进需求](epson-scan-requirements.md)。预览窗口位置、放大对话框和离线选框工具见 [预览专项记录](preview-review.md)。

## 已生成的修改

[Misaka Scan 0.3.0](../releases/0.3.0/README.md) 以一个 `Setup.exe` 交付。运行 `python -B .\scripts\build-installer.py` 可从 0.2.0 重建。安装器用内置原厂安装器部署软件和原厂签名驱动，校验 `Escndv.exe`、`Esui.dll` 和 `Eptif.dll` 后再部署扫描组件。由 EXE 自动解出的 2381 个文件全部与预期 SHA-256 相符。[安装包清单](../releases/0.3.0/manifest.json)

[Misaka Scan 0.2.0](../releases/0.2.0/README.md) 在原生预览窗口的系统菜单增加 Extra-Exposure 和扩展单次扫描入口。随包的私有运行时和 x86/x64 采集组件放在 `MisakaScanTools`。测试用原生 DLL 回放 `WM_INITDIALOG`、两个 `WM_SYSCOMMAND`、普通关闭命令及逐行绘制。私有运行时在隔离设置中创建了面板，两个随包进程均成功枚举本机 V550。从 `releases/0.2.0` 运行其私有运行时及 TWAIN 组件，实机 300 DPI 小区扫描生成 BigTIFF 并逐像素读回。[原生测试结果](../.agent-work/output/native-scan-menu-verification/result.txt) [发布件实机记录](../.agent-work/output/release-0.2.0-live-verification.json)

```powershell
python -B .\scripts\build-epson-scan.py --output-name Misaka-Scan-3.9.2.4-scan-menu-r2 --scan-tools
python -B .\scripts\publish-release.py 0.2.0 Misaka-Scan-3.9.2.4-scan-menu-r2 docs/release-0.2.0.md
```

[Misaka Scan 0.1.0](../releases/0.1.0/README.md) 已版本化。构建与发布可分别运行以下命令，发布脚本会复核源构建和复制后的文件校验清单。

```powershell
python -B .\scripts\build-epson-scan.py --output-name Misaka-Scan-3.9.2.4-progressive-test-r2
python -B .\scripts\publish-release.py 0.1.0 Misaka-Scan-3.9.2.4-progressive-test-r2 docs/release-0.1.0.md
```

### Misaka Scan 预览测试版

| 语言资源 | 命令 2000 | 命令 2001 |
| --- | --- | --- |
| 简体中文 `0804` | 缩略图 → 自动裁切 | 普通 → 全幅预览 |
| 默认英语及 `0809` | Thumbnail → Auto Crop | Normal → Full Preview |

Epson 将两个模式分别描述为自动选择图像区域与曝光，以及显示完整预览供手动选区。原有菜单命令 `2000` 和 `2001` 对应新标签。配置页把「品质预览」改为「高质量预览（较慢）」，英文为 “High-quality preview (slower)”。复选框沿用 ID `0x58B`、快捷键 Q 及原有勾选含义。勾选将 `Fast Preview` 设为 0，取消勾选则为 1。实际扫描耗时仍取决于介质和设置。[Epson V550 用户指南](https://files.support.epson.com/docid/cpd3/cpd39283/helpcontents.html) [Apple HIG Toggles](https://developer.apple.com/design/human-interface-guidelines/toggles)

测试版位于 `.agent-work/output/Misaka-Scan-3.9.2.4-preview-test/setup/`，包含 158 个安装文件。应用标题及关于菜单更新到默认、美国英语 `0409`、英国英语 `0809` 和简体中文 `0804` 四份语言资源，启动错误文本和应用版本字段也已更新。原版 `Setup.exe` 读取更新后的显示名称。构建后展开 CAB 并复核每个成员的 SHA-256。原生安装、启动及其余语言 DLL 和帮助内容还待验收。虚拟机内可用安装前快照回退。[构建清单](../.agent-work/output/Misaka-Scan-3.9.2.4-preview-test/manifest.json) [对话框验证](../.agent-work/output/native-preview-resource-validation.json)

窗口恢复测试版另存于 `.agent-work/output/Misaka-Scan-3.9.2.4-preview-window-test/setup/`。相较上一包仅替换 `EsCore.cab` 内的 `Esui.dll`。可用以下命令构建到新的文件夹。旧包与原始包各自保留，组件回归可直接切回旧包。[窗口版清单](../.agent-work/output/Misaka-Scan-3.9.2.4-preview-window-test/manifest.json)

```powershell
python -B .\scripts\build-epson-scan.py --output-name Misaka-Scan-3.9.2.4-preview-window-test
```

REA 发现 `Esui.dll!0x10052220` 会把保存的坐标和尺寸直接转给 `0x100569a0`，后者用 `MoveWindow` 恢复预览。本版在原生恢复分支查询离保存位置最近的显示器，并把尺寸和坐标限定在其工作区。有效负坐标可保留。显示器查询失败时沿用原版默认布局。测试从最终 CAB 展开 DLL，通过 Windows PE 映射检查和 x86 指令重放，覆盖 9 个模拟场景及本机显示器。完整应用启动和交互须在隔离环境回归。[窗口恢复证据](../.agent-work/analysis/rea-preview-window-restore.json) [组件结果](../.agent-work/output/native-window-verification/result.txt) [Apple 反馈指南](https://developer.apple.com/design/human-interface-guidelines/feedback)

逐行预览测试包位于 `.agent-work/output/Misaka-Scan-3.9.2.4-progressive-test-r2/setup/`。相较窗口恢复版，本包只更新 `EsCore.cab` 中的 `Esui.dll`。首版重放把窗口回调误设为 cdecl，复核原函数 `RET 0x10` 后按 stdcall 更正，并重放最终打包 DLL。宿主机未安装；`Get-VM` 在本会话返回拒绝访问，当前缺少可访问的 Windows 测试客体以完成应用验收。[逐行预览证据](preview-review.md#原版静态证据) [测试包清单](../.agent-work/output/Misaka-Scan-3.9.2.4-progressive-test-r2/manifest.json)

`Esui.dll!0x100011e0` 按型号配置从 `EsciRes.dll` 选择 110–115 中的启动位图，关于界面固定加载 110。用内置 imagegen 编辑原始 110 号位图，提示要求仅将三处文字改为 `MISAKA Scan`、`MISAKA` 和 `Edited 2026, MISAKACHEY.`，保留原图排版、配色和质感。构建只将生成的三处文字区域写入六张原始位图，逐像素核对其余区域，保留各款的功能标识。原图 480 × 200、24 位 RGB，BMP 保留资源字节，PNG 与 BMP 像素一致。[原始开屏图编辑包](../.agent-work/output/original-epson-scan-splash/epson-scan-original-splash.zip) [生成素材](../assets/misaka-scan-splash-2026.png) [打包后像素检查](../.agent-work/output/misaka-scan-2026-splash-validation.json)

从项目根目录重建。将现有生成目录移开后可再次生成，原始安装包和解包原件位于各自原路径。

```powershell
python -B .\scripts\build-preview-menu.py
python -B .\scripts\build-epson-scan.py
```

第一步核对原版 SHA-256，用 Windows 资源 API 更新各语言的 `RT_MENU/UI_PREVIEW_MENU` 和 `RT_DIALOG/UI_CONFIG_PREVIEW`。随后使用 Windows 菜单解析器及标准对话框模板解析复核菜单命令、复选框和其他控件。第二步用 Windows 自带 MakeCab 重建原 LZX-21 资源 CAB 并回读验证，保留文件名、顺序、时间及属性。[`DLGITEMTEMPLATE`](https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-dlgitemtemplate) [MakeCab](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/makecab)

### 正式扫描直存 PNG

0.8.0 在原有文件保存类型中新增 `PNG (*.png)`。`EpPng.dll` 提供 x86 `EPScanEntry`，`PngScan.netmodule` 负责逐行编码。保存方式沿用 Epson 的文件名、选框与扫描流程。图像和 ICC 数据使用 DEFLATE 压缩，逐块写入 PNG。扫描完成时才提交目标文件。[Apple 保存界面指南](https://developer.apple.com/design/human-interface-guidelines/file-management) [PNG 规范](https://www.w3.org/TR/png/)

从项目目录重新构建独立版本包。构建目录与版本号应指向尚未存在的路径，版本号对应 `docs/release-<版本号>.md`。

```powershell
python -B .\scripts\build-epson-scan.py --basic --native-png --output-name Misaka-Scan-3.9.2.4-native-png-081
python -B .\scripts\build-installer.py 0.8.1 Misaka-Scan-3.9.2.4-native-png-081
```

`Esui.dll!0x1002e5a0` 初始化已发现的格式，`0x10030aa0` 填充保存类型下拉框，`0x1002f790` 和 `0x1002faa0` 传入图像几何和扫描分段。按 `Eptif.dll!0x10002930` 和 `0x10005c40` 核对像素类型与行排列，按 `0x10005fc0` 和 `0x10003210` 核对尺寸估算和 ICC 参数。ICC 在预检时读取，编码时使用与输出颜色类型相符的配置。[主程序证据](../.agent-work/analysis/rea-png-host-format.json) [插件接口证据](../.agent-work/analysis/rea-png-tiff-protocol.json)

0.8.1 的回归测试通过 `Esui.dll!0x1002de00` 重放 PNG 预检。0.8.0 遇到不可读取的 ICC 路径时返回 `0xCD`，收到延后的图像尺寸时返回 `0xD1`。两种状态均落入 `0x10016260` 的通用错误分支。0.8.1 将正式图像格式校验放在操作 2，使用 Windows 色彩管理读取可用 ICC，并在预检中只估算目标位置所需空间。[扫描预检证据](../.agent-work/analysis/rea-png-scan-start.json) [TWAIN 预检证据](../.agent-work/analysis/rea-png-twain-preflight.json) [Windows 色彩配置读取](https://learn.microsoft.com/en-us/windows/win32/api/icm/nf-icm-getcolorprofilefromhandle)

### 0.8.2 平板反射扫描

专业模式保留「原稿」区的自动曝光类型。30 份语言资源移除原稿类型、来源和胶片类型的可见控件，以及胶片尺寸页。原稿区内部沿用原版控件 ID，供窗口初始化使用。全新安装包移除胶片 ICC，重新展开 `PerV550.cab` 后核对剩余五个成员与原厂文件逐字节一致。

`Esui.dll` 在 `0x1006d0c0` 将原稿类型限定为反射，在 `0x1006d520` 将原稿来源限定为平板。旧预设和预览状态分别在 `0x10065e30` 和 `0x10066bf0` 恢复为平板反射。接口 `0x10091f30` 拒绝其他来源设置请求，继续传递平板请求和查询。`0x1006edda` 跳过启动时胶片探测的回退分支。原厂驱动内的设备定义和共享能力保留。[REA 证据](../.agent-work/analysis/rea-reflective-only-082.json)

```powershell
python -B .\scripts\build-epson-scan.py --basic --native-png --reflective-only --output-name Misaka-Scan-3.9.2.4-reflective-082
python -B .\scripts\build-installer.py 0.8.2 Misaka-Scan-3.9.2.4-reflective-082
```

已用 Windows 创建默认、阿拉伯语、美国英语和简体中文四套原稿区对话框。原地升级、重复升级和失败回退使用 0.8.1 项目内副本验证。通过 x86 来源回放、旧设置回放、五种原生 PNG 像素格式回放，以及用既有 V550 反射样本做的 PNG 像素一致性检查。当次独立实机采集返回取消，完整应用的预览和点击「扫描」仍待实机验收。[版本说明](release-0.8.2.md) [安装包清单](../releases/0.8.2/manifest.json)

### 0.8.3 保存格式、花卉与安装包

保存设置继续调用原生格式声明和下拉框。`Esui.dll!0x1002e5a0` 按 TIFF、BITMAP、PNG、JPEG、PDF 的顺序读取五个确定的编码器。已有格式按原模块名和扩展名匹配，退役格式回到第一项。构建省略三种退役格式、两个专用辅助库与各语言的对应资源，保留 PDF 依赖和 Epson 许可。PNG 将若干整行合并后再送入 DEFLATE，滤波、DPI、ICC 和取消后的临时文件语义保持一致。[REA 证据](../.agent-work/analysis/rea-compact-format-art-083.json)

11 套花卉以审阅目录的编号顺序轮换。构建核对原有七个位图及每套完整的审阅图，只写入两块经过批准的左侧位图。开屏、主窗口头图和关于页依赖同一次启动的选定序号。序号保存在当前用户的 `HKCU\Software\MisakaChey\MISAKA Scan` 的 `NextFlower` 值中。[已批准素材](../assets/branding-review/2026-11-20/README.md)

安装包合并安装与升级使用的 CAB 内容。验证通过后替换应用文件，清退摘要与原厂一致的旧编码器及资源，失败时恢复。安装程序文件属性使用产品名 MISAKA Scan、说明 MISAKA Scan Setup、版本 0.8.3 和封装署名 MisakaChey。

```powershell
python -B .\scripts\build-epson-scan.py --basic --native-png --reflective-only --compact --output-name Misaka-Scan-3.9.2.4-compact-083-sequence
python -B .\scripts\build-installer.py 0.8.3 Misaka-Scan-3.9.2.4-compact-083-sequence
```

Setup 主图由内置 imagegen 生成。构建从透明母稿导出 16 至 256 像素的 10 档 Windows ICO。图标使用简洁的平板扫描仪和安装箭头，按原生文件图标尺寸核对。[图标母稿](../assets/misaka-scan-setup-icon.png) [Apple HIG 图标指南](https://developer.apple.com/design/human-interface-guidelines/app-icons)

```text
Use case: logo-brand.
Asset: transparent standalone Windows installer application icon for MISAKA Scan, a flatbed photo scanner app. One simple recognizable icon at 16 to 32 pixels.
Design a front three-quarter, slightly top-down view of a compact flatbed photo scanner with a low wide base, a half-open cobalt indigo lid, a pale blue scanner glass bed, and one small warm yellow square status light on the front edge. Add a bold, blocky downward install arrow, integrated cleanly above the scanner bed, in bright pale ivory with a dark indigo edge if needed to remain readable. Leave room between silhouettes so the icon reads as a scanner installer when tiny.
Use a clean dimensional illustration, only a few broad forms, crisp antialiased contours, restrained highlights. Cobalt brand blue close to #171794, cool blue glass, very dark navy base, ivory arrow and one yellow accent. Crisp on light and dark Windows backgrounds. Square centered composition, edges fully visible on a true transparent background. No text, initials, brand mark, typography, photograph, scenery, tiny controls or generic operating system tile.
```

### 0.8.4 开屏标志和启动等待

`Esui.dll!0x100011e0` 可选择六张开屏位图。原版 110 和 113 号缺少 Digital ICE 标志，与同组 112 和 115 号的像素差异仅限标志范围。构建核对差异后复用对应的有标志位图，保留同组的原有文字及花卉素材。窗口绘制路径仍使用 0.8.3 的配套轮换逻辑。

应用原在 `0x10089083` 调用 `0x10001050` 等待约 2 秒，消息队列空闲时持续轮询。启动调用改用 450 毫秒时限，有窗口消息时继续处理，空闲时由 Windows 等待消息或时限。共用的原版等待函数继续服务其他调用。[启动体验指南](https://developer.apple.com/design/human-interface-guidelines/launching) [消息等待 API](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-msgwaitformultipleobjectsex)

```powershell
python -B .\scripts\build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --output-name Misaka-Scan-3.9.2.4-compact-084-startup
python -B .\scripts\build-installer.py 0.8.4 Misaka-Scan-3.9.2.4-compact-084-startup
```

### PNG 离线导出

[ExportScanPng.exe](../.agent-work/output/ExportScanPng.exe) 接收项目目录内的单页 TIFF，输出 PNG。支持 8 位灰度、16 位灰度、每通道 8 位 RGB 和每通道 16 位 RGB。像素转换走 Windows Imaging Component。程序将源色彩配置交给 PNG 编码器，读取像素时关闭自动色彩转换。工具只处理已生成的文件，不作为 `FFmt` 插件装入 Epson Scan。[Windows Imaging Component 原生像素格式](https://learn.microsoft.com/en-us/windows/desktop/wic/-wic-codec-native-pixel-formats)

从项目根目录运行，目标文件的父目录需先存在。

```powershell
& .\.agent-work\output\ExportScanPng.exe .\scan.tif .\scan.png
```

用本机 .NET Framework 编译器重建。

```powershell
$fw = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
& "$fw\csc.exe" /nologo /optimize+ /platform:x64 /out:.agent-work\output\ExportScanPng.exe `
    "/reference:$fw\WPF\PresentationCore.dll" "/reference:$fw\WPF\WindowsBase.dll" `
    "/reference:$fw\System.Xaml.dll" (Resolve-Path -LiteralPath '.\scripts\ExportScanPng.cs').Path
```

合成样本验证了 RGB 8 位、灰度 16 位、RGB 16 位三种像素的逐值一致性。另验证了 RGB 样本的 ICC 字节和 DPI、灰度样本的 DPI，以及拒绝多页和有旋转标记的 TIFF。输出文件采用独占创建和同目录移动，已有目标会保留。测试未覆盖实际 Epson TIFF 中的全部标签、压缩和色彩配置组合。

## 程序内部路径

| 方向 | 静态观察 | 剩余验证 |
| --- | --- | --- |
| 预览与界面 | `Esui.dll!0x10066bf0/0x10066e30` 读写 `Normal Preview Resolution`、`Thumbnail Preview Resolution`。`0x10065b10/0x1006b820` 持久化独立的反射和 TPU 预览模式。菜单、预览配置和主对话框来自 `esres.dll`。 | 追踪预览模式和分辨率如何进入扫描参数，测量预览缩放能否复用现有图像。 |
| 扫描速度 | `Esui.dll!0x100661a0/0x1006bb80` 读写 `Fast Preview`。`0x1001a920/0x1001ac70` 初始化和保存对应复选框。`0x1003b090/0x1003b130` 读取同一字段并参与部分反射预览分支选择。`0x10092cb0` 动态绑定 `EsImFl.dll` 的锐化、去网纹、缩放等后处理接口。 | 空台 WIA 基准已记录在[预览专项](preview-review.md)。仍需按相同采集条件比较原生程序的预览、正式采集、图像处理和编码耗时。 |
| 原生格式 | `Esui.dll!0x1002ca10` 构造自身旁的 `FFmt` 目录。`0x1002d8f0` 枚举并加载其中的 DLL，检查 `EPScanEntry`。`0x1002cc90` 用三个参数调用插件入口。TIFF 插件的 `EPScanEntry` 位于 `0x10002140`，按操作码 0–9、11 分派，访问共享参数块及其子结构。 | 0.8.0 通过原生格式插件加入 PNG。 |
| ICM / IT8 | `Esui.dll!0x10030360` 加载 `EsIcm.dll`，`0x100304e0/0x10030520` 解析 `InitTransform` 和 `TransformBits`。`EsIcm.dll` 导入 Windows `mscms.dll` 的 `OpenColorProfileA`、`CreateColorTransformA` 和 `TranslateBitmapBits`。随包两个 ICC 的描述分别明确标注 reflective 和 film，均为 `scnr` RGB 输入配置。 | IT8 建档需要对应介质的目标扫描与该靶的参考数据。保留独立的反射和透射配置，验证匹配、色差、位深和 ICC 应用。 |
| 反射与透射 Multi-Exposure | `Auto Exposure`、`Exposure Level` 在配置读写中可见。静态结果尚未定位到控制曝光时间或传感器积分时间的调用。SilverFast 将 V550 列入其 Multi-Exposure 支持列表，其功能说明针对透射介质。 | 反射与透射分别验证，找出可观测的采集曝光差异、重复扫描的对齐和线性像素合成。当前未实现曝光控制或多次采集。 |

### IT8 建档接入

0.6.0 专业模式调查。`Esui.dll!0x10088760` 分派四种模式，专业模式是 `0x10`。启动入口 `0x10088c10` 和消息切换入口 `0x10089150` 分别设置了专业模式启动和切换约束。`0x10011b10` 必须创建 `UI_ADVANCE_SETTINGS`，并通过 `0x100131e0` 计算面板高度。`0x100111f0` 还使用同一对象读取旧参数，因此保留对象和控件句柄，收起资源且将布局高度归零。配置入口 `0x1000e5a0` 使用 `0x1001d860` 的模态属性表，退出时恢复主窗口。新增预览命令先排队关闭属性表，随后派发原主窗口按钮的命令。Extra-Exposure 启动窗口后也请求关闭属性表，仍需实机验证主程序是否在退出配置后释放设备。

Epson 的 ICM 入口可作为输入 ICC 的应用路径。反射 IT8.7/2 和透射 IT8.7/1 分别需要靶标、对应布局和该批次的测量参考文件。扫描完整靶标，优先使用 16 位每通道 RGB TIFF，关闭改变色块值的自动色彩校正。ArgyllCMS 的识别诊断图用于确认色块定位，比较训练和独立复扫的 ΔE00，随后在同介质扫描中验证像素转换及输出嵌入。本机尚未找到 ArgyllCMS 可执行文件，本项目也没有匹配的靶标测量数据。[ArgyllCMS scanin](https://www.argyllcms.com/doc/scanin.html) [ArgyllCMS 输入设备建档](https://www.argyllcms.com/doc/Scenarios.html) [ArgyllCMS profcheck](https://www.argyllcms.com/doc/profcheck.html)

0.5.0 核查的 Epson TWAIN 数据源能枚举反射与透射光路。此前在反射模式查询 `ICAP_EXPOSURETIME` 时，`MSG_GET` 与 `MSG_GETCURRENT` 都失败并返回条件码 `6`。该结果只覆盖已测的 TWAIN 来源和介质，仍需为透射及反射分别确认采集曝光的控制与读回。[TWAIN 能力记录](../.agent-work/analysis/v550-native-twain-capabilities.json) [TWAIN 能力定义](https://github.com/twain/twain-dsm/blob/master/TWAIN_DSM/src/twain.h)

```powershell
scanin -v -dipn reflective.tif target-layout.cht batch-reference.cie reflective-diag.tif
colprof -v -D "V550 Reflective" -qm -as reflective
profcheck -k -v 2 reflective.ti3 reflective.icm
```

透射建档独立使用该片的布局和参考文件，并在 `colprof` 加上 `-Z t`。独立复扫以同批参考数据建立另一份 `.ti3`，交给 `profcheck` 与已有 ICC 比较。应用输入 ICC 时，应分别验证预览显示转换、正式输出到目标色彩空间，以及未转换的扫描在支持的格式中嵌入输入 ICC。[`colprof` 参数](https://www.argyllcms.com/doc/colprof.html)

双曝光验收应采集相同区域、光学分辨率和位深的两份原始图像，记录实际曝光差异，再比较暗部信噪比、饱和像素和对齐误差。普通重复扫描只能用来评估重复采样和配准。透射已有第三方功能依据，反射路径需要独立的曝光证据。[SilverFast 支持列表](https://www.silverfast.com/highlights/multi-exposure-list/en.html) [SilverFast Multi-Exposure 说明](https://www.silverfast.com/about-silverfast-why-scanning-basics-of-scanning/why-silverfast/silverfast-feature-highlights/multi-exposure-more-dynamic-range-for-scanning-more-details-less-noise/)

### TIFF 无损压缩

`Eptif.dll!0x10001840` 通过 `Eptifres.dll` 的字符串 2000–2005 构建 TIFF 压缩下拉框。`0x10001b10` 按下拉行读取压缩值，`0x10001d10` 读写 `CompressionC`（彩色和灰度）与 `Compression`（黑白）。彩色／灰度现有 None（1）和 JPEG（7），黑白现有 None（1）和 CCITT Group 4（4）。

写入端 `0x10006470` 在 `0x10006b22` 选择 `Compression` 标签 `0x103` 的参数。测试版改用已有 LZW（5），配置中原来保存的 JPEG（7）会回退到不压缩（1）。彩色和灰度界面提供「不压缩（无损，最快）」和「LZW（无损，快）」，黑白保留无损 CCITT Group 4。原版内置的 libtiff 3.8.2 对 Deflate（8、32946）使用未实现回调，后续须接入编码器才能提供该选项。[REA 压缩证据](../.agent-work/analysis/rea-epson-scan-tiff-compression.json) [LibTIFF 压缩标签](https://libtiff.gitlab.io/libtiff/functions/libtiff.html)

在本地 32 位测试进程重放压缩选择，并用打包后的原生 DLL 编码。未压缩、LZW 和旧 JPEG 设置的回退共验证 24 个样本，涵盖 8/16 位灰度和每通道 8/16 位 RGB、两种字节序、压缩标签和 300 DPI。Windows WIC 解码后核对了两种字节序 LZW RGB16 的全部 16 位值。512 × 512 合成 RGB8 样本由约 787 KB 降为 154 KB，LZW 行写入阶段约 12–17 毫秒，未压缩约 5–6 毫秒。完整应用保存、ICC、多页 TIFF 及不同真实图像的编码耗时待补测。[组件测试输出](../.agent-work/output/tiff-native-verification/)

从最终打包产物展开 30 个 `ResLang.cab`，核对 TIFF 资源并由 Windows 创建每个设置对话框。简体中文资源使用中文选项文字，其余资源的压缩选项当前使用英文。打包后的 `Eptif.dll` 与组件验证版本的 SHA-256 一致。[打包资源验证](../.agent-work/output/tiff-language-validation.json)

### 大图和高 DPI 限制

原版资源 `0x6d98–0x6d9b` 所写的像素上限来自 `Esui.dll!0x1002d420`，两个保存前路径都调用该函数。图像参数中的位深字段为 48 时，两轴上限是 10,500 × 30,000，其他情况在此分支检查 21,000 × 30,000。旋转方向会交换受限的轴。超过任一轴上限时函数返回失败，界面提示降低分辨率、比例或选区。V550 全幅 8.5 × 11.7 英寸在 2400 DPI、100% 比例约为 20,400 × 28,080 像素。它落在这一分支的 24 位尺寸上限内，48 位则会触发限制。若整图展开为 RGB，像素本身分别约占 1.60 GiB 和 3.20 GiB，实际运行还要容纳重采样和图像处理的缓冲区。[REA 尺寸限制证据](../.agent-work/analysis/rea-epson-scan-size-limits.json) [Epson V550 规格](https://epson.com/Certified-ReNew/Scanners/Epson-Perfection-V550-Photo-Color-Scanner/p/B11B210201)

原版 `Escndv.exe` 为 x86 PE，`IMAGE_FILE_LARGE_ADDRESS_AWARE` 未设置，普通独立进程的用户虚拟地址空间上限为 2 GiB。此外 `0x1002fd70` 调用格式插件做保存验证，在特定多图分支用 `0x1008c850` 汇总预计字节数，再通过 `0xe8` 显示文件过大。此分支涉及格式和批处理状态，不能把其常数当作所有扫描的统一上限。原版还在资源中区分驱动拒绝区域、去网纹、Digital ICE 和保存格式等提示，需结合显示的具体文案查对应层。[Windows 进程地址空间上限](https://learn.microsoft.com/en-us/windows/win32/memory/memory-limits-for-Windows-releases)

可在隔离副本调整应用层的尺寸检查。单独修改数字不会扩大驱动允许的物理区域，也不能解决原位深的内存、处理和文件偏移上限。分块扫描让每次采集在驱动和单图尺寸限制内完成，输出可用分段合成和 64 位编码。经典 TIFF 的 32 位偏移仍需遵守，超大单文件需支持 BigTIFF 的写入器和读取端。已完成 300/600 DPI 混合分辨率的两块实机拼接。更高的 DPI、超限整幅、透射和完整队列仍待测试。[Extra-Exposure 实测](preview-review.md#extra-exposure-分块拼接) [BigTIFF 格式](https://libtiff.gitlab.io/libtiff/specification/bigtiff.html)

单次采集直出可另走原生 TWAIN 连续行带和 x64 保存进程。已核对原生应用、数据源、保存插件的位数并读出本机 WIA 能力，详见 [64 位迁移调查](x64-large-scan.md)。

## REA 证据

- [主界面、预览、ICM、资源和插件发现](../.agent-work/analysis/rea-epson-scan-features.json)。预览和注册表 `ev_bd0509b995074eb1f88ca213fa41548fd35116e3ca3b1b3ffafcda1743881551`，插件及色彩分派 `ev_9f307384e0a3703e5cb53d0cd254b3736d618b41029298776d53092cc4c4cce3`，目录解析 `ev_48f0e9a019863e8f636716d1d330c1c6e1c8f19e29bedcf374dcdcb51f46f5e5`。
- [格式调用包装函数](../.agent-work/analysis/rea-epson-scan-format-dispatch.json)和 [TIFF 插件](../.agent-work/analysis/rea-epson-scan-tiff.json)。宿主操作码 `ev_88e30aa48fc2f01e8268f138f4e1feb4f56f9046555536e84383d3109324e41e`，TIFF 入口 `ev_8208dd0ae04f57ba74e8dcfe310e3b3dfd60b99c2a923d028a6953fc88734fef`。
- [Epson Scan 到 TWAIN 的桥接及 ICM 导入](../.agent-work/analysis/rea-epson-scan-twain-bridge.json)。TWAIN 加载 `ev_7c88cc2d2d24d7cb611a71cefddc3d9d46b89fca6d6011b74b79659b3a028211`，ICM 导入 `ev_a5a0d354676da4b7b813d1bf982a0be34403300154751b7e2468f89eb9b29357`。

由于原版会访问 Windows TWAIN 管理器并读写设置，复制 EXE 和 DLL 本身无法隔离它。完整程序试运行应在独立 Windows 虚拟机快照中进行，使用模拟数据源验证界面和插件生命周期。当前没有把原版或修改件作为应用启动，也没有给虚拟机连接 V550。
