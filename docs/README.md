# 项目目录

| 位置 | 用途 |
| --- | --- |
| [`README.md`](../README.md) / [`README.en.md`](../README.en.md) | 中英文项目入口、安装说明、机型支持与构建命令。 |
| [`.github/`](../.github/) | GitHub Issue 模板与仓库界面配置。 |
| [0.9.0 版本说明](release-0.9.0.md) | macOS 正式构建、验收范围和 Windows 状态。 |
| [`docs/HANDOFF.md`](HANDOFF.md) | 本机构建输入、验证证据和接手续记。 |
| [`docs/macos/`](macos/) / [`macos/`](../macos/) | macOS Apple Silicon 隔离适配源码、架构研究、构建测试手册与交接记录。 |
| [`docs/research/`](research/) | Epson V550 原厂组件、连接、预览和大幅采集研究。旧文档入口保留转链。 |
| [`docs/engineering/`](engineering/) | 当前代码审计、性能与故障回放。 |
| [`docs/epson-scan-customization.md`](epson-scan-customization.md) | 构建和修改记录。各版本的源说明沿用 `docs/release-<版本>.md`，供安装器构建读取。 |
| [`scripts/`](../scripts/) | Windows 构建入口、采集工具与 PNG 等编码实现。原有命令和文件名供历史文档与工具继续引用。 |
| [`scripts/patches/`](../scripts/patches/) | 构建入口加载的 PE 资源、扫描模式、预览和编码内部补丁。 |
| [`tests/`](../tests/) | Python 与原有 x86 测试入口。新增的原生 TWAIN 回放放在 `tests/native/`。 |
| [`assets/`](../assets/) | 现用界面素材、历史母稿与配对审阅资料。 |
| [`releases/`](../releases/) | 历史安装件、版本说明和校验清单。 |
| `V550_EScan_3924_AM.exe` | 本机原厂构建输入，保留原始路径与文件。 |
| `.agent-work/` | 本机构建、解包副本、测试输出及发布回执。 |

[许可证](../LICENSE) / [版权与第三方声明（中文）](../NOTICE.md) / [Copyright & Third-Party Notices (English)](../NOTICE.en.md)
