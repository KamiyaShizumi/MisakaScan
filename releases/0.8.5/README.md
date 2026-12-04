# MISAKA Scan 0.8.5

**已由 0.8.6 取代。** 0.8.5 存在资源 DLL 原生加载失败的启动回归。请使用 [0.8.6](../0.8.6/README.md)。

本版合并了逐字节相同的开屏和图标资源。界面 DLL 仍使用原有资源编号，422 项资源的内容均保持一致。资源 DLL 从 4,374,528 字节缩小到 3,710,976 字节，节省 648 KiB。

PNG 编码缩小文件写入缓冲，并在一次遍历中完成 16 位样本的字节序转换与 Sub 滤波。五种 PNG 位深和通道组合继续保留像素、分辨率及适用的 ICC 配置。

## 重建与安装

使用项目内原版 Epson 3.9.2.4 安装包，在 Windows 运行以下命令。构建需要 Python、Pillow、Windows .NET Framework x86 和 x64 编译器，以及系统自带的 Expand 和 MakeCab。

```powershell
python -B scripts/build-epson-scan.py --basic --native-png --reflective-only --compact --startup-fixes --compact-resources --output-name Misaka-Scan-3.9.2.4-compact-085
python -B scripts/build-installer.py 0.8.5 Misaka-Scan-3.9.2.4-compact-085
```

关闭扫描程序后运行 `MISAKA-Scan-0.8.5-Setup.exe`。本机升级前备份会被替换的应用文件。回退时，先关闭扫描程序，再按备份中的相对路径还原这些文件。
