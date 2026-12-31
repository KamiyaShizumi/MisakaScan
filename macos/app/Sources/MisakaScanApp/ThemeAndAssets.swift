import AppKit
import CoreGraphics
import MisakaScannerKit
import SwiftUI

enum MisakaPalette {
    /// Measured from Windows MISAKA Scan 0.8.6 baseline bitmaps & slides/slide1.png.
    static let brandCobalt = Color(red: 0x00 / 255.0, green: 0x00 / 255.0, blue: 0x99 / 255.0)
    static let iconCobalt = Color(red: 0x17 / 255.0, green: 0x17 / 255.0, blue: 0x94 / 255.0)
    static let windowBg = Color(red: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF0 / 255.0)
    static let headerBg = Color.white
    static let inputBg = Color.white
    static let canvasSurroundBg = Color(red: 0xCC / 255.0, green: 0xCC / 255.0, blue: 0xCC / 255.0)
    static let canvasBorder = Color(red: 0x4A / 255.0, green: 0x4A / 255.0, blue: 0x4A / 255.0)
    static let sectionRuleDark = Color(red: 0xCE / 255.0, green: 0xCE / 255.0, blue: 0xCE / 255.0)
    static let sectionRuleLight = Color.white
    static let controlBorder = Color(red: 0xAD / 255.0, green: 0xAD / 255.0, blue: 0xAD / 255.0)
    static let controlBorderStrong = Color(red: 0x7A / 255.0, green: 0x7A / 255.0, blue: 0x7A / 255.0)
    static let buttonFaceTop = Color(red: 0xF6 / 255.0, green: 0xF6 / 255.0, blue: 0xF6 / 255.0)
    static let buttonFaceBottom = Color(red: 0xDF / 255.0, green: 0xDF / 255.0, blue: 0xDF / 255.0)
    static let buttonPressed = Color(red: 0xD4 / 255.0, green: 0xD4 / 255.0, blue: 0xD4 / 255.0)
    static let tabActiveBg = Color.white
    static let tabInactiveBg = Color(red: 0xE5 / 255.0, green: 0xE5 / 255.0, blue: 0xE5 / 255.0)
    static let textPrimary = Color(red: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1A / 255.0)
    static let textSecondary = Color(red: 0x55 / 255.0, green: 0x55 / 255.0, blue: 0x55 / 255.0)
    static let textMuted = Color(red: 0x76 / 255.0, green: 0x76 / 255.0, blue: 0x76 / 255.0)
    static let readyGreen = Color(red: 0x1E / 255.0, green: 0x7A / 255.0, blue: 0x34 / 255.0)
    static let warningAmber = Color(red: 0xB5 / 255.0, green: 0x56 / 255.0, blue: 0x00 / 255.0)
    static let errorRed = Color(red: 0xB3 / 255.0, green: 0x26 / 255.0, blue: 0x1E / 255.0)
    static let marqueeBlue = Color(red: 0x00 / 255.0, green: 0x00 / 255.0, blue: 0x99 / 255.0)
    static let borderGreen = Color(red: 0x17 / 255.0, green: 0x8A / 255.0, blue: 0x2E / 255.0)
    static let surfaceSecondary = windowBg
    static let borderSubtle = controlBorder
}

enum MisakaAssetLoader {
    /// Loads a staged pure Retina flower motif (no Epson backgrounds or third-party badges).
    static func loadFlower(slug: String, kind: String) -> NSImage? {
        let name = "\(slug)-\(kind)-flower"
        let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Flowers")
            ?? Bundle.main.url(forResource: name, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else { return nil }
        if kind == "header" {
            img.size = NSSize(width: 78, height: 56)
        } else if kind == "splash" {
            img.size = NSSize(width: 206, height: 164)
        }
        return img
    }

    static func loadToolbarIcon(named name: String) -> NSImage? {
        let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: "Toolbar")
            ?? Bundle.main.url(forResource: name, withExtension: "png")
        guard let url, let img = NSImage(contentsOf: url) else { return nil }
        img.size = NSSize(width: 18, height: 18)
        return img
    }

    static func loadAppIcon128() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon-128", withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }
}

enum FlowerAssetLoader {
    static func loadImage(slug: String, kind: String) -> NSImage? {
        MisakaAssetLoader.loadFlower(slug: slug, kind: kind)
    }
}

struct MisakaEtchedDivider: View {
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(MisakaPalette.sectionRuleDark).frame(height: 1)
            Rectangle().fill(MisakaPalette.sectionRuleLight).frame(height: 1)
        }
    }
}

struct MisakaSectionHeader: View {
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(MisakaPalette.textPrimary)
            MisakaEtchedDivider()
        }
        .padding(.top, 2)
    }
}

struct MisakaClassicButtonStyle: ButtonStyle {
    var isPrimary: Bool = false
    var compact: Bool = false
    var minHeight: CGFloat = 24
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let borderColor: Color = {
            if !isEnabled { return MisakaPalette.sectionRuleDark }
            if configuration.isPressed { return MisakaPalette.iconCobalt }
            return isPrimary ? MisakaPalette.iconCobalt : MisakaPalette.controlBorder
        }()
        let borderWidth: CGFloat = isPrimary ? 1.5 : 1.0

        configuration.label
            .font(.system(size: compact ? 11 : 12, weight: isPrimary ? .medium : .regular))
            .foregroundStyle(isEnabled ? MisakaPalette.textPrimary : MisakaPalette.textMuted)
            .padding(.horizontal, compact ? 6 : 10)
            .padding(.vertical, compact ? 2 : 3)
            .frame(minHeight: minHeight)
            .background(
                Group {
                    if configuration.isPressed {
                        MisakaPalette.buttonPressed
                    } else {
                        LinearGradient(
                            colors: [MisakaPalette.buttonFaceTop, MisakaPalette.buttonFaceBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(borderColor, lineWidth: borderWidth)
            )
            .opacity(isEnabled ? 1.0 : 0.6)
    }
}

struct MisakaToolSquareButtonStyle: ButtonStyle {
    var selected: Bool = false
    var width: CGFloat = 32
    var height: CGFloat = 28
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let borderColor: Color = {
            if !isEnabled { return MisakaPalette.sectionRuleDark }
            if selected || configuration.isPressed { return MisakaPalette.iconCobalt }
            return MisakaPalette.controlBorder
        }()

        configuration.label
            .foregroundStyle(isEnabled ? MisakaPalette.textPrimary : MisakaPalette.textMuted)
            .frame(width: width, height: height)
            .background(
                Group {
                    if configuration.isPressed || selected {
                        Color(red: 0xD8 / 255.0, green: 0xDF / 255.0, blue: 0xF0 / 255.0)
                    } else {
                        LinearGradient(
                            colors: [MisakaPalette.buttonFaceTop, MisakaPalette.buttonFaceBottom],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(borderColor, lineWidth: selected ? 1.5 : 1.0)
            )
            .opacity(isEnabled ? 1.0 : 0.55)
    }
}

struct MisakaNumericBox: View {
    let text: String
    var width: CGFloat = 56
    var height: CGFloat = 22

    var body: some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(MisakaPalette.textPrimary)
            .lineLimit(1)
            .frame(width: width, height: height, alignment: .trailing)
            .padding(.horizontal, 4)
            .background(MisakaPalette.inputBg)
            .overlay(
                Rectangle()
                    .stroke(MisakaPalette.controlBorder, lineWidth: 1)
            )
    }
}

/// Full-width classic Windows 0.8.6 main window header banner (height 56 pt, pure #FFFFFF).
/// Left flush 78x56 pt pure flower motif feathers seamlessly into #FFFFFF with curved scanline sheen.
struct MisakaHeaderBannerView: View {
    let flower: FlowerThemeInfo
    let zhCN: Bool

    var body: some View {
        let label = zhCN ? flower.nameZh : flower.nameEn
        ZStack(alignment: .leading) {
            MisakaPalette.headerBg

            if let img = MisakaAssetLoader.loadFlower(slug: flower.slug, kind: "header") {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 78, height: 56, alignment: .leading)
                    .clipped()
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0.00),
                                .init(color: .black, location: 0.52),
                                .init(color: .black.opacity(0.45), location: 0.76),
                                .init(color: .black.opacity(0.12), location: 0.90),
                                .init(color: .clear, location: 1.00)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .accessibilityLabel(Text(label))
            }

            // Seamless full-span curved-plume scanline sheen (starts at 0 opacity, no vertical seam).
            Canvas { context, size in
                let stripeColor = Color(red: 0xCE / 255.0, green: 0xDB / 255.0, blue: 0xD0 / 255.0)
                var y: CGFloat = 1
                while y < size.height {
                    let ny = (y - 28.0) / 28.0
                    let endX = max(120.0, 210.0 - 26.0 * ny * ny)
                    let topFade = min(1.0, y / 4.0)
                    let botFade = y > 50.0 ? max(0.0, (size.height - y) / 6.0) : 1.0
                    let rowAlpha = topFade * botFade
                    if rowAlpha > 0.01 {
                        let stripe = Path(CGRect(x: 0, y: y, width: endX, height: 1.5))
                        context.fill(
                            stripe,
                            with: .linearGradient(
                                Gradient(stops: [
                                    .init(color: stripeColor.opacity(0.0), location: 0.00),
                                    .init(color: stripeColor.opacity(0.06 * rowAlpha), location: 0.25),
                                    .init(color: stripeColor.opacity(0.52 * rowAlpha), location: 0.46),
                                    .init(color: stripeColor.opacity(0.22 * rowAlpha), location: 0.74),
                                    .init(color: stripeColor.opacity(0.0), location: 1.00)
                                ]),
                                startPoint: CGPoint(x: 0, y: y),
                                endPoint: CGPoint(x: endX, y: y)
                            )
                        )
                    }
                    y += 3.0
                }
            }

            HStack(alignment: .center, spacing: 0) {
                Text(MisakaConstants.productName)
                    .font(.system(size: 23, weight: .light))
                    .foregroundStyle(Color(red: 0x2F / 255.0, green: 0x2F / 255.0, blue: 0x2F / 255.0))
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 1, y: 1.2)
                    .padding(.leading, 68)

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 1) {
                    Text(zhCN ? "平板反射" : "Flatbed")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(MisakaPalette.textSecondary)
                    Text("V550")
                        .font(.system(size: 9.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(MisakaPalette.textMuted)
                }
                .padding(.trailing, 10)
            }
        }
        .frame(height: 56)
        .frame(maxWidth: .infinity)
        .clipped()
        .overlay(alignment: .bottom) {
            MisakaEtchedDivider()
        }
    }
}

/// Exact 480x200 pt classic splash / about graphic matching Windows 0.8.6 proportions.
/// Contains ZERO third-party trademarks or Digital ICE bitmap.
struct MisakaSplashGraphicView: View {
    let flower: FlowerThemeInfo
    let zhCN: Bool

    var body: some View {
        let label = zhCN ? flower.nameZh : flower.nameEn
        VStack(spacing: 0) {
            // Top 36 pt solid #000099 cobalt brand bar
            ZStack(alignment: .trailing) {
                MisakaPalette.brandCobalt
                Text(MisakaConstants.splashWordmark)
                    .font(.system(size: 22, weight: .heavy))
                    .tracking(0.4)
                    .foregroundStyle(.white)
                    .padding(.trailing, 12)
            }
            .frame(height: 36)
            .shadow(color: Color.black.opacity(0.24), radius: 2, x: 0, y: 1.5)
            .zIndex(2)

            // Bottom 164 pt pure white body
            ZStack(alignment: .topLeading) {
                Color.white

                // Flush-left 206x164 pt pure Retina flower artwork spanning full body height
                if let img = MisakaAssetLoader.loadFlower(slug: flower.slug, kind: "splash") {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 206, height: 164, alignment: .topLeading)
                        .clipped()
                        .mask(
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0.00),
                                    .init(color: .black, location: 0.56),
                                    .init(color: .black.opacity(0.45), location: 0.78),
                                    .init(color: .black.opacity(0.12), location: 0.92),
                                    .init(color: .clear, location: 1.00)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .accessibilityLabel(Text(label))
                }

                // Seamless curved-plume horizontal scanlines (zero vertical seam, soft bottom taper).
                Canvas { context, size in
                    let stripeColor = Color(red: 0xCE / 255.0, green: 0xDC / 255.0, blue: 0xCE / 255.0)
                    var y: CGFloat = 2
                    while y < size.height - 1 {
                        let ny = (y - 76.0) / 88.0
                        let endX = max(180.0, 324.0 - 52.0 * ny * ny)
                        let topFade = min(1.0, y / 10.0)
                        let botFade = y > 136.0 ? max(0.0, 1.0 - (y - 136.0) / 28.0) : 1.0
                        let rowAlpha = 0.58 * topFade * botFade
                        if rowAlpha > 0.01 {
                            let stripe = Path(CGRect(x: 0, y: y, width: endX, height: 1.5))
                            context.fill(
                                stripe,
                                with: .linearGradient(
                                    Gradient(stops: [
                                        .init(color: stripeColor.opacity(0.0), location: 0.00),
                                        .init(color: stripeColor.opacity(0.06 * rowAlpha), location: 0.26),
                                        .init(color: stripeColor.opacity(0.68 * rowAlpha), location: 0.48),
                                        .init(color: stripeColor.opacity(0.32 * rowAlpha), location: 0.72),
                                        .init(color: stripeColor.opacity(0.0), location: 1.00)
                                    ]),
                                    startPoint: CGPoint(x: 0, y: y),
                                    endPoint: CGPoint(x: endX, y: y)
                                )
                            )
                        }
                        y += 3.0
                    }
                }

                // Title block (right-center)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(MisakaConstants.productName)
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(Color(red: 0x2D / 255.0, green: 0x2D / 255.0, blue: 0x2D / 255.0))
                        .shadow(color: Color.black.opacity(0.24), radius: 2, x: 1.5, y: 1.5)
                    Text("Epson Perfection V550 Photo")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(Color(red: 0x68 / 255.0, green: 0x68 / 255.0, blue: 0x68 / 255.0))
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.top, 18)
                .padding(.trailing, 14)

                // Footer attribution (bottom-right only, matching approved rose splash)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Text(MisakaConstants.splashFooter)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0x78 / 255.0, green: 0x78 / 255.0, blue: 0x78 / 255.0))
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                }
            }
            .frame(height: 164)
        }
        .frame(width: 480, height: 200)
        .background(Color.white)
        .overlay(Rectangle().stroke(Color(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x22 / 255.0), lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(MisakaConstants.productName))
    }
}

struct FlowerBadgeView: View {
    let flower: FlowerThemeInfo
    let kind: String
    let width: CGFloat
    let height: CGFloat
    var zhCN: Bool = true

    var body: some View {
        let label = zhCN ? flower.nameZh : flower.nameEn
        if let img = MisakaAssetLoader.loadFlower(slug: flower.slug, kind: kind) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: width, height: height)
                .clipped()
                .accessibilityLabel(Text(label))
        } else {
            Rectangle()
                .fill(MisakaPalette.iconCobalt.opacity(0.12))
                .frame(width: width, height: height)
                .overlay(
                    Text(label)
                        .font(.system(size: 10))
                        .foregroundStyle(MisakaPalette.iconCobalt)
                )
                .accessibilityLabel(Text(label))
        }
    }
}

// MARK: - Classic vector glyphs matching Windows 0.8.6 button silhouettes

struct PreviewPageGlyph: View {
    var body: some View {
        Canvas { context, size in
            let page = CGRect(x: 2, y: 1, width: size.width - 5, height: size.height - 2)
            context.fill(Path(page), with: .color(.white))
            context.stroke(Path(page), with: .color(MisakaPalette.textSecondary), lineWidth: 1.0)
            let scanLine = CGRect(x: 3, y: size.height * 0.48, width: size.width - 7, height: 3)
            context.fill(Path(scanLine), with: .color(Color(red: 0x00 / 255.0, green: 0x8C / 255.0, blue: 0xC8 / 255.0)))
            let tri = Path { p in
                p.move(to: CGPoint(x: 3, y: 2))
                p.addLine(to: CGPoint(x: 8, y: 6))
                p.addLine(to: CGPoint(x: 3, y: 10))
                p.closeSubpath()
            }
            context.fill(tri, with: .color(Color(red: 0x55 / 255.0, green: 0x55 / 255.0, blue: 0x55 / 255.0)))
        }
        .frame(width: 18, height: 20)
    }
}

struct ColorScanBarGlyph: View {
    var body: some View {
        Canvas { context, size in
            let page = CGRect(x: 2, y: 1, width: size.width - 5, height: size.height - 2)
            context.fill(Path(page), with: .color(.white))
            context.stroke(Path(page), with: .color(MisakaPalette.textSecondary), lineWidth: 1.0)
            let bar = CGRect(x: 3, y: size.height * 0.56, width: size.width - 7, height: 4.5)
            context.fill(
                Path(bar),
                with: .linearGradient(
                    Gradient(colors: [.red, .yellow, .green, .blue]),
                    startPoint: CGPoint(x: bar.minX, y: bar.midY),
                    endPoint: CGPoint(x: bar.maxX, y: bar.midY)
                )
            )
            let fold = Path { p in
                p.move(to: CGPoint(x: page.maxX - 4, y: page.minY))
                p.addLine(to: CGPoint(x: page.maxX, y: page.minY + 4))
                p.addLine(to: CGPoint(x: page.maxX - 4, y: page.minY + 4))
                p.closeSubpath()
            }
            context.fill(fold, with: .color(Color(red: 0xD0 / 255.0, green: 0xD0 / 255.0, blue: 0xD0 / 255.0)))
        }
        .frame(width: 18, height: 20)
    }
}

struct SaveFolderGlyph: View {
    var body: some View {
        Canvas { context, size in
            let tab = Path(CGRect(x: 2, y: 4, width: 7, height: 3))
            context.fill(tab, with: .color(Color(red: 0xE5 / 255.0, green: 0xB8 / 255.0, blue: 0x4B / 255.0)))
            let body = Path(CGRect(x: 2, y: 6, width: 15, height: 11))
            context.fill(body, with: .color(Color(red: 0xF5 / 255.0, green: 0xD0 / 255.0, blue: 0x6B / 255.0)))
            context.stroke(body, with: .color(Color(red: 0x9C / 255.0, green: 0x77 / 255.0, blue: 0x20 / 255.0)), lineWidth: 1)
            let card = Path(CGRect(x: 8, y: 10, width: 8, height: 6))
            context.fill(card, with: .color(.white))
            context.stroke(card, with: .color(MisakaPalette.iconCobalt), lineWidth: 0.9)
            let hill = Path { p in
                p.move(to: CGPoint(x: 9, y: 15))
                p.addLine(to: CGPoint(x: 11.5, y: 12))
                p.addLine(to: CGPoint(x: 14, y: 14))
                p.addLine(to: CGPoint(x: 15, y: 15))
                p.closeSubpath()
            }
            context.fill(hill, with: .color(MisakaPalette.readyGreen))
        }
        .frame(width: 18, height: 20)
    }
}

struct RotateGlyph: View {
    let clockwise: Bool

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2 + 1)
            let radius: CGFloat = 6.5
            var arc = Path()
            if clockwise {
                arc.addArc(
                    center: center, radius: radius,
                    startAngle: .degrees(195), endAngle: .degrees(350),
                    clockwise: false
                )
            } else {
                arc.addArc(
                    center: center, radius: radius,
                    startAngle: .degrees(345), endAngle: .degrees(190),
                    clockwise: true
                )
            }
            context.stroke(arc, with: .color(MisakaPalette.borderGreen), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            var arrow = Path()
            if clockwise {
                arrow.move(to: CGPoint(x: center.x + radius + 3.2, y: center.y - 2.0))
                arrow.addLine(to: CGPoint(x: center.x + radius - 3.0, y: center.y - 1.2))
                arrow.addLine(to: CGPoint(x: center.x + radius + 0.6, y: center.y + 3.2))
            } else {
                arrow.move(to: CGPoint(x: center.x - radius - 3.2, y: center.y - 2.0))
                arrow.addLine(to: CGPoint(x: center.x - radius + 3.0, y: center.y - 1.2))
                arrow.addLine(to: CGPoint(x: center.x - radius - 0.6, y: center.y + 3.2))
            }
            arrow.closeSubpath()
            context.fill(arrow, with: .color(MisakaPalette.borderGreen))
        }
        .frame(width: 22, height: 20)
    }
}

struct MarqueeAddGlyph: View {
    var body: some View {
        Canvas { context, _ in
            context.stroke(
                Path(CGRect(x: 4, y: 4, width: 12, height: 11)),
                with: .color(MisakaPalette.iconCobalt),
                style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 1.5])
            )
            context.fill(Path(CGRect(x: 9.2, y: 6.5, width: 1.6, height: 6)), with: .color(MisakaPalette.iconCobalt))
            context.fill(Path(CGRect(x: 7, y: 8.7, width: 6, height: 1.6)), with: .color(MisakaPalette.iconCobalt))
        }
        .frame(width: 20, height: 19)
    }
}

struct MarqueeFullBedGlyph: View {
    var body: some View {
        Canvas { context, _ in
            context.fill(Path(CGRect(x: 4, y: 3, width: 12, height: 13)), with: .color(.white))
            context.stroke(Path(CGRect(x: 4, y: 3, width: 12, height: 13)), with: .color(MisakaPalette.textSecondary), lineWidth: 1.0)
            context.stroke(
                Path(CGRect(x: 5.5, y: 4.5, width: 9, height: 10)),
                with: .color(MisakaPalette.iconCobalt),
                style: StrokeStyle(lineWidth: 1.1, dash: [2, 1.5])
            )
        }
        .frame(width: 20, height: 19)
    }
}

struct AutoBorderGlyph: View {
    var body: some View {
        Canvas { context, _ in
            let rect = CGRect(x: 3.5, y: 3.5, width: 13, height: 12)
            context.stroke(Path(rect), with: .color(MisakaPalette.textSecondary), lineWidth: 1)
            let doc = Path(CGRect(x: 6, y: 5.5, width: 8, height: 8))
            context.fill(doc, with: .color(MisakaPalette.borderGreen.opacity(0.28)))
            context.stroke(doc, with: .color(MisakaPalette.borderGreen), lineWidth: 1.4)
        }
        .frame(width: 20, height: 19)
    }
}

struct MagnifierGlyph: View {
    var body: some View {
        Canvas { context, _ in
            context.stroke(Path(ellipseIn: CGRect(x: 3, y: 2.5, width: 9, height: 9)), with: .color(MisakaPalette.textPrimary), lineWidth: 1.4)
            var handle = Path()
            handle.move(to: CGPoint(x: 10.5, y: 10))
            handle.addLine(to: CGPoint(x: 14.5, y: 14))
            context.stroke(handle, with: .color(MisakaPalette.textPrimary), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
        }
        .frame(width: 16, height: 16)
    }
}
