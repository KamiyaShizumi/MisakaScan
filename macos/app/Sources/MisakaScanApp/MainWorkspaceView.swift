import AppKit
import CoreGraphics
import MisakaScannerKit
import SwiftUI

private enum DocumentSizeUnit: String, CaseIterable, Identifiable {
    case mm
    case inches

    var id: String { rawValue }

    func label(zh: Bool) -> String {
        switch self {
        case .mm: return zh ? "毫米" : "mm"
        case .inches: return zh ? "英寸" : "in"
        }
    }
}

struct MainWorkspaceView: View {
    /// Windows 0.8.6 compact image-type dropdown order (highest depth first).
    private static let windowsDisplayOrder: [ScanPixelFormat] = [.rgb16, .rgb8, .gray16, .gray8, .gray1]

    @ObservedObject var scanner: ScannerManager
    @Binding var settings: ScanSettings
    @Binding var marquees: [ScanMarquee]
    @Binding var previewImage: CGImage?
    @Binding var previewSize: CGSize
    @Binding var detectedQuad: CoreBridge.DetectedDocument?
    @Binding var zoomScale: Double
    @Binding var zoomActualSize: Bool
    let flower: FlowerThemeInfo
    @Binding var zhCN: Bool

    let onOpenSaveSettings: () -> Void
    let onOpenConfiguration: () -> Void
    let onOpenAbout: () -> Void
    let onCloseWindow: () -> Void

    @MisakaViewState private var scanTask: Task<Void, Never>?
    @MisakaViewState private var previewCapture: CapturedImage?
    @MisakaViewState private var expandedCorners: [CGPoint] = []
    @MisakaViewState private var deskewedImage: CGImage?
    @MisakaViewState private var showDeskewedPreview: Bool = false
    @MisakaViewState private var dragStartCanvas: CGPoint?
    @MisakaViewState private var dragCurrentCanvas: CGPoint?
    @MisakaViewState private var previewRotationSteps: Int = 0
    @MisakaViewState private var previewTabMode: PreviewTabMode = .fullPreview
    @MisakaViewState private var imageTypeExpanded: Bool = true
    @MisakaViewState private var sizeUnit: DocumentSizeUnit = .mm
    @MisakaViewState private var hoverRGB: (Int, Int, Int)?

    init(
        scanner: ScannerManager,
        settings: Binding<ScanSettings>,
        marquees: Binding<[ScanMarquee]>,
        previewImage: Binding<CGImage?>,
        previewSize: Binding<CGSize>,
        detectedQuad: Binding<CoreBridge.DetectedDocument?>,
        zoomScale: Binding<Double>,
        zoomActualSize: Binding<Bool>,
        flower: FlowerThemeInfo,
        zhCN: Binding<Bool>,
        onOpenSaveSettings: @escaping () -> Void,
        onOpenConfiguration: @escaping () -> Void,
        onOpenAbout: @escaping () -> Void,
        onCloseWindow: @escaping () -> Void = {},
        initialPreviewCapture: CapturedImage? = nil,
        initialExpandedCorners: [CGPoint] = [],
        initialDeskewedImage: CGImage? = nil,
        initialHoverRGB: (Int, Int, Int)? = nil,
        initialTabMode: PreviewTabMode = .fullPreview
    ) {
        self.scanner = scanner
        self._settings = settings
        self._marquees = marquees
        self._previewImage = previewImage
        self._previewSize = previewSize
        self._detectedQuad = detectedQuad
        self._zoomScale = zoomScale
        self._zoomActualSize = zoomActualSize
        self.flower = flower
        self._zhCN = zhCN
        self.onOpenSaveSettings = onOpenSaveSettings
        self.onOpenConfiguration = onOpenConfiguration
        self.onOpenAbout = onOpenAbout
        self.onCloseWindow = onCloseWindow
        self._previewCapture = MisakaViewState(initialValue: initialPreviewCapture)
        self._expandedCorners = MisakaViewState(initialValue: initialExpandedCorners)
        self._deskewedImage = MisakaViewState(initialValue: initialDeskewedImage)
        self._hoverRGB = MisakaViewState(initialValue: initialHoverRGB)
        self._previewTabMode = MisakaViewState(initialValue: initialTabMode)
    }

    var body: some View {
        HStack(spacing: 0) {
            leftControlPanel
                .frame(width: 376)
                .background(MisakaPalette.windowBg)

            Rectangle()
                .fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0))
                .frame(width: 1)

            PreviewPaneView(
                scanner: scanner,
                settings: $settings,
                marquees: $marquees,
                previewImage: $previewImage,
                previewSize: $previewSize,
                detectedQuad: $detectedQuad,
                expandedCorners: $expandedCorners,
                deskewedImage: $deskewedImage,
                showDeskewedPreview: $showDeskewedPreview,
                zoomScale: $zoomScale,
                zoomActualSize: $zoomActualSize,
                zhCN: $zhCN,
                previewRotationSteps: $previewRotationSteps,
                tabMode: $previewTabMode,
                dragStartCanvas: $dragStartCanvas,
                dragCurrentCanvas: $dragCurrentCanvas,
                hoverRGB: $hoverRGB,
                previewCapture: previewCapture,
                onAddMarquee: addMarquee,
                onRemoveSelectedMarquees: removeSelectedMarquees,
                onSelectAllMarquees: {
                    for i in marquees.indices { marquees[i].selected = true }
                },
                onFullBedMarquee: {
                    marquees = [ScanMarquee()]
                },
                onSuggestBorder: runBorderDetection,
                onCommitDrag: commitDraggedMarquee,
                onOpenConfiguration: onOpenConfiguration,
                onOpenAbout: onOpenAbout
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(MisakaPalette.windowBg)
        .preferredColorScheme(.light)
    }

    // MARK: - Left Compact Control Panel (Windows 0.8.6 Compact Layout)

    private var leftControlPanel: some View {
        VStack(spacing: 0) {
            MisakaHeaderBannerView(flower: flower, zhCN: zhCN)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    originalSection
                    destinationSection
                    adjustmentsAndBorderSection
                    scannerSourceSection
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            pinnedBottomActions
        }
    }

    /// Windows 0.8.6 compact "原稿": single Automatic Exposure Type row (reflective flatbed only).
    private var originalSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            MisakaSectionHeader(title: zhCN ? "原稿" : "Original")

            HStack(spacing: 6) {
                Text(zhCN ? "自动曝光类型(X):" : "Auto Exposure:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 96, alignment: .leading)

                Picker(zhCN ? "自动曝光类型" : "Auto Exposure", selection: $settings.autoExposure) {
                    Text(zhCN ? "照片（自动曝光）" : "Photo (Auto)").tag(true)
                    Text(zhCN ? "关闭自动曝光" : "Off").tag(false)
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Windows 0.8.6 "目标设备" section with aligned 96 pt label column.
    private var destinationSection: some View {
        let active = marquees.first(where: { $0.selected }) ?? marquees.first ?? ScanMarquee()
        let wVal = sizeUnit == .mm ? String(format: "%.1f", active.width * 25.4) : String(format: "%.2f", active.width)
        let hVal = sizeUnit == .mm ? String(format: "%.1f", active.height * 25.4) : String(format: "%.2f", active.height)

        return VStack(alignment: .leading, spacing: 6) {
            MisakaSectionHeader(title: zhCN ? "目标设备" : "Destination")

            HStack(spacing: 4) {
                Button {
                    imageTypeExpanded.toggle()
                } label: {
                    Text(imageTypeExpanded ? "-" : "+")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(MisakaPalette.textPrimary)
                        .frame(width: 13, height: 13)
                        .background(Color.white)
                        .overlay(Rectangle().stroke(MisakaPalette.controlBorderStrong, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(zhCN ? "展开或折叠图像选项" : "Toggle image options"))

                Text(zhCN ? "图像类型(I):" : "Image Type:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 79, alignment: .leading)

                Picker(zhCN ? "图像类型" : "Image Type", selection: $settings.pixelFormat) {
                    ForEach(Self.windowsDisplayOrder) { fmt in
                        Text(fmt.label(zh: zhCN)).tag(fmt)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }

            if imageTypeExpanded {
                HStack(spacing: 14) {
                    Toggle(zhCN ? "速度优先扫描" : "Fast Priority", isOn: Binding(
                        get: { !settings.highQualityPreview },
                        set: { settings.highQualityPreview = !$0 }
                    ))
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))

                    Toggle(zhCN ? "色彩平滑" : "Color Smoothing", isOn: $settings.colorSmoothing)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))

                    Spacer()
                }
                .padding(.leading, 22)
            }

            HStack(spacing: 6) {
                Text(zhCN ? "分辨率(L):" : "Resolution:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 96, alignment: .leading)

                Picker(zhCN ? "分辨率" : "Resolution", selection: $settings.dpi) {
                    ForEach([75, 150, 300, 600, 1200, 2400], id: \.self) { dpi in
                        Text("\(dpi)").tag(dpi)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 116)

                Text("dpi")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textSecondary)

                Spacer()
            }

            HStack(spacing: 4) {
                Text(zhCN ? "文稿大小:" : "Doc Size:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 96, alignment: .leading)

                Text(zhCN ? "宽" : "W")
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textSecondary)
                MisakaNumericBox(text: wVal, width: 52, height: 21)

                Text(zhCN ? "高" : "H")
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textSecondary)
                MisakaNumericBox(text: hVal, width: 52, height: 21)

                Picker(zhCN ? "单位" : "Unit", selection: $sizeUnit) {
                    ForEach(DocumentSizeUnit.allCases) { u in
                        Text(u.label(zh: zhCN)).tag(u)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 64)
            }

            HStack(spacing: 6) {
                Text(zhCN ? "保存格式:" : "File Format:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 96, alignment: .leading)

                Picker(zhCN ? "保存格式" : "File Format", selection: $settings.saveFormat) {
                    ForEach(SaveFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// Mirrors Windows "调节器" slot with real working macOS border detection, deskew, and margin controls.
    private var adjustmentsAndBorderSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            MisakaSectionHeader(title: zhCN ? "调节与边框" : "Adjustments & Border")

            HStack(spacing: 6) {
                Button(zhCN ? "建议边框" : "Detect") {
                    runBorderDetection()
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))
                .disabled(previewCapture == nil || scanner.isBusy)

                Button(zhCN ? "应用选框" : "Apply") {
                    applyDetectedBorderToMarquee()
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))
                .disabled(expandedCorners.count != 4 || scanner.isBusy)

                Button {
                    showDeskewedPreview.toggle()
                    previewTabMode = showDeskewedPreview ? .autoCrop : .fullPreview
                } label: {
                    Text(zhCN ? "校正预览" : "Deskew")
                }
                .buttonStyle(MisakaClassicButtonStyle(isPrimary: showDeskewedPreview, compact: true, minHeight: 24))
                .disabled(deskewedImage == nil)

                Spacer()

                Button(zhCN ? "重置" : "Reset") {
                    detectedQuad = nil
                    expandedCorners = []
                    deskewedImage = nil
                    showDeskewedPreview = false
                    previewTabMode = .fullPreview
                    settings.marginMM = MisakaConstants.defaultMarginMM
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))
            }

            HStack(spacing: 6) {
                Text(zhCN ? "四边留边:" : "Margin:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 68, alignment: .leading)

                Slider(
                    value: $settings.marginMM,
                    in: MisakaConstants.minMarginMM...MisakaConstants.maxMarginMM,
                    step: 0.5
                )
                .controlSize(.small)

                MisakaNumericBox(text: String(format: "%.1f mm", settings.marginMM), width: 64, height: 21)
            }

            if let q = detectedQuad {
                HStack(spacing: 8) {
                    Text(zhCN
                         ? String(format: "检测倾角: %.2f deg   对比度: %.1f", q.angleDeg, q.borderContrast)
                         : String(format: "Angle: %.2f deg   Contrast: %.1f", q.angleDeg, q.borderContrast))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(MisakaPalette.textSecondary)
                    Spacer()
                }
            }
        }
    }

    /// Compact macOS backend & session switcher.
    private var scannerSourceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            MisakaSectionHeader(title: zhCN ? "扫描来源" : "Scanner Source")

            HStack(spacing: 6) {
                Text(zhCN ? "采集接口:" : "Backend:")
                    .font(.system(size: 11.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(width: 68, alignment: .leading)

                Picker(zhCN ? "数据源" : "Source", selection: Binding(
                    get: { scanner.selectedBackendKind },
                    set: { scanner.selectBackend($0) }
                )) {
                    Text(zhCN ? "ImageCaptureCore（默认真机）" : "ImageCaptureCore (Default ICA)").tag(BackendKind.imageCapture)
                    Text(zhCN ? "Virtual V550（离线模拟）" : "Virtual V550 (Offline Sim)").tag(BackendKind.virtualV550)
                    Text(zhCN ? "IOKit USB 探测（04B8:013B）" : "IOKit USB Probe (04B8:013B)").tag(BackendKind.rawUSBProbe)
                }
                .labelsHidden()
                .controlSize(.small)
                .disabled(scanner.isBusy)
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(scanner.activeBackend.isAvailable ? MisakaPalette.readyGreen : MisakaPalette.warningAmber)
                    .frame(width: 8, height: 8)
                Text(scanner.activeBackend.isAvailable
                     ? (scanner.selectedBackendKind == .rawUSBProbe
                        ? (zhCN ? "已连接，可在配置中探测 USB" : "Connected: probe in Config")
                        : scanner.selectedBackendKind == .virtualV550
                            ? (zhCN ? "虚拟图像已就绪" : "Virtual image ready")
                            : (zhCN ? "系统 ICA 扫描已就绪" : "System ICA ready"))
                     : (zhCN ? "未检测到设备" : "No device detected"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(MisakaPalette.textSecondary)
                Spacer()
                Button(zhCN ? "刷新" : "Refresh") {
                    scanner.refreshDevices()
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 20))
                .disabled(scanner.isBusy)
                if scanner.selectedBackendKind == .imageCapture && scanner.icaSessionOpen {
                    Button(zhCN ? "关闭会话" : "Close") {
                        scanner.closeICASession(zhCN: zhCN)
                    }
                    .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 20))
                    .disabled(scanner.isBusy)
                }
            }

            if scanner.selectedBackendKind == .virtualV550 {
                HStack(spacing: 4) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(MisakaPalette.warningAmber)
                    Text(zhCN ? "当前为离线虚拟模拟（非真机）" : "Offline virtual simulation (not real hardware)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(MisakaPalette.warningAmber)
                }
            }
        }
    }

    /// Pinned Windows 0.8.6 bottom action cluster (never scrolls away).
    private var pinnedBottomActions: some View {
        VStack(spacing: 0) {
            MisakaEtchedDivider()

            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        startPreview()
                    } label: {
                        HStack(spacing: 6) {
                            PreviewPageGlyph()
                            Text(zhCN ? "预览(P)" : "Preview")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MisakaClassicButtonStyle(minHeight: 34))
                    .disabled(scanner.isBusy || scanner.selectedBackendKind == .rawUSBProbe || !scanner.activeBackend.isAvailable)

                    if scanner.isBusy {
                        Button {
                            scanTask?.cancel()
                            scanner.cancel(zhCN: zhCN)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(MisakaPalette.errorRed)
                                Text(zhCN ? "取消" : "Cancel")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(MisakaClassicButtonStyle(isPrimary: true, minHeight: 34))
                    } else {
                        Button {
                            startFormalScan()
                        } label: {
                            HStack(spacing: 6) {
                                ColorScanBarGlyph()
                                Text(zhCN ? "扫描(S)" : "Scan")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(MisakaClassicButtonStyle(isPrimary: true, minHeight: 34))
                        .disabled(scanner.isBusy || scanner.selectedBackendKind == .rawUSBProbe || !scanner.activeBackend.isAvailable)
                    }

                    Button {
                        onOpenSaveSettings()
                    } label: {
                        SaveFolderGlyph()
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle(width: 36, height: 34))
                    .help(zhCN ? "文件保存设置..." : "File Save Settings...")
                    .accessibilityLabel(Text(zhCN ? "文件保存设置" : "File Save Settings"))
                }

                HStack(spacing: 8) {
                    Button {
                        onOpenAbout()
                    } label: {
                        Text(zhCN ? "帮助(H)" : "Help")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))

                    Button {
                        onOpenConfiguration()
                    } label: {
                        Text(zhCN ? "配置(O)..." : "Config...")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))

                    Button {
                        onCloseWindow()
                    } label: {
                        Text(zhCN ? "关闭(C)" : "Close")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 24))
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(MisakaPalette.windowBg)
        }
    }

    // MARK: - Preserved Interaction & Capture Logic (unchanged from alpha.5)

    private func commitDraggedMarquee(from start: CGPoint, to end: CGPoint, canvasSize: CGSize) {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        let x0 = max(0.0, min(Double(min(start.x, end.x) / canvasSize.width) * MisakaConstants.bedWidthInches, MisakaConstants.bedWidthInches - 0.1))
        let y0 = max(0.0, min(Double(min(start.y, end.y) / canvasSize.height) * MisakaConstants.bedHeightInches, MisakaConstants.bedHeightInches - 0.1))
        let x1 = max(x0 + 0.1, min(Double(max(start.x, end.x) / canvasSize.width) * MisakaConstants.bedWidthInches, MisakaConstants.bedWidthInches))
        let y1 = max(y0 + 0.1, min(Double(max(start.y, end.y) / canvasSize.height) * MisakaConstants.bedHeightInches, MisakaConstants.bedHeightInches))
        let rect = ScanMarquee(x: x0, y: y0, width: x1 - x0, height: y1 - y0, selected: true)
        if let firstSel = marquees.firstIndex(where: { $0.selected }) {
            marquees[firstSel] = rect
        } else if marquees.count < MisakaConstants.maxMarquees {
            marquees.append(rect)
        }
        scanner.statusMessage = zhCN
            ? String(format: "已绘制选框: %.2f x %.2f in", rect.width, rect.height)
            : String(format: "Marquee set: %.2f x %.2f in", rect.width, rect.height)
    }

    private func addMarquee() {
        guard marquees.count < MisakaConstants.maxMarquees else { return }
        let idx = Double(marquees.count % 8) * 0.25
        let m = ScanMarquee(
            x: min(idx, MisakaConstants.bedWidthInches - 2.0),
            y: min(idx, MisakaConstants.bedHeightInches - 2.0),
            width: 2.0,
            height: 2.0,
            selected: true
        )
        marquees.append(m)
    }

    private func removeSelectedMarquees() {
        let kept = marquees.filter { !$0.selected }
        if kept.isEmpty {
            marquees = [ScanMarquee()]
        } else {
            marquees = kept
        }
    }

    private func startPreview() {
        scanner.lastError = nil
        scanner.isBusy = true
        scanner.statusMessage = zhCN ? "正在逐行预扫描..." : "Prescanning progressively..."
        detectedQuad = nil
        expandedCorners = []
        deskewedImage = nil
        showDeskewedPreview = false
        previewTabMode = .fullPreview
        previewRotationSteps = 0
        let fullBed = ScanMarquee()

        let backend = scanner.activeBackend
        scanner.beginScanTracking(backend)
        let currentSettings = settings
        let isZh = zhCN

        final class ProgressiveAccumulator {
            var buffer = Data()
            var width: Int = 0
            var height: Int = 0
            var format: ScanPixelFormat = .rgb8
            var lastPaint = Date.distantPast
        }
        let acc = ProgressiveAccumulator()

        scanTask = Task.detached(priority: .userInitiated) {
            do {
                let captured = try await backend.streamScan(
                    settings: currentSettings,
                    marquee: fullBed,
                    isPreview: true
                ) { band in
                    let rb = band.format.rowBytes(width: band.width)
                    guard band.width > 0, band.height > 0, band.data.count >= band.rows * rb else { return }
                    if acc.width == 0 || acc.width != band.width || acc.height != band.height || acc.format != band.format {
                        acc.width = band.width
                        acc.height = band.height
                        acc.format = band.format
                        acc.buffer = Data(count: rb * band.height)
                    }
                    let offset = band.yStart * rb
                    if offset >= 0 && offset + band.rows * rb <= acc.buffer.count {
                        acc.buffer.replaceSubrange(offset..<(offset + band.rows * rb), with: band.data.prefix(band.rows * rb))
                    }
                    let now = Date()
                    let shouldPaint = now.timeIntervalSince(acc.lastPaint) >= 0.08 || (band.yStart + band.rows >= band.height)
                    var stepCG: CGImage?
                    if shouldPaint {
                        acc.lastPaint = now
                        stepCG = try? NativeImageExporter.makeCGImage(
                            rawPixels: acc.buffer,
                            width: acc.width,
                            height: acc.height,
                            pixelFormat: acc.format
                        )
                    }
                    Task { @MainActor in
                        if let stepCG {
                            previewImage = stepCG
                            previewSize = CGSize(width: band.width, height: band.height)
                        }
                        scanner.statusMessage = isZh
                            ? "预扫描进度: \(band.yStart + band.rows) / \(band.height) 行"
                            : "Prescan: \(band.yStart + band.rows) / \(band.height) rows"
                    }
                }
                let cg = try NativeImageExporter.makeCGImage(
                    rawPixels: captured.rawPixels,
                    width: captured.width,
                    height: captured.height,
                    pixelFormat: captured.pixelFormat,
                    iccProfile: captured.iccProfile
                )
                await MainActor.run {
                    previewCapture = captured
                    previewImage = cg
                    previewSize = CGSize(width: captured.width, height: captured.height)
                    scanner.endScanTracking()
                    scanner.isBusy = false
                    scanTask = nil
                    scanner.statusMessage = isZh
                        ? "预扫描完成 (\(captured.width) x \(captured.height) px)"
                        : "Prescan complete (\(captured.width) x \(captured.height) px)"
                }
            } catch {
                await MainActor.run {
                    scanner.endScanTracking()
                    scanner.isBusy = false
                    scanTask = nil
                    let msg = (error as? ScannerError)?.localizedMessage(zh: isZh) ?? error.localizedDescription
                    scanner.lastError = msg
                }
            }
        }
    }

    private func runBorderDetection() {
        guard let capture = previewCapture, capture.pixelFormat == .rgb8 else {
            scanner.statusMessage = zhCN ? "当前预览格式不支持边框检测" : "Border detection requires RGB8 preview"
            return
        }
        if let doc = CoreBridge.detectDocumentRGB8(
            capture.rawPixels,
            width: capture.width,
            height: capture.height
        ) {
            let expanded = CoreBridge.expandBorderMM(
                corners: doc.corners,
                imageWidth: Double(capture.width),
                imageHeight: Double(capture.height),
                dpiX: capture.dpiX,
                dpiY: capture.dpiY,
                marginMM: settings.marginMM
            )
            detectedQuad = doc
            expandedCorners = expanded.corners
            if let desk = CoreBridge.deskewQuadRGB8(
                capture.rawPixels,
                width: capture.width,
                height: capture.height,
                corners: expanded.corners
            ) {
                deskewedImage = try? NativeImageExporter.makeCGImage(
                    rawPixels: desk.data,
                    width: desk.width,
                    height: desk.height,
                    pixelFormat: .rgb8,
                    iccProfile: capture.iccProfile
                )
            }
            scanner.statusMessage = zhCN
                ? String(format: "已检测文档边界，实际留边 %.2f mm", expanded.actualMM)
                : String(format: "Document border detected, actual margin %.2f mm", expanded.actualMM)
        } else {
            detectedQuad = nil
            expandedCorners = []
            deskewedImage = nil
            showDeskewedPreview = false
            scanner.statusMessage = zhCN ? "未检测到高对比度文档边框" : "No high-contrast document border found"
        }
    }

    private func applyDetectedBorderToMarquee() {
        guard let capture = previewCapture, expandedCorners.count == 4 else { return }
        let minX = expandedCorners.map(\.x).min() ?? 0
        let maxX = expandedCorners.map(\.x).max() ?? CGFloat(capture.width)
        let minY = expandedCorners.map(\.y).min() ?? 0
        let maxY = expandedCorners.map(\.y).max() ?? CGFloat(capture.height)
        let dpiX = max(1.0, capture.dpiX)
        let dpiY = max(1.0, capture.dpiY)
        let xIn = max(0.0, min(Double(minX) / dpiX, MisakaConstants.bedWidthInches - 0.1))
        let yIn = max(0.0, min(Double(minY) / dpiY, MisakaConstants.bedHeightInches - 0.1))
        let wIn = max(0.1, min(Double(maxX - minX) / dpiX, MisakaConstants.bedWidthInches - xIn))
        let hIn = max(0.1, min(Double(maxY - minY) / dpiY, MisakaConstants.bedHeightInches - yIn))
        let updated = ScanMarquee(x: xIn, y: yIn, width: wIn, height: hIn, selected: true)
        if let firstSel = marquees.firstIndex(where: { $0.selected }) {
            marquees[firstSel] = updated
        } else {
            marquees = [updated]
        }
        scanner.statusMessage = zhCN ? "已将检测边界应用到选框" : "Applied detected border to marquee"
    }

    private func startFormalScan() {
        scanner.lastError = nil
        scanner.isBusy = true
        let targets = marquees.filter { $0.selected }
        let activeList = targets.isEmpty ? [ScanMarquee()] : targets
        let backend = scanner.activeBackend
        scanner.beginScanTracking(backend)
        let currentSettings = settings
        let isZh = zhCN

        scanTask = Task.detached(priority: .userInitiated) {
            var output = ScanOutputSequence(settings: currentSettings, total: activeList.count)
            do {
                var savedNames: [String] = []
                for (index, marquee) in activeList.enumerated() {
                    try Task.checkCancellation()
                    let outURL = try output.nextURL()
                    let captured = try await backend.streamScan(
                        settings: currentSettings,
                        marquee: marquee,
                        isPreview: false
                    ) { band in
                        Task { @MainActor in
                            scanner.statusMessage = isZh
                                ? "正式扫描 (\(index + 1)/\(activeList.count)): \(band.yStart + band.rows) / \(band.height) 行"
                                : "Scanning (\(index + 1)/\(activeList.count)): \(band.yStart + band.rows) / \(band.height) rows"
                        }
                    }
                    try output.save(captured, to: outURL)
                    savedNames.append("\(outURL.lastPathComponent) [\(captured.width)x\(captured.height)]")
                }
                let finalSeq = output.nextNumber
                let savedList = savedNames.joined(separator: ", ")
                await MainActor.run {
                    if currentSettings.useSequentialCounter {
                        settings.sequentialCounter = finalSeq
                    }
                    scanner.endScanTracking()
                    scanner.isBusy = false
                    scanTask = nil
                    scanner.statusMessage = isZh
                        ? "已保存: \(savedList)"
                        : "Saved: \(savedList)"
                }
            } catch {
                let finalSeq = output.nextNumber
                await MainActor.run {
                    if currentSettings.useSequentialCounter {
                        settings.sequentialCounter = finalSeq
                    }
                    scanner.endScanTracking()
                    scanner.isBusy = false
                    scanTask = nil
                    let msg = (error as? ScannerError)?.localizedMessage(zh: isZh) ?? error.localizedDescription
                    scanner.lastError = msg
                }
            }
        }
    }
}
