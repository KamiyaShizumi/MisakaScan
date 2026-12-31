import AppKit
import CoreGraphics
import Foundation
import MisakaScannerKit
import SwiftUI

private let installerCobalt = Color(red: 0x00 / 255.0, green: 0x00 / 255.0, blue: 0x99 / 255.0)
private let installerIconCobalt = Color(red: 0x17 / 255.0, green: 0x17 / 255.0, blue: 0x94 / 255.0)
private let installerBg = Color(red: 0xF0 / 255.0, green: 0xF0 / 255.0, blue: 0xF0 / 255.0)
private let installerRule = Color(red: 0xCE / 255.0, green: 0xCE / 255.0, blue: 0xCE / 255.0)
private let installerBorder = Color(red: 0xAD / 255.0, green: 0xAD / 255.0, blue: 0xAD / 255.0)
private let installerText = Color(red: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1A / 255.0)
private let installerSecondary = Color(red: 0x55 / 255.0, green: 0x55 / 255.0, blue: 0x55 / 255.0)

private struct InstallerClassicButtonStyle: ButtonStyle {
    var isPrimary: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: isPrimary ? .medium : .regular))
            .foregroundStyle(isEnabled ? installerText : Color.gray)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .frame(minHeight: 26)
            .background(
                configuration.isPressed
                    ? Color(red: 0xD4 / 255.0, green: 0xD4 / 255.0, blue: 0xD4 / 255.0)
                    : Color(red: 0xEB / 255.0, green: 0xEB / 255.0, blue: 0xEB / 255.0)
            )
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(
                        isEnabled ? (isPrimary ? installerIconCobalt : installerBorder) : installerRule,
                        lineWidth: isPrimary ? 1.5 : 1.0
                    )
            )
            .opacity(isEnabled ? 1.0 : 0.6)
    }
}

private func loadInstallerIcon() -> NSImage? {
    if let url = Bundle.main.url(forResource: "AppIcon-128", withExtension: "png"),
       let img = NSImage(contentsOf: url) {
        return img
    }
    return NSApp.applicationIconImage
}

private func loadBundledManifest() -> InstallerManifest {
    let fallback = InstallerManifest(
        appVersion: CoreBridge.version(),
        distributionMode: .publicSourceOnly
    )
    guard let url = Bundle.main.url(forResource: "InstallerManifest", withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let decoded = try? JSONDecoder().decode(InstallerManifest.self, from: data) else {
        return fallback
    }
    return decoded
}

private func resolveResourceURL(relPath: String) -> URL? {
    guard let resURL = Bundle.main.resourceURL else { return nil }
    let url = resURL.appendingPathComponent(relPath)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
}

private func writeJSONOutput<T: Encodable>(_ value: T, to path: String?) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(value),
          let text = String(data: data, encoding: .utf8) else { return }
    print(text)
    fflush(stdout)
    if let path {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url)
    }
}

private func cliArgValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

@MainActor
private func captureInstallerVisual(to dirPath: String) -> Int32 {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.appearance = NSAppearance(named: .aqua)

    let outDir = URL(fileURLWithPath: dirPath)
    do {
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    } catch {
        fputs("error: failed to create output dir: \(error)\n", stderr)
        return 1
    }

    let size = CGSize(width: 580, height: 460)
    let mockProbe = InstallerDriverProbe(
        bundleExists: true,
        bundleVersion: "5.8.23",
        codesignStrictOK: true,
        teamIdentifier: InstallerConstants.officialICATeamID,
        receiptPresent: true
    )
    let rootView = InstallerContentView(
        snapshotProbe: mockProbe,
        snapshotStatus: "就绪：检测到官方 Epson ICA 5.8.23，将直接安装 MISAKA Scan.app。",
        snapshotLogs: [
            "[probe] bundle=/Library/Image Capture/Devices/EPSON Scanner.app version=5.8.23",
            "[codesign] strict verify PASS TeamIdentifier=TXAEAV5RN4",
            "[receipt] official package receipt verified",
            "[plan] decision=skip_already_installed:5.8.23"
        ],
        snapshotZhCN: true
    )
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
    let hosting = NSHostingView(rootView: rootView)
    hosting.appearance = NSAppearance(named: .aqua)
    hosting.frame = CGRect(origin: .zero, size: size)
    window.contentView = hosting
    window.layoutIfNeeded()
    hosting.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
    hosting.displayIfNeeded()

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size.width) * 2,
        pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fputs("error: failed to allocate NSBitmapImageRep\n", stderr)
        return 1
    }
    rep.size = size
    hosting.cacheDisplay(in: hosting.bounds, to: rep)
    window.orderOut(nil)
    window.contentView = nil
    window.close()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        fputs("error: failed to encode installer PNG\n", stderr)
        fflush(stderr)
        return 1
    }
    let outURL = outDir.appendingPathComponent("mac-08-installer.png")
    do {
        try png.write(to: outURL, options: .atomic)
        print("{\"ok\": true, \"file\": \"mac-08-installer.png\", \"bytes\": \(png.count)}")
        fflush(stdout)
        return 0
    } catch {
        fputs("error: failed to write installer PNG: \(error)\n", stderr)
        fflush(stderr)
        return 1
    }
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
struct MisakaScanInstallerEntry {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if let dir = cliArgValue("--visual-capture-dir", in: args) {
            let code = MainActor.assumeIsolated {
                captureInstallerVisual(to: dir)
            }
            fflush(stdout)
            fflush(stderr)
            exit(code)
        }
        let isCLI = args.contains("--check") || args.contains("--install") || args.contains("--uninstall")
        if isCLI {
            let defaultTimeout: Double
            if args.contains("--install") {
                defaultTimeout = 300.0
            } else if args.contains("--uninstall") {
                defaultTimeout = 60.0
            } else {
                defaultTimeout = 30.0
            }
            let timeoutSec = cliArgValue("--timeout-sec", in: args).flatMap(Double.init) ?? defaultTimeout
            let gate = AsyncCLICompletionGate()
            Task {
                let result = await runCLI(args: args)
                gate.complete(with: result)
            }
            let code = waitForAsyncCLI(gate: gate, timeoutSeconds: timeoutSec)
            exit(code)
        }
        MisakaScanInstallerGUI.main()
    }

    static func runCLI(args: [String]) async -> Int32 {
        let jsonOut = cliArgValue("--json-out", in: args)
        let manifest = loadBundledManifest()
        let engine = InstallerEngine(appVersion: manifest.appVersion)

        if args.contains("--check") {
            let probe = LiveInstallerSystemAdapter().probeOfficialICA()
            let decision = InstallerVersionLogic.evaluate(probe: probe)
            let payload: [String: String] = [
                "version": manifest.appVersion,
                "distributionMode": manifest.distributionMode.rawValue,
                "bundleExists": String(probe.bundleExists),
                "bundleVersion": probe.bundleVersion ?? "missing",
                "codesignStrictOK": String(probe.codesignStrictOK),
                "teamIdentifier": probe.teamIdentifier ?? "none",
                "receiptPresent": String(probe.receiptPresent),
                "decision": decision.label
            ]
            writeJSONOutput(payload, to: jsonOut)
            return 0
        }

        if args.contains("--uninstall") {
            let outcome = engine.runUninstall()
            writeJSONOutput(outcome, to: jsonOut)
            return outcome.ok ? 0 : 1
        }

        // --install
        guard let appURL = resolveResourceURL(relPath: manifest.bundledAppRelPath) else {
            let errOutcome = InstallerOutcome(
                ok: false, cancelled: false, skippedDriverInstall: false,
                installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                decisionLabel: "missing_bundled_app",
                summary: "Bundled MISAKA Scan.app missing inside installer resources.",
                removedPaths: [], logs: []
            )
            writeJSONOutput(errOutcome, to: jsonOut)
            return 1
        }

        var dmgURL: URL?
        if let customDmg = cliArgValue("--vendor-dmg", in: args) {
            dmgURL = URL(fileURLWithPath: customDmg)
        } else if manifest.distributionMode == .privateLocalOnly,
                  let rel = manifest.vendorDmgRelPath {
            dmgURL = resolveResourceURL(relPath: rel)
        }

        let outcome = await engine.runInstall(
            bundledAppURL: appURL,
            dmgURL: dmgURL,
            distributionMode: manifest.distributionMode
        )
        writeJSONOutput(outcome, to: jsonOut)
        return outcome.ok ? 0 : 1
    }
}

struct MisakaScanInstallerGUI: App {
    var body: some Scene {
        WindowGroup("Install MISAKA Scan") {
            InstallerContentView()
                .frame(minWidth: 560, minHeight: 440)
                .preferredColorScheme(.light)
        }
        .defaultSize(width: 580, height: 460)
    }
}

private struct InstallerContentView: View {
    private let manifest = loadBundledManifest()
    private let adapter = LiveInstallerSystemAdapter()
    private let snapshotMode: Bool

    @MisakaViewState private var zhCN: Bool
    @MisakaViewState private var probe: InstallerDriverProbe
    @MisakaViewState private var selectedDmgURL: URL?
    @MisakaViewState private var isRunning: Bool = false
    @MisakaViewState private var statusText: String
    @MisakaViewState private var outcome: InstallerOutcome?
    @MisakaViewState private var logLines: [String]

    init(
        snapshotProbe: InstallerDriverProbe? = nil,
        snapshotStatus: String = "",
        snapshotLogs: [String] = [],
        snapshotZhCN: Bool = Locale.preferredLanguages.first?.hasPrefix("zh") ?? true
    ) {
        self.snapshotMode = snapshotProbe != nil
        self._zhCN = MisakaViewState(initialValue: snapshotZhCN)
        self._probe = MisakaViewState(initialValue: snapshotProbe ?? InstallerDriverProbe(
            bundleExists: false, bundleVersion: nil, codesignStrictOK: false,
            teamIdentifier: nil, receiptPresent: false
        ))
        self._statusText = MisakaViewState(initialValue: snapshotStatus)
        self._logLines = MisakaViewState(initialValue: snapshotLogs)
    }

    var body: some View {
        let decision = InstallerVersionLogic.evaluate(probe: probe)
        VStack(spacing: 0) {
            // Top cobalt accent bar + crisp white brand banner
            Rectangle()
                .fill(installerCobalt)
                .frame(height: 4)

            HStack(spacing: 12) {
                if let icon = loadInstallerIcon() {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 46, height: 46)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(zhCN ? "MISAKA Scan 安装向导" : "MISAKA Scan Installer")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(installerText)
                    Text("v\(manifest.appVersion)  macOS Apple Silicon")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(installerSecondary)
                }

                Spacer()

                if manifest.distributionMode == .privateLocalOnly {
                    Text(zhCN ? "仅限私人本地验收" : "Private Local Only")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16))
                        .foregroundStyle(Color(red: 0xB5 / 255.0, green: 0x56 / 255.0, blue: 0x00 / 255.0))
                        .overlay(Rectangle().stroke(Color.orange.opacity(0.45), lineWidth: 1))
                }

                Toggle(zhCN ? "中文" : "zh-CN", isOn: $zhCN)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 16)
            .frame(height: 68)
            .background(Color.white)
            .overlay(alignment: .bottom) {
                VStack(spacing: 0) {
                    Rectangle().fill(installerRule).frame(height: 1)
                    Rectangle().fill(Color.white).frame(height: 1)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(zhCN ? "官方 Epson ICA 5.8.23 驱动检测" : "Official Epson ICA 5.8.23 Check")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(installerText)
                    Rectangle().fill(installerRule).frame(height: 1)

                    Text(driverStatusDescription(decision))
                        .font(.system(size: 11.5))
                        .foregroundStyle(installerText)
                    Text(zhCN
                         ? "不会修改或重签名原厂驱动；安装原厂驱动时需通过 macOS 管理员授权并确认官方许可协议。卸载 MISAKA Scan 时会保留共用官方驱动。"
                         : "Vendor driver is never modified or re-signed; standard macOS admin auth and official Epson EULA apply. Uninstalling MISAKA Scan preserves the shared official driver.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(installerSecondary)

                    if case .installOfficialRequired = decision {
                        dmgPickerRow()
                    } else if case .upgradeOfficialRecommended = decision {
                        dmgPickerRow()
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white)
                .overlay(Rectangle().stroke(installerRule, lineWidth: 1))

                if !statusText.isEmpty {
                    Text(statusText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(outcome?.ok == false ? Color(red: 0xB3 / 255.0, green: 0x26 / 255.0, blue: 0x1E / 255.0) : installerText)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(logLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(installerText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(8)
                }
                .frame(minHeight: 118)
                .background(Color.white)
                .overlay(Rectangle().stroke(installerBorder, lineWidth: 1))

                HStack(spacing: 8) {
                    Button(zhCN ? "刷新状态" : "Refresh") {
                        refreshProbe()
                    }
                    .buttonStyle(InstallerClassicButtonStyle())
                    .disabled(isRunning)

                    Button(zhCN ? "卸载 MISAKA Scan（保留官方驱动）" : "Uninstall App (Keep ICA)") {
                        runUninstall()
                    }
                    .buttonStyle(InstallerClassicButtonStyle())
                    .disabled(isRunning)

                    Spacer()

                    Button(zhCN ? "安装 MISAKA Scan" : "Install MISAKA Scan") {
                        runInstall()
                    }
                    .buttonStyle(InstallerClassicButtonStyle(isPrimary: true))
                    .disabled(isRunning)
                }
            }
            .padding(16)
        }
        .background(installerBg)
        .preferredColorScheme(.light)
        .onAppear {
            guard !snapshotMode else { return }
            refreshProbe()
            if manifest.distributionMode == .privateLocalOnly,
               let rel = manifest.vendorDmgRelPath,
               let bundledDmg = resolveResourceURL(relPath: rel) {
                selectedDmgURL = bundledDmg
            }
        }
    }

    @ViewBuilder
    private func dmgPickerRow() -> some View {
        HStack(spacing: 8) {
            if let dmg = selectedDmgURL {
                Text(dmg.lastPathComponent)
                    .font(.system(size: 10.5, design: .monospaced))
                    .lineLimit(1)
            } else {
                Text(zhCN ? "未选择官方 ESICA_5.8.23.dmg" : "No official ESICA_5.8.23.dmg selected")
                    .font(.system(size: 10.5))
                    .foregroundStyle(installerSecondary)
            }
            Spacer()
            Button(zhCN ? "官方下载页" : "Official Download") {
                if let url = URL(string: manifest.officialDownloadURL) {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(InstallerClassicButtonStyle())
            Button(zhCN ? "选择 DMG..." : "Choose DMG...") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowedFileTypes = ["dmg"]
                if panel.runModal() == .OK {
                    selectedDmgURL = panel.url
                }
            }
            .buttonStyle(InstallerClassicButtonStyle())
        }
        .padding(.top, 2)
    }

    private func driverStatusDescription(_ decision: InstallerDriverDecision) -> String {
        switch decision {
        case .skipAlreadyInstalled(let v):
            return zhCN
                ? "已检测到已验证官方 Epson ICA \(v)（TeamIdentifier=\(InstallerConstants.officialICATeamID)），将跳过驱动安装。"
                : "Verified official Epson ICA \(v) detected (TeamIdentifier=\(InstallerConstants.officialICATeamID)); driver install will be skipped."
        case .installOfficialRequired:
            return zhCN
                ? "未检测到官方 Epson ICA 5.8.23。安装前将通过 macOS 标准安装器运行原版签名包。"
                : "Official Epson ICA 5.8.23 not found. macOS Installer will launch the unmodified signed vendor package."
        case .upgradeOfficialRecommended(let v):
            return zhCN
                ? "检测到较旧官方 Epson ICA \(v)，建议升级至 5.8.23。"
                : "Older official Epson ICA \(v) detected; upgrade to 5.8.23 recommended."
        case .refuseUnknownOrTampered(let reason):
            return zhCN
                ? "检测到未知或签名异常驱动，已停止覆盖：\(reason)"
                : "Unknown or tampered driver detected; refusing to overwrite: \(reason)"
        }
    }

    private func refreshProbe() {
        probe = adapter.probeOfficialICA()
    }

    private func runInstall() {
        guard let appURL = resolveResourceURL(relPath: manifest.bundledAppRelPath) else {
            statusText = zhCN ? "安装包内缺少 MISAKA Scan.app 载荷。" : "Bundled MISAKA Scan.app payload missing."
            return
        }
        isRunning = true
        logLines = []
        statusText = zhCN ? "正在执行安装..." : "Installing..."
        let engine = InstallerEngine(adapter: adapter, appVersion: manifest.appVersion)
        let dmg = selectedDmgURL
        let mode = manifest.distributionMode
        Task {
            let result = await engine.runInstall(
                bundledAppURL: appURL,
                dmgURL: dmg,
                distributionMode: mode
            ) { entry in
                Task { @MainActor in
                    logLines.append("[\(entry.stage)] \(entry.message)")
                }
            }
            await MainActor.run {
                outcome = result
                statusText = result.summary
                isRunning = false
                refreshProbe()
            }
        }
    }

    private func runUninstall() {
        isRunning = true
        logLines = []
        let engine = InstallerEngine(adapter: adapter, appVersion: manifest.appVersion)
        let result = engine.runUninstall { entry in
            logLines.append("[\(entry.stage)] \(entry.message)")
        }
        outcome = result
        statusText = result.summary
        isRunning = false
        refreshProbe()
    }
}
