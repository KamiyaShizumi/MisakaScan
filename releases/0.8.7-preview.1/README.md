# MISAKA Scan TWAIN 工具 v0.8.7-preview.1

面向 Epson Perfection V550 Photo 的独立命令行预览。Windows 需安装 V550 的 x86 TWAIN 数据源与 .NET Framework 4.x，并提供 Python 3.13。桌面程序的稳定安装版为 [v0.8.6](https://github.com/KamiyaShizumi/MisakaScan/releases/tag/v0.8.6)。

## 更新

- 批量写入连续 TWAIN 行带，保留带行填充的转存路径。同输入 48 MiB 回放中位耗时从 120.1 ms 降至 24.1 ms，输出 SHA-256 一致。
- 首条行带失败时重置待传输状态，后续行带失败及取消按 TWAIN 状态结束传输。TIFF 保存取消后可回收卡住的采集进程。
- README 加入花卉画廊和开发导航，GitHub 提供问题与功能建议表单。许可范围见 `NOTICE.md`。

## 运行

完整解压 ZIP 后，关闭当前扫描程序，在解压目录执行。下例采集半英寸见方的 300 DPI、24 位反射图像。

```powershell
& .\.agent-work\output\TwainV550.exe capabilities
python -B .\scripts\scan_tiff.py .\.agent-work\output\sample.tiff 300 24 0 0 0.5 0.5
```

输出路径位于解压目录的 `.agent-work/output/`，文件名应为该目录中的新文件名。驱动使用系统上已安装的 V550 数据源。

## 校验与重建

发布附件的 `SHA256SUMS.txt` 校验 ZIP 与 `manifest.json`，清单同时记录 ZIP 成员的 SHA-256。包内保留了两个 C# 源文件和 TIFF 脚本。可从解压目录用相同的 x86 .NET Framework 工具链重新编译采集器。

```powershell
& "$env:windir\Microsoft.NET\Framework\v4.0.30319\csc.exe" /nologo /optimize+ /platform:x86 /target:exe /reference:System.Windows.Forms.dll /reference:System.Web.Extensions.dll /out:.agent-work/output/TwainV550.exe scripts/TwainV550.cs scripts/TwainTransfer.cs
```

300 和 600 DPI 的实机采集记录及故障回放范围见 [V550 传输审计](https://github.com/KamiyaShizumi/MisakaScan/blob/main/docs/engineering/v550-transfer-audit.md)。
