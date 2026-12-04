# Misaka Scan 0.3.0

运行同目录下的 `Setup.exe`。安装器内置 Epson Scan 3.9.2.4 安装目录、V550 原厂签名驱动及 0.2.0 的 Misaka Scan 修改。Epson 安装流程结束后自动验证主要程序文件，并安装 Extra-Exposure 和实验性单次扫描所需组件。

驱动 INF、CAT 及驱动 CAB 与原包一致。外层 `Setup.exe` 为本地构建，使用 Windows 管理员授权。可执行 `Setup.exe --extract <新目录>` 核对内置安装文件。`manifest.json` 记录安装器和解出的各文件 SHA-256。

如需恢复，先通过 Windows 应用管理卸载扫描软件，再用项目保存的 `V550_EScan_3924_AM.exe` 安装原版。若自动部署失败，原版安装包及备份驱动用于恢复。
