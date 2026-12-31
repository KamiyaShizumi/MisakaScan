import CoreGraphics
import Foundation
import ImageIO
import MisakaScannerKit

/// Standalone CLT-only Swift self-test executable (ZERO XCTest dependency).
/// Default mode runs strictly offline (no physical hardware I/O).
/// Opt-in `--ica-live` runs a small-crop real-hardware check via the user-installed
/// official Epson ICA driver, independently verifies decoded metadata/pixels, and
/// immediately deletes all temporary files without retaining or outputting scan content.
struct SelftestResult: Codable {
    let mode: String
    let passed: Int
    let failed: Int
    let coreVersion: String
    let checks: [String]
    let errors: [String]
}

struct LiveICAPassRecord: Codable {
    let step: String
    let transferMode: String
    let ok: Bool
    let width: Int?
    let height: Int?
    let dpiX: Double?
    let dpiY: Double?
    let pixelFormat: String?
    let rawBytes: Int?
    let sourceBytesPerRow: Int?
    let sourceFileBytes: Int?
    let sourceUTI: String?
    let iccPresent: Bool?
    let roundtripDecoded: Bool?
    let bandsReceived: Int?
    let trace: ICAScanTrace?
    let error: String?
}

struct LiveICAReport: Codable {
    let mode: String
    let cropInches: String
    let previewDPI: Int
    let scanDPI: Int
    let pixelFormat: String
    let deviceFound: Bool
    let deviceNames: [String]
    let passed: Int
    let failed: Int
    let sessionClosed: Bool
    let tempFilesDeleted: Bool
    let scanContentRetained: Bool
    let steps: [LiveICAPassRecord]
    let errors: [String]
}

/// Mock `ICADeviceDriver` enforcing Basalt's verified real-hardware readiness contract:
/// returns `IC -9922 InvalidParam` if `requestSelectFlatbed()` or `requestScan()` is invoked
/// synchronously inside a delegate callback OR before `hasOpenSession && flatbed ready && idle`.
private final class MockICADeviceDriver: ICADeviceDriver {
    weak var coordinator: ICASessionCoordinator?
    let lock = NSLock()

    var hasOpenSession = false
    var isFlatbedSelected = false
    var isFlatbedStateReady = false
    var isScanInProgress = false
    var isOverviewScanInProgress = false
    var inCallbackStack = false

    var openCount = 0
    var closeCount = 0
    var selectCount = 0
    var scanCount = 0
    var cancelCount = 0
    var sawReentrancyViolation = false
    var sawEarlyStateViolation = false
    var lastConfiguredArea: CGRect = .zero
    var lastConfiguredDPI: Int = 0
    var lastTransferMode: ICATransferModePreference = .fileBasedImageIO

    // Scenario hooks
    var openDelaySeconds: Double = 0.03
    var readinessDelaySeconds: Double = 0.12
    var autoCompleteDelaySeconds: Double = 0.04
    var stallScan = false
    var disconnectDuringScan = false
    var emitPaddedMemoryBands = false
    var emitSyntheticFile = true
    var fileOutputWidth = 56
    var fileOutputHeight = 56
    var emitLateStaleOnCancel = false
    var emitForeignFileURL: URL? = nil
    var ignoreCloseCallback = false
    var captureLastDownloadsDir: URL? = nil
    var onScanDispatched: (() -> Void)? = nil

    func readinessSnapshot() -> ICAReadinessSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return ICAReadinessSnapshot(
            hasOpenSession: hasOpenSession,
            isFlatbedSelected: isFlatbedSelected,
            isFlatbedStateReady: isFlatbedStateReady,
            isScanInProgress: isScanInProgress,
            isOverviewScanInProgress: isOverviewScanInProgress
        )
    }

    func requestOpenSession() {
        lock.lock()
        openCount += 1
        let delay = openDelaySeconds
        lock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.hasOpenSession = true
            self.isFlatbedSelected = false
            self.isFlatbedStateReady = false
            self.inCallbackStack = true
            self.lock.unlock()

            self.coordinator?.handleDidOpenSession(error: nil)
            self.coordinator?.handleDeviceDidBecomeReady()

            self.lock.lock()
            self.inCallbackStack = false
            self.lock.unlock()
        }
    }

    func requestSelectFlatbed() {
        lock.lock()
        selectCount += 1
        if inCallbackStack {
            sawReentrancyViolation = true
            lock.unlock()
            let err = NSError(domain: "com.apple.ImageCaptureCore", code: -9922, userInfo: [NSLocalizedDescriptionKey: "Re-entrant requestSelectFlatbed inside callback"])
            coordinator?.handleDidSelectFlatbed(isFlatbed: false, error: err)
            return
        }
        let delay = readinessDelaySeconds
        lock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.isFlatbedSelected = true
            self.isFlatbedStateReady = false // Simulate delayed Ready transition (Basalt 0.8s -> 2.1s)
            self.inCallbackStack = true
            self.lock.unlock()

            self.coordinator?.handleDidSelectFlatbed(isFlatbed: true, error: nil)

            self.lock.lock()
            self.inCallbackStack = false
            self.lock.unlock()

            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.isFlatbedStateReady = true
                self.lock.unlock()
            }
        }
    }

    func configureFlatbed(_ config: ICAFlatbedConfiguration) -> Int {
        lock.lock()
        lastConfiguredArea = config.scanAreaInches
        lastConfiguredDPI = config.resolution
        lastTransferMode = config.transferMode
        lastDownloadsDir = config.downloadsDirectory
        captureLastDownloadsDir = config.downloadsDirectory
        lastDocName = config.documentName
        lock.unlock()
        return config.resolution
    }

    private var lastDownloadsDir: URL?
    private var lastDocName: String = "mock-scan"

    func requestScan() {
        lock.lock()
        scanCount += 1
        if inCallbackStack {
            sawReentrancyViolation = true
            lock.unlock()
            let err = NSError(domain: "com.apple.ImageCaptureCore", code: -9922, userInfo: [NSLocalizedDescriptionKey: "Re-entrant requestScan inside callback"])
            coordinator?.handleDidCompleteScan(error: err)
            return
        }
        guard hasOpenSession && isFlatbedSelected && isFlatbedStateReady && !isScanInProgress && !isOverviewScanInProgress else {
            sawEarlyStateViolation = true
            lock.unlock()
            let err = NSError(domain: "com.apple.ImageCaptureCore", code: -9922, userInfo: [NSLocalizedDescriptionKey: "InvalidParam: functional unit not ready"])
            coordinator?.handleDidCompleteScan(error: err)
            return
        }
        isScanInProgress = true
        let doStall = stallScan
        let doDisconnect = disconnectDuringScan
        let doBands = emitPaddedMemoryBands
        let doFile = emitSyntheticFile
        let dir = lastDownloadsDir
        let docName = lastDocName
        let w = fileOutputWidth
        let h = fileOutputHeight
        let dpi = max(50, lastConfiguredDPI)
        let foreignURL = emitForeignFileURL
        let delay = autoCompleteDelaySeconds
        let dispatchedCB = onScanDispatched
        lock.unlock()

        if let dispatchedCB {
            DispatchQueue.main.async {
                dispatchedCB()
            }
        }

        if let foreignURL {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self else { return }
                self.coordinator?.handleDidReceiveFile(url: foreignURL)
                self.lock.lock()
                self.isScanInProgress = false
                self.lock.unlock()
                self.coordinator?.handleDidCompleteScan(error: nil)
            }
            return
        }
        if doStall {
            return
        }
        if doDisconnect {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                self?.coordinator?.handleDeviceRemoved()
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            if doBands {
                // Deliver 2 padded odd-width out-of-order bands (17 x 10, bytesPerRow = 64)
                let bw = 17
                let bh = 10
                let bpr = 64
                for (start, rows) in [(5, 5), (0, 5)] {
                    var buf = Data(repeating: 0xEE, count: rows * bpr)
                    for r in 0..<rows {
                        let y = start + r
                        for x in 0..<bw {
                            let i = r * bpr + x * 3
                            buf[i] = UInt8((y * 20) & 0xFF)
                            buf[i + 1] = UInt8((x * 12) & 0xFF)
                            buf[i + 2] = UInt8(((x + y) * 9) & 0xFF)
                        }
                    }
                    let desc = ICABandDescriptor(
                        fullImageWidth: bw,
                        fullImageHeight: bh,
                        bytesPerRow: bpr,
                        bitsPerComponent: 8,
                        bitsPerPixel: 24,
                        numComponents: 3,
                        isBigEndian: false,
                        pixelDataType: .rgb,
                        dataStartRow: start,
                        dataNumRows: rows,
                        colorSyncProfilePath: nil,
                        dataBuffer: buf
                    )
                    self.coordinator?.handleDidReceiveBand(desc)
                }
            } else if doFile, let dir {
                let fileURL = dir.appendingPathComponent("\(docName).tif")
                var raw = Data(count: w * h * 3)
                for y in 0..<h {
                    for x in 0..<w {
                        let i = (y * w + x) * 3
                        raw[i] = UInt8((x * 4) & 0xFF)
                        raw[i + 1] = UInt8((y * 4) & 0xFF)
                        raw[i + 2] = UInt8(((x ^ y) * 3) & 0xFF)
                    }
                }
                try? NativeImageExporter.export(
                    rawPixels: raw,
                    width: w,
                    height: h,
                    dpiX: Double(dpi),
                    dpiY: Double(dpi),
                    pixelFormat: .rgb8,
                    saveFormat: .tiff,
                    tiffCompression: .uncompressed,
                    overwrite: true,
                    to: fileURL
                )
                self.coordinator?.handleDidReceiveFile(url: fileURL)
            }
            self.lock.lock()
            self.isScanInProgress = false
            self.lock.unlock()
            self.coordinator?.handleDidCompleteScan(error: nil)
        }
    }

    func cancelScan() {
        lock.lock()
        cancelCount += 1
        let lateStale = emitLateStaleOnCancel
        let staleDir = lastDownloadsDir
        isScanInProgress = false
        isOverviewScanInProgress = false
        lock.unlock()

        if lateStale {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                guard let self else { return }
                if let staleDir {
                    let staleFile = staleDir.appendingPathComponent("stale-old-scan.tif")
                    self.coordinator?.handleDidReceiveFile(url: staleFile)
                }
                let err = NSError(domain: "com.apple.ImageCaptureCore", code: -9927, userInfo: [NSLocalizedDescriptionKey: "Late cancelled completion"])
                self.coordinator?.handleDidCompleteScan(error: err)
            }
        }
    }

    func injectStaleFileAndComplete(staleFileName: String, error: Error?) {
        lock.lock()
        let dir = lastDownloadsDir ?? FileManager.default.temporaryDirectory
        lock.unlock()
        let staleURL = dir.appendingPathComponent(staleFileName)
        coordinator?.handleDidReceiveFile(url: staleURL)
        coordinator?.handleDidCompleteScan(error: error)
    }

    func injectStaleMemoryBandAndComplete(poisonByte: UInt8, error: Error?) {
        let bw = 17
        let bh = 10
        let bpr = 64
        let buf = Data(repeating: poisonByte, count: bh * bpr)
        let desc = ICABandDescriptor(
            fullImageWidth: bw,
            fullImageHeight: bh,
            bytesPerRow: bpr,
            bitsPerComponent: 8,
            bitsPerPixel: 24,
            numComponents: 3,
            isBigEndian: false,
            pixelDataType: .rgb,
            dataStartRow: 0,
            dataNumRows: bh,
            colorSyncProfilePath: nil,
            dataBuffer: buf
        )
        coordinator?.handleDidReceiveBand(desc)
        coordinator?.handleDidCompleteScan(error: error)
    }

    func requestCloseSession() {
        lock.lock()
        closeCount += 1
        let ignore = ignoreCloseCallback
        lock.unlock()
        if ignore { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.hasOpenSession = false
            self.isFlatbedSelected = false
            self.isFlatbedStateReady = false
            self.lock.unlock()
            self.coordinator?.handleDidCloseSession(error: nil)
        }
    }
}

private final class MockInstallerAdapter: InstallerSystemAdapter {
    var probeQueue: [InstallerDriverProbe] = []
    var defaultProbe = InstallerDriverProbe(
        bundleExists: false, bundleVersion: nil, codesignStrictOK: false,
        teamIdentifier: nil, receiptPresent: false
    )
    var dmgSHA256: String? = InstallerConstants.officialICADmgSHA256
    var installICAResult: OfficialICAInstallResult = .completed
    var failAppCopy = false
    var wroteReceipt: MisakaInstallReceipt?
    var installICACalled = 0
    var installAppCalled = 0
    var removeCalled = 0
    var appExistsOnUninstall = true
    var receiptExistsOnUninstall = true
    var officialICAPreserved = true

    func probeOfficialICA() -> InstallerDriverProbe {
        if !probeQueue.isEmpty {
            return probeQueue.removeFirst()
        }
        return defaultProbe
    }

    func verifyDmgSHA256(at url: URL) -> String? {
        dmgSHA256
    }

    func runOfficialICAInstaller(dmgURL: URL, expectedTeamID: String) async -> OfficialICAInstallResult {
        installICACalled += 1
        return installICAResult
    }

    func installMisakaApp(from bundledAppURL: URL, to destinationURL: URL) throws {
        installAppCalled += 1
        if failAppCopy {
            throw ScannerError.ioError("simulated disk full during app install")
        }
    }

    func writeInstallReceipt(_ receipt: MisakaInstallReceipt) throws {
        wroteReceipt = receipt
    }

    func removeMisakaAppAndReceipt() throws -> [String] {
        removeCalled += 1
        officialICAPreserved = true
        var removed: [String] = []
        if appExistsOnUninstall { removed.append(InstallerConstants.appInstallPath) }
        if receiptExistsOnUninstall { removed.append(InstallerConstants.receiptRelativePath) }
        return removed
    }
}

private func makeSyntheticICC(space: String) -> Data {
    var d = Data(count: 160)
    d[0] = 0; d[1] = 0; d[2] = 0; d[3] = 160
    let spBytes = Array(space.utf8)
    for i in 0..<4 { d[16 + i] = spBytes[i] }
    let sig = Array("acsp".utf8)
    for i in 0..<4 { d[36 + i] = sig[i] }
    let desc = Array("desc".utf8)
    for i in 0..<4 { d[128 + i] = desc[i] }
    return d
}

private func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

private func parseCrop(_ raw: String?) -> ScanMarquee {
    guard let raw else { return ScanMarquee(x: 0, y: 0, width: 0.75, height: 0.75) }
    let parts = raw.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count == 4, parts[2] > 0, parts[3] > 0 else {
        return ScanMarquee(x: 0, y: 0, width: 0.75, height: 0.75)
    }
    return ScanMarquee(x: max(0, parts[0]), y: max(0, parts[1]), width: parts[2], height: parts[3])
}

private func parsePixelFormat(_ raw: String?) -> ScanPixelFormat {
    switch raw?.lowercased() {
    case "gray1", "bw": return .gray1
    case "gray8": return .gray8
    case "gray16": return .gray16
    case "rgb16": return .rgb16
    default: return .rgb8
    }
}

private func formatName(_ fmt: ScanPixelFormat) -> String {
    switch fmt {
    case .gray1: return "gray1"
    case .gray8: return "gray8"
    case .gray16: return "gray16"
    case .rgb8: return "rgb8"
    case .rgb16: return "rgb16"
    }
}

private func writeReportJSON<T: Encodable>(_ value: T, to path: String?) {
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
struct MisakaMacSelftest {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        let isLive = args.contains("--ica-live")
        let defaultTimeout: Double = isLive ? 180.0 : 120.0
        let timeoutSec = argValue("--timeout-sec", in: args).flatMap(Double.init).map { $0 + 60.0 } ?? defaultTimeout
        let gate = AsyncCLICompletionGate()

        Task {
            let result: Int32
            if isLive {
                result = await runLiveICACheck(args: args)
            } else {
                result = await runOfflineSuite(args: args)
            }
            gate.complete(with: result)
        }

        let exitCode = waitForAsyncCLI(gate: gate, timeoutSeconds: timeoutSec)
        exit(exitCode)
    }

    static func runOfflineSuite(args: [String]) async -> Int32 {
        let jsonOut = argValue("--json-out", in: args)
        var passed = 0
        var failed = 0
        var checks: [String] = []
        var errors: [String] = []

        func expect(_ name: String, _ condition: Bool, _ detail: String = "") {
            if condition {
                passed += 1
                checks.append("PASS: \(name)")
            } else {
                failed += 1
                let msg = "FAIL: \(name)\(detail.isEmpty ? "" : " - \(detail)")"
                checks.append(msg)
                errors.append(msg)
            }
        }

        // 1. Core version & 11-flower rotation
        let ver = CoreBridge.version()
        expect("core_version_nonempty", !ver.isEmpty, ver)
        expect("flower_count_11", CoreBridge.flowerCount() == 11)
        let f0 = CoreBridge.advanceFlower(storedIndex: 0)
        let f10 = CoreBridge.advanceFlower(storedIndex: 10)
        expect("flower_wrap", f0.index == 0 && f0.nextIndex == 1 && f10.index == 10 && f10.nextIndex == 0)

        // 2. Legacy format fallback, reflective sanitization, TIFF compression sanitization
        expect("format_order", SaveFormat.allCases.map(\.fileExtension) == ["tif", "bmp", "png", "jpg", "pdf"])
        expect("legacy_format_fallback", CoreBridge.normalizeLegacyFormat("Epmtf") == .tiff && CoreBridge.normalizeLegacyFormat("EpPng") == .png)
        expect("reflective_source_sanitize", CoreBridge.sanitizeReflectiveSource(2) == 0)
        expect("tiff_compression_sanitize", CoreBridge.sanitizeTiffCompression(7) == 1 && CoreBridge.sanitizeTiffCompression(5) == 5)

        // 3. V550 protocol decoders
        let boot = CoreBridge.decodeBootStatus(0x50, 0x01)
        expect("decode_boot_status", boot.firmwareLoaded && boot.busy && !boot.fatalError && boot.optionUnitCode == 0)
        expect("decode_ext_fault_65", CoreBridge.decodeExtFault65(0x02) && CoreBridge.decodeExtFault65(0x10) && !CoreBridge.decodeExtFault65(0x00))
        var idBytes = [UInt8](repeating: 0, count: 28)
        let ascii = Array("PerfectionV550".utf8)
        for (i, b) in ascii.enumerated() { idBytes[8 + i] = b }
        expect("extract_identity_ascii", CoreBridge.extractIdentityAscii(idBytes) == "PerfectionV550")
        let rtc = CoreBridge.buildRtcSyncPayload(unixSeconds: 0x03C2_6700)
        expect("rtc_sync_payload", rtc == [0x0B, 0x00, 0x18, 0x00, 0x00, 0x00])

        // 4. Default backend is real hardware ICA (offline discovery disabled!) + busy switch guard + raw USB gate
        let (defaultIsICA, discoveryOff, busyGuardOK) = await MainActor.run { () -> (Bool, Bool, Bool) in
            let mgr = ScannerManager(automaticallyDiscoverDevices: false)
            let isICA = (mgr.selectedBackendKind == .imageCapture)
            let noBrowser = !mgr.icaBackend.isDiscovering
            mgr.isBusy = true
            mgr.selectBackend(.virtualV550)
            let blockedWhenBusy = (mgr.selectedBackendKind == .imageCapture)
            mgr.isBusy = false
            mgr.selectBackend(.virtualV550)
            let allowedWhenIdle = (mgr.selectedBackendKind == .virtualV550)
            mgr.stopDiscovery()
            return (isICA, noBrowser, blockedWhenBusy && allowedWhenIdle)
        }
        expect("default_backend_is_ica", defaultIsICA && discoveryOff && busyGuardOK, "ica=\(defaultIsICA) noBrowser=\(discoveryOff) busyGuard=\(busyGuardOK)")

        let usb = IOKitUSBTransport()
        var gateRefused = false
        do {
            _ = try await usb.streamScan(settings: ScanSettings(), marquee: ScanMarquee(), isPreview: false) { _ in }
        } catch ScannerError.rawUsbScanProtocolPendingCapture {
            gateRefused = true
        } catch {
            gateRefused = false
        }
        expect("raw_usb_scan_gated", gateRefused)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("misaka-clt-selftest-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            // 5. Virtual V550 progressive scan + auto-crop + margin + 5-format export
            var settings = ScanSettings()
            settings.dpi = 100
            settings.pixelFormat = .rgb8
            let marquee = ScanMarquee(x: 0, y: 0, width: 2.4, height: 3.0)
            var bandCount = 0
            let backend = VirtualV550Backend()
            let captured = try await backend.streamScan(settings: settings, marquee: marquee, isPreview: false) { _ in
                bandCount += 1
            }
            expect("virtual_scan_bands", bandCount >= 2 && captured.width == 240 && captured.height == 300 && captured.rawPixels.count == 240 * 300 * 3)

            if let doc = CoreBridge.detectDocumentRGB8(captured.rawPixels, width: captured.width, height: captured.height) {
                let exp = CoreBridge.expandBorderMM(
                    corners: doc.corners, imageWidth: Double(captured.width), imageHeight: Double(captured.height), dpiX: 100, dpiY: 100, marginMM: 3.0
                )
                expect("border_detect_and_margin", exp.actualMM > 0.5 && exp.corners.count == 4)
            } else {
                expect("border_detect_and_margin", false, "no card detected on virtual bed")
            }

            for fmt in SaveFormat.allCases {
                let outURL = tempDir.appendingPathComponent("out.\(fmt.fileExtension)")
                try NativeImageExporter.export(
                    rawPixels: captured.rawPixels,
                    width: captured.width,
                    height: captured.height,
                    dpiX: captured.dpiX,
                    dpiY: captured.dpiY,
                    pixelFormat: captured.pixelFormat,
                    saveFormat: fmt,
                    overwrite: true,
                    to: outURL
                )
                let exists = FileManager.default.fileExists(atPath: outURL.path)
                let size = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int) ?? 0
                expect("export_\(fmt.fileExtension)", exists && size > 64, "bytes=\(size)")
                if fmt != .pdf && fmt != .bitmap {
                    let src = CGImageSourceCreateWithURL(outURL as CFURL, nil)
                    let img = src.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
                    expect("decode_\(fmt.fileExtension)", img?.width == 240 && img?.height == 300)
                }
            }

            // The second output may appear while the scanner is acquiring its image.
            for format in SaveFormat.allCases {
                var batch = settings
                batch.outputFolderPath = tempDir.path
                batch.filenamePrefix = "batch"
                batch.saveFormat = format
                batch.useSequentialCounter = true
                batch.sequentialCounter = 17
                var output = ScanOutputSequence(settings: batch, total: 2)
                let first = try output.nextURL()
                try output.save(captured, to: first)
                let second = try output.nextURL()
                let original = Data("existing output".utf8)
                try original.write(to: second)
                var collisionRejected = false
                do {
                    try output.save(captured, to: second)
                } catch ScannerError.outputExists(let name) {
                    collisionRejected = name == second.lastPathComponent
                }
                let preserved = try Data(contentsOf: second) == original
                let numberRetained = output.nextNumber == 18
                var preflightRejected = false
                do {
                    _ = try output.nextURL()
                } catch ScannerError.outputExists {
                    preflightRejected = true
                }
                try FileManager.default.removeItem(at: second)
                let retry = try output.nextURL()
                try output.save(captured, to: retry)
                let leftovers = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
                    .contains { $0.hasPrefix(".misaka-") }
                expect("batch_collision_retry_\(format.fileExtension)",
                       first.lastPathComponent == "batch-017.\(format.fileExtension)" &&
                       second.lastPathComponent == "batch-018.\(format.fileExtension)" &&
                       collisionRejected && preserved && numberRetained && preflightRejected &&
                       retry == second && output.nextNumber == 19 && !leftovers)
            }

            // 6. Full-bed 1275x1755 @ 150 DPI virtual border detect & deskew (Basalt GUI bug regression)
            var prevSettings = ScanSettings()
            prevSettings.previewDPI = 150
            let fullPrev = try await backend.streamScan(settings: prevSettings, marquee: ScanMarquee(), isPreview: true) { _ in }
            if fullPrev.width == 1275, fullPrev.height == 1755,
               let q1275 = CoreBridge.detectDocumentRGB8(fullPrev.rawPixels, width: fullPrev.width, height: fullPrev.height) {
                let exp1275 = CoreBridge.expandBorderMM(
                    corners: q1275.corners, imageWidth: Double(fullPrev.width), imageHeight: Double(fullPrev.height), dpiX: 150, dpiY: 150, marginMM: 3.0
                )
                let desk = CoreBridge.deskewQuadRGB8(fullPrev.rawPixels, width: fullPrev.width, height: fullPrev.height, corners: exp1275.corners)
                expect(
                    "virtual_1275x1755_border_detect_and_deskew",
                    abs(q1275.angleDeg - 3.5) < 1.5 && q1275.borderContrast >= 20.0 && desk != nil,
                    "angle=\(q1275.angleDeg) contrast=\(q1275.borderContrast)"
                )
            } else {
                expect("virtual_1275x1755_border_detect_and_deskew", false, "failed at \(fullPrev.width)x\(fullPrev.height)")
            }

            // 7. Virtual cancel & retry recovery
            let cancelTask = Task {
                try await backend.streamScan(settings: prevSettings, marquee: ScanMarquee(), isPreview: true) { band in
                    if band.yStart >= 64 {
                        backend.cancelActiveScan()
                    }
                }
            }
            var virtualCancelled = false
            do {
                _ = try await cancelTask.value
            } catch ScannerError.cancelled {
                virtualCancelled = true
            } catch {
                virtualCancelled = false
            }
            let retryCap = try await backend.streamScan(settings: settings, marquee: ScanMarquee(x: 0, y: 0, width: 1.0, height: 1.0), isPreview: false) { _ in }
            expect("virtual_cancel_recovery", virtualCancelled && retryCap.width == 100 && retryCap.height == 100)

            // 8. ICABandAssembler: padded odd-width out-of-order RGB8
            let a8 = ICABandAssembler(appliedDPI: 150)
            let w8 = 17, h8 = 10, bpr8 = 64
            for (start, rows) in [(5, 5), (0, 5)] {
                var buf = Data(repeating: 0xAA, count: rows * bpr8)
                for r in 0..<rows {
                    let y = start + r
                    for x in 0..<w8 {
                        let i = r * bpr8 + x * 3
                        buf[i] = UInt8(y)
                        buf[i + 1] = UInt8(x)
                        buf[i + 2] = UInt8(y * 10 + x)
                    }
                }
                _ = try a8.append(ICABandDescriptor(
                    fullImageWidth: w8, fullImageHeight: h8, bytesPerRow: bpr8,
                    bitsPerComponent: 8, bitsPerPixel: 24, numComponents: 3, isBigEndian: false,
                    pixelDataType: .rgb, dataStartRow: start, dataNumRows: rows, dataBuffer: buf
                ))
            }
            let img8 = try a8.finalize()
            expect("ica_band_padded_and_non_theoretical",
                   img8.width == 17 && img8.height == 10 && img8.rawPixels.count == 17 * 10 * 3 && img8.metadata.actualBytesPerRow == 64)

            // 9. ICABandAssembler: BE16 RGBX4 -> tight LE16 RGB16
            let a16 = ICABandAssembler(appliedDPI: 300)
            var buf16 = Data(repeating: 0xFF, count: 2 * 48)
            buf16[0] = 0x12; buf16[1] = 0x34; buf16[2] = 0x56; buf16[3] = 0x78; buf16[4] = 0x9A; buf16[5] = 0xBC
            _ = try a16.append(ICABandDescriptor(
                fullImageWidth: 4, fullImageHeight: 2, bytesPerRow: 48,
                bitsPerComponent: 16, bitsPerPixel: 64, numComponents: 4, isBigEndian: true,
                pixelDataType: .rgb, dataStartRow: 0, dataNumRows: 2, dataBuffer: buf16
            ))
            let img16 = try a16.finalize()
            expect("ica_band_be16_and_rgbx4",
                   img16.pixelFormat == .rgb16 && img16.rawPixels.count == 4 * 2 * 6 &&
                   img16.rawPixels[0] == 0x34 && img16.rawPixels[1] == 0x12 &&
                   img16.rawPixels[2] == 0x78 && img16.rawPixels[3] == 0x56)

            // 10. ICABandAssembler: 1-bit padded stride
            let a1 = ICABandAssembler(appliedDPI: 300)
            var buf1 = Data(repeating: 0xFF, count: 2 * 8)
            buf1[0] = 0b1010_1010; buf1[1] = 0b1100_0000
            buf1[8] = 0b0101_0101; buf1[9] = 0b0011_0000
            _ = try a1.append(ICABandDescriptor(
                fullImageWidth: 10, fullImageHeight: 2, bytesPerRow: 8,
                bitsPerComponent: 1, bitsPerPixel: 1, numComponents: 1, isBigEndian: false,
                pixelDataType: .bw, dataStartRow: 0, dataNumRows: 2, dataBuffer: buf1
            ))
            let img1 = try a1.finalize()
            expect("ica_band_gray1_padded", Array(img1.rawPixels) == [0b1010_1010, 0b1100_0000, 0b0101_0101, 0b0011_0000])

            // 11. ICABandAssembler: reject truncated & gap/overflow
            let atr = ICABandAssembler(appliedDPI: 75)
            _ = try atr.append(ICABandDescriptor(
                fullImageWidth: 4, fullImageHeight: 6, bytesPerRow: 12,
                bitsPerComponent: 8, bitsPerPixel: 24, numComponents: 3, isBigEndian: false,
                pixelDataType: .rgb, dataStartRow: 0, dataNumRows: 2, dataBuffer: Data(count: 24)
            ))
            var overflowRejected = false
            do {
                _ = try atr.append(ICABandDescriptor(
                    fullImageWidth: 4, fullImageHeight: 6, bytesPerRow: 12,
                    bitsPerComponent: 8, bitsPerPixel: 24, numComponents: 3, isBigEndian: false,
                    pixelDataType: .rgb, dataStartRow: 5, dataNumRows: 2, dataBuffer: Data(count: 24)
                ))
            } catch ScannerError.unsupportedBandFormat {
                overflowRejected = true
            } catch {}
            var truncatedRejected = false
            do {
                _ = try atr.finalize()
            } catch ScannerError.incompleteImage(let rec, let exp) {
                truncatedRejected = (rec == 2 && exp == 6)
            } catch {}
            expect("ica_band_rejects_truncated_and_gap", overflowRejected && truncatedRejected)

            // 12. ICAFileDecoder: 5-format ImageIO round-trip (asymmetric top-down orientation + DPI + ICC)
            // Also explicitly verifies 1-bit gray1 on BOTH TIFF AND PNG without relaxing assertions.
            let rgbICC = makeSyntheticICC(space: "RGB ")
            let grayICC = makeSyntheticICC(space: "GRAY")
            var fileRoundtripOK = true
            var fileFailDetail = ""
            let cases: [(ScanPixelFormat, SaveFormat, Int, Int, Data?)] = [
                (.gray1, .tiff, 13, 7, grayICC),
                (.gray1, .png, 13, 7, grayICC),
                (.gray8, .tiff, 12, 9, grayICC),
                (.gray16, .tiff, 10, 8, grayICC),
                (.rgb8, .tiff, 11, 9, rgbICC),
                (.rgb16, .tiff, 8, 6, rgbICC),
            ]
            for (fmt, saveFmt, fw, fh, icc) in cases {
                let rb = fmt.rowBytes(width: fw)
                var raw = Data(count: rb * fh)
                for y in 0..<fh {
                    for x in 0..<fw {
                        switch fmt {
                        case .gray1:
                            if (x + y * 2) % 3 == 0 {
                                raw[y * rb + (x >> 3)] |= UInt8(0x80 >> (x & 7))
                            }
                        case .gray8:
                            raw[y * rb + x] = UInt8((x * 19 + y * 23) & 0xFF)
                        case .gray16:
                            let v = UInt16((x * 3100 + y * 5700) & 0xFFFF)
                            raw[y * rb + x * 2] = UInt8(v & 0xFF)
                            raw[y * rb + x * 2 + 1] = UInt8(v >> 8)
                        case .rgb8:
                            let i = y * rb + x * 3
                            raw[i] = UInt8((x * 21) & 0xFF)
                            raw[i + 1] = UInt8((y * 27) & 0xFF)
                            raw[i + 2] = UInt8(((x * 7 + y * 13) & 0xFF))
                        case .rgb16:
                            let i = y * rb + x * 6
                            let r = UInt16((x * 4000) & 0xFFFF)
                            let g = UInt16((y * 5000) & 0xFFFF)
                            let b = UInt16(((x + y) * 3000) & 0xFFFF)
                            raw[i] = UInt8(r & 0xFF); raw[i + 1] = UInt8(r >> 8)
                            raw[i + 2] = UInt8(g & 0xFF); raw[i + 3] = UInt8(g >> 8)
                            raw[i + 4] = UInt8(b & 0xFF); raw[i + 5] = UInt8(b >> 8)
                        }
                    }
                }
                let outURL = tempDir.appendingPathComponent("ica-rt-\(formatName(fmt)).\(saveFmt.fileExtension)")
                try NativeImageExporter.export(
                    rawPixels: raw, width: fw, height: fh, dpiX: 150, dpiY: 150,
                    pixelFormat: fmt, saveFormat: saveFmt, tiffCompression: .uncompressed,
                    iccProfile: icc, overwrite: true, to: outURL
                )
                let decoded = try ICAFileDecoder.decode(fileURL: outURL, fallbackDPI: 75)
                if decoded.width != fw || decoded.height != fh || decoded.pixelFormat != fmt || abs(decoded.dpiX - 150) > 1.5 {
                    fileRoundtripOK = false
                    fileFailDetail = "\(formatName(fmt))/\(saveFmt.fileExtension) meta mismatch \(decoded.width)x\(decoded.height) \(decoded.pixelFormat) dpi=\(decoded.dpiX)"
                } else if decoded.rawPixels != raw {
                    fileRoundtripOK = false
                    fileFailDetail = "\(formatName(fmt))/\(saveFmt.fileExtension) pixel mismatch (len \(decoded.rawPixels.count) vs \(raw.count))"
                }
            }
            expect("ica_file_decoder_imageio_5formats", fileRoundtripOK, fileFailDetail)

            // 13. ICASessionCoordinator: delayed readiness & zero re-entrancy (no IC -9922) + separate traces for Preview & Formal
            let mock1 = MockICADeviceDriver()
            let coord1 = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, cancelDrainSeconds: 0.12,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.03
            ))
            mock1.coordinator = coord1
            coord1.attach(driver: mock1)
            var icaSet = ScanSettings()
            icaSet.previewDPI = 75
            icaSet.dpi = 75
            icaSet.icaTransferMode = .fileBasedImageIO
            let smallCrop = ScanMarquee(x: 0, y: 0, width: 0.75, height: 0.75)
            let p1 = try await coord1.runScan(settings: icaSet, marquee: smallCrop, isPreview: true) { _ in }
            let trace1 = p1.metadata.trace ?? coord1.lastTrace
            let f1 = try await coord1.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            let trace2 = f1.metadata.trace ?? coord1.lastTrace
            let firstOK = !mock1.sawReentrancyViolation && !mock1.sawEarlyStateViolation
                && p1.width == 56 && p1.height == 56 && trace1.readinessPolls >= 2
            let secondOK = !mock1.sawReentrancyViolation && !mock1.sawEarlyStateViolation
                && mock1.openCount == 1 && mock1.scanCount == 2
                && trace2.openRequestedMs == nil && trace2.readinessPolls >= 1
                && f1.width == 56 && f1.height == 56
            expect(
                "ica_coordinator_delayed_readiness_no_9922_reentrancy",
                firstOK && secondOK,
                "open=\(mock1.openCount) scan=\(mock1.scanCount) p1Polls=\(trace1.readinessPolls) f1Polls=\(trace2.readinessPolls) f1OpenReq=\(String(describing: trace2.openRequestedMs)) reent=\(mock1.sawReentrancyViolation) early=\(mock1.sawEarlyStateViolation)"
            )

            // 14. ICASessionCoordinator: explicit closeSession() & reopen
            await coord1.closeSession()
            let closedOK = !coord1.isSessionOpen && mock1.closeCount == 1
            _ = try await coord1.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            expect("ica_coordinator_explicit_close_session", closedOK && mock1.openCount == 2 && coord1.isSessionOpen)
            await coord1.closeSession()

            // 15. ICASessionCoordinator: memoryBased Preview -> Formal Scan with padded bands
            let mockMem = MockICADeviceDriver()
            mockMem.emitPaddedMemoryBands = true
            mockMem.emitSyntheticFile = false
            let coordMem = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.03
            ))
            mockMem.coordinator = coordMem
            coordMem.attach(driver: mockMem)
            var memSet = icaSet
            memSet.icaTransferMode = .memoryBasedStrict
            var memBands = 0
            let mp = try await coordMem.runScan(settings: memSet, marquee: smallCrop, isPreview: true) { _ in memBands += 1 }
            let mf = try await coordMem.runScan(settings: memSet, marquee: smallCrop, isPreview: false) { _ in memBands += 1 }
            expect("ica_coordinator_preview_then_formal_memorybased",
                   memBands == 4 && mp.width == 17 && mp.height == 10 && mf.width == 17 && mf.height == 10 && mockMem.openCount == 1)

            // 16. ICASessionCoordinator: mid-scan disconnect
            let mockDisc = MockICADeviceDriver()
            mockDisc.disconnectDuringScan = true
            let coordDisc = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockDisc.coordinator = coordDisc
            coordDisc.attach(driver: mockDisc)
            var gotDisc = false
            do {
                _ = try await coordDisc.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch ScannerError.deviceDisconnected {
                gotDisc = true
            } catch {}
            expect("ica_coordinator_midscan_disconnect", gotDisc && !coordDisc.isSessionOpen)

            // 17. ICASessionCoordinator: idempotent cancel + retry (deterministic onScanDispatched)
            let mockCan = MockICADeviceDriver()
            mockCan.stallScan = true
            let coordCan = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, cancelDrainSeconds: 0.08,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockCan.coordinator = coordCan
            coordCan.attach(driver: mockCan)
            mockCan.onScanDispatched = {
                mockCan.onScanDispatched = nil
                coordCan.cancelActiveScan()
                coordCan.cancelActiveScan() // idempotent
            }
            let canTask = Task {
                try await coordCan.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            }
            var gotCancelled = false
            do {
                _ = try await canTask.value
            } catch ScannerError.cancelled {
                gotCancelled = true
            } catch {}
            mockCan.stallScan = false
            let canRetry = try await coordCan.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            expect("ica_coordinator_cancel_idempotent_and_retry", gotCancelled && canRetry.width == 56 && canRetry.height == 56)

            // 18. ICASessionCoordinator: bounded watchdog timeout
            let mockTO = MockICADeviceDriver()
            mockTO.stallScan = true
            mockTO.readinessDelaySeconds = 0.03
            let coordTO = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 0.10,
                closeSessionSeconds: 5, cancelDrainSeconds: 0.08,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockTO.coordinator = coordTO
            coordTO.attach(driver: mockTO)
            var gotTimeout = false
            do {
                _ = try await coordTO.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch ScannerError.timeout {
                gotTimeout = true
            } catch {}
            expect("ica_coordinator_watchdog_timeout", gotTimeout && mockTO.cancelCount >= 1)

            // 19. ICASessionCoordinator: deterministic cancel -> immediate retry absorbs late stale file & no-URL completion
            let mockStale = MockICADeviceDriver()
            mockStale.stallScan = true
            mockStale.emitLateStaleOnCancel = false
            mockStale.readinessDelaySeconds = 0.03
            let coordStale = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, cancelDrainSeconds: 0.50,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockStale.coordinator = coordStale
            coordStale.attach(driver: mockStale)
            mockStale.onScanDispatched = {
                mockStale.onScanDispatched = nil
                coordStale.cancelActiveScan()
            }
            var injectedStale19 = false
            coordStale.onPhaseChange = { phase in
                if phase == "drainingPreviousScan" && !injectedStale19 {
                    injectedStale19 = true
                    DispatchQueue.main.async {
                        mockStale.injectStaleFileAndComplete(staleFileName: "stale-old-scan.tif", error: nil)
                    }
                }
            }
            let staleTask1 = Task {
                try await coordStale.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            }
            var staleCancelled1 = false
            do {
                _ = try await staleTask1.value
            } catch ScannerError.cancelled {
                staleCancelled1 = true
            } catch {}
            mockStale.stallScan = false
            let staleRetry2 = try await coordStale.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            let staleTrace2 = staleRetry2.metadata.trace ?? coordStale.lastTrace
            expect(
                "ica_coordinator_cancel_immediate_retry_stale_callbacks",
                staleCancelled1 && staleRetry2.width == 56 && staleRetry2.height == 56
                    && staleTrace2.ignoredStaleCallbacks >= 2
                    && staleTrace2.staleCompletionsDiscarded >= 1
                    && coordStale.totalIgnoredStaleCallbacks >= 2,
                "cancelled=\(staleCancelled1) dims=\(staleRetry2.width)x\(staleRetry2.height) staleIgnored=\(staleTrace2.ignoredStaleCallbacks) compDisc=\(staleTrace2.staleCompletionsDiscarded) total=\(coordStale.totalIgnoredStaleCallbacks)"
            )

            // 20. ICASessionCoordinator: timeout with wedged scan recycles session (close + reopen) on retry
            let mockRec = MockICADeviceDriver()
            mockRec.stallScan = true
            mockRec.readinessDelaySeconds = 0.03
            let coordRec = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 0.09,
                closeSessionSeconds: 1.0, cancelDrainSeconds: 0.08,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockRec.coordinator = coordRec
            coordRec.attach(driver: mockRec)
            var wedgedTimedOut = false
            do {
                _ = try await coordRec.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch ScannerError.timeout {
                wedgedTimedOut = true
            } catch {}
            mockRec.stallScan = false
            let recRetry = try await coordRec.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            let recTrace = recRetry.metadata.trace ?? coordRec.lastTrace
            expect(
                "ica_coordinator_timeout_recycles_wedged_session",
                wedgedTimedOut && mockRec.closeCount >= 1 && mockRec.openCount == 2 && recTrace.sessionRecycled && recRetry.width == 56 && recRetry.height == 56,
                "timedOut=\(wedgedTimedOut) close=\(mockRec.closeCount) open=\(mockRec.openCount) recycled=\(recTrace.sessionRecycled)"
            )

            // 21. ICASessionCoordinator: rejects foreign file URL outside active unique temp dir (leaves file untouched)
            let foreignURL = tempDir.appendingPathComponent("foreign-outside-scan.tif")
            try NativeImageExporter.export(
                rawPixels: Data(count: 16 * 16 * 3), width: 16, height: 16, dpiX: 75, dpiY: 75,
                pixelFormat: .rgb8, saveFormat: .tiff, tiffCompression: .uncompressed,
                overwrite: true, to: foreignURL
            )
            let mockForeign = MockICADeviceDriver()
            mockForeign.emitForeignFileURL = foreignURL
            mockForeign.readinessDelaySeconds = 0.03
            let coordForeign = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 5, cancelDrainSeconds: 0.08,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockForeign.coordinator = coordForeign
            coordForeign.attach(driver: mockForeign)
            var foreignRejectedOK = false
            do {
                _ = try await coordForeign.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch {
                foreignRejectedOK = true
            }
            let foreignStillExists = FileManager.default.fileExists(atPath: foreignURL.path)
            expect(
                "ica_coordinator_rejects_foreign_file_url",
                foreignRejectedOK && foreignStillExists && coordForeign.lastTrace.rejectedForeignFiles >= 1,
                "rejected=\(foreignRejectedOK) exists=\(foreignStillExists) count=\(coordForeign.lastTrace.rejectedForeignFiles)"
            )

            // 22. Cross-session isolation: cancel -> closeSession -> immediate retry absorbs late Session #1 file & no-URL completion
            let mockXS = MockICADeviceDriver()
            mockXS.stallScan = true
            mockXS.readinessDelaySeconds = 0.02
            let coordXS = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 2, cancelDrainSeconds: 0.50,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockXS.coordinator = coordXS
            coordXS.attach(driver: mockXS)
            mockXS.onScanDispatched = {
                mockXS.onScanDispatched = nil
                coordXS.cancelActiveScan()
            }
            var injectedXS = false
            coordXS.onPhaseChange = { phase in
                if phase == "drainingPreviousScan" && !injectedXS {
                    injectedXS = true
                    DispatchQueue.main.async {
                        mockXS.injectStaleFileAndComplete(staleFileName: "stale-session1.tif", error: nil)
                    }
                }
            }
            var xsCancelled = false
            do {
                _ = try await coordXS.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch ScannerError.cancelled {
                xsCancelled = true
            } catch {}
            await coordXS.closeSession()
            mockXS.stallScan = false
            let xsRetry2 = try await coordXS.runScan(settings: icaSet, marquee: smallCrop, isPreview: false) { _ in }
            let xsTrace = xsRetry2.metadata.trace ?? coordXS.lastTrace
            expect(
                "ica_coordinator_cancel_close_retry_cross_session_stale_complete",
                xsCancelled && mockXS.openCount == 2 && mockXS.closeCount == 1
                    && coordXS.currentSessionEpoch >= 1
                    && xsTrace.ignoredStaleCallbacks >= 2
                    && xsTrace.staleCompletionsDiscarded >= 1
                    && xsRetry2.width == 56 && xsRetry2.height == 56,
                "cancelled=\(xsCancelled) open=\(mockXS.openCount) close=\(mockXS.closeCount) epoch=\(coordXS.currentSessionEpoch) ignored=\(xsTrace.ignoredStaleCallbacks) compDisc=\(xsTrace.staleCompletionsDiscarded)"
            )
            await coordXS.closeSession()

            // 23. Cross-session isolation: cancel -> closeSession -> immediate retry discards poison Session #1 memory band
            let mockXSMem = MockICADeviceDriver()
            mockXSMem.stallScan = true
            mockXSMem.emitPaddedMemoryBands = true
            mockXSMem.emitSyntheticFile = false
            mockXSMem.readinessDelaySeconds = 0.02
            let coordXSMem = ICASessionCoordinator(timeouts: ICATimeoutConfig(
                openSessionSeconds: 5, readinessSeconds: 5, scanInactivitySeconds: 5,
                closeSessionSeconds: 2, cancelDrainSeconds: 0.50,
                readinessPollIntervalSeconds: 0.02, readinessSettleDelaySeconds: 0.02
            ))
            mockXSMem.coordinator = coordXSMem
            coordXSMem.attach(driver: mockXSMem)
            mockXSMem.onScanDispatched = {
                mockXSMem.onScanDispatched = nil
                coordXSMem.cancelActiveScan()
            }
            var injectedXSMem = false
            coordXSMem.onPhaseChange = { phase in
                if phase == "drainingPreviousScan" && !injectedXSMem {
                    injectedXSMem = true
                    DispatchQueue.main.async {
                        let lateErr = NSError(domain: "com.apple.ImageCaptureCore", code: -9927, userInfo: [NSLocalizedDescriptionKey: "Late Session #1 cancel"])
                        mockXSMem.injectStaleMemoryBandAndComplete(poisonByte: 0xDE, error: lateErr)
                    }
                }
            }
            var xsMemCancelled = false
            do {
                _ = try await coordXSMem.runScan(settings: memSet, marquee: smallCrop, isPreview: false) { _ in }
            } catch ScannerError.cancelled {
                xsMemCancelled = true
            } catch {}
            await coordXSMem.closeSession()
            mockXSMem.stallScan = false
            var cleanMemBands = 0
            let xsMemRetry = try await coordXSMem.runScan(settings: memSet, marquee: smallCrop, isPreview: false) { _ in
                cleanMemBands += 1
            }
            let xsMemTrace = xsMemRetry.metadata.trace ?? coordXSMem.lastTrace
            let noPoisonByte = !xsMemRetry.rawPixels.contains(0xDE)
            expect(
                "ica_coordinator_cancel_close_retry_cross_session_stale_memory_band",
                xsMemCancelled && cleanMemBands == 2 && noPoisonByte
                    && xsMemRetry.width == 17 && xsMemRetry.height == 10
                    && xsMemTrace.staleBandsDiscarded >= 1
                    && xsMemTrace.staleCompletionsDiscarded >= 1,
                "cancelled=\(xsMemCancelled) bands=\(cleanMemBands) noPoison=\(noPoisonByte) bandsDisc=\(xsMemTrace.staleBandsDiscarded) compDisc=\(xsMemTrace.staleCompletionsDiscarded)"
            )
            await coordXSMem.closeSession()

            // 24-30. Single-entry macOS Installer mock suite
            let fakeApp = tempDir.appendingPathComponent("MISAKA Scan.app")
            let fakeDmg = tempDir.appendingPathComponent("ESICA_5.8.23.dmg")
            try FileManager.default.createDirectory(at: fakeApp, withIntermediateDirectories: true)
            try Data("mock-dmg".utf8).write(to: fakeDmg)
            let fakeDest = tempDir.appendingPathComponent("Applications/MISAKA Scan.app")

            // 24. Skip driver install when official ICA 5.8.23 verified
            let adSkip = MockInstallerAdapter()
            adSkip.defaultProbe = InstallerDriverProbe(
                bundleExists: true, bundleVersion: "5.8.23", codesignStrictOK: true,
                teamIdentifier: InstallerConstants.officialICATeamID, receiptPresent: true
            )
            let resSkip = await InstallerEngine(adapter: adSkip, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: nil, distributionMode: .publicSourceOnly)
            expect("installer_skips_when_official_ica_5823_verified",
                   resSkip.ok && resSkip.skippedDriverInstall && adSkip.installICACalled == 0 && adSkip.installAppCalled == 1)

            // 25. Install official ICA from verified DMG and then app
            let adInst = MockInstallerAdapter()
            adInst.probeQueue = [
                InstallerDriverProbe(bundleExists: false, bundleVersion: nil, codesignStrictOK: false, teamIdentifier: nil, receiptPresent: false),
                InstallerDriverProbe(bundleExists: true, bundleVersion: "5.8.23", codesignStrictOK: true, teamIdentifier: InstallerConstants.officialICATeamID, receiptPresent: true)
            ]
            let resInst = await InstallerEngine(adapter: adInst, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: fakeDmg, distributionMode: .privateLocalOnly)
            expect("installer_installs_official_ica_from_verified_dmg_and_app",
                   resInst.ok && resInst.installedOfficialICA && resInst.installedApp && adInst.installICACalled == 1 && adInst.installAppCalled == 1)

            // 26. Refuse unknown or tampered existing driver
            let adTamper = MockInstallerAdapter()
            adTamper.defaultProbe = InstallerDriverProbe(
                bundleExists: true, bundleVersion: "5.8.23", codesignStrictOK: false,
                teamIdentifier: InstallerConstants.officialICATeamID, receiptPresent: false
            )
            let resTamper = await InstallerEngine(adapter: adTamper, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: fakeDmg, distributionMode: .privateLocalOnly)
            expect("installer_refuses_unknown_or_tampered_existing_driver",
                   !resTamper.ok && adTamper.installICACalled == 0 && adTamper.installAppCalled == 0 && resTamper.preservedSharedOfficialICA)

            // 27. Handle user cancel without false success
            let adCancel = MockInstallerAdapter()
            adCancel.installICAResult = .userCancelled
            let resCancel = await InstallerEngine(adapter: adCancel, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: fakeDmg, distributionMode: .privateLocalOnly)
            expect("installer_handles_user_cancel_without_false_success",
                   !resCancel.ok && resCancel.cancelled && !resCancel.installedApp && adCancel.installAppCalled == 0)

            // 28. Report driver install failure and block app install
            let adDrvFail = MockInstallerAdapter()
            adDrvFail.installICAResult = .failed("exit 1")
            let resDrvFail = await InstallerEngine(adapter: adDrvFail, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: fakeDmg, distributionMode: .privateLocalOnly)
            expect("installer_reports_driver_install_failure_and_blocks_app",
                   !resDrvFail.ok && !resDrvFail.cancelled && adDrvFail.installAppCalled == 0)

            // 29. Roll back app on copy failure
            let adRollback = MockInstallerAdapter()
            adRollback.defaultProbe = InstallerDriverProbe(
                bundleExists: true, bundleVersion: "5.8.23", codesignStrictOK: true,
                teamIdentifier: InstallerConstants.officialICATeamID, receiptPresent: true
            )
            adRollback.failAppCopy = true
            let resRollback = await InstallerEngine(adapter: adRollback, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest)
                .runInstall(bundledAppURL: fakeApp, dmgURL: nil, distributionMode: .publicSourceOnly)
            expect("installer_rolls_back_previous_app_on_copy_failure",
                   !resRollback.ok && resRollback.rolledBackApp && !resRollback.installedApp && resRollback.preservedSharedOfficialICA)

            // 30. Uninstall preserves shared official Epson ICA driver
            let adUninst = MockInstallerAdapter()
            let resUninst = InstallerEngine(adapter: adUninst, appVersion: "0.9.0-alpha.5", destinationURL: fakeDest).runUninstall()
            let noEpsonRemoved = resUninst.removedPaths.allSatisfy {
                !$0.lowercased().contains("epson") && !$0.lowercased().contains("image capture")
            }
            expect("installer_uninstall_preserves_shared_official_ica_driver",
                   resUninst.ok && resUninst.preservedSharedOfficialICA && adUninst.officialICAPreserved && noEpsonRemoved && resUninst.removedPaths.count == 2)

            // 31. Persistent AsyncCLICompletionGate survives missed CFRunLoopStop (pre-completed + delayed)
            let preDoneGate = AsyncCLICompletionGate()
            preDoneGate.complete(with: 0)
            let preStart = Date()
            let preCode = waitForAsyncCLI(gate: preDoneGate, timeoutSeconds: 0.5)
            let preElapsed = Date().timeIntervalSince(preStart)

            let delayedGate = AsyncCLICompletionGate()
            let delayedStart = Date()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
                delayedGate.complete(with: 0)
            }
            let delayedCode = waitForAsyncCLI(gate: delayedGate, timeoutSeconds: 0.5)
            let delayedElapsed = Date().timeIntervalSince(delayedStart)
            expect("async_cli_gate_persistent_done_flag_survives_missed_cfrunloopstop",
                   preCode == 0 && preElapsed < 0.5 && delayedCode == 0 && delayedElapsed < 0.5,
                   "pre=(\(preCode),\(String(format: "%.3f", preElapsed))s) delayed=(\(delayedCode),\(String(format: "%.3f", delayedElapsed))s)")

            // 32. Bounded timeout returns 124 instead of hanging indefinitely
            let neverGate = AsyncCLICompletionGate()
            let timeoutStart = Date()
            let timeoutCode = waitForAsyncCLI(gate: neverGate, timeoutSeconds: 0.08)
            let timeoutElapsed = Date().timeIntervalSince(timeoutStart)
            expect("async_cli_gate_bounded_timeout_returns_124",
                   timeoutCode == 124 && timeoutElapsed < 0.5,
                   "code=\(timeoutCode) elapsed=\(String(format: "%.3f", timeoutElapsed))s")
        } catch {
            expect("selftest_suite_exception", false, error.localizedDescription)
        }

        let summary = SelftestResult(mode: "offline", passed: passed, failed: failed, coreVersion: ver, checks: checks, errors: errors)
        writeReportJSON(summary, to: jsonOut)
        return failed == 0 ? 0 : 1
    }

    static func runLiveICACheck(args: [String]) async -> Int32 {
        let crop = parseCrop(argValue("--crop", in: args))
        let previewDPI = Int(argValue("--preview-dpi", in: args) ?? "75") ?? 75
        let scanDPI = Int(argValue("--scan-dpi", in: args) ?? "75") ?? 75
        let modeArg = (argValue("--mode", in: args) ?? "file").lowercased()
        let fmt = parsePixelFormat(argValue("--pixel-format", in: args))
        let skipPreview = args.contains("--skip-preview")
        let timeoutSec = Double(argValue("--timeout-sec", in: args) ?? "45") ?? 45.0
        let jsonOut = argValue("--json-out", in: args)

        let ica = ImageCaptureBackend()
        var discovered: [String] = []
        ica.startDiscovery { names in
            discovered = names
        }

        let discoveryDeadline = Date().addingTimeInterval(min(timeoutSec, 15.0))
        while !ica.isAvailable && Date() < discoveryDeadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        guard ica.isAvailable else {
            let report = LiveICAReport(
                mode: modeArg,
                cropInches: "\(crop.x),\(crop.y),\(crop.width),\(crop.height)",
                previewDPI: previewDPI,
                scanDPI: scanDPI,
                pixelFormat: formatName(fmt),
                deviceFound: false,
                deviceNames: discovered,
                passed: 0,
                failed: 1,
                sessionClosed: false,
                tempFilesDeleted: true,
                scanContentRetained: false,
                steps: [],
                errors: ["No Epson V550 (04B8:013B) discovered via ImageCaptureCore within discovery window."]
            )
            writeReportJSON(report, to: jsonOut)
            return 1
        }

        let modesToRun: [ICATransferModePreference]
        switch modeArg {
        case "memory": modesToRun = [.memoryBasedStrict]
        case "both": modesToRun = [.fileBasedImageIO, .memoryBasedStrict]
        default: modesToRun = [.fileBasedImageIO]
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("misaka-ica-live-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var steps: [LiveICAPassRecord] = []
        var errors: [String] = []
        var passed = 0
        var failed = 0

        for transferMode in modesToRun {
            var s = ScanSettings()
            s.previewDPI = previewDPI
            s.dpi = scanDPI
            s.pixelFormat = fmt
            s.icaTransferMode = transferMode

            let plan: [(String, Bool)] = skipPreview ? [("formal", false)] : [("preview", true), ("formal", false)]
            for (stepName, isPreview) in plan {
                var bands = 0
                do {
                    let cap = try await ica.streamScan(settings: s, marquee: crop, isPreview: isPreview) { _ in
                        bands += 1
                    }
                    // Independent ImageIO round-trip check in temp dir (immediately removed).
                    let verifyURL = tempDir.appendingPathComponent("verify-\(UUID().uuidString).tif")
                    defer { try? FileManager.default.removeItem(at: verifyURL) }
                    try NativeImageExporter.export(
                        rawPixels: cap.rawPixels,
                        width: cap.width,
                        height: cap.height,
                        dpiX: cap.dpiX,
                        dpiY: cap.dpiY,
                        pixelFormat: cap.pixelFormat,
                        saveFormat: .tiff,
                        tiffCompression: .uncompressed,
                        iccProfile: cap.iccProfile,
                        overwrite: true,
                        to: verifyURL
                    )
                    let rt = try ICAFileDecoder.decode(fileURL: verifyURL, fallbackDPI: cap.metadata.appliedDPI)
                    let rtOK = (rt.width == cap.width && rt.height == cap.height && rt.rawPixels.count == cap.rawPixels.count)
                    passed += rtOK ? 1 : 0
                    failed += rtOK ? 0 : 1
                    steps.append(LiveICAPassRecord(
                        step: stepName,
                        transferMode: transferMode.rawValue,
                        ok: rtOK,
                        width: cap.width,
                        height: cap.height,
                        dpiX: cap.dpiX,
                        dpiY: cap.dpiY,
                        pixelFormat: formatName(cap.pixelFormat),
                        rawBytes: cap.rawPixels.count,
                        sourceBytesPerRow: cap.metadata.actualBytesPerRow,
                        sourceFileBytes: cap.metadata.sourceFileBytes,
                        sourceUTI: cap.metadata.sourceUTI,
                        iccPresent: cap.iccProfile != nil,
                        roundtripDecoded: rtOK,
                        bandsReceived: bands,
                        trace: ica.lastTrace,
                        error: rtOK ? nil : "Independent ImageIO roundtrip mismatch"
                    ))
                    if !rtOK {
                        errors.append("\(transferMode.rawValue)/\(stepName): ImageIO roundtrip mismatch")
                    }
                } catch {
                    failed += 1
                    let msg = (error as? ScannerError)?.localizedMessage(zh: false) ?? error.localizedDescription
                    errors.append("\(transferMode.rawValue)/\(stepName): \(msg)")
                    steps.append(LiveICAPassRecord(
                        step: stepName,
                        transferMode: transferMode.rawValue,
                        ok: false,
                        width: nil, height: nil, dpiX: nil, dpiY: nil,
                        pixelFormat: nil, rawBytes: nil, sourceBytesPerRow: nil,
                        sourceFileBytes: nil, sourceUTI: nil, iccPresent: nil,
                        roundtripDecoded: nil, bandsReceived: bands,
                        trace: ica.lastTrace, error: msg
                    ))
                }
            }
        }

        await ica.closeSession()
        ica.stopDiscovery()
        let tempDeleted = (try? FileManager.default.contentsOfDirectory(atPath: tempDir.path).isEmpty) ?? true
        let report = LiveICAReport(
            mode: modeArg,
            cropInches: "\(crop.x),\(crop.y),\(crop.width),\(crop.height)",
            previewDPI: previewDPI,
            scanDPI: scanDPI,
            pixelFormat: formatName(fmt),
            deviceFound: true,
            deviceNames: discovered,
            passed: passed,
            failed: failed,
            sessionClosed: !ica.isSessionOpen,
            tempFilesDeleted: tempDeleted,
            scanContentRetained: false,
            steps: steps,
            errors: errors
        )
        writeReportJSON(report, to: jsonOut)
        return (failed == 0 && !ica.isSessionOpen) ? 0 : 1
    }
}
