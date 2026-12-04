# MISAKA Scan 交接

**2026-12-05**

## 接手入口

- 项目路径为 `firmware.program/scanner.epson.perfection.v550.photo`。在项目自己的 Git 仓库查看 `main`，以交接时的远端提交为起点。硬件目标为 Epson Perfection V550 Photo，USB `04B8:013B`。[私有 GitHub 仓库](https://github.com/KamiyaShizumi/MisakaScan)
- 当前功能版本为 0.8.6，源代码版本标签指向 `b0fda97`。目录迁移提交 `255e548` 将 `release/` 改为 `releases/`。Git 历史从 0.8.5 导入，早期版本标签指向归档提交。历史构建以各版附件与校验清单为准。
- 发布资料位于 `releases/<版本>/`。私有仓库已核对 17 个 Releases、51 个附件的大小和 SHA-256，最新版本为 `v0.8.6`。本机发布回执位于 `.agent-work/github-releases-20261205/github-receipt.json`。0.1.0 和 0.2.0 的目录式安装内容打为 ZIP，其余版本保留现有安装 EXE。0.8.5 有已知的启动回归，当前推荐 0.8.6。[GitHub Releases](https://github.com/KamiyaShizumi/MisakaScan/releases)

## 本机构建输入

| 必要文件 | SHA-256 |
| --- | --- |
| `V550_EScan_3924_AM.exe` | `63c54d7cc16ea62b159b35c807332c99d93914ce4d6ee6ea394812ffd42cb28d` |
| `assets/digital-ice-original-badge.bmp` | `7c5858d7999676a3be4f870573bea87e7ef689c62c21cfe56a448b7474c98cc5` |

两个文件保存在现有本机项目中，接手时可从同一工作区读取。换设备时先校验摘要，再按同样的相对路径放置。使用 Windows 上的 Python 3.13.3、Pillow 13.0.0、.NET Framework 4.x 编译工具与系统 Expand、MakeCab。Setup 为 x64，Epson 应用与原生回归夹具为 x86。[重建命令](../README.md#重建-v086)

本轮采用中央开发指引 2.1.0、Git 规范 2.0.0、交接规范 2.1.0 和共同美术规范 4.2.1。README 使用既有安装图标及已批准花卉素材。构建中间产物、设备样本和本机验收日志均保存在当前项目的 `.agent-work/`。

## 证据与继续工作

- 0.8.6 已在本机从 0.8.5 原地升级，11 个文件校验一致，用户现场确认启动。原生 DLL 加载回归和 PNG 像素、分辨率、ICC 回放均通过。[0.8.6 发布验收](../releases/0.8.6/README.md)
- 300 和 600 DPI 的 V550 反射样本已通过独立 TWAIN 采集，并送入当时安装的 PNG 编码器验证。完整界面的多档 Windows 显示缩放与长时间扫描仍可继续实机验收。[实机与组件测试记录](final-audit-0.8.5.md)
- 重新构建后，先运行 `python -B -m unittest discover -s tests -p "test_*.py"`，再用 x86 编译并运行 `tests/NativeCompactRelease.cs`。原生测试以从最终 CAB 取得的 DLL 为输入，用 Windows 原生加载方式验证 `Esui.dll` 和 `EsciRes.dll`，覆盖花卉轮换、开屏标志和保存格式。
- 若扩展到其他 Epson 机型，先核对该机型原厂安装包、TWAIN 数据源、设备标识和 ABI，再确认平板预览、取消、重试及正式扫描保存。README 的候选机型依据来自官方驱动版本，当前的 V550 安装包保持其设备范围。[机型兼容](../README.md#机型兼容)
