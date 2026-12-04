# Epson Perfection V550 Photo

本目录保存 Epson Perfection V550 Photo（USB `04B8:013B`）的 Windows 驱动与 Epson Scan 3.9.2.4 安装包，以及本地静态分析资料。

| 路径 | 内容 |
| --- | --- |
| `V550_EScan_3924_AM.exe` | 原始安装包，保留在根目录 |
| [docs/epson-scan-requirements.md](docs/epson-scan-requirements.md) | Epson Scan 持续需求、实施状态和验收条件 |
| [docs/preview-review.md](docs/preview-review.md) | 预览操作、V550 空台实测、边框建议与原版调用证据 |
| [docs/reverse-engineering.md](docs/reverse-engineering.md) | 组件、调用关系、证据地址和待验证事项 |
| [docs/epson-scan-customization.md](docs/epson-scan-customization.md) | Epson Scan 测试版、重建方法、修改范围和 PNG 离线导出 |
| [docs/x64-large-scan.md](docs/x64-large-scan.md) | 64 位迁移、单次大图采集、WIA 实机能力和 BigTIFF 偏移验证 |
| [Misaka Scan 0.1.0](releases/0.1.0/README.md) | 首个修改版安装目录、SHA-256 清单与隔离使用说明 |
| [Misaka Scan 0.2.0](releases/0.2.0/README.md) | Extra-Exposure 和实验性单次扫描原生入口、安装目录及采集组件 |
| [Misaka Scan 0.3.0](releases/0.3.0/README.md) | 单文件 Setup.exe，内置应用、原厂签名驱动及扫描组件 |
| [Misaka Scan 0.4.0](releases/0.4.0/README.md) | 设置及扫描仪选择对话框的品牌修正 |
| [Misaka Scan 0.5.0](releases/0.5.0/README.md) | 主窗口头图、配置里的扫描入口和原生预览重绘 |
| [MISAKA Scan 0.6.0](releases/0.6.0/README.md) | 专业模式、原生预扫描命令、TIFF PackBits 和保留原厂驱动的原地更新 |
| [MISAKA Scan 0.8.0](releases/0.8.0/README.md) | 0.7.4 基础版新增正式扫描直存 PNG |
| [MISAKA Scan 0.8.1](releases/0.8.1/README.md) | 修正 PNG 扫描预检提前报错 |
| [MISAKA Scan 0.8.2](releases/0.8.2/README.md) | V550 仅提供平板反射扫描 |
| [MISAKA Scan 0.8.3](releases/0.8.3/README.md) | 五种原生保存格式、花卉顺序轮换及精简安装包 |
| [MISAKA Scan 0.8.4](releases/0.8.4/README.md) | 补全开屏 Digital ICE 标志并缩短启动等待 |
| [MISAKA Scan 0.8.5](releases/0.8.5/README.md) | 资源去重与 PNG 编码优化，已由 0.8.6 取代 |
| [MISAKA Scan 0.8.6](releases/0.8.6/README.md) | 修复启动时原生资源 DLL 无法加载 |
| [开屏与头图素材](assets/branding-review/2026-11-20/README.md) | 0.8.3 收录的 11 套配套花卉 |
| [docs/v550-connection-verification.md](docs/v550-connection-verification.md) | 0.3.0 安装后重新连接与 WIA、TWAIN 实机验证 |
| [原始开屏图编辑包](.agent-work/output/original-epson-scan-splash/epson-scan-original-splash.zip) | 原始资源 110–115，每张提供原尺寸 BMP 和无损 PNG |
| [.agent-work/analysis/inventory.json](.agent-work/analysis/inventory.json) | 安装包、158 个 ZIP 文件和 492 个 CAB 文件的路径、大小与 SHA-256 |
| `.agent-work/analysis/` | REA 导出的证据 |
| `.agent-work/extracted/package/` | 安装包中 ZIP 的成员，保持内部路径 |
| `.agent-work/extracted/cab/` | 66 个 CAB 的内容，每个 CAB 使用独立目录，保留语言变体及同名文件 |

原包 SHA-256 为 `63c54d7cc16ea62b159b35c807332c99d93914ce4d6ee6ea394812ffd42cb28d`。当前阶段使用 REA 做静态分析，并通过本机已安装的 WIA 驱动完成 V550 空台及实物采集。Misaka Scan 测试版的完整应用运行验收仍需独立 Windows 环境。

各阶段在 `releases/<版本号>/` 保存已校验的完整安装目录 `setup`、`manifest.json` 和独立版本说明。首版为 0.1.0，后续构建使用新版本目录，保留旧版本。需求文档持续记录组件实测与整套应用验收状态。
## Git 仓库和本机构建输入

仓库保存修改脚本、测试、获准采用的项目美术、版本说明及校验清单。构建需要使用本机留存的 Epson 原版安装包和 `assets/digital-ice-original-badge.bmp`。按上文 SHA-256 核对原版安装包，按目标版本说明执行构建。历史安装包、原厂组件、解包和验收输出保存在项目本机目录。

最新版本见 [MISAKA Scan 0.8.6](releases/0.8.6/README.md)。
