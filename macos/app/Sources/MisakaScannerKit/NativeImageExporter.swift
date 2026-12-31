import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum NativeImageExporter {
    /// Streams raw image rows into TIFF, BITMAP, PNG, JPEG, or single-page PDF.
    /// TIFF/BMP/PNG use the zero-dependency Rust core (`misaka-scan-core`).
    /// JPEG and PDF use native macOS `ImageIO` / `CoreGraphics` with atomic temp-file publish.
    public static func export(
        rawPixels: Data,
        width: Int,
        height: Int,
        dpiX: Double,
        dpiY: Double,
        pixelFormat: ScanPixelFormat,
        saveFormat: SaveFormat,
        tiffCompression: TiffCompressionOption = .lzw,
        jpegQuality: Double = 0.92,
        iccProfile: Data? = nil,
        overwrite: Bool = false,
        to url: URL
    ) throws {
        let rowBytes = pixelFormat.rowBytes(width: width)
        guard rawPixels.count >= rowBytes * height else {
            throw ScannerError.ioError("图像像素缓冲长度不足。")
        }

        switch saveFormat {
        case .png:
            let writer = try CorePngWriter(
                url: url,
                width: width,
                height: height,
                dpiX: dpiX,
                dpiY: dpiY,
                format: pixelFormat,
                iccProfile: iccProfile,
                overwrite: overwrite
            )
            do {
                try rawPixels.withUnsafeBytes { raw in
                    for y in 0..<height {
                        let start = y * rowBytes
                        let slice = UnsafeRawBufferPointer(rebasing: raw[start..<(start + rowBytes)])
                        try writer.writeRow(slice)
                    }
                }
                try writer.finish()
            } catch {
                writer.cancel()
                throw error
            }

        case .tiff:
            let writer = try CoreTiffWriter(
                url: url,
                width: width,
                height: height,
                dpiX: dpiX,
                dpiY: dpiY,
                format: pixelFormat,
                compression: tiffCompression,
                iccProfile: iccProfile,
                overwrite: overwrite
            )
            do {
                try rawPixels.withUnsafeBytes { raw in
                    for y in 0..<height {
                        let start = y * rowBytes
                        let slice = UnsafeRawBufferPointer(rebasing: raw[start..<(start + rowBytes)])
                        try writer.writeRow(slice)
                    }
                }
                _ = try writer.finish()
            } catch {
                writer.cancel()
                throw error
            }

        case .bitmap:
            guard pixelFormat == .gray1 || pixelFormat == .gray8 || pixelFormat == .rgb8 else {
                throw ScannerError.ioError("BITMAP 仅支持 1-位黑白、8-位灰度或 24-位彩色。")
            }
            let writer = try CoreBmpWriter(
                url: url,
                width: width,
                height: height,
                dpiX: dpiX,
                dpiY: dpiY,
                format: pixelFormat,
                overwrite: overwrite
            )
            do {
                try rawPixels.withUnsafeBytes { raw in
                    for y in 0..<height {
                        let start = y * rowBytes
                        let slice = UnsafeRawBufferPointer(rebasing: raw[start..<(start + rowBytes)])
                        try writer.writeRow(slice)
                    }
                }
                try writer.finish()
            } catch {
                writer.cancel()
                throw error
            }

        case .jpeg:
            let cgImage = try makeCGImage(
                rawPixels: rawPixels,
                width: width,
                height: height,
                pixelFormat: pixelFormat,
                iccProfile: iccProfile
            )
            try writeAtomic(to: url, overwrite: overwrite) { tempURL in
                guard let dest = CGImageDestinationCreateWithURL(
                    tempURL as CFURL,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                ) else {
                    throw ScannerError.ioError("无法创建 JPEG 编码器。")
                }
                let props: [CFString: Any] = [
                    kCGImageDestinationLossyCompressionQuality: jpegQuality,
                    kCGImagePropertyDPIWidth: dpiX,
                    kCGImagePropertyDPIHeight: dpiY
                ]
                CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
                guard CGImageDestinationFinalize(dest) else {
                    throw ScannerError.ioError("JPEG 写入失败。")
                }
            }

        case .pdf:
            let cgImage = try makeCGImage(
                rawPixels: rawPixels,
                width: width,
                height: height,
                pixelFormat: pixelFormat,
                iccProfile: iccProfile
            )
            let widthPt = Double(width) / max(1.0, dpiX) * 72.0
            let heightPt = Double(height) / max(1.0, dpiY) * 72.0
            var mediaBox = CGRect(x: 0, y: 0, width: widthPt, height: heightPt)
            try writeAtomic(to: url, overwrite: overwrite) { tempURL in
                guard let ctx = CGContext(tempURL as CFURL, mediaBox: &mediaBox, nil) else {
                    throw ScannerError.ioError("无法创建 PDF 上下文。")
                }
                ctx.beginPDFPage(nil)
                ctx.draw(cgImage, in: mediaBox)
                ctx.endPDFPage()
                ctx.closePDF()
            }
        }
    }

    public static func makeCGImage(
        rawPixels: Data,
        width: Int,
        height: Int,
        pixelFormat: ScanPixelFormat,
        iccProfile: Data? = nil
    ) throws -> CGImage {
        let colorSpace: CGColorSpace
        if let icc = iccProfile, let cs = CGColorSpace(iccData: icc as CFData) {
            colorSpace = cs
        } else {
            colorSpace = pixelFormat.isColor ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceGray()
        }
        let bpc = Int(pixelFormat.bitsPerSample)
        let bpp = bpc * Int(pixelFormat.samplesPerPixel)
        let rowBytes = pixelFormat.rowBytes(width: width)
        var bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        if bpc == 16 {
            bitmapInfo.insert(.byteOrder16Little)
        }
        guard let provider = CGDataProvider(data: rawPixels as CFData),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: bpc,
                  bitsPerPixel: bpp,
                  bytesPerRow: rowBytes,
                  space: colorSpace,
                  bitmapInfo: bitmapInfo,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw ScannerError.ioError("无法创建 CGImage 预览对象。")
        }
        return image
    }

    private static func writeAtomic(to target: URL, overwrite: Bool, body: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let dir = target.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if !overwrite && fm.fileExists(atPath: target.path) {
            throw ScannerError.outputExists(target.lastPathComponent)
        }
        let tempURL = dir.appendingPathComponent(".misaka-\(UUID().uuidString).tmp")
        do {
            try body(tempURL)
            if !overwrite {
                guard renamex_np(tempURL.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
                    let code = errno
                    if code == EEXIST {
                        throw ScannerError.outputExists(target.lastPathComponent)
                    }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
                }
            } else if fm.fileExists(atPath: target.path) {
                _ = try fm.replaceItemAt(target, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: target)
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }
}

/// One batch uses a fixed timestamp. Advance only after a file is committed.
public struct ScanOutputSequence {
    private let settings: ScanSettings
    private let total: Int
    private let timestamp: String
    private var savedCount = 0

    public init(settings: ScanSettings, total: Int) {
        self.settings = settings
        self.total = total
        timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    }

    public var nextNumber: Int {
        max(1, settings.sequentialCounter) + savedCount
    }

    public func nextURL() throws -> URL {
        let prefix = ScanSettings.sanitizedFilenamePrefix(settings.filenamePrefix)
        let suffix: String
        if settings.useSequentialCounter {
            suffix = String(format: "-%03ld", nextNumber)
        } else {
            let index = total > 1 ? String(format: "-%02ld", savedCount + 1) : ""
            suffix = "-\(timestamp)\(index)"
        }
        let name = "\(prefix)\(suffix).\(settings.saveFormat.fileExtension)"
        let url = URL(fileURLWithPath: settings.outputFolderPath).appendingPathComponent(name)
        if !settings.overwriteExisting && FileManager.default.fileExists(atPath: url.path) {
            throw ScannerError.outputExists(name)
        }
        return url
    }

    public mutating func save(_ captured: CapturedImage, to url: URL) throws {
        try Task.checkCancellation()
        try NativeImageExporter.export(
            rawPixels: captured.rawPixels,
            width: captured.width, height: captured.height,
            dpiX: captured.dpiX, dpiY: captured.dpiY,
            pixelFormat: captured.pixelFormat, saveFormat: settings.saveFormat,
            tiffCompression: settings.tiffCompression, jpegQuality: settings.jpegQuality,
            iccProfile: captured.iccProfile, overwrite: settings.overwriteExisting, to: url
        )
        savedCount += 1
    }
}
