import AppKit
import CoreGraphics
import Foundation
import MisakaScannerKit
import SwiftUI

/// Deterministic offscreen visual capture runner for Windows 0.8.6 vs macOS parity checks.
/// Uses ONLY `VirtualV550Backend` synthetic images and never touches ICA or real hardware.
@MainActor
enum VisualCaptureRunner {
    struct CaptureEntry: Codable {
        let filename: String
        let widthPx: Int
        let heightPx: Int
        let bytes: Int
        let sha256: String
    }

    struct CaptureManifest: Codable {
        let schema: String
        let appVersion: String
        let flowerSlug: String
        let backend: String
        let hardwareScanPerformed: Bool
        let headerFlowerLoaded: Bool
        let splashFlowerLoaded: Bool
        let appIconLoaded: Bool
        let toolbarIconsLoaded: Int
        let originalSplashLoaded: Bool
        let originalSplashFilename: String?
        let originalSplashSHA256: String?
        let virtualDetectedAngleDeg: Double?
        let virtualBorderContrast: Double?
        let captures: [CaptureEntry]
    }

    static func run(outputDirPath: String, flowerSlug: String) async -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.appearance = NSAppearance(named: .aqua)

        let outDir = URL(fileURLWithPath: outputDirPath)
        do {
            try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        } catch {
            fputs("error: could not create visual capture dir: \(error)\n", stderr)
            return 1
        }

        let flower = resolveFlower(slug: flowerSlug)
        let headerLoaded = MisakaAssetLoader.loadFlower(slug: flower.slug, kind: "header") != nil
        let splashLoaded = MisakaAssetLoader.loadFlower(slug: flower.slug, kind: "splash") != nil
        let originalSplash = OriginalSplashAssetLoader.load(slug: flower.slug)
        let appIconLoaded = Bundle.main.url(forResource: "AppIcon-128", withExtension: "png") != nil
        let toolbarCount = ["progressive", "extra-exposure", "multi-exposure"]
            .filter { MisakaAssetLoader.loadToolbarIcon(named: $0) != nil }
            .count

        // Build real synthetic virtual V550 preview image (1275x1755 @ 150 DPI).
        let scanner = ScannerManager(automaticallyDiscoverDevices: false)
        scanner.selectBackend(.virtualV550)
        scanner.statusMessage = "就绪（虚拟 V550 离线预览）"

        var previewSettings = ScanSettings()
        previewSettings.previewDPI = 150
        previewSettings.dpi = 300
        previewSettings.pixelFormat = .rgb8
        previewSettings.saveFormat = .png

        let captured: CapturedImage
        do {
            captured = try await scanner.activeBackend.streamScan(
                settings: previewSettings,
                marquee: ScanMarquee(),
                isPreview: true
            ) { _ in }
        } catch {
            fputs("error: virtual preview failed: \(error)\n", stderr)
            return 1
        }

        guard let fullCG = try? NativeImageExporter.makeCGImage(
            rawPixels: captured.rawPixels,
            width: captured.width,
            height: captured.height,
            pixelFormat: captured.pixelFormat,
            iccProfile: captured.iccProfile
        ) else {
            fputs("error: failed to create CGImage from virtual capture\n", stderr)
            return 1
        }

        let detectedDoc = CoreBridge.detectDocumentRGB8(
            captured.rawPixels,
            width: captured.width,
            height: captured.height
        )
        let expandedCorners: [CGPoint]
        let deskewedCG: CGImage?
        if let doc = detectedDoc {
            let expanded = CoreBridge.expandBorderMM(
                corners: doc.corners,
                imageWidth: Double(captured.width),
                imageHeight: Double(captured.height),
                dpiX: captured.dpiX,
                dpiY: captured.dpiY,
                marginMM: previewSettings.marginMM
            )
            expandedCorners = expanded.corners
            if let desk = CoreBridge.deskewQuadRGB8(
                captured.rawPixels,
                width: captured.width,
                height: captured.height,
                corners: expanded.corners
            ) {
                deskewedCG = try? NativeImageExporter.makeCGImage(
                    rawPixels: desk.data,
                    width: desk.width,
                    height: desk.height,
                    pixelFormat: .rgb8,
                    iccProfile: captured.iccProfile
                )
            } else {
                deskewedCG = nil
            }
        } else {
            expandedCorners = []
            deskewedCG = nil
        }

        // Half-painted progressive buffer for busy state screenshot
        let rowBytes = captured.pixelFormat.rowBytes(width: captured.width)
        let halfRows = captured.height / 2
        var halfBuffer = Data(repeating: 0xFF, count: rowBytes * captured.height)
        let validBytes = halfRows * rowBytes
        if validBytes <= captured.rawPixels.count {
            halfBuffer.replaceSubrange(0..<validBytes, with: captured.rawPixels.prefix(validBytes))
        }
        let halfCG = try? NativeImageExporter.makeCGImage(
            rawPixels: halfBuffer,
            width: captured.width,
            height: captured.height,
            pixelFormat: captured.pixelFormat
        )

        var entries: [CaptureEntry] = []
        let mainSize = CGSize(width: 1080, height: 740)

        func save<V: View>(_ view: V, size: CGSize, name: String) -> Bool {
            let dest = outDir.appendingPathComponent(name)
            guard let entry = renderPNG(view: view, size: size, filename: name, to: dest) else {
                fputs("error: failed to render \(name)\n", stderr)
                return false
            }
            entries.append(entry)
            return true
        }

        // 1. Startup splash graphic (480x200 @2x -> 960x400; uses unmodified splash-115.png in private-local builds)
        if !save(StartupSplashView(flower: flower, zhCN: true), size: CGSize(width: 480, height: 200), name: "mac-01-splash-rose.png") {
            return 1
        }

        // 2. Main window idle
        let idleScanner = ScannerManager(automaticallyDiscoverDevices: false)
        idleScanner.selectBackend(.virtualV550)
        idleScanner.statusMessage = "就绪"
        if !save(
            MainWorkspaceView(
                scanner: idleScanner,
                settings: .constant(previewSettings),
                marquees: .constant([ScanMarquee()]),
                previewImage: .constant(nil),
                previewSize: .constant(.zero),
                detectedQuad: .constant(nil),
                zoomScale: .constant(1.0),
                zoomActualSize: .constant(false),
                flower: flower,
                zhCN: .constant(true),
                onOpenSaveSettings: {},
                onOpenConfiguration: {},
                onOpenAbout: {}
            ),
            size: mainSize,
            name: "mac-02-main-idle.png"
        ) { return 1 }

        // 3. Main window with virtual V550 preview + detected border
        scanner.statusMessage = "预扫描完成 (\(captured.width) x \(captured.height) px)"
        let previewMarquee = ScanMarquee(x: 1.0, y: 1.2, width: 6.2, height: 8.6, selected: true)
        if !save(
            MainWorkspaceView(
                scanner: scanner,
                settings: .constant(previewSettings),
                marquees: .constant([previewMarquee]),
                previewImage: .constant(fullCG),
                previewSize: .constant(CGSize(width: captured.width, height: captured.height)),
                detectedQuad: .constant(detectedDoc),
                zoomScale: .constant(1.0),
                zoomActualSize: .constant(false),
                flower: flower,
                zhCN: .constant(true),
                onOpenSaveSettings: {},
                onOpenConfiguration: {},
                onOpenAbout: {},
                initialPreviewCapture: captured,
                initialExpandedCorners: expandedCorners,
                initialDeskewedImage: deskewedCG,
                initialHoverRGB: (240, 240, 240)
            ),
            size: mainSize,
            name: "mac-03-main-preview-virtual.png"
        ) { return 1 }

        // 4. Main window busy (progressive mid-scan)
        let busyScanner = ScannerManager(automaticallyDiscoverDevices: false)
        busyScanner.selectBackend(.virtualV550)
        busyScanner.isBusy = true
        busyScanner.statusMessage = "预扫描进度: \(halfRows) / \(captured.height) 行"
        if !save(
            MainWorkspaceView(
                scanner: busyScanner,
                settings: .constant(previewSettings),
                marquees: .constant([ScanMarquee()]),
                previewImage: .constant(halfCG),
                previewSize: .constant(CGSize(width: captured.width, height: captured.height)),
                detectedQuad: .constant(nil),
                zoomScale: .constant(1.0),
                zoomActualSize: .constant(false),
                flower: flower,
                zhCN: .constant(true),
                onOpenSaveSettings: {},
                onOpenConfiguration: {},
                onOpenAbout: {}
            ),
            size: mainSize,
            name: "mac-04-main-busy.png"
        ) { return 1 }

        // 5. Save Settings sheet
        var saveDemo = previewSettings
        saveDemo.saveFormat = .tiff
        saveDemo.useSequentialCounter = true
        if !save(SaveSettingsSheet(settings: .constant(saveDemo), zhCN: true), size: CGSize(width: 500, height: 420), name: "mac-05-save-settings.png") {
            return 1
        }

        // 6. Configuration sheet
        if !save(ConfigurationSheet(scanner: idleScanner, settings: .constant(previewSettings), zhCN: true), size: CGSize(width: 560, height: 430), name: "mac-06-config-dialog.png") {
            return 1
        }

        // 7. About sheet
        if !save(AboutSheet(flower: flower, zhCN: true), size: CGSize(width: 480, height: 360), name: "mac-07-about-dialog.png") {
            return 1
        }

        let manifest = CaptureManifest(
            schema: "misaka-visual-capture-manifest-v1",
            appVersion: "0.9.0",
            flowerSlug: flower.slug,
            backend: "virtualV550",
            hardwareScanPerformed: false,
            headerFlowerLoaded: headerLoaded,
            splashFlowerLoaded: splashLoaded,
            appIconLoaded: appIconLoaded,
            toolbarIconsLoaded: toolbarCount,
            originalSplashLoaded: originalSplash != nil,
            originalSplashFilename: originalSplash?.filename,
            originalSplashSHA256: originalSplash?.sha256Hex,
            virtualDetectedAngleDeg: detectedDoc?.angleDeg,
            virtualBorderContrast: detectedDoc?.borderContrast,
            captures: entries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let jsonData = try? encoder.encode(manifest) else { return 1 }
        do {
            try jsonData.write(to: outDir.appendingPathComponent("visual-capture-manifest.json"), options: .atomic)
        } catch {
            fputs("error: failed to write visual-capture-manifest.json: \(error)\n", stderr)
            return 1
        }
        if let text = String(data: jsonData, encoding: .utf8) {
            print(text)
            fflush(stdout)
        }
        return 0
    }

    private static func resolveFlower(slug: String) -> FlowerThemeInfo {
        let count = CoreBridge.flowerCount()
        for idx in 0..<count {
            let info = CoreBridge.advanceFlower(storedIndex: idx)
            if info.slug == slug {
                return info
            }
        }
        return CoreBridge.advanceFlower(storedIndex: 0)
    }

    private static func renderPNG<V: View>(view: V, size: CGSize, filename: String, to url: URL) -> CaptureEntry? {
        let root = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .light)

        let window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -4000, y: -4000), size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        let hosting = NSHostingView(rootView: root)
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = CGRect(origin: .zero, size: size)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        hosting.displayIfNeeded()

        let pxW = Int(size.width) * 2
        let pxH = Int(size.height) * 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = size
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        guard let png = rep.representation(using: .png, properties: [:]) else {
            return nil
        }
        do {
            try png.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        let digest = CoreBridge.sha256File(url: url) ?? ""
        return CaptureEntry(filename: filename, widthPx: pxW, heightPx: pxH, bytes: png.count, sha256: digest)
    }
}
