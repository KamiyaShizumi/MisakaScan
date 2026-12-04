# MISAKA Scan 0.8.6

修复 0.8.5 启动时 Windows 拒绝加载 `EsciRes.dll` 的问题，错误码为 `0xc000007b`。资源节恢复原有虚拟范围，磁盘上的重复资源仍合并保存。开屏、Digital ICE、配套花卉和 PNG 编码沿用此前设置。

## 验证

0.8.5 在 Windows x86 原生加载测试中返回 Win32 193。0.8.6 保留压缩前的资源节虚拟范围并通过同一测试，仍节省 648 KiB 磁盘空间。Windows PE 节要求按节对齐并连续排列。[Microsoft PE 格式说明](https://learn.microsoft.com/en-us/windows/win32/debug/pe-format)

从打包后的 CAB 回放确认六张开屏、11 套花卉轮换和五种保存格式。PNG 的五种像素格式通过像素、分辨率及 ICC 验证。项目副本中的原地升级和校验失败回退均通过。本机 11 个安装文件与清单一致，用户现场确认 0.8.6 启动。

## 安装与回退

关闭扫描程序后运行 `MISAKA-Scan-0.8.6-Setup.exe`。本机升级测试使用 0.8.5 的安装位置。需要完整回退时，可用 0.8.4 安装包原地恢复至故障前的版本。

## 重建

```powershell
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-086
python -B scripts/build-installer.py 0.8.6 Misaka-Scan-3.9.2.4-compact-086
```

发布验收使用 x86 `NativeCompactRelease` 测试。测试用 Windows 原生 DLL 加载方式打开 `Esui.dll` 和 `EsciRes.dll`，再检查资源与格式。
