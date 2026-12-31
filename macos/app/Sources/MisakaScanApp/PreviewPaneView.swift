import AppKit
import CoreGraphics
import MisakaScannerKit
import SwiftUI

enum PreviewTabMode: String, CaseIterable {
    case fullPreview
    case autoCrop
}

struct PreviewPaneView: View {
    @ObservedObject var scanner: ScannerManager
    @Binding var settings: ScanSettings
    @Binding var marquees: [ScanMarquee]
    @Binding var previewImage: CGImage?
    @Binding var previewSize: CGSize
    @Binding var detectedQuad: CoreBridge.DetectedDocument?
    @Binding var expandedCorners: [CGPoint]
    @Binding var deskewedImage: CGImage?
    @Binding var showDeskewedPreview: Bool
    @Binding var zoomScale: Double
    @Binding var zoomActualSize: Bool
    @Binding var zhCN: Bool
    @Binding var previewRotationSteps: Int
    @Binding var tabMode: PreviewTabMode
    @Binding var dragStartCanvas: CGPoint?
    @Binding var dragCurrentCanvas: CGPoint?
    @Binding var hoverRGB: (Int, Int, Int)?

    let previewCapture: CapturedImage?
    let onAddMarquee: () -> Void
    let onRemoveSelectedMarquees: () -> Void
    let onSelectAllMarquees: () -> Void
    let onFullBedMarquee: () -> Void
    let onSuggestBorder: () -> Void
    let onCommitDrag: (CGPoint, CGPoint, CGSize) -> Void
    let onOpenConfiguration: () -> Void
    let onOpenAbout: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            previewTopTabBar

            HStack(spacing: 0) {
                previewLeftToolRail

                Rectangle()
                    .fill(MisakaPalette.sectionRuleDark)
                    .frame(width: 1)

                VStack(spacing: 0) {
                    previewFlatbedViewport

                    if let err = scanner.lastError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(MisakaPalette.errorRed)
                            Text(err)
                                .font(.system(size: 11))
                                .foregroundStyle(MisakaPalette.textPrimary)
                                .lineLimit(2)
                            Spacer()
                            Button(zhCN ? "忽略" : "Dismiss") {
                                scanner.lastError = nil
                            }
                            .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 20))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color(red: 0xFD / 255.0, green: 0xEC / 255.0, blue: 0xEA / 255.0))
                        .overlay(alignment: .top) {
                            Rectangle().fill(MisakaPalette.errorRed.opacity(0.45)).frame(height: 1)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            previewStatusBar
        }
        .background(MisakaPalette.windowBg)
    }

    private var previewTopTabBar: some View {
        HStack(alignment: .bottom, spacing: 0) {
            HStack(alignment: .bottom, spacing: 2) {
                classicTabButton(title: zhCN ? "全幅预览" : "Full Preview", mode: .fullPreview)
                classicTabButton(title: zhCN ? "自动裁切" : "Auto Crop", mode: .autoCrop)
            }
            .padding(.leading, 8)
            .padding(.top, 4)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Text(zhCN ? "预扫描:" : "Prescan:")
                    .font(.system(size: 11))
                    .foregroundStyle(MisakaPalette.textSecondary)
                Picker(zhCN ? "预扫描 DPI" : "Preview DPI", selection: $settings.previewDPI) {
                    ForEach(MisakaConstants.previewDPITiers, id: \.self) { dpi in
                        Text("\(dpi) DPI").tag(dpi)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 88)

                Toggle(zhCN ? "高质量预览" : "HQ Preview", isOn: $settings.highQualityPreview)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))

                Toggle(zhCN ? "中文" : "zh-CN", isOn: $zhCN)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }
            .padding(.trailing, 10)
            .padding(.bottom, 4)
        }
        .frame(height: 30)
        .background(MisakaPalette.windowBg)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(height: 1)
        }
    }

    private func classicTabButton(title: String, mode: PreviewTabMode) -> some View {
        let active = tabMode == mode
        return Button {
            tabMode = mode
            if mode == .autoCrop {
                if detectedQuad == nil, previewCapture != nil {
                    onSuggestBorder()
                }
                if deskewedImage != nil {
                    showDeskewedPreview = true
                }
            } else {
                showDeskewedPreview = false
            }
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: active ? .medium : .regular))
                .foregroundStyle(MisakaPalette.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, active ? 5 : 4)
                .background(active ? MisakaPalette.tabActiveBg : MisakaPalette.tabInactiveBg)
                .overlay(alignment: .top) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(height: 1)
                }
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(width: 1)
                }
                .overlay(alignment: .trailing) {
                    Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(width: 1)
                }
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(active ? MisakaPalette.tabActiveBg : Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0))
                        .frame(height: 1)
                }
        }
        .buttonStyle(.plain)
    }

    private var previewLeftToolRail: some View {
        VStack(spacing: 8) {
            // Zoom control block
            Button {
                if zoomActualSize {
                    zoomActualSize = false
                    zoomScale = 1.0
                } else {
                    zoomActualSize = true
                }
            } label: {
                HStack(spacing: 4) {
                    MagnifierGlyph()
                    Text(zhCN ? "缩放" : "Zoom")
                        .font(.system(size: 11))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 26))
            .help(zhCN ? "在适合窗口与 100% 原尺寸之间切换" : "Toggle Fit and 100% Actual Size")

            HStack(spacing: 2) {
                Button("-") {
                    zoomActualSize = false
                    zoomScale = max(0.25, zoomScale - 0.25)
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 20))
                .accessibilityLabel(Text(zhCN ? "缩小预览" : "Zoom out preview"))

                Text(zoomActualSize ? "1:1" : "\(Int((zoomScale * 100).rounded()))%")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(maxWidth: .infinity)

                Button("+") {
                    zoomActualSize = false
                    zoomScale = min(4.0, zoomScale + 0.25)
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 20))
                .accessibilityLabel(Text(zhCN ? "放大预览" : "Zoom in preview"))
            }

            // Marquee group (2x2 square icons + full-width Select All)
            VStack(spacing: 4) {
                Text(zhCN ? "选取框" : "Marquee")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                MisakaEtchedDivider()

                HStack(spacing: 4) {
                    Button {
                        onAddMarquee()
                    } label: {
                        MarqueeAddGlyph()
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle())
                    .disabled(marquees.count >= MisakaConstants.maxMarquees || scanner.isBusy)
                    .help(zhCN ? "新增选框" : "Add Marquee")
                    .accessibilityLabel(Text(zhCN ? "新增选框" : "Add Marquee"))

                    Button {
                        onFullBedMarquee()
                    } label: {
                        MarqueeFullBedGlyph()
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle())
                    .disabled(scanner.isBusy)
                    .help(zhCN ? "重置为全幅区域" : "Reset to Full Bed")
                    .accessibilityLabel(Text(zhCN ? "重置为全幅区域" : "Reset to Full Bed"))
                }

                HStack(spacing: 4) {
                    Button {
                        onSuggestBorder()
                    } label: {
                        AutoBorderGlyph()
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle(selected: detectedQuad != nil))
                    .disabled(previewCapture == nil || scanner.isBusy)
                    .help(zhCN ? "自动查找边框" : "Auto Locate Border")
                    .accessibilityLabel(Text(zhCN ? "自动查找边框" : "Auto Locate Border"))

                    Button {
                        onRemoveSelectedMarquees()
                    } label: {
                        VStack(spacing: 0) {
                            Rectangle()
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
                                .foregroundStyle(MisakaPalette.textSecondary)
                                .frame(width: 12, height: 10)
                            Text("\(marquees.count)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(MisakaPalette.textPrimary)
                        }
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle())
                    .disabled(marquees.count <= 1 || scanner.isBusy)
                    .help(zhCN ? "删除当前选框（当前 \(marquees.count)/\(MisakaConstants.maxMarquees)）" : "Remove selected marquee (\(marquees.count)/\(MisakaConstants.maxMarquees))")
                    .accessibilityLabel(Text(zhCN ? "删除选框，当前 \(marquees.count) 个" : "Remove marquee, \(marquees.count) active"))
                }

                Button(zhCN ? "全选(A)" : "Select All") {
                    onSelectAllMarquees()
                }
                .buttonStyle(MisakaClassicButtonStyle(compact: true, minHeight: 22))
                .frame(maxWidth: .infinity)
                .disabled(scanner.isBusy)
            }

            // Rotate group (matches Windows green curved arrows)
            VStack(spacing: 4) {
                Text(zhCN ? "旋转" : "Rotate")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                MisakaEtchedDivider()

                HStack(spacing: 4) {
                    Button {
                        previewRotationSteps = (previewRotationSteps + 3) % 4
                    } label: {
                        RotateGlyph(clockwise: false)
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle())
                    .disabled(previewImage == nil)
                    .help(zhCN ? "向左旋转 90 度" : "Rotate 90 deg CCW")
                    .accessibilityLabel(Text(zhCN ? "向左旋转" : "Rotate Left"))

                    Button {
                        previewRotationSteps = (previewRotationSteps + 1) % 4
                    } label: {
                        RotateGlyph(clockwise: true)
                    }
                    .buttonStyle(MisakaToolSquareButtonStyle())
                    .disabled(previewImage == nil)
                    .help(zhCN ? "向右旋转 90 度" : "Rotate 90 deg CW")
                    .accessibilityLabel(Text(zhCN ? "向右旋转" : "Rotate Right"))
                }
            }

            // Extension toolbar icon (self-authored Extra-Exposure asset)
            VStack(spacing: 4) {
                Text(zhCN ? "扩展" : "Tools")
                    .font(.system(size: 10.5))
                    .foregroundStyle(MisakaPalette.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                MisakaEtchedDivider()

                Button {
                    onOpenConfiguration()
                } label: {
                    if let icon = MisakaAssetLoader.loadToolbarIcon(named: "extra-exposure") {
                        Image(nsImage: icon)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 18, height: 18)
                    } else {
                        Image(systemName: "square.grid.2x2")
                            .font(.system(size: 12))
                    }
                }
                .buttonStyle(MisakaToolSquareButtonStyle(width: 68, height: 26))
                .help(zhCN ? "打开 Extra-Exposure 分块规划配置" : "Open Extra-Exposure tile plan config")
                .accessibilityLabel(Text(zhCN ? "分块规划配置" : "Tile Plan Config"))
            }

            Spacer(minLength: 4)

            // Bottom-left utility icons (? and Fit)
            HStack(spacing: 4) {
                Button {
                    onOpenAbout()
                } label: {
                    Text("?")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color(red: 0xC8 / 255.0, green: 0x90 / 255.0, blue: 0x00 / 255.0))
                }
                .buttonStyle(MisakaToolSquareButtonStyle(width: 32, height: 26))
                .help(zhCN ? "关于 MISAKA Scan" : "About MISAKA Scan")
                .accessibilityLabel(Text(zhCN ? "帮助与关于" : "Help and About"))

                Button {
                    zoomActualSize = false
                    zoomScale = 1.0
                } label: {
                    Text(zhCN ? "适屏" : "Fit")
                        .font(.system(size: 10))
                }
                .buttonStyle(MisakaToolSquareButtonStyle(width: 32, height: 26))
                .help(zhCN ? "适合窗口大小" : "Fit to Window")
                .accessibilityLabel(Text(zhCN ? "适合窗口" : "Fit to Window"))
            }
        }
        .padding(6)
        .frame(width: 84)
        .background(MisakaPalette.windowBg)
    }

    private var previewFlatbedViewport: some View {
        GeometryReader { geo in
            let sheetSize = resolvedSheetSize(in: geo.size)
            let displayedCG = showDeskewedPreview ? deskewedImage : previewImage
            let isFitDefault = !zoomActualSize && abs(zoomScale - 1.0) < 0.001

            ScrollView(isFitDefault ? [] : [.horizontal, .vertical]) {
                ZStack {
                    Color.clear
                        .frame(
                            minWidth: max(geo.size.width, sheetSize.width + 24),
                            minHeight: max(geo.size.height, sheetSize.height + 24)
                        )

                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(Color.white)
                            .overlay(
                                Rectangle()
                                    .stroke(MisakaPalette.canvasBorder, lineWidth: 1)
                            )

                        if let cg = displayedCG {
                            Image(decorative: cg, scale: 1.0)
                                .resizable()
                                .interpolation(zoomActualSize ? .none : .high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: sheetSize.width, height: sheetSize.height)
                                .rotationEffect(.degrees(Double(previewRotationSteps * 90)))
                                .clipped()

                            if !showDeskewedPreview && previewRotationSteps == 0 {
                                overlayLayer(canvasSize: sheetSize)
                            }
                        } else {
                            VStack(spacing: 10) {
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(MisakaPalette.controlBorder, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    .frame(width: 64, height: 82)
                                    .overlay(
                                        Image(systemName: "scanner")
                                            .font(.system(size: 24, weight: .light))
                                            .foregroundStyle(MisakaPalette.textMuted)
                                    )
                                Text(zhCN ? "点击左侧「预览(P)」开始逐行预扫描" : "Click Preview(P) to start progressive prescan")
                                    .font(.system(size: 12))
                                    .foregroundStyle(MisakaPalette.textMuted)
                                Text(zhCN ? "支持拖动框选、自动边界检测与 1.0 - 30.0 mm 留边" : "Supports marquee drag, auto border detect, and 1.0 - 30.0 mm margin")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(MisakaPalette.textMuted.opacity(0.85))
                            }
                            .frame(width: sheetSize.width, height: sheetSize.height)
                        }

                        if scanner.isBusy {
                            VStack {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .colorInvert()
                                        .brightness(1.0)
                                    Text(scanner.statusMessage)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.white)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(MisakaPalette.brandCobalt.opacity(0.88))
                                Spacer()
                            }
                            .frame(width: sheetSize.width, height: sheetSize.height)
                        }
                    }
                    .frame(width: sheetSize.width, height: sheetSize.height)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 6)
                            .onChanged { value in
                                guard !scanner.isBusy, !showDeskewedPreview, previewRotationSteps == 0 else { return }
                                dragStartCanvas = value.startLocation
                                dragCurrentCanvas = value.location
                            }
                            .onEnded { value in
                                guard !scanner.isBusy, !showDeskewedPreview, previewRotationSteps == 0 else {
                                    dragStartCanvas = nil
                                    dragCurrentCanvas = nil
                                    return
                                }
                                onCommitDrag(value.startLocation, value.location, sheetSize)
                                dragStartCanvas = nil
                                dragCurrentCanvas = nil
                            }
                    )
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let loc):
                            sampleRGB(at: loc, sheetSize: sheetSize)
                        case .ended:
                            hoverRGB = nil
                        }
                    }
                }
            }
            .background(MisakaPalette.canvasSurroundBg)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func resolvedSheetSize(in viewport: CGSize) -> CGSize {
        if zoomActualSize, let cg = (showDeskewedPreview ? deskewedImage : previewImage) {
            return CGSize(width: CGFloat(cg.width), height: CGFloat(cg.height))
        }
        let aspect = CGFloat(MisakaConstants.bedWidthInches / MisakaConstants.bedHeightInches)
        let availW = max(180, viewport.width - 24)
        let availH = max(240, viewport.height - 24)
        let fitW: CGFloat
        let fitH: CGFloat
        if availW / availH > aspect {
            fitH = availH
            fitW = fitH * aspect
        } else {
            fitW = availW
            fitH = fitW / aspect
        }
        return CGSize(width: fitW * CGFloat(zoomScale), height: fitH * CGFloat(zoomScale))
    }

    @ViewBuilder
    private func overlayLayer(canvasSize: CGSize) -> some View {
        Canvas { context, size in
            let scaleX = size.width / CGFloat(MisakaConstants.bedWidthInches)
            let scaleY = size.height / CGFloat(MisakaConstants.bedHeightInches)
            for m in marquees {
                let rect = CGRect(
                    x: CGFloat(m.x) * scaleX,
                    y: CGFloat(m.y) * scaleY,
                    width: CGFloat(m.width) * scaleX,
                    height: CGFloat(m.height) * scaleY
                )
                let color = m.selected ? MisakaPalette.marqueeBlue : Color.gray
                context.stroke(
                    Path(rect),
                    with: .color(color),
                    style: StrokeStyle(lineWidth: m.selected ? 1.5 : 1.0, dash: m.selected ? [] : [4, 3])
                )
                if m.selected {
                    let h: CGFloat = 5
                    for corner in [
                        CGPoint(x: rect.minX, y: rect.minY),
                        CGPoint(x: rect.maxX, y: rect.minY),
                        CGPoint(x: rect.minX, y: rect.maxY),
                        CGPoint(x: rect.maxX, y: rect.maxY)
                    ] {
                        let box = CGRect(x: corner.x - h / 2, y: corner.y - h / 2, width: h, height: h)
                        context.fill(Path(box), with: .color(.white))
                        context.stroke(Path(box), with: .color(MisakaPalette.marqueeBlue), lineWidth: 1)
                    }
                }
            }
            if let start = dragStartCanvas, let current = dragCurrentCanvas {
                let dragRect = CGRect(
                    x: min(start.x, current.x),
                    y: min(start.y, current.y),
                    width: abs(current.x - start.x),
                    height: abs(current.y - start.y)
                )
                context.stroke(
                    Path(dragRect),
                    with: .color(MisakaPalette.marqueeBlue),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])
                )
            }
            if expandedCorners.count == 4, previewSize.width > 0, previewSize.height > 0 {
                let sx = size.width / previewSize.width
                let sy = size.height / previewSize.height
                var p = Path()
                p.move(to: CGPoint(x: expandedCorners[0].x * sx, y: expandedCorners[0].y * sy))
                for i in 1..<4 {
                    p.addLine(to: CGPoint(x: expandedCorners[i].x * sx, y: expandedCorners[i].y * sy))
                }
                p.closeSubpath()
                context.stroke(p, with: .color(MisakaPalette.borderGreen), lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }

    private func sampleRGB(at location: CGPoint, sheetSize: CGSize) {
        guard let capture = previewCapture,
              capture.pixelFormat == .rgb8,
              capture.width > 0, capture.height > 0,
              sheetSize.width > 0, sheetSize.height > 0,
              previewRotationSteps == 0,
              !showDeskewedPreview else {
            hoverRGB = nil
            return
        }
        let px = Int((location.x / sheetSize.width) * CGFloat(capture.width))
        let py = Int((location.y / sheetSize.height) * CGFloat(capture.height))
        guard px >= 0, px < capture.width, py >= 0, py < capture.height else {
            hoverRGB = nil
            return
        }
        let idx = (py * capture.width + px) * 3
        guard idx + 2 < capture.rawPixels.count else {
            hoverRGB = nil
            return
        }
        hoverRGB = (
            Int(capture.rawPixels[idx]),
            Int(capture.rawPixels[idx + 1]),
            Int(capture.rawPixels[idx + 2])
        )
    }

    private var previewStatusBar: some View {
        let active = marquees.first(where: { $0.selected }) ?? marquees.first ?? ScanMarquee()
        let wMM = active.width * 25.4
        let hMM = active.height * 25.4
        let px = active.pixelDimensions(dpi: settings.dpi)
        let bytes = active.estimatedUncompressedBytes(dpi: settings.dpi, format: settings.pixelFormat)
        let mb = Double(bytes) / 1_048_576.0

        return HStack(spacing: 0) {
            Text(zhCN
                 ? String(format: "↔ %.1f 毫米  ↕ %.1f 毫米", wMM, hMM)
                 : String(format: "W %.1f mm  H %.1f mm", wMM, hMM))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(MisakaPalette.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 192, alignment: .leading)

            Rectangle().fill(MisakaPalette.sectionRuleDark).frame(width: 1, height: 18)

            Text(zhCN
                 ? String(format: "%d x %d 像素  %.2f MB", px.width, px.height, mb)
                 : String(format: "%d x %d px  %.2f MB", px.width, px.height, mb))
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(MisakaPalette.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 205, alignment: .leading)

            Rectangle().fill(MisakaPalette.sectionRuleDark).frame(width: 1, height: 18)

            Text(scanner.statusMessage)
                .font(.system(size: 10.5))
                .foregroundStyle(MisakaPalette.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

            Rectangle().fill(MisakaPalette.sectionRuleDark).frame(width: 1, height: 18)

            Text(hoverRGB.map { String(format: "R:%d G:%d B:%d", $0.0, $0.1, $0.2) } ?? "R:--- G:--- B:---")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(MisakaPalette.textPrimary)
                .padding(.horizontal, 8)
                .frame(width: 128, alignment: .trailing)
        }
        .frame(height: 24)
        .background(MisakaPalette.windowBg)
        .overlay(alignment: .top) {
            Rectangle().fill(Color(red: 0xBD / 255.0, green: 0xBD / 255.0, blue: 0xBD / 255.0)).frame(height: 1)
        }
    }
}
