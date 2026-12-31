# MISAKA Scan 0.9.0

## macOS

面向 Apple Silicon 和 macOS 14 及更新版本，使用官方 Epson ICA 5.8.23 驱动。安装包采用临时签名，驱动由用户从 Epson 官方获取。安装步骤见[中文说明](../README.md#下载与安装)和[英文说明](../README.en.md#download-and-install)。

- 同名文件冲突时，TIFF、BMP、PNG、JPEG 和 PDF 都会提示具体文件名。重试沿用原编号，成功保存后才递增。
- 修复指定相对输出目录时的安装包校验错误。
- 本轮通过 42 项 Rust 测试、55 项 Swift 离线自测、8 张界面尺寸检查和安装器及应用的严格签名验证。安装器识别到系统中已有的官方 ICA 5.8.23。
- 用户验收的是 0.9.0-alpha.9。本次正式构建使用虚拟 V550 验证，实机扫描待验收。

## Windows

Windows 正式版构建目标为 0.9.0，待 Windows 原生环境编译、安装和回归验证。现有稳定安装版为 [0.8.6](../releases/0.8.6/README.md)。本次公开附件仅提供 macOS 安装器及校验信息。
