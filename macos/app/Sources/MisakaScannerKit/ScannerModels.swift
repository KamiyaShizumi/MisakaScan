import Foundation

public enum MisakaConstants {
    public static let productName = "MISAKA Scan"
    public static let maintainer = "KamiyaShizumi (aka MisakaChey)"
    public static let splashWordmark = "MISAKA"
    public static let splashFooter = "Edited 2026, MISAKACHEY."
    public static let startupSplashMilliseconds: UInt64 = 450
    public static let maxMarquees = 64
    public static let bedWidthInches: Double = 8.5
    public static let bedHeightInches: Double = 11.7
    public static let minDPI = 50
    public static let maxDPI = 6400
    public static let previewDPITiers = [75, 150, 300, 600]
    public static let minMarginMM: Double = 1.0
    public static let maxMarginMM: Double = 30.0
    public static let defaultMarginMM: Double = 3.0
    public static let epsonVendorID: UInt16 = 0x04B8
    public static let v550ProductID: UInt16 = 0x013B
    public static let nextFlowerDefaultsKey = "NextFlower"
}

/// Exact MISAKA Scan 5-format order: TIFF, BITMAP, PNG, JPEG, PDF.
public enum SaveFormat: Int32, CaseIterable, Identifiable, Codable {
    case tiff = 0
    case bitmap = 1
    case png = 2
    case jpeg = 3
    case pdf = 4

    public var id: Int32 { rawValue }

    public var displayName: String {
        switch self {
        case .tiff: return "TIFF (*.tif)"
        case .bitmap: return "BITMAP (*.bmp)"
        case .png: return "PNG (*.png)"
        case .jpeg: return "JPEG (*.jpg)"
        case .pdf: return "PDF (*.pdf)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .tiff: return "tif"
        case .bitmap: return "bmp"
        case .png: return "png"
        case .jpeg: return "jpg"
        case .pdf: return "pdf"
        }
    }
}

public enum TiffCompressionOption: UInt16, CaseIterable, Identifiable, Codable {
    case uncompressed = 1
    case lzw = 5
    case deflate = 8

    public var id: UInt16 { rawValue }

    public func label(zh: Bool) -> String {
        switch self {
        case .uncompressed:
            return zh ? "不压缩（无损，最快）" : "Uncompressed (lossless, fastest)"
        case .lzw:
            return zh ? "LZW（无损，快）" : "LZW (lossless, fast)"
        case .deflate:
            return zh ? "Deflate（无损，体积更小）" : "Deflate (lossless, smaller)"
        }
    }
}

public enum ScanPixelFormat: Int32, CaseIterable, Identifiable, Codable {
    case gray1 = 0
    case gray8 = 1
    case gray16 = 2
    case rgb8 = 3
    case rgb16 = 4

    public var id: Int32 { rawValue }

    public var bitsPerSample: UInt16 {
        switch self {
        case .gray1: return 1
        case .gray8, .rgb8: return 8
        case .gray16, .rgb16: return 16
        }
    }

    public var samplesPerPixel: UInt16 {
        switch self {
        case .gray1, .gray8, .gray16: return 1
        case .rgb8, .rgb16: return 3
        }
    }

    public var isColor: Bool { samplesPerPixel == 3 }

    public func label(zh: Bool) -> String {
        switch self {
        case .gray1: return zh ? "1-位黑白" : "1-bit Black & White"
        case .gray8: return zh ? "8-位灰度" : "8-bit Grayscale"
        case .gray16: return zh ? "16-位灰度" : "16-bit Grayscale"
        case .rgb8: return zh ? "24-位彩色" : "24-bit Color"
        case .rgb16: return zh ? "48-位彩色" : "48-bit Color"
        }
    }

    public func rowBytes(width: Int) -> Int {
        let bits = width * Int(bitsPerSample) * Int(samplesPerPixel)
        return (bits + 7) / 8
    }
}

/// Preferred ImageCaptureCore transfer mode.
/// `fileBasedImageIO` is the default because real hardware ICA drivers reliably deliver
/// full TIFF metadata, DPI, and ColorSync profiles via `CGImageSource`.
public enum ICATransferModePreference: String, CaseIterable, Identifiable, Codable {
    case fileBasedImageIO
    case memoryBasedStrict

    public var id: String { rawValue }

    public func label(zh: Bool) -> String {
        switch self {
        case .fileBasedImageIO:
            return zh ? "fileBased + ImageIO（推荐）" : "fileBased + ImageIO (recommended)"
        case .memoryBasedStrict:
            return zh ? "memoryBased（严格 band 解码）" : "memoryBased (strict band decode)"
        }
    }
}

public struct ICAScanTrace: Equatable, Codable {
    public var openRequestedMs: Int?
    public var openRepliedMs: Int?
    public var deviceReadyMs: Int?
    public var flatbedSelectedMs: Int?
    public var readinessSettledMs: Int?
    public var scanRequestedMs: Int?
    public var firstDataMs: Int?
    public var scanCompletedMs: Int?
    public var closeCompletedMs: Int?
    public var readinessPolls: Int = 0
    public var appliedDPI: Int = 0
    public var rejectedForeignFiles: Int = 0
    public var ignoredStaleCallbacks: Int = 0
    public var staleBandsDiscarded: Int = 0
    public var staleCompletionsDiscarded: Int = 0
    public var sessionRecycled: Bool = false
    public var lastErrorDetail: String?

    public init() {}
}

public struct CaptureSourceMetadata: Equatable, Codable {
    public let backendKind: BackendKind
    public let transferMode: String
    public let actualBytesPerRow: Int
    public let originalBitsPerPixel: Int
    public let isBigEndian: Bool
    public let appliedDPI: Int
    public let sourceUTI: String?
    public let sourceFileBytes: Int?
    public let trace: ICAScanTrace?

    public init(
        backendKind: BackendKind,
        transferMode: String,
        actualBytesPerRow: Int,
        originalBitsPerPixel: Int,
        isBigEndian: Bool,
        appliedDPI: Int,
        sourceUTI: String? = nil,
        sourceFileBytes: Int? = nil,
        trace: ICAScanTrace? = nil
    ) {
        self.backendKind = backendKind
        self.transferMode = transferMode
        self.actualBytesPerRow = actualBytesPerRow
        self.originalBitsPerPixel = originalBitsPerPixel
        self.isBigEndian = isBigEndian
        self.appliedDPI = appliedDPI
        self.sourceUTI = sourceUTI
        self.sourceFileBytes = sourceFileBytes
        self.trace = trace
    }
}

/// Strictly decoded image carrying ACTUAL returned geometry, DPI, pixel format, and ICC.
/// Export and preview rendering MUST always read these fields rather than theoretical marquee math.
public struct CapturedImage {
    public let width: Int
    public let height: Int
    public let dpiX: Double
    public let dpiY: Double
    public let pixelFormat: ScanPixelFormat
    public let rawPixels: Data
    public let iccProfile: Data?
    public let metadata: CaptureSourceMetadata

    public init(
        width: Int,
        height: Int,
        dpiX: Double,
        dpiY: Double,
        pixelFormat: ScanPixelFormat,
        rawPixels: Data,
        iccProfile: Data? = nil,
        metadata: CaptureSourceMetadata
    ) {
        self.width = width
        self.height = height
        self.dpiX = dpiX
        self.dpiY = dpiY
        self.pixelFormat = pixelFormat
        self.rawPixels = rawPixels
        self.iccProfile = iccProfile
        self.metadata = metadata
    }
}

public struct ScanMarquee: Identifiable, Equatable, Codable {
    public let id: UUID
    /// Coordinates in inches relative to the 8.5 x 11.7 in flatbed.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var selected: Bool

    public init(
        id: UUID = UUID(),
        x: Double = 0,
        y: Double = 0,
        width: Double = MisakaConstants.bedWidthInches,
        height: Double = MisakaConstants.bedHeightInches,
        selected: Bool = true
    ) {
        self.id = id
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.selected = selected
    }

    /// Estimate only (for preflight disk check & status bar preview before scan completes).
    /// Never use this to decode or export returned image buffers.
    public func pixelDimensions(dpi: Int) -> (width: Int, height: Int) {
        (
            max(1, Int((width * Double(dpi)).rounded())),
            max(1, Int((height * Double(dpi)).rounded()))
        )
    }

    public func estimatedUncompressedBytes(dpi: Int, format: ScanPixelFormat) -> Int64 {
        let px = pixelDimensions(dpi: dpi)
        return Int64(format.rowBytes(width: px.width)) * Int64(px.height)
    }
}

public struct ScanSettings: Equatable, Codable {
    /// Reflective flatbed only — transmission/film options intentionally removed.
    public var dpi: Int = 300
    public var previewDPI: Int = 150
    public var highQualityPreview: Bool = false
    public var pixelFormat: ScanPixelFormat = .rgb8
    public var saveFormat: SaveFormat = .png
    public var tiffCompression: TiffCompressionOption = .lzw
    public var jpegQuality: Double = 0.92
    public var autoExposure: Bool = true
    public var colorSmoothing: Bool = false
    public var marginMM: Double = MisakaConstants.defaultMarginMM
    public var icaTransferMode: ICATransferModePreference = .fileBasedImageIO
    public var useSequentialCounter: Bool = false
    public var sequentialCounter: Int = 1
    public var outputFolderPath: String = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
    public var filenamePrefix: String = "MISAKA-Scan"
    public var overwriteExisting: Bool = false

    public init() {}

    /// Strips path separators, drive/volume colons, NUL bytes, and parent-dir traversals.
    public static func sanitizedFilenamePrefix(_ raw: String) -> String {
        let disallowed = CharacterSet(charactersIn: "/\\:\0")
        let parts = raw.components(separatedBy: disallowed).joined(separator: "-")
        let collapsed = parts.replacingOccurrences(of: "..", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? "MISAKA-Scan" : collapsed
    }
}

public struct FlowerThemeInfo: Equatable, Identifiable {
    public let index: UInt32
    public let nextIndex: UInt32
    public let slug: String
    public let nameZh: String
    public let nameEn: String

    public var id: UInt32 { index }
}

public struct ScanBand {
    public let yStart: Int
    public let rows: Int
    public let width: Int
    public let height: Int
    public let format: ScanPixelFormat
    public let data: Data

    public init(yStart: Int, rows: Int, width: Int, height: Int, format: ScanPixelFormat, data: Data) {
        self.yStart = yStart
        self.rows = rows
        self.width = width
        self.height = height
        self.format = format
        self.data = data
    }
}

public enum BackendKind: String, CaseIterable, Identifiable, Codable {
    case imageCapture
    case rawUSBProbe
    case virtualV550

    public var id: String { rawValue }
}

public struct UsbProbeDevice: Identifiable, Equatable, Codable {
    public let vendorID: UInt16
    public let productID: UInt16
    public let locationID: UInt32
    public let manufacturer: String
    public let product: String
    public let serial: String
    public let interfaceClass: UInt8
    public let interfaceSubclass: UInt8
    public let interfaceProtocol: UInt8
    public let endpoints: [UsbEndpointSummary]
    public let currentConfiguration: UInt8?
    public let advertisedConfiguration: UInt8?
    public let advertisedBulkIn: UInt8?
    public let advertisedBulkOut: UInt8?

    public var id: UInt32 { locationID }
}

public struct UsbEndpointSummary: Equatable, Codable {
    public let address: UInt8
    public let directionIn: Bool
    public let transferType: UInt8
    public let maxPacketSize: UInt16
    public let pipeRef: UInt8
}

public enum ScannerError: LocalizedError, Equatable {
    case deviceNotFound
    case sessionNotOpen
    case cancelled
    case deviceDisconnected
    case timeout(String)
    case incompleteImage(receivedRows: Int, expectedRows: Int)
    case unsupportedBandFormat(String)
    case icaDriverError(domain: String, code: Int, message: String)
    case rawUsbScanProtocolPendingCapture
    case coreFailure(Int32, String)
    case outputExists(String)
    case ioError(String)

    public func localizedMessage(zh: Bool) -> String {
        switch self {
        case .deviceNotFound:
            return zh
                ? "未检测到 Epson Perfection V550 Photo（USB 04B8:013B）。"
                : "Epson Perfection V550 Photo (USB 04B8:013B) was not detected."
        case .sessionNotOpen:
            return zh ? "扫描会话尚未打开。" : "Scanner session is not open."
        case .cancelled:
            return zh ? "扫描已取消，临时文件已清理。" : "Scan cancelled and temporary files removed."
        case .deviceDisconnected:
            return zh ? "扫描仪已断开连接，临时文件已清理。" : "Scanner disconnected and temporary files removed."
        case .timeout(let phase):
            return zh ? "扫描操作超时（阶段: \(phase)）。" : "Scanner operation timed out (phase: \(phase))."
        case .incompleteImage(let received, let expected):
            return zh
                ? "扫描数据不完整（已收到 \(received) / \(expected) 行）。"
                : "Incomplete scan image (received \(received) of \(expected) rows)."
        case .unsupportedBandFormat(let detail):
            return zh ? "不支持的 ICA 图像带格式: \(detail)" : "Unsupported ICA band format: \(detail)"
        case .icaDriverError(let domain, let code, let message):
            return zh
                ? "ICA 驱动错误 [\(domain) \(code)]: \(message)"
                : "ICA driver error [\(domain) \(code)]: \(message)"
        case .rawUsbScanProtocolPendingCapture:
            return zh
                ? "原生 USB 图像采集指令尚待实机抓包验证。当前请使用 ImageCaptureCore（需官方 ICA 驱动）或 Virtual V550 模拟器完成端到端流程。"
                : "Raw USB image acquisition commands await verified wire captures. Use ImageCaptureCore (official ICA driver) or Virtual V550 simulator."
        case .coreFailure(let code, let ctx):
            return zh ? "核心库错误 (\(code)): \(ctx)" : "Core error (\(code)): \(ctx)"
        case .outputExists(let name):
            return zh
                ? "文件“\(name)”已存在。请更改文件名或选择其他保存目录。"
                : "“\(name)” already exists. Change the filename or choose another folder."
        case .ioError(let msg):
            return msg
        }
    }

    public var errorDescription: String? {
        let isZh = Locale.preferredLanguages.first?.hasPrefix("zh") ?? true
        return localizedMessage(zh: isZh)
    }
}
