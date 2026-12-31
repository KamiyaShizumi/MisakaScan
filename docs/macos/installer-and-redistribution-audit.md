# macOS 单入口安装器与许可/再分发审计（0.9.0-alpha.5）

## 1. 设计目标

让 macOS 发行包解压后仅包含**一个可点击安装入口**：`Install MISAKA Scan.app`，提供与 Windows 安装器一致的一体化体验：

1. 自动检测系统已安装的官方 Epson ICA 5.8.23 驱动状态（bundle 版本、严格签名与 `TeamIdentifier=TXAEAV5RN4`、以及官方 receipt）。
2. 已安装并验证为官方 `5.8.23+` 时自动跳过驱动安装，直接安装 `MISAKA Scan.app`。
3. 未安装或检测到更旧的官方签名驱动时，若提供已通过 SHA-256 校验的未修改原版 `ESICA_5.8.23.dmg`，则只读挂载并校验 `.pkg` 签名，再调用 macOS 标准 `Installer.app`（`open -W -a Installer`），由用户亲自阅读许可协议并完成 macOS 管理员授权——**绝不绕过系统授权或 EULA**。
4. 检测到未知版本或签名异常驱动时**拒绝覆盖**，中止安装并回显原因。
5. 安装自身 `MISAKA Scan.app` 时采用暂存 + 备份原子替换，拷贝失败自动回滚旧版本。
6. 卸载仅移除 `/Applications/MISAKA Scan.app` 与 `~/Library/Application Support/MISAKA Scan/install-manifest.json`，**绝不删除共用官方 Epson ICA 驱动及其 receipt**。

## 2. 为什么选择 `Install MISAKA Scan.app` 而非 `productbuild` 分发 `.pkg`

| 对比项 | `productbuild` Distribution `.pkg` | 单入口 `Install MISAKA Scan.app`（本方案） |
| --- | --- | --- |
| 内嵌已签名官方 `.pkg` | 需要解包组件或重新打包签名，会破坏精工爱普生 `TXAEAV5RN4` 原厂签名，触及 Epson 许可第 3 条风险 | 原封不动保留 `ESICA_5.8.23.dmg` 字节流（SHA-256 前后一致校验），仅调用系统 `Installer.app` |
| 公开发布 vs 私人本地候选 | 难以在同一套流程下干净剥离原厂包 | `--mode public`（零 Epson 二进制）与 `--mode private-local`（明确标注 `private-local-only`）严格隔离 |
| 管理员授权与 EULA | 由外层统一处理，容易混淆自研与原厂许可 | 原厂驱动安装仍走官方 `Installer.app` 标准管理员密码与 EULA 确认弹窗 |
| 卸载安全 | 需手动维护复杂 `pkgutil` receipt 与共享依赖 | 独立 `install-manifest.json`，卸载恒保证 `preserve_official_ica_driver == true` |

## 3. 许可与再分发边界（Epson 5.8.23）

- **严格遵守 Epson ICA 5.8.23 安装许可第 3 条**：零逆向、零反编译、零反汇编、零解包修改、零重签名任何 Epson 专有驱动或应用。
- **公开授权未确认**：标准 Epson 软件许可不允许未经授权的公开再分发。因此：
  - **`--mode public`（默认 / 可公开候选）**：不包含任何 Epson 二进制文件；缺失驱动时在同一入口内提供官方支持页下载链接与本地 `ESICA_5.8.23.dmg` 选择器，待用户从官方获取后继续安装。
  - **`--mode private-local --vendor-ica-dmg <path>`（仅限私人本地验收）**：构建时严格校验 `ESICA_5.8.23.dmg` 的 SHA-256 为 `3dee4cd767cb069e2dbe84397f91aebd12061a2181f517a59a28efa52ed0b1e2`，原封不动复制进 `Contents/Resources/Vendor/ESICA_5.8.23.dmg`，签名外层后再次校验 SHA-256 未变，`InstallerManifest.json` 与外层 `manifest.json` 明确写入 `"distribution": "private-local-only"`。**严禁对外发布该私人本地包。**

## 4. 驱动检测权威依据（源自 Basalt 实测 `30a-unchanged-official-driver.json`）

- 权威路径：`/Library/Image Capture/Devices/EPSON Scanner.app`
- 权威版本：`Contents/Info.plist` 中 `CFBundleShortVersionString` / `CFBundleVersion`（目标 `5.8.23`）
- 权威签名：`codesign --verify --deep --strict` 退出码 `0` 且 `TeamIdentifier=TXAEAV5RN4`
- 官方 receipt：`com.epson.pkg.EpsonScannerICADriver.arm`（注：receipt 内部版本号为 `1.0.0`，仅作辅助存在检查，**不得**单独用于版本号比对）
- 预期未修改官方 DMG SHA-256：`3dee4cd767cb069e2dbe84397f91aebd12061a2181f517a59a28efa52ed0b1e2`

## 5. 测试覆盖与待 Mac 实机评估矩阵

| 场景 | Rust `installer_plan.rs` | Swift `MisakaMacSelftest` Mock | Mac 实机评估状态 |
| --- | --- | --- | --- |
| 已安装官方 ICA 5.8.23 -> 跳过 | 已通过（unit test） | 已编写（`installer_skips_when_official_ica_5823_verified`） | 待 Mac 编译复测 |
| 未安装 + 校验通过官方 DMG -> 正常安装 + 后验 | 已通过（unit test） | 已编写（`installer_installs_official_ica_from_verified_dmg_and_app`） | 待 Mac 编译复测 |
| 未知/签名异常驱动 -> 拒绝覆盖 | 已通过（unit test） | 已编写（`installer_refuses_unknown_or_tampered_existing_driver`） | 待 Mac 编译复测 |
| 用户取消管理员/EULA -> 不误报成功 | 规则覆盖 | 已编写（`installer_handles_user_cancel_without_false_success`） | 待 Mac 编译复测 |
| 原厂驱动安装失败 -> 阻止安装 App | 规则覆盖 | 已编写（`installer_reports_driver_install_failure_and_blocks_app`） | 待 Mac 编译复测 |
| App 拷贝失败 -> 自动回滚旧版本 | — | 已编写（`installer_rolls_back_previous_app_on_copy_failure`） | 待 Mac 编译复测 |
| 卸载 App -> 保留共用官方 Epson ICA | 已通过（unit test） | 已编写（`installer_uninstall_preserves_shared_official_ica_driver`） | 待 Mac 编译复测 |
| 单入口 ZIP 结构校验 | `build-macos-installer.sh` 内置 Python 顶层断言 | — | 待 Mac 执行脚本验证 |

## 6. 执行与记录

- 主线实现与文档：Antigravity（Neon Extra High 规划 + Gemini Helium Medium 审计）。
- 现场独立验收代理：Laura 的 Dots 子代理（**不保留对话记录**）。
