import CoreGraphics
import Foundation
import ImageIO

/// Decodes `.fileBased` ImageCaptureCore scan outputs using native `ImageIO` / `CoreGraphics`.
/// Always derives width, height, DPI, pixel format, and ColorSync ICC profile strictly from the
/// decoded file rather than theoretical marquee estimates.
///
/// Important macOS ImageIO nuance: `CGImageSourceCreateImageAtIndex` often promotes 1-bit TIFFs
/// to 8-bit monochrome `CGImage` (`bitsPerComponent == 8`). To preserve genuine `.gray1` output,
/// this decoder inspects both `kCGImagePropertyDepth` AND container headers (PNG `IHDR`,
/// Classic TIFF / BigTIFF first IFD tags 258/262/277).
public enum ICAFileDecoder {
    private static let minICCBytes = 128
    private static let maxICCBytes = 16 * 1024 * 1024

    private struct ContainerMonochromeInfo {
        let bitsPerSample: Int
        let isWhiteZero: Bool
    }

    public static func decode(fileURL: URL, fallbackDPI: Int) throws -> CapturedImage {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileBytes = (attrs?[.size] as? Int) ?? 0
        guard fileBytes > 0 else {
            throw ScannerError.ioError("ICA file is empty or missing: \(fileURL.lastPathComponent)")
        }

        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, sourceOptions as CFDictionary) else {
            throw ScannerError.ioError("ImageIO failed to open scanned file: \(fileURL.lastPathComponent)")
        }

        let uti = CGImageSourceGetType(source) as String?
        let props = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        let dpiX = positiveDouble(props[kCGImagePropertyDPIWidth]) ?? Double(max(1, fallbackDPI))
        let dpiY = positiveDouble(props[kCGImagePropertyDPIHeight]) ?? dpiX

        let imageOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary) else {
            throw ScannerError.ioError("ImageIO failed to decode scanned image: \(fileURL.lastPathComponent)")
        }

        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else {
            throw ScannerError.ioError("Decoded image has invalid dimensions \(width)x\(height).")
        }

        let containerMono = inspectContainerMonochromeInfo(fileURL: fileURL)
        let icc = extractValidICC(from: cgImage.colorSpace)
        let format = resolveFormat(from: cgImage, properties: props, containerMono: containerMono)
        let rawPixels = try extractTightPixels(from: cgImage, format: format, containerMono: containerMono)

        let metadata = CaptureSourceMetadata(
            backendKind: .imageCapture,
            transferMode: "ica-fileBased-ImageIO",
            actualBytesPerRow: cgImage.bytesPerRow,
            originalBitsPerPixel: cgImage.bitsPerPixel,
            isBigEndian: cgImage.byteOrderInfo == .order16Big || cgImage.byteOrderInfo == .order32Big,
            appliedDPI: Int(dpiX.rounded()),
            sourceUTI: uti,
            sourceFileBytes: fileBytes
        )

        return CapturedImage(
            width: width,
            height: height,
            dpiX: dpiX,
            dpiY: dpiY,
            pixelFormat: format,
            rawPixels: rawPixels,
            iccProfile: icc,
            metadata: metadata
        )
    }

    private static func positiveDouble(_ raw: Any?) -> Double? {
        if let n = raw as? NSNumber {
            let v = n.doubleValue
            return (v.isFinite && v > 0) ? v : nil
        }
        return nil
    }

    private static func extractValidICC(from colorSpace: CGColorSpace?) -> Data? {
        guard let data = colorSpace?.copyICCData() as Data?,
              data.count >= minICCBytes, data.count <= maxICCBytes else {
            return nil
        }
        guard data[36..<40].elementsEqual([0x61, 0x63, 0x73, 0x70]) else {
            return nil
        }
        return data
    }

    private static func resolveFormat(
        from image: CGImage,
        properties: [CFString: Any],
        containerMono: ContainerMonochromeInfo?
    ) -> ScanPixelFormat {
        let propDepth = (properties[kCGImagePropertyDepth] as? NSNumber)?.intValue
        let propColorModel = properties[kCGImagePropertyColorModel] as? String
        let isMono = (image.colorSpace?.model == .monochrome)
            || (propColorModel == (kCGImagePropertyColorModelGray as String))
            || (containerMono != nil)

        if isMono {
            if image.bitsPerComponent == 1 || propDepth == 1 || containerMono?.bitsPerSample == 1 {
                return .gray1
            }
            if image.bitsPerComponent == 16 || propDepth == 16 || containerMono?.bitsPerSample == 16 {
                return .gray16
            }
            return .gray8
        }
        if image.colorSpace?.model == .rgb || propColorModel == (kCGImagePropertyColorModelRGB as String) {
            return (image.bitsPerComponent == 16 || propDepth == 16) ? .rgb16 : .rgb8
        }
        return .rgb8
    }

    private static func extractTightPixels(
        from image: CGImage,
        format: ScanPixelFormat,
        containerMono: ContainerMonochromeInfo?
    ) throws -> Data {
        let width = image.width
        let height = image.height
        let tightRowBytes = format.rowBytes(width: width)

        switch format {
        case .gray1:
            let trailingBits = width & 7
            let lastByteMask: UInt8 = trailingBits == 0 ? 0xFF : UInt8((0xFF << (8 - trailingBits)) & 0xFF)
            let isWhiteZero = containerMono?.isWhiteZero ?? false

            if image.bitsPerComponent == 1,
               image.bitsPerPixel == 1,
               image.decode == nil,
               !isWhiteZero,
               let providerData = image.dataProvider?.data as Data? {
                let srcRowBytes = image.bytesPerRow
                if srcRowBytes >= tightRowBytes && providerData.count >= srcRowBytes * height {
                    var out = Data(count: tightRowBytes * height)
                    providerData.withUnsafeBytes { srcRaw in
                        out.withUnsafeMutableBytes { dstRaw in
                            guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                  let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                            for y in 0..<height {
                                let dstRow = dstBase.advanced(by: y * tightRowBytes)
                                dstRow.update(from: srcBase.advanced(by: y * srcRowBytes), count: tightRowBytes)
                                dstRow[tightRowBytes - 1] &= lastByteMask
                            }
                        }
                    }
                    return out
                }
            }
            // Reliable fallback when ImageIO upconverts 1-bit TIFF to 8-bit grayscale or uses WhiteIsZero/decode.
            let gray8 = try renderGray8(image: image)
            var out = Data(count: tightRowBytes * height)
            gray8.withUnsafeBytes { srcRaw in
                out.withUnsafeMutableBytes { dstRaw in
                    guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for y in 0..<height {
                        let sOff = y * width
                        let dOff = y * tightRowBytes
                        for x in 0..<width {
                            if srcBase[sOff + x] >= 128 {
                                dstBase[dOff + (x >> 3)] |= UInt8(0x80 >> (x & 7))
                            }
                        }
                    }
                }
            }
            return out

        case .gray8:
            return try renderGray8(image: image)

        case .gray16:
            let cs = (image.colorSpace?.model == .monochrome ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceGray()
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            var buf = Data(count: tightRowBytes * height)
            try buf.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 16,
                    bytesPerRow: tightRowBytes,
                    space: cs,
                    bitmapInfo: bitmapInfo.rawValue
                ) else {
                    throw ScannerError.ioError("Failed to create 16-bit grayscale decode context.")
                }
                ctx.interpolationQuality = .none
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return buf

        case .rgb8:
            let cs = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
            let srcRowBytes = width * 4
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
            var scratch = Data(count: srcRowBytes * height)
            try scratch.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: srcRowBytes,
                    space: cs,
                    bitmapInfo: bitmapInfo.rawValue
                ) else {
                    throw ScannerError.ioError("Failed to create 8-bit RGB decode context.")
                }
                ctx.interpolationQuality = .none
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            var out = Data(count: tightRowBytes * height)
            scratch.withUnsafeBytes { srcRaw in
                out.withUnsafeMutableBytes { dstRaw in
                    guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for i in 0..<(width * height) {
                        let s = i * 4
                        let d = i * 3
                        dstBase[d] = srcBase[s]
                        dstBase[d + 1] = srcBase[s + 1]
                        dstBase[d + 2] = srcBase[s + 2]
                    }
                }
            }
            return out

        case .rgb16:
            let cs = (image.colorSpace?.model == .rgb ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceRGB()
            let srcRowBytes = width * 8
            let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            var scratch = Data(count: srcRowBytes * height)
            try scratch.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(
                    data: raw.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 16,
                    bytesPerRow: srcRowBytes,
                    space: cs,
                    bitmapInfo: bitmapInfo.rawValue
                ) else {
                    throw ScannerError.ioError("Failed to create 16-bit RGB decode context.")
                }
                ctx.interpolationQuality = .none
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            var out = Data(count: tightRowBytes * height)
            scratch.withUnsafeBytes { srcRaw in
                out.withUnsafeMutableBytes { dstRaw in
                    guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for i in 0..<(width * height) {
                        let s = i * 8
                        let d = i * 6
                        dstBase.advanced(by: d).update(from: srcBase.advanced(by: s), count: 6)
                    }
                }
            }
            return out
        }
    }

    private static func renderGray8(image: CGImage) throws -> Data {
        let width = image.width
        let height = image.height
        let cs = (image.colorSpace?.model == .monochrome ? image.colorSpace : nil) ?? CGColorSpaceCreateDeviceGray()
        var buf = Data(count: width * height)
        try buf.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                throw ScannerError.ioError("Failed to create 8-bit grayscale decode context.")
            }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buf
    }

    // MARK: - Container Header Inspection (PNG IHDR & TIFF/BigTIFF First IFD)

    private static func inspectContainerMonochromeInfo(fileURL: URL) -> ContainerMonochromeInfo? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 64), header.count >= 8 else { return nil }

        // PNG signature: 89 50 4E 47 0D 0A 1A 0A, IHDR starts at byte 8 (len 4, "IHDR" 4, W 4, H 4, depth 1, colorType 1)
        let pngSig: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        if header.count >= 26 && header[0..<8].elementsEqual(pngSig) {
            let chunkType = header[12..<16]
            if chunkType.elementsEqual([0x49, 0x48, 0x44, 0x52]) {
                let bitDepth = Int(header[24])
                let colorType = Int(header[25])
                if colorType == 0 && (bitDepth == 1 || bitDepth == 8 || bitDepth == 16) {
                    return ContainerMonochromeInfo(bitsPerSample: bitDepth, isWhiteZero: false)
                }
            }
            return nil
        }

        // TIFF / BigTIFF header check
        let isLE: Bool
        if header[0] == 0x49 && header[1] == 0x49 {
            isLE = true
        } else if header[0] == 0x4D && header[1] == 0x4D {
            isLE = false
        } else {
            return nil
        }

        let magic = readU16(header, at: 2, littleEndian: isLE)
        guard magic == 42 || magic == 43 else { return nil }

        let isBigTiff = (magic == 43)
        let ifdOffset: UInt64
        if isBigTiff {
            guard header.count >= 16 else { return nil }
            let offSize = readU16(header, at: 4, littleEndian: isLE)
            guard offSize == 8 else { return nil }
            ifdOffset = readU64(header, at: 8, littleEndian: isLE)
        } else {
            ifdOffset = UInt64(readU32(header, at: 4, littleEndian: isLE))
        }

        guard let _ = try? handle.seek(toOffset: ifdOffset) else { return nil }
        let countLen = isBigTiff ? 8 : 2
        guard let countData = try? handle.read(upToCount: countLen), countData.count == countLen else { return nil }
        let entryCount = isBigTiff
            ? Int(min(readU64(countData, at: 0, littleEndian: isLE), 256))
            : Int(min(readU16(countData, at: 0, littleEndian: isLE), 256))
        let entrySize = isBigTiff ? 20 : 12
        guard let ifdData = try? handle.read(upToCount: entryCount * entrySize),
              ifdData.count >= entryCount * entrySize else { return nil }

        var bitsPerSample: Int?
        var samplesPerPixel: Int = 1
        var photometric: Int?

        for i in 0..<entryCount {
            let base = i * entrySize
            let tag = readU16(ifdData, at: base, littleEndian: isLE)
            let fieldType = readU16(ifdData, at: base + 2, littleEndian: isLE)
            let valueCount = isBigTiff
                ? readU64(ifdData, at: base + 4, littleEndian: isLE)
                : UInt64(readU32(ifdData, at: base + 4, littleEndian: isLE))
            let valOff = base + (isBigTiff ? 12 : 8)

            guard valueCount == 1 else { continue }
            let scalar: Int?
            if fieldType == 3 {
                scalar = Int(readU16(ifdData, at: valOff, littleEndian: isLE))
            } else if fieldType == 4 {
                scalar = Int(readU32(ifdData, at: valOff, littleEndian: isLE))
            } else {
                scalar = nil
            }
            guard let scalar else { continue }

            switch tag {
            case 258: bitsPerSample = scalar
            case 262: photometric = scalar
            case 277: samplesPerPixel = scalar
            default: break
            }
        }

        if samplesPerPixel == 1,
           let bps = bitsPerSample,
           (bps == 1 || bps == 8 || bps == 16),
           let photo = photometric,
           (photo == 0 || photo == 1) {
            return ContainerMonochromeInfo(bitsPerSample: bps, isWhiteZero: photo == 0)
        }
        return nil
    }

    private static func readU16(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt16 {
        let s = data.startIndex + offset
        let b0 = UInt16(data[s])
        let b1 = UInt16(data[s + 1])
        return littleEndian ? (b0 | (b1 << 8)) : ((b0 << 8) | b1)
    }

    private static func readU32(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt32 {
        let s = data.startIndex + offset
        let b0 = UInt32(data[s])
        let b1 = UInt32(data[s + 1])
        let b2 = UInt32(data[s + 2])
        let b3 = UInt32(data[s + 3])
        return littleEndian
            ? (b0 | (b1 << 8) | (b2 << 16) | (b3 << 24))
            : ((b0 << 24) | (b1 << 16) | (b2 << 8) | b3)
    }

    private static func readU64(_ data: Data, at offset: Int, littleEndian: Bool) -> UInt64 {
        let lo = UInt64(readU32(data, at: offset, littleEndian: littleEndian))
        let hi = UInt64(readU32(data, at: offset + 4, littleEndian: littleEndian))
        return littleEndian ? (lo | (hi << 32)) : ((lo << 32) | hi)
    }
}
