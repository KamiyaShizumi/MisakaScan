import Foundation
import ImageCaptureCore

public enum ICABandPixelType: Equatable {
    case bw
    case gray
    case rgb
    case unsupported(Int)

    public init(icaType: ICScannerPixelDataType) {
        switch icaType {
        case .BW:
            self = .bw
        case .gray:
            self = .gray
        case .RGB:
            self = .rgb
        @unknown default:
            self = .unsupported(Int(icaType.rawValue))
        }
    }
}

/// Pure value descriptor decoupled from `ICScannerBandData` so band geometry, padding,
/// endianness, and channel normalization are fully unit-testable without live hardware.
public struct ICABandDescriptor {
    public let fullImageWidth: Int
    public let fullImageHeight: Int
    public let bytesPerRow: Int
    public let bitsPerComponent: Int
    public let bitsPerPixel: Int
    public let numComponents: Int
    public let isBigEndian: Bool
    public let pixelDataType: ICABandPixelType
    public let dataStartRow: Int
    public let dataNumRows: Int
    public let colorSyncProfilePath: String?
    public let dataBuffer: Data

    public init(
        fullImageWidth: Int,
        fullImageHeight: Int,
        bytesPerRow: Int,
        bitsPerComponent: Int,
        bitsPerPixel: Int,
        numComponents: Int,
        isBigEndian: Bool,
        pixelDataType: ICABandPixelType,
        dataStartRow: Int,
        dataNumRows: Int,
        colorSyncProfilePath: String? = nil,
        dataBuffer: Data
    ) {
        self.fullImageWidth = fullImageWidth
        self.fullImageHeight = fullImageHeight
        self.bytesPerRow = bytesPerRow
        self.bitsPerComponent = bitsPerComponent
        self.bitsPerPixel = bitsPerPixel
        self.numComponents = numComponents
        self.isBigEndian = isBigEndian
        self.pixelDataType = pixelDataType
        self.dataStartRow = dataStartRow
        self.dataNumRows = dataNumRows
        self.colorSyncProfilePath = colorSyncProfilePath
        self.dataBuffer = dataBuffer
    }

    public init?(bandData: ICScannerBandData) {
        guard let buffer = bandData.dataBuffer else { return nil }
        self.init(
            fullImageWidth: Int(bandData.fullImageWidth),
            fullImageHeight: Int(bandData.fullImageHeight),
            bytesPerRow: Int(bandData.bytesPerRow),
            bitsPerComponent: Int(bandData.bitsPerComponent),
            bitsPerPixel: Int(bandData.bitsPerPixel),
            numComponents: Int(bandData.numComponents),
            isBigEndian: bandData.isBigEndian,
            pixelDataType: ICABandPixelType(icaType: bandData.pixelDataType),
            dataStartRow: Int(bandData.dataStartRow),
            dataNumRows: Int(bandData.dataNumRows),
            colorSyncProfilePath: bandData.colorSyncProfilePath,
            dataBuffer: buffer
        )
    }
}

/// Assembles `ICScannerBandData` strictly from reported geometry (`fullImageWidth`,
/// `fullImageHeight`, `bytesPerRow`, `dataStartRow`, `dataNumRows`, `bitsPerComponent`,
/// `bitsPerPixel`, `numComponents`, `isBigEndian`, `pixelDataType`, `colorSyncProfilePath`).
/// Never assumes theoretical marquee dimensions or tightly packed source rows.
public final class ICABandAssembler {
    private static let minICCBytes = 128
    private static let maxICCBytes = 16 * 1024 * 1024

    public let appliedDPI: Int
    private var width: Int?
    private var height: Int?
    private var targetFormat: ScanPixelFormat?
    private var sourceBytesPerRow: Int = 0
    private var sourceBitsPerPixel: Int = 0
    private var sourceBigEndian: Bool = false
    private var sourceNumComponents: Int = 0
    private var assembled = Data()
    private var coveredRows: [Bool] = []
    private var coveredCount: Int = 0
    private var iccProfile: Data?
    private var attemptedICCLoad: Bool = false

    public init(appliedDPI: Int) {
        self.appliedDPI = max(1, appliedDPI)
    }

    public var receivedRowCount: Int { coveredCount }
    public var expectedRowCount: Int { height ?? 0 }

    public func append(_ band: ICABandDescriptor) throws -> ScanBand {
        guard band.fullImageWidth > 0, band.fullImageHeight > 0, band.dataNumRows > 0 else {
            throw ScannerError.unsupportedBandFormat("invalid dimensions \(band.fullImageWidth)x\(band.fullImageHeight) rows=\(band.dataNumRows)")
        }
        guard band.dataStartRow >= 0 else {
            throw ScannerError.unsupportedBandFormat("negative dataStartRow \(band.dataStartRow)")
        }
        let (endRow, endOverflow) = band.dataStartRow.addingReportingOverflow(band.dataNumRows)
        guard !endOverflow, endRow <= band.fullImageHeight else {
            throw ScannerError.unsupportedBandFormat("band range \(band.dataStartRow)..<\(endRow) exceeds height \(band.fullImageHeight)")
        }

        let fmt = try resolveFormat(band)
        let minSrcBPP = max(band.bitsPerPixel, band.bitsPerComponent * band.numComponents)
        let minSrcRowBytes = (band.fullImageWidth * minSrcBPP + 7) / 8
        guard band.bytesPerRow >= minSrcRowBytes else {
            throw ScannerError.unsupportedBandFormat("bytesPerRow \(band.bytesPerRow) < minimum \(minSrcRowBytes)")
        }
        let (requiredBytes, mulOverflow) = band.dataNumRows.multipliedReportingOverflow(by: band.bytesPerRow)
        guard !mulOverflow, band.dataBuffer.count >= requiredBytes else {
            throw ScannerError.unsupportedBandFormat("buffer too short: need \(requiredBytes), got \(band.dataBuffer.count)")
        }

        let tightRowBytes = fmt.rowBytes(width: band.fullImageWidth)

        if let existingW = width, let existingH = height, let existingFmt = targetFormat {
            guard existingW == band.fullImageWidth,
                  existingH == band.fullImageHeight,
                  existingFmt == fmt,
                  sourceNumComponents == band.numComponents,
                  sourceBigEndian == band.isBigEndian else {
                throw ScannerError.unsupportedBandFormat(
                    "mismatched band layout: expected \(existingW)x\(existingH) \(existingFmt) comp=\(sourceNumComponents) be=\(sourceBigEndian), got \(band.fullImageWidth)x\(band.fullImageHeight) \(fmt) comp=\(band.numComponents) be=\(band.isBigEndian)"
                )
            }
        } else {
            let (totalBytes, totalOverflow) = tightRowBytes.multipliedReportingOverflow(by: band.fullImageHeight)
            guard !totalOverflow else {
                throw ScannerError.unsupportedBandFormat("image byte size overflow")
            }
            width = band.fullImageWidth
            height = band.fullImageHeight
            targetFormat = fmt
            sourceBytesPerRow = band.bytesPerRow
            sourceBitsPerPixel = minSrcBPP
            sourceBigEndian = band.isBigEndian
            sourceNumComponents = band.numComponents
            assembled = Data(count: totalBytes)
            coveredRows = [Bool](repeating: false, count: band.fullImageHeight)
        }

        if !attemptedICCLoad, let path = band.colorSyncProfilePath, !path.isEmpty {
            attemptedICCLoad = true
            iccProfile = Self.loadValidICC(atPath: path)
        }

        var normalizedChunk = Data(count: tightRowBytes * band.dataNumRows)
        let srcBytesPerPixel = max(minSrcBPP / 8, 1)

        try band.dataBuffer.withUnsafeBytes { srcRaw in
            try normalizedChunk.withUnsafeMutableBytes { chunkRaw in
                try assembled.withUnsafeMutableBytes { dstRaw in
                    guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let chunkBase = chunkRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        throw ScannerError.ioError("Failed to bind band buffer memory.")
                    }

                    for r in 0..<band.dataNumRows {
                        let dstRowIndex = band.dataStartRow + r
                        if coveredRows[dstRowIndex] {
                            throw ScannerError.unsupportedBandFormat("duplicate row \(dstRowIndex)")
                        }
                        let srcRowPtr = srcBase.advanced(by: r * band.bytesPerRow)
                        let chunkRowPtr = chunkBase.advanced(by: r * tightRowBytes)

                        switch (fmt, band.numComponents, band.isBigEndian) {
                        case (.gray1, 1, _), (.gray8, 1, _), (.rgb8, 3, _):
                            chunkRowPtr.update(from: srcRowPtr, count: tightRowBytes)
                        case (.gray16, 1, false), (.rgb16, 3, false):
                            chunkRowPtr.update(from: srcRowPtr, count: tightRowBytes)
                        case (.gray16, 1, true), (.rgb16, 3, true):
                            var i = 0
                            while i + 1 < tightRowBytes {
                                chunkRowPtr[i] = srcRowPtr[i + 1]
                                chunkRowPtr[i + 1] = srcRowPtr[i]
                                i += 2
                            }
                        case (.rgb8, 4, _):
                            let stride = max(srcBytesPerPixel, 4)
                            for x in 0..<band.fullImageWidth {
                                let s = x * stride
                                let d = x * 3
                                chunkRowPtr[d] = srcRowPtr[s]
                                chunkRowPtr[d + 1] = srcRowPtr[s + 1]
                                chunkRowPtr[d + 2] = srcRowPtr[s + 2]
                            }
                        case (.rgb16, 4, let isBE):
                            let stride = max(srcBytesPerPixel, 8)
                            for x in 0..<band.fullImageWidth {
                                let s = x * stride
                                let d = x * 6
                                for c in 0..<3 {
                                    let off = s + c * 2
                                    if isBE {
                                        chunkRowPtr[d + c * 2] = srcRowPtr[off + 1]
                                        chunkRowPtr[d + c * 2 + 1] = srcRowPtr[off]
                                    } else {
                                        chunkRowPtr[d + c * 2] = srcRowPtr[off]
                                        chunkRowPtr[d + c * 2 + 1] = srcRowPtr[off + 1]
                                    }
                                }
                            }
                        default:
                            throw ScannerError.unsupportedBandFormat("unsupported component layout for \(fmt) comp=\(band.numComponents)")
                        }

                        dstBase.advanced(by: dstRowIndex * tightRowBytes)
                            .update(from: chunkRowPtr, count: tightRowBytes)
                        coveredRows[dstRowIndex] = true
                        coveredCount += 1
                    }
                }
            }
        }

        return ScanBand(
            yStart: band.dataStartRow,
            rows: band.dataNumRows,
            width: band.fullImageWidth,
            height: band.fullImageHeight,
            format: fmt,
            data: normalizedChunk
        )
    }

    public func finalize() throws -> CapturedImage {
        guard let w = width, let h = height, let fmt = targetFormat else {
            throw ScannerError.incompleteImage(receivedRows: 0, expectedRows: 0)
        }
        guard coveredCount == h else {
            throw ScannerError.incompleteImage(receivedRows: coveredCount, expectedRows: h)
        }
        return CapturedImage(
            width: w,
            height: h,
            dpiX: Double(appliedDPI),
            dpiY: Double(appliedDPI),
            pixelFormat: fmt,
            rawPixels: assembled,
            iccProfile: iccProfile,
            metadata: CaptureSourceMetadata(
                backendKind: .imageCapture,
                transferMode: "ica-memoryBased",
                actualBytesPerRow: sourceBytesPerRow,
                originalBitsPerPixel: sourceBitsPerPixel,
                isBigEndian: sourceBigEndian,
                appliedDPI: appliedDPI,
                sourceUTI: nil,
                sourceFileBytes: nil
            )
        )
    }

    private func resolveFormat(_ band: ICABandDescriptor) throws -> ScanPixelFormat {
        switch (band.pixelDataType, band.bitsPerComponent, band.numComponents) {
        case (.bw, 1, 1):
            return .gray1
        case (.gray, 8, 1):
            return .gray8
        case (.gray, 16, 1):
            return .gray16
        case (.rgb, 8, 3), (.rgb, 8, 4):
            return .rgb8
        case (.rgb, 16, 3), (.rgb, 16, 4):
            return .rgb16
        default:
            throw ScannerError.unsupportedBandFormat(
                "type=\(band.pixelDataType) bpc=\(band.bitsPerComponent) bpp=\(band.bitsPerPixel) comp=\(band.numComponents)"
            )
        }
    }

    private static func loadValidICC(atPath path: String) -> Data? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int,
              size >= minICCBytes, size <= maxICCBytes,
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              data.count >= minICCBytes, data.count <= maxICCBytes else {
            return nil
        }
        // Basic ICC header signature check (`acsp` at offset 36..40).
        let sig = data[36..<40]
        guard sig.elementsEqual([0x61, 0x63, 0x73, 0x70]) else { return nil }
        return data
    }
}
