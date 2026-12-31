import CMisakaScanCore
import Foundation

/// Deterministic Virtual V550 flatbed backend backed by Rust `misaka-scan-core`.
/// Allows full progressive preview, 64 marquees, auto-crop/deskew, and 5-format export testing
/// without requiring physical hardware or proprietary drivers.
public final class VirtualV550Backend: ScannerBackend {
    public let kind: BackendKind = .virtualV550
    public let displayName: String = "Virtual V550 模拟器（离线测试）"
    public let isAvailable: Bool = true

    private let lock = NSLock()
    private var activeRequest: UUID?
    private var cancelledRequest: UUID?

    private func begin(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard activeRequest == nil else { return false }
        activeRequest = id
        cancelledRequest = nil
        return true
    }

    private func isCancelled(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledRequest == id
    }

    private func end(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        if activeRequest == id { activeRequest = nil; cancelledRequest = nil }
    }

    public init() {}

    public func streamScan(
        settings: ScanSettings,
        marquee: ScanMarquee,
        isPreview: Bool,
        onBand: @escaping (ScanBand) -> Void
    ) async throws -> CapturedImage {
        let dpi = isPreview ? settings.previewDPI : settings.dpi
        let fmt: ScanPixelFormat = isPreview ? .rgb8 : settings.pixelFormat
        let px = marquee.pixelDimensions(dpi: dpi)
        let rowBytes = fmt.rowBytes(width: px.width)
        let bandRows = max(8, min(64, 65_536 / max(1, rowBytes)))

        let requestID = UUID()
        guard begin(requestID) else { throw ScannerError.ioError("另一个扫描任务正在运行。") }
        defer { end(requestID) }
        var ptr: OpaquePointer?
        let st = misaka_virtual_scanner_create(
            UInt32(px.width),
            UInt32(px.height),
            UInt32(dpi),
            UInt32(bandRows),
            fmt.rawValue,
            &ptr
        )
        guard st == MISAKA_STATUS_OK, let scanner = ptr else {
            throw ScannerError.coreFailure(Int32(st.rawValue), "virtual_scanner_create")
        }

        // Only this task may use or free the Rust scanner pointer.
        defer { misaka_virtual_scanner_free(scanner) }

        var full = Data(capacity: rowBytes * px.height)
        var bandBuffer = Data(count: rowBytes * bandRows)
        var info = MisakaBandInfo(y_start: 0, rows: 0, byte_len: 0, finished: 0)

        while true {
            try Task.checkCancellation()
            if isCancelled(requestID) { throw ScannerError.cancelled }
            let rc = bandBuffer.withUnsafeMutableBytes { raw -> MisakaStatus in
                misaka_virtual_scanner_next_band(
                    scanner,
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    &info
                )
            }
            if rc == MISAKA_STATUS_CANCELLED {
                throw ScannerError.cancelled
            }
            guard rc == MISAKA_STATUS_OK else {
                throw ScannerError.coreFailure(Int32(rc.rawValue), "virtual_scanner_next_band")
            }
            if info.finished != 0 {
                break
            }
            let chunk = bandBuffer.prefix(info.byte_len)
            full.append(chunk)
            onBand(ScanBand(
                yStart: Int(info.y_start),
                rows: Int(info.rows),
                width: px.width,
                height: px.height,
                format: fmt,
                data: Data(chunk)
            ))
            await Task.yield()
        }

        return CapturedImage(
            width: px.width,
            height: px.height,
            dpiX: Double(dpi),
            dpiY: Double(dpi),
            pixelFormat: fmt,
            rawPixels: full,
            iccProfile: nil,
            metadata: CaptureSourceMetadata(
                backendKind: .virtualV550,
                transferMode: "virtual-bands",
                actualBytesPerRow: rowBytes,
                originalBitsPerPixel: Int(fmt.bitsPerSample) * Int(fmt.samplesPerPixel),
                isBigEndian: false,
                appliedDPI: dpi,
                sourceUTI: nil,
                sourceFileBytes: nil
            )
        )
    }

    public func cancelActiveScan() {
        lock.lock(); defer { lock.unlock() }
        cancelledRequest = activeRequest
    }
}
