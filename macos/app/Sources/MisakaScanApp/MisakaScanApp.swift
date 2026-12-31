import AppKit
import CoreGraphics
import Foundation
import MisakaScannerKit
import SwiftUI

private func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

/// Thread-safe persistent completion gate so async CLI entrypoints never hang
/// if `CFRunLoopStop` fires before or between `CFRunLoopRunInMode` slices.
private final class AsyncCLICompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var code: Int32 = 1

    func complete(with exitCode: Int32) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        code = exitCode
        finished = true
        lock.unlock()
        CFRunLoopStop(CFRunLoopGetMain())
    }

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    var exitCode: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return code
    }
}

private func waitForAsyncCLI(gate: AsyncCLICompletionGate, timeoutSeconds: Double) -> Int32 {
    let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
    while !gate.isFinished {
        if Date() >= deadline {
            let msg = "{\"ok\": false, \"error\": \"async CLI timed out after \(timeoutSeconds)s\"}\n"
            fputs(msg, stderr)
            fflush(stderr)
            fflush(stdout)
            return 124
        }
        _ = CFRunLoopRunInMode(.defaultMode, 0.02, false)
    }
    fflush(stdout)
    fflush(stderr)
    return gate.exitCode
}

@main
struct MisakaScanAppEntry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let captureDir = argValue("--visual-capture-dir", in: args) {
            let flowerSlug = argValue("--flower", in: args) ?? "01-rose"
            let timeoutSec = argValue("--timeout-sec", in: args).flatMap(Double.init) ?? 60.0
            let gate = AsyncCLICompletionGate()
            Task { @MainActor in
                let result = await VisualCaptureRunner.run(outputDirPath: captureDir, flowerSlug: flowerSlug)
                gate.complete(with: result)
            }
            let code = waitForAsyncCLI(gate: gate, timeoutSeconds: timeoutSec)
            exit(code)
        }
        MisakaScanAppGUI.main()
    }
}

struct MisakaScanAppGUI: App {
    @StateObject private var scanner = ScannerManager()
    @MisakaViewState private var settings = ScanSettings()
    @MisakaViewState private var marquees: [ScanMarquee] = [ScanMarquee()]
    @MisakaViewState private var previewImage: CGImage?
    @MisakaViewState private var previewSize: CGSize = .zero
    @MisakaViewState private var showSplash: Bool = true
    @MisakaViewState private var showSaveSheet: Bool = false
    @MisakaViewState private var showConfigSheet: Bool = false
    @MisakaViewState private var showAboutWindow: Bool = false
    @MisakaViewState private var detectedQuad: CoreBridge.DetectedDocument?
    @MisakaViewState private var zoomScale: Double = 1.0
    @MisakaViewState private var zoomActualSize: Bool = false
    @MisakaViewState private var zhCN: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? true

    private let activeFlower: FlowerThemeInfo

    init() {
        let defaults = UserDefaults.standard
        let stored = UInt32(max(0, defaults.integer(forKey: MisakaConstants.nextFlowerDefaultsKey)))
        let flower = CoreBridge.advanceFlower(storedIndex: stored)
        defaults.set(Int(flower.nextIndex), forKey: MisakaConstants.nextFlowerDefaultsKey)
        self.activeFlower = flower
    }

    var body: some Scene {
        WindowGroup(MisakaConstants.productName) {
            ZStack {
                MainWorkspaceView(
                    scanner: scanner,
                    settings: $settings,
                    marquees: $marquees,
                    previewImage: $previewImage,
                    previewSize: $previewSize,
                    detectedQuad: $detectedQuad,
                    zoomScale: $zoomScale,
                    zoomActualSize: $zoomActualSize,
                    flower: activeFlower,
                    zhCN: $zhCN,
                    onOpenSaveSettings: { showSaveSheet = true },
                    onOpenConfiguration: { showConfigSheet = true },
                    onOpenAbout: { showAboutWindow = true },
                    onCloseWindow: { NSApp.keyWindow?.close() }
                )
                .disabled(showSplash)

                if showSplash {
                    SplashOverlayView(flower: activeFlower, zhCN: zhCN) {
                        showSplash = false
                    }
                    .transition(.opacity)
                }
            }
            .frame(minWidth: 960, minHeight: 660)
            .preferredColorScheme(.light)
            .task {
                try? await Task.sleep(nanoseconds: MisakaConstants.startupSplashMilliseconds * 1_000_000)
                showSplash = false
            }
            .sheet(isPresented: $showSaveSheet) {
                SaveSettingsSheet(settings: $settings, zhCN: zhCN)
            }
            .sheet(isPresented: $showConfigSheet) {
                ConfigurationSheet(scanner: scanner, settings: $settings, zhCN: zhCN)
            }
            .sheet(isPresented: $showAboutWindow) {
                AboutSheet(flower: activeFlower, zhCN: zhCN)
            }
        }
        .defaultSize(width: 1080, height: 740)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(zhCN ? "关于 MISAKA Scan" : "About MISAKA Scan") {
                    showAboutWindow = true
                }
            }
            CommandMenu(zhCN ? "扫描" : "Scan") {
                Button(zhCN ? "文件保存设置..." : "File Save Settings...") {
                    showSaveSheet = true
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                Button(zhCN ? "配置..." : "Configuration...") {
                    showConfigSheet = true
                }
                .keyboardShortcut(",", modifiers: [.command])

                Divider()

                Button(zhCN ? "取消当前任务" : "Cancel Active Scan") {
                    scanner.cancel(zhCN: zhCN)
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            CommandMenu(zhCN ? "预览" : "Preview") {
                Button(zhCN ? "适合窗口" : "Fit to Window") {
                    zoomActualSize = false
                    zoomScale = 1.0
                }
                .keyboardShortcut("0", modifiers: [.command])

                Button(zhCN ? "实际尺寸 (100%)" : "Actual Size (100%)") {
                    zoomActualSize = true
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button(zhCN ? "放大" : "Zoom In") {
                    zoomActualSize = false
                    zoomScale = min(4.0, zoomScale + 0.25)
                }
                .keyboardShortcut("=", modifiers: [.command])

                Button(zhCN ? "缩小" : "Zoom Out") {
                    zoomActualSize = false
                    zoomScale = max(0.25, zoomScale - 0.25)
                }
                .keyboardShortcut("-", modifiers: [.command])

                Divider()

                Button(zhCN ? "全选选框" : "Select All Marquees") {
                    for i in marquees.indices { marquees[i].selected = true }
                }
                .keyboardShortcut("a", modifiers: [.command])
            }
        }
    }
}
