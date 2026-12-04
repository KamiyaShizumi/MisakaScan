# MISAKA Scan 0.8.5 自审计

## 分辨率、显示与采集

按 Apple HIG 的布局适配要求核对窗口缩放与内容边界，区分显示缩放和扫描输出的 DPI。保持现用位图尺寸和版式。开屏为 480 × 200，主页面头图为 380 × 48。以 Windows 加载的最终 DLL 回放验证六个开屏资源、Digital ICE、11 套成组轮换和五种保存格式。旧平板反射设置中的 600 DPI 通过原生恢复回放。PNG 以不同的水平与垂直分辨率验证，五种像素格式均保留像素和适用 ICC 配置。[Apple HIG 布局指南](https://developer.apple.com/design/human-interface-guidelines/layout)

## 资源占用与编码

422 项资源逐字节校验一致。资源 DLL 减少 663,552 字节，Setup 减少 17,408 字节。PNG 的文件写入缓冲由 64 KiB 减到 4 KiB。16 位 PNG 在同一次遍历完成字节序转换和 Sub 滤波。

## Defender

2026-12-05 的事件 1116 和 1117 均指向一次性 PowerShell 回归命令的 `CmdLine`。将 Python 静态检查、原生回放和安装包验证作为独立步骤，分别保存退出状态并与事件日志对照。若遇到安装文件或测试 EXE 告警，先按日志核对对象，暂停运行该对象并复核构建来源及哈希。[Microsoft Defender 事件说明](https://learn.microsoft.com/en-us/defender-endpoint/troubleshoot-microsoft-defender-antivirus)

相同的 5100 × 7020、48 位带状样本重复编码，0.8.4 和 0.8.5 的 PNG SHA-256 一致。整段编码计时受当时系统负载影响，未验证到整体提速。安装包在本机完成升级，11 项安装后校验通过。安装、重复升级和校验失败回退均在副本通过。Python 回归通过 16 项。

升级前后的实机主窗口采集均未取得可核对的画面。设备管理枚举显示 V550 驱动已启动，WIA 采集入口未枚举到设备，未取得 300 DPI 实机样本。对于屏幕缩放与完整正式扫描，当前验收范围为组件回放。

0.8.5 发布目录的 Defender 定向扫描记录了 1000 和 1001 开始及完成事件，期间无新增检测。实时保护保持启用。
