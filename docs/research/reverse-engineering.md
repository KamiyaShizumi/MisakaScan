# Epson Perfection V550 Photo 静态逆向记录

分析日期为 2026-11-14。目标是项目根目录中的 `V550_EScan_3924_AM.exe`。函数和交叉引用使用各自 PE 映像的虚拟地址。ZIP 与固件位置使用文件偏移。反编译使用 REA 6.8.0 和 Ghidra 12.1.4。

## 样本与解包

- 原包为 31,611,336 字节的 x86 PE32 自解压程序，SHA-256 为 `63c54d7cc16ea62b159b35c807332c99d93914ce4d6ee6ea394812ffd42cb28d`。ZIP 首个本地文件头位于偏移 147,582，中央目录起于 31,580,371。REA 的 PE 归档检查仅覆盖外层，7-Zip 26.02 识别 `_winzip_`，Python 3.13.3 的 `zipfile` 直接读取内嵌 ZIP。
- REA 在外层 PE 的文件偏移 31,600,640 处解析到 PKCS#7 证书表，签名者序列号与内嵌的 Epson America, Inc. 证书匹配。记录只覆盖本地证书表解析，签名有效性、信任链和撤销状态尚未验证。证据 `ev_0d7997fe4b0effe1375614600b15efa943fa1e6ef110566c11c4928c57bdd5e2`。
- Epson 将同名文件列为 Scanner Driver and EPSON Scan Utility 3.9.2.4。`EsCore.cab/Version.dat` 也保存 `3.9.2.4`。单独的 `Escndv.exe` 文件版本为 `5.1.1.4`，`ESEB.INF` 的 `DriverVer` 是 `09/12/2025,1.1.0.0`。[Epson V550 官方支持页](https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201?review-filter=Windows+11)
- ZIP 共 158 个文件，逐项通过 CRC 并与解包后的 SHA-256 比对。66 个 CAB 均通过 7-Zip 测试，展开 492 个文件，逐项核对成员名称和大小，并记录 SHA-256。展开目录保留每个 CAB 的来源路径。全量数据见 [inventory.json](../../.agent-work/analysis/inventory.json)。

| 包内位置 | 作用与定位依据 |
| --- | --- |
| `Setup.exe`、`Setup.ini`、`LIB/<LCID>/Es00eb.sif` | `Setup.exe` 的版本资源标为 EPSON Scan Setup 1.9.0.0。INI 指定型号代码后缀 `EB`、默认语言目录 `0809` 和 SIF 路径模板。SIF 记录安装路径、快捷方式、INF 注册与注册表值。 |
| `ESEB.INF`、`eseb.cat` | Windows PnP 匹配、STI/WIA 安装规则和 INF 引用的安全目录文件。 |
| `EsCore.cab` | Epson Scan 启动程序、UI、设备与扫描组件、图像处理和文件格式插件。 |
| `PerV550.cab` | V550 的 TWAIN 数据源 `PerV550.ds`、`ES00EB.idx/.dti/.hrd`、两份 ICC 配置。SIF 将 `ES00EB.hrd` 注册为型号 `ES00EB` 的 Hardware File。 |
| `ModUsd.cab` | 各架构的 WIA 模块和命令解释器，以及共用固件文件 `esfweb.bin`。 |
| `ModExt.cab`、`EsNet.cab`、`LIB/ESCSVC.cab` | 扩展模块、网络组件及设置工具、两种架构的服务程序。包内有网络模块，V550 的设备声明为 USB。 |
| `ResLang.cab`、`ResNet.cab`、`LIB/<LCID>/` | 语言资源、帮助、许可与安装配置。各语言 CAB 独立保存。 |

## Windows 驱动结构

`ESEB.INF` 的设备类为 `Image`，五个安装节均匹配 `USB\VID_04B8&PID_013B`。安装节及其服务节通过 `Include=sti.inf` 继承 Windows 的 `STI.USBSection` 和 `STI.USBSection.Services`。安装包和全部 CAB 成员中没有 `.sys` 文件。实际加载的系统驱动文件名有待本机或测试机的 PnP 记录确认。[Microsoft WIA 驱动文档](https://learn.microsoft.com/en-us/windows-hardware/drivers/image/windows-image-acquisition-drivers)

| INF 安装节 | WIA 用户态模块 | `ExtCmdModule` |
| --- | --- | --- |
| `ES00EB_NTx86_51` | `eswiaud.dll` | `EsintEB.dll` |
| `ES00EB_NTx64_52` | `esxwiaud.dll` | `EsxuinEB.dll` |
| `ES00EB_NTx86_60` | `esw2ud.dll` | `EsintEB.dll` |
| `ES00EB_NTx64_60` | `esxw2ud.dll` | `EsxuinEB.dll` |
| `ES00EB_NTarm64_100` | `esaw2ud.dll` | `EsauinEB.dll` |

各节均声明 `ExtBinModule="esfweb.bin"`。REA 确认 x64 和 ARM64 WIA 模块均导入 `wiaservc.dll`、导出 `DllGetClassObject`，和 INF 的 COM 注册相符。x64 安装节还通过 `ESDDINTP.x64.Files` 将 x86 的 `EsintEB.dll` 复制到 `SysWOW64`。

### x64 WIA 调用关系

1. `esxw2ud.dll!0x18002ba50`（日志名 `CWIADriver::Initialize`）调用 `0x180034710` 查询扫描仪的注册表配置，读取 `ModelCode`、`TwainDS`、`ExtCmdModule` 和 `ExtBinModule` 等值，并以 `CreateFileW` 打开设备路径。
2. `0x1800350d0` 在固件文件名存在时请求设备状态。满足状态判断后调用 `0x1800329e0`，其日志名为 `CWIADriver::DownLoadFirmware`。该函数打开固件文件，读取并跨过最前面的 256 字节，取其后的数据，计算单字节加和并写入传输缓冲区的最后一字节，再分块传输并检查设备应答。包内 `esfweb.bin` 总长 65,793 字节，开头四字节为 ASCII `EDLA`，偏移 `0x100` 后余 65,537 字节，与函数限制一致。尚无证据确认此传输写入设备的哪类存储。
3. 初始化代码继续调用 `0x180034f30`，由 `0x18001e090` 动态加载命令解释器，解析 `INTInit`、可选 `INTInitEx`、`INTRead`、`INTWrite`。随包 x64 `EsxuinEB.dll` 导出 `INTInit`，因此对应分支将 `0x18001e450` 和 `0x18001e720` 作为读写回调传入。这两个回调使用同一设备句柄调用带 OVERLAPPED 的 `ReadFile` 和 `WriteFile`。WIA 模块中的 `DeviceIoControl` 路径另见 `0x18001ddb0` 和 `0x180032290`。
4. `EsxuinEB.dll!INTInit`（`0x180013130`）保存两个 I/O 回调并创建解释器状态。`INTRead` 与 `INTWrite` 的 PE 导出共用地址 `0x180013230`，通过 `0x180013120` 进入同一个内部函数 `0x1800206c0`。证据 `ev_6ad348908890f206e46ddb8173e80a13c73da40b1e1f5a57e212aaf501fa9013`、`ev_35b1f530ded22c4dffcb80b16e53674215f451024c5b0329c6b9ba3aeeba0f04`、`ev_b3aff39b01cecd9e03ec2e113434e5877f081a10d156c0faab2789191b94a910`。

固件文件 SHA-256 为 `112667671c0c00c1b474901c0c945a5d50c26e817cf356698f8ccb361c32ee31`。上述调用证据为 `ev_43222fa5a78cce701194882f4b85e30d201bb26e1271001b95b3ad2365f71ffd`、`ev_e3a2a32801ec37e2535ef343b9ec16a4833fce1bbdbe074a47bc78815efab9d0`。x86 和 ARM64 本轮以 INF、PE 架构和导入导出为依据，尚未逐函数对照 x64 行为。

## Epson Scan 与 TWAIN

- `LIB/0809/Es00eb.sif` 将 Epson Scan 快捷方式与事件应用都指向 `Escndv.exe`，并声明 `%WINDIR%\twain_32\escndv`、其下的型号目录 `es00eb` 及 `essys`。
- `Escndv.exe!0x401260` 在程序所在目录枚举 `*.DS`，在 `ESSYS` 查找 `*.idx`，并构造 Epson Scan 的型号注册表路径。`0x404930` 调用 `0x403f10`，按型号子目录及程序目录查找并加载 `ESUI.DLL`，先查找 `UIEntryFromExeW`，再查找 `UIEntryFromExe`，然后通过取得的指针调用。另一个分支 `0x40a800` / `0x40aa70` 会从系统目录加载 `STI.DLL` 并解析 `StiCreateInstanceW`。证据 `ev_957b67812c770874126e6c0c1fb028e0de93aa2175ce14ce82092272f5fa4cbe`、`ev_5f5aa073eb97216f51a02c5201ce90faa07845266500c106f64e87e18c714a63`、`ev_adcc1795c085a64b9de594dc2383533837cf93c97daa88b9a5736fd72f45a065`。
- `Esui.dll` 导出的 `UIEntryFromExe`（`0x1008ae90`）先调用 `0x1008abd0` 加载 `EsciRes.dll` 和 `EsRes.dll`，成功后创建 UI 对象，经 `0x1007b8f0` 和 `0x1007b790` 执行初始化与后续调用，并在返回前清理。证据 `ev_ddce72a9b212ac60f298d473ac6ea5122c71675d20cbd9b14a9ffbeb0497d125`、`ev_2538edf29c66d9ea555c0fadd89c7feb8e036cc342efbc8e846990256a1993f7`。
- `PerV550.ds` 是 x86 PE，导出 `DS_Entry`（`0x100020b0`）。其中一条分支经 `0x10001fd0` 到 `0x10001a20` 加载 `EsDSCl.dll`，由 `0x10001460` 解析 `DSCtl_Init` 和 `DS_Entry`。REA 核对了 `EsDSCl.dll` 的两个实际导出，地址分别为 `0x100012e0`、`0x100016b0`。证据 `ev_e4d9bc65afa726f57700821fb02a2f1b7dd2f06d7d138072774caba75e141f03`、`ev_63a2973c60d4da45244487752aee80e8d89d7b269606f9b5c2a1a36702169484`、`ev_f13823290c621e11cada6040adeb4f83a0a4217d902cbced2f7967cf9a619ea9`。
- `EsDSCl.dll!DS_Entry` 的一条分支经 `0x10001360` 加载 `EsTWPMG.dll` 并解析 `DS_Entry`，再经 `0x10001330` 解析 `DS_Initialize`。它也有一条经 `0x10001440` 加载 `ESUI.DLL` 并解析 `UIConnectUI` 的路径。`EsTWPMG.dll!0x1002aa00` 加载 `EsScnCl.dll` 并解析 `SIQueryInterface`。证据 `ev_79e20751503e7123f92a235002c7e8e6b55ce6cc1c67d9dbe96e6cd246ab7d62`、`ev_a54e9c30221e83dbb1f4b26d1a59bb6cfd6a07b0436e9a257a4a9e268dc2f075`、`ev_9779d1433b553a5d4c6023e24be7452d0f9f047a385a90502b4bd2857643ea54`。
- `EsScnCl.dll` 导出 `SIQueryInterface`（`0x10038d80`），在 `0x10005fc0` 和 `0x100077c0` 加载 `EsDevCl.dll`，后者还解析 `PMQueryInterface`（`EsDevCl.dll!0x10012720`）。证据 `ev_e60b5e967814e8c94c70fc2300728cc0b393513cdf6c9a21a19648aa4e56e3ad`、`ev_be67f4ac21e260ef6b4d18eea0ff0f7e97970d24931a5e479a1de6baa010acf1`。
- `EsDevCl.dll` 在 `0x10002a80` 和 `0x1000f220` 加载 `EsDevIF.dll`，动态解析 `DDInit`、`DDOpen`、`DDRead`、`DDWrite` 等导出。在 `0x10012880` 读取 `Hardware File` 注册表值，与 SIF 注册 `ES00EB.hrd` 的配置相符。证据 `ev_ca9cc971943a2438af09737c5b8202dadf07dcbb40b839b600a0e44852ec4ed9`。
- `EsDevIF.dll` 的 `DDOpen`（`0x1000b4d0`）会按配置选择传输对象，`DDRead` / `DDWrite`（`0x1000b510` / `0x1000b540`）通过该对象的虚表转发。该 DLL 在 `0x10008c30` 和 `0x10009180` 构造 `Scanner` 设备路径，通过 `CreateFileA` 和 `DeviceIoControl` 枚举或探测设备，也导入 `WSOCK32.dll`。V550 实际选择的传输对象待验证。证据 `ev_4a7e38c4b6e811cd30c95b497dae5200506cf700b7bae6f162280987a0c9d569`、`ev_66839b6368748ae03561057faf2060712f77da1f6cf1496dbc48cde9c197d593`。

## 证据与复核

- REA 证据包包括 [安装包](../../.agent-work/analysis/rea-installer.json)、[Epson Scan 与模块表](../../.agent-work/analysis/rea-epson-scan.json)、[Epson Scan UI](../../.agent-work/analysis/rea-epson-scan-ui.json)、[V550 TWAIN 数据源](../../.agent-work/analysis/rea-twain.json)、[TWAIN 数据源控制](../../.agent-work/analysis/rea-twain-source-control.json)、[TWAIN 协议管理](../../.agent-work/analysis/rea-twain-protocol-manager.json)、[扫描组件](../../.agent-work/analysis/rea-scan-core.json)、[设备控制](../../.agent-work/analysis/rea-device-control.json)、[设备接口](../../.agent-work/analysis/rea-device-interface.json)、[x64 WIA](../../.agent-work/analysis/rea-wia-x64.json)和 [x64 命令解释器](../../.agent-work/analysis/rea-interpreter-x64.json)。按上文证据 ID 查找 `records`，可复核函数地址、反编译、交叉引用、导入和导出。
- 安装包可用 `python -m zipfile -l .\V550_EScan_3924_AM.exe` 复核清单，使用 Python `ZipFile.testzip()` 复核 ZIP CRC，用 `7z t` 测试 CAB，再用 `7z l -slt` 比对成员名称和大小。复核 SHA-256 时按清单中的相对路径读取文件。
- 已复查原包 SHA-256。静态分析产物和解包副本均位于本项目；归档时保留原包，可从原包重新提取。此子项目使用独立 Git 仓库。上级仓库通过 `firmware.program` 忽略规则保持隔离。
- 已通过 PnP 与 WIA 枚举本机的 V550，设备使用 `eseb.inf` 1.1.0.0 和系统 `usbscan` 服务。WIA 空台预览的采集与分段时序见[预览专项](preview-review.md)。原生 TWAIN 实机时序、正式扫描、固件载入过程和 `ES00EB.hrd/.idx/.dti` 字段仍待验证。
