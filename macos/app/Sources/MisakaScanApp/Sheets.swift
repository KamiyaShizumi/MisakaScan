import AppKit
import MisakaScannerKit
import SwiftUI

struct SaveSettingsSheet: View {
    @Binding var settings: ScanSettings
    let zhCN: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Classic white header strip with left cobalt accent stripe
            HStack(spacing: 10) {
                Rectangle()
                    .fill(MisakaPalette.brandCobalt)
                    .frame(width: 4, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(zhCN ? "文件保存设置" : "File Save Settings")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MisakaPalette.textPrimary)
                    Text(zhCN ? "固定 5 种格式顺序，保留实际返回像素与 DPI" : "Fixed 5-format order with actual decoded dimensions and DPI")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MisakaPalette.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.white)
            .overlay(alignment: .bottom) { MisakaEtchedDivider() }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    MisakaSectionHeader(title: zhCN ? "图像格式" : "Image Format")

                    HStack {
                        Text(zhCN ? "类型:" : "Format:")
                            .font(.system(size: 11.5))
                            .frame(width: 78, alignment: .leading)
                        Picker(zhCN ? "图像格式" : "Image Format", selection: $settings.saveFormat) {
                            ForEach(SaveFormat.allCases) { fmt in
                                Text(fmt.displayName).tag(fmt)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    }

                    if settings.saveFormat == .tiff {
                        HStack {
                            Text(zhCN ? "TIFF 压缩:" : "Compression:")
                                .font(.system(size: 11.5))
                                .frame(width: 78, alignment: .leading)
                            Picker(zhCN ? "TIFF 压缩" : "TIFF Compression", selection: $settings.tiffCompression) {
                                ForEach(TiffCompressionOption.allCases) { opt in
                                    Text(opt.label(zh: zhCN)).tag(opt)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                        }
                    } else if settings.saveFormat == .jpeg {
                        HStack {
                            Text(zhCN ? "JPEG 质量:" : "Quality:")
                                .font(.system(size: 11.5))
                                .frame(width: 78, alignment: .leading)
                            Slider(value: $settings.jpegQuality, in: 0.5...1.0)
                                .controlSize(.small)
                            MisakaNumericBox(text: "\(Int(settings.jpegQuality * 100))%", width: 46, height: 21)
                        }
                    } else if settings.saveFormat == .png {
                        Text(zhCN
                             ? "PNG 使用原生无损编码，保留 DPI 与兼容 ICC 色彩配置。"
                             : "PNG uses native lossless encoding, preserving DPI and compatible ICC profiles.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(MisakaPalette.textSecondary)
                            .padding(.leading, 82)
                    }
                }
                .padding(10)
                .background(Color.white)
                .overlay(Rectangle().stroke(MisakaPalette.sectionRuleDark, lineWidth: 1))

                VStack(alignment: .leading, spacing: 8) {
                    MisakaSectionHeader(title: zhCN ? "位置与文件名" : "Location & Filename")

                    HStack {
                        Text(zhCN ? "前缀:" : "Prefix:")
                            .font(.system(size: 11.5))
                            .frame(width: 78, alignment: .leading)
                        TextField("", text: $settings.filenamePrefix)
                            .textFieldStyle(.squareBorder)
                            .font(.system(size: 11.5))
                    }

                    HStack {
                        Toggle(zhCN ? "使用连续编号命名（-001, -002）" : "Use sequential counter (-001, -002)", isOn: $settings.useSequentialCounter)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11.5))
                        Spacer()
                        if settings.useSequentialCounter {
                            Stepper(value: $settings.sequentialCounter, in: 1...9999) {
                                Text(String(format: "#%03d", settings.sequentialCounter))
                                    .font(.system(size: 11, design: .monospaced))
                            }
                            .controlSize(.small)
                        }
                    }

                    let safePreviewPrefix = ScanSettings.sanitizedFilenamePrefix(settings.filenamePrefix)
                    let previewSuffix = settings.useSequentialCounter
                        ? String(format: "-%03d", max(1, settings.sequentialCounter))
                        : "-<timestamp>"
                    Text((zhCN ? "示例: " : "Sample: ") + "\(safePreviewPrefix)\(previewSuffix).\(settings.saveFormat.fileExtension)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MisakaPalette.textSecondary)

                    HStack {
                        Text(zhCN ? "保存目录:" : "Folder:")
                            .font(.system(size: 11.5))
                            .frame(width: 78, alignment: .leading)
                        TextField("", text: $settings.outputFolderPath)
                            .textFieldStyle(.squareBorder)
                            .font(.system(size: 11))
                        Button(zhCN ? "浏览..." : "Choose...") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            if panel.runModal() == .OK, let url = panel.url {
                                settings.outputFolderPath = url.path
                            }
                        }
                        .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 22))
                    }

                    Toggle(zhCN ? "允许覆盖同名文件" : "Overwrite existing files", isOn: $settings.overwriteExisting)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11.5))
                }
                .padding(10)
                .background(Color.white)
                .overlay(Rectangle().stroke(MisakaPalette.sectionRuleDark, lineWidth: 1))

                Spacer(minLength: 4)

                HStack {
                    Spacer()
                    Button(zhCN ? "确定" : "OK") { dismiss() }
                        .buttonStyle(MisakaClassicButtonStyle(isPrimary: true, minHeight: 26))
                        .keyboardShortcut(.defaultAction)
                        .frame(width: 96)
                }
            }
            .padding(14)
        }
        .frame(width: 500, height: 420)
        .background(MisakaPalette.windowBg)
        .preferredColorScheme(.light)
    }
}

struct ConfigurationSheet: View {
    private enum ConfigTab: Int {
        case preview = 0
        case diagnostics = 1
    }

    @ObservedObject var scanner: ScannerManager
    @Binding var settings: ScanSettings
    let zhCN: Bool
    @Environment(\.dismiss) private var dismiss
    @MisakaViewState private var activeTab: ConfigTab = .preview
    @MisakaViewState private var probeJSON: String = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Rectangle()
                    .fill(MisakaPalette.brandCobalt)
                    .frame(width: 4, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(zhCN ? "配置" : "Configuration")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(MisakaPalette.textPrimary)
                    Text(zhCN ? "预览、ICA 传输与只读 USB 诊断" : "Preview, ICA transfer, and read-only USB diagnostics")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MisakaPalette.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.white)
            .overlay(alignment: .bottom) { MisakaEtchedDivider() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 2) {
                    configTabButton(title: zhCN ? "预览" : "Preview", tab: .preview)
                    configTabButton(title: zhCN ? "设备诊断" : "Diagnostics", tab: .diagnostics)
                    Spacer()
                }
                .padding(.top, 10)
                .padding(.horizontal, 14)

                VStack(alignment: .leading, spacing: 12) {
                    if activeTab == .preview {
                        previewTabBody
                    } else {
                        diagnosticsTabBody
                    }
                    Spacer()
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.white)
                .overlay(Rectangle().stroke(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0), lineWidth: 1))
                .padding(.horizontal, 14)

                HStack {
                    Spacer()
                    Button(zhCN ? "关闭" : "Close") { dismiss() }
                        .buttonStyle(MisakaClassicButtonStyle(isPrimary: true, minHeight: 26))
                        .keyboardShortcut(.defaultAction)
                        .frame(width: 96)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .frame(width: 560, height: 430)
        .background(MisakaPalette.windowBg)
        .preferredColorScheme(.light)
    }

    private func configTabButton(title: String, tab: ConfigTab) -> some View {
        let active = activeTab == tab
        return Button {
            activeTab = tab
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .medium : .regular))
                .foregroundStyle(MisakaPalette.textPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(active ? Color.white : MisakaPalette.tabInactiveBg)
                .overlay(alignment: .top) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(height: 1)
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(width: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private var previewTabBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            MisakaSectionHeader(title: zhCN ? "预览与扩展功能" : "Preview & Experimental")
            Text(zhCN
                 ? "仅保留平板反射扫描选项。Extra-Exposure 分块拼接规划位于此处。"
                 : "Flatbed reflective mode only. Extra-Exposure tile planning is shown below.")
                .font(.system(size: 11))
                .foregroundStyle(MisakaPalette.textSecondary)

            HStack {
                Text(zhCN ? "默认预扫描 DPI:" : "Default Prescan DPI:")
                    .font(.system(size: 11.5))
                    .frame(width: 120, alignment: .leading)
                Picker(zhCN ? "默认预扫描 DPI" : "Default Prescan DPI", selection: $settings.previewDPI) {
                    ForEach(MisakaConstants.previewDPITiers, id: \.self) { dpi in
                        Text("\(dpi) DPI").tag(dpi)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 120)
                Spacer()
            }

            Toggle(zhCN ? "高质量预览（较慢）" : "High-quality preview (slower)", isOn: $settings.highQualityPreview)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))

            let tilePlan = CoreBridge.planTiles(
                x: 0, y: 0,
                width: MisakaConstants.bedWidthInches,
                height: MisakaConstants.bedHeightInches,
                dpi: settings.dpi
            )
            let maxRow = (tilePlan.map(\.row).max() ?? 0) + 1
            let maxCol = (tilePlan.map(\.col).max() ?? 0) + 1
            HStack(spacing: 8) {
                if let icon = MisakaAssetLoader.loadToolbarIcon(named: "extra-exposure") {
                    Image(nsImage: icon)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 18, height: 18)
                }
                Text(zhCN
                     ? "Extra-Exposure 全床规划（\(settings.dpi) DPI）: \(tilePlan.count) 块（\(maxRow) x \(maxCol) 网格）"
                     : "Extra-Exposure full-bed plan (\(settings.dpi) DPI): \(tilePlan.count) tile(s) (\(maxRow) x \(maxCol))")
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textPrimary)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MisakaPalette.windowBg)
            .overlay(Rectangle().stroke(MisakaPalette.sectionRuleDark, lineWidth: 1))

            MisakaSectionHeader(title: zhCN ? "ImageCaptureCore 传输设置" : "ImageCaptureCore Transfer")

            HStack {
                Text(zhCN ? "传输模式:" : "Transfer Mode:")
                    .font(.system(size: 11.5))
                    .frame(width: 120, alignment: .leading)
                Picker(zhCN ? "传输模式" : "Transfer Mode", selection: $settings.icaTransferMode) {
                    ForEach(ICATransferModePreference.allCases) { mode in
                        Text(mode.label(zh: zhCN)).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            HStack {
                Circle()
                    .fill(scanner.icaSessionOpen ? MisakaPalette.readyGreen : MisakaPalette.textMuted)
                    .frame(width: 8, height: 8)
                Text(scanner.icaSessionOpen
                     ? (zhCN ? "ICA 会话已打开" : "ICA session open")
                     : (zhCN ? "ICA 会话未打开" : "ICA session closed"))
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textSecondary)
                Spacer()
                Button(zhCN ? "关闭 ICA 会话" : "Close ICA Session") {
                    scanner.closeICASession(zhCN: zhCN)
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 22))
                .disabled(!scanner.icaSessionOpen || scanner.isBusy)
            }
        }
    }

    private var diagnosticsTabBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            MisakaSectionHeader(title: zhCN ? "USB 04B8:013B 只读诊断" : "USB 04B8:013B Read-Only Diagnostics")
            Text(zhCN
                 ? "不安装原厂驱动、不修改固件、不降低系统安全性。"
                 : "No vendor driver install, no firmware modification, no reduced system security.")
                .font(.system(size: 11))
                .foregroundStyle(MisakaPalette.textSecondary)
            Button(zhCN ? "执行只读 USB 探测（ESC 0x03）" : "Run Read-Only USB Probe (ESC 0x03)") {
                let transport = scanner.usbTransport
                Task.detached(priority: .userInitiated) {
                    let report = transport.probe()
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let text = (try? encoder.encode(report)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
                    await MainActor.run {
                        probeJSON = text
                    }
                }
            }
            .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))
            ScrollView {
                Text(probeJSON.isEmpty ? (zhCN ? "尚未执行探测" : "Not probed yet") : probeJSON)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(height: 175)
            .padding(8)
            .background(MisakaPalette.windowBg)
            .overlay(Rectangle().stroke(MisakaPalette.controlBorder, lineWidth: 1))
        }
    }
}

struct AboutSheet: View {
    let flower: FlowerThemeInfo
    let zhCN: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            MisakaSplashGraphicView(flower: flower, zhCN: zhCN)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(MisakaConstants.productName) 0.9.0")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(MisakaPalette.textPrimary)
                    Spacer()
                    Text("Core v\(CoreBridge.version())")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(MisakaPalette.textSecondary)
                }

                Text(zhCN
                     ? "维护者: \(MisakaConstants.maintainer)   启动花卉: \(flower.nameZh)"
                     : "Maintainer: \(MisakaConstants.maintainer)   Theme: \(flower.nameEn)")
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textSecondary)

                MisakaEtchedDivider()

                Text(zhCN
                     ? "MIT 许可仅覆盖原创修改与新增代码。Epson 商标与专有组件归精工爱普生株式会社所有。本 macOS 版本仅通过 Apple ImageCaptureCore / ImageIO 公共接口通信。"
                     : "MIT License applies only to original modifications and new code. Epson trademarks and proprietary components belong to Seiko Epson Corporation. This macOS build uses public Apple ImageCaptureCore / ImageIO APIs only.")
                    .font(.system(size: 10))
                    .foregroundStyle(MisakaPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Spacer()
                    Button(zhCN ? "确定" : "OK") { dismiss() }
                        .buttonStyle(MisakaClassicButtonStyle(isPrimary: true, minHeight: 26))
                        .keyboardShortcut(.defaultAction)
                        .frame(width: 96)
                }
                .padding(.top, 4)
            }
            .padding(14)
            .background(MisakaPalette.windowBg)
        }
        .frame(width: 480, height: 360)
        .background(MisakaPalette.windowBg)
        .preferredColorScheme(.light)
    }
}
