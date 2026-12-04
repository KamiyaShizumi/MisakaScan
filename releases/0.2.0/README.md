# Misaka Scan 0.2.0

基于 Epson Scan 3.9.2.4 修改。此版本增加 Extra-Exposure 和扩展单次扫描的原生菜单入口，并随包提供其采集组件、图像处理模块和私有运行时。

## 使用

1. 将此版本的完整目录放入独立 Windows 虚拟机，创建快照，然后运行 `setup/Setup.exe`。原版安装机制仍使用系统的 Epson Scan 路径和注册表，已有原版的宿主机请使用独立虚拟机。
2. 将此版本的 `MisakaScanTools` 文件夹完整复制到 Misaka Scan 的 `escndv.exe` 同一目录。默认位置为 `%WINDIR%\twain_32\escndv\MisakaScanTools`。保持目录名称及内部结构。
3. 打开 Misaka Scan 的预览窗口，通过标题栏左上角菜单或 Alt+空格选择 `Extra-Exposure...` 或 `Extended Single Scan (Experimental)...`。打开的采集面板会先要求全幅预览和一个选区。必要时关闭原生扫描对话框，释放设备后再在采集面板中开始扫描。
4. 输出和可恢复任务默认保存在 `%LOCALAPPDATA%\Misaka Scan\Scans`。Extra-Exposure 可在采集面板的「扫描」菜单继续任务和重扫单块。回退可还原安装前快照。

## 版本范围

- Extra-Exposure 支持网格、逐块 DPI 和区域、重叠、三种融合方式、低纹理回退、手动偏移、取消和继续任务。V550 实机测得混合 DPI 四块自动匹配及 2400 DPI 两块按扫描台坐标拼接。当前输出为每通道 8 位 RGB。
- 扩展单次扫描是实验功能，采用 24 位 RGB 的单次反射扫描。已实测 2400 DPI、4 × 5 英寸、9600 × 12000 的 BigTIFF。更大选区、48 位及透射功能待验证。
- 保留 0.1.0 的原生逐行预览、窗口恢复、无损 TIFF 和开屏。原生菜单与 DLL 指令回放已验证，打包私有运行时已验证加载。整套软件在 Windows 客体上的安装和端到端运行尚待验收。

`manifest.json` 中的 `files` 和 `scan_tools` 分别校验安装目录和运行组件。私有 Python 运行时及依赖的许可证随对应文件分发。
