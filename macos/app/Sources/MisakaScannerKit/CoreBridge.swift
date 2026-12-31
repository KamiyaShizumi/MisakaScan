import CMisakaScanCore
import CoreGraphics
import Foundation

public enum CoreBridge {
    public static func version() -> String {
        guard let ptr = misaka_core_version() else { return "unknown" }
        defer { misaka_string_free(ptr) }
        return String(cString: ptr)
    }

    public static func flowerCount() -> UInt32 {
        misaka_flower_count()
    }

    public static func advanceFlower(storedIndex: UInt32) -> FlowerThemeInfo {
        var info = MisakaFlowerInfo(index: 0, next_index: 0, slug: nil, name_zh: nil, name_en: nil)
        _ = misaka_flower_advance(storedIndex, &info)
        defer { misaka_flower_info_free(&info) }
        return FlowerThemeInfo(
            index: info.index,
            nextIndex: info.next_index,
            slug: info.slug.map { String(cString: $0) } ?? "01-rose",
            nameZh: info.name_zh.map { String(cString: $0) } ?? "玫瑰",
            nameEn: info.name_en.map { String(cString: $0) } ?? "Rose"
        )
    }

    public static func normalizeLegacyFormat(_ code: String) -> SaveFormat {
        let raw = code.withCString { misaka_normalize_legacy_format($0) }
        return SaveFormat(rawValue: raw) ?? .tiff
    }

    public static func sanitizeReflectiveSource(_ rawSourceCode: Int32) -> Int32 {
        misaka_sanitize_reflective_source(rawSourceCode)
    }

    public static func sanitizeTiffCompression(_ rawTag: UInt16) -> UInt16 {
        misaka_sanitize_tiff_compression(rawTag)
    }

    public static func buildRtcSyncPayload(unixSeconds: Int64) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 6)
        _ = buf.withUnsafeMutableBufferPointer { ptr in
            misaka_build_rtc_sync_payload(unixSeconds, ptr.baseAddress)
        }
        return buf
    }

    public struct DecodedBootStatus: Equatable, Codable {
        public let raw0: UInt8
        public let raw1: UInt8
        public let firmwareLoaded: Bool
        public let busy: Bool
        public let fatalError: Bool
        public let cancelOrCover: Bool
        public let modeFlag08: Bool
        public let optionAttached: Bool
        public let optionUnitCode: UInt8
    }

    public static func decodeBootStatus(_ s0: UInt8, _ s1: UInt8) -> DecodedBootStatus {
        var st = MisakaV550BootStatus(
            raw_0: 0, raw_1: 0, firmware_loaded: 0, busy: 0,
            fatal_error: 0, cancel_or_cover: 0, mode_flag_08: 0,
            option_attached: 0, option_unit_code: 0
        )
        _ = misaka_v550_decode_boot_status(s0, s1, &st)
        return DecodedBootStatus(
            raw0: st.raw_0,
            raw1: st.raw_1,
            firmwareLoaded: st.firmware_loaded != 0,
            busy: st.busy != 0,
            fatalError: st.fatal_error != 0,
            cancelOrCover: st.cancel_or_cover != 0,
            modeFlag08: st.mode_flag_08 != 0,
            optionAttached: st.option_attached != 0,
            optionUnitCode: st.option_unit_code
        )
    }

    public static func decodeExtFault65(_ raw: UInt8) -> Bool {
        var fatal: Int32 = 0
        _ = misaka_v550_decode_ext_fault_65(raw, &fatal)
        return fatal != 0
    }

    public static func extractIdentityAscii(_ raw: [UInt8]) -> String {
        var out: UnsafeMutablePointer<CChar>?
        let st = raw.withUnsafeBufferPointer { ptr in
            misaka_v550_extract_identity_ascii(ptr.baseAddress, ptr.count, &out)
        }
        guard st == MISAKA_STATUS_OK, let out else { return "" }
        defer { misaka_string_free(out) }
        return String(cString: out)
    }

    public struct VerifiedFirmware: Equatable {
        public let totalLen: Int
        public let payloadLen: Int
        public let magicOK: Bool
        public let matchesKnownV550Hash: Bool
        public let computedChecksum: UInt8
        public let embeddedLastByte: UInt8
        public let checksumMatchesFile: Bool
        public let sha256Hex: String
    }

    public static func verifyBYOFirmware(_ data: Data) throws -> VerifiedFirmware {
        var summary = MisakaFirmwareSummary(
            total_len: 0,
            payload_len: 0,
            magic_ok: 0,
            matches_known_v550_hash: 0,
            computed_checksum: 0,
            embedded_last_byte: 0,
            checksum_matches_file: 0,
            sha256_hex: nil
        )
        let st = data.withUnsafeBytes { raw in
            misaka_verify_byo_firmware(raw.bindMemory(to: UInt8.self).baseAddress, data.count, &summary)
        }
        defer { misaka_firmware_summary_free(&summary) }
        guard st == MISAKA_STATUS_OK else {
            throw ScannerError.coreFailure(Int32(st.rawValue), "invalid BYO esfweb.bin")
        }
        return VerifiedFirmware(
            totalLen: summary.total_len,
            payloadLen: summary.payload_len,
            magicOK: summary.magic_ok != 0,
            matchesKnownV550Hash: summary.matches_known_v550_hash != 0,
            computedChecksum: summary.computed_checksum,
            embeddedLastByte: summary.embedded_last_byte,
            checksumMatchesFile: summary.checksum_matches_file != 0,
            sha256Hex: summary.sha256_hex.map { String(cString: $0) } ?? ""
        )
    }

    public struct DetectedDocument {
        public let corners: [CGPoint]
        public let angleDeg: Double
        public let fillRatio: Double
        public let borderContrast: Double
        public let isAxisAligned: Bool
    }

    public static func detectDocumentRGB8(_ rgb: Data, width: Int, height: Int) -> DetectedDocument? {
        var quad = MisakaDetectedQuad()
        let st = rgb.withUnsafeBytes { raw in
            misaka_detect_document_rgb8(
                raw.bindMemory(to: UInt8.self).baseAddress,
                UInt32(width),
                UInt32(height),
                &quad
            )
        }
        guard st == MISAKA_STATUS_OK, quad.found != 0 else { return nil }
        let pts = [
            CGPoint(x: quad.corners.0.x, y: quad.corners.0.y),
            CGPoint(x: quad.corners.1.x, y: quad.corners.1.y),
            CGPoint(x: quad.corners.2.x, y: quad.corners.2.y),
            CGPoint(x: quad.corners.3.x, y: quad.corners.3.y),
        ]
        return DetectedDocument(
            corners: pts,
            angleDeg: quad.angle_deg,
            fillRatio: quad.fill_ratio,
            borderContrast: quad.border_contrast,
            isAxisAligned: quad.is_axis_aligned != 0
        )
    }

    public static func expandBorderMM(
        corners: [CGPoint],
        imageWidth: Double,
        imageHeight: Double,
        dpiX: Double,
        dpiY: Double,
        marginMM: Double
    ) -> (corners: [CGPoint], actualMM: Double) {
        guard corners.count == 4 else { return (corners, 0) }
        let input = corners.map { MisakaPoint2(x: Double($0.x), y: Double($0.y)) }
        var output = [MisakaPoint2](repeating: MisakaPoint2(x: 0, y: 0), count: 4)
        var actualMM: Double = 0
        _ = input.withUnsafeBufferPointer { inPtr in
            output.withUnsafeMutableBufferPointer { outPtr in
                misaka_expand_border_mm(
                    inPtr.baseAddress,
                    imageWidth,
                    imageHeight,
                    dpiX,
                    dpiY,
                    marginMM,
                    outPtr.baseAddress,
                    &actualMM
                )
            }
        }
        return (output.map { CGPoint(x: $0.x, y: $0.y) }, actualMM)
    }

    public static func deskewQuadRGB8(
        _ rgb: Data,
        width: Int,
        height: Int,
        corners: [CGPoint]
    ) -> (data: Data, width: Int, height: Int)? {
        guard corners.count == 4, width > 0, height > 0 else { return nil }
        let input = corners.map { MisakaPoint2(x: Double($0.x), y: Double($0.y)) }
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outW: UInt32 = 0
        var outH: UInt32 = 0
        var outLen: Int = 0
        let st = rgb.withUnsafeBytes { raw in
            input.withUnsafeBufferPointer { inPtr in
                misaka_deskew_quad_rgb8(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    UInt32(width),
                    UInt32(height),
                    inPtr.baseAddress,
                    &outPtr,
                    &outW,
                    &outH,
                    &outLen
                )
            }
        }
        guard st == MISAKA_STATUS_OK, let ptr = outPtr, outLen > 0 else { return nil }
        defer { misaka_bytes_free(ptr, outLen) }
        let copy = Data(bytes: ptr, count: outLen)
        return (copy, Int(outW), Int(outH))
    }

    public struct PlannedTile: Equatable, Identifiable {
        public let index: Int
        public let row: Int
        public let col: Int
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public let captureDPI: Int
        public var id: Int { index }
    }

    public static func sha256File(url: URL) -> String? {
        var outPtr: UnsafeMutablePointer<CChar>?
        let st = url.path.withCString { cPath in
            misaka_sha256_file(cPath, &outPtr)
        }
        guard st == MISAKA_STATUS_OK, let outPtr else { return nil }
        defer { misaka_string_free(outPtr) }
        return String(cString: outPtr)
    }

    public static func planTiles(
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        dpi: Int,
        overlapInches: Double = 0.2,
        maxTilePixels: UInt64 = 16_000_000
    ) -> [PlannedTile] {
        var buf = [MisakaTileRect](
            repeating: MisakaTileRect(index: 0, row: 0, col: 0, x: 0, y: 0, width: 0, height: 0, capture_dpi: 0),
            count: 128
        )
        var count: Int = 0
        let st = buf.withUnsafeMutableBufferPointer { ptr in
            misaka_plan_tiles(x, y, width, height, UInt32(max(1, dpi)), overlapInches, maxTilePixels, ptr.baseAddress, ptr.count, &count)
        }
        guard st == MISAKA_STATUS_OK, count > 0 else { return [] }
        let limit = min(count, buf.count)
        return (0..<limit).map { i in
            let t = buf[i]
            return PlannedTile(
                index: Int(t.index),
                row: Int(t.row),
                col: Int(t.col),
                x: t.x,
                y: t.y,
                width: t.width,
                height: t.height,
                captureDPI: Int(t.capture_dpi)
            )
        }
    }
}

public final class CorePngWriter {
    private var handle: OpaquePointer?
    private let filename: String

    public init(
        url: URL,
        width: Int,
        height: Int,
        dpiX: Double,
        dpiY: Double,
        format: ScanPixelFormat,
        invertGray1: Bool = false,
        inputLittleEndian: Bool = true,
        iccProfile: Data? = nil,
        overwrite: Bool = false
    ) throws {
        filename = url.lastPathComponent
        var ptr: OpaquePointer?
        let st = url.path.withCString { cPath -> MisakaStatus in
            if let icc = iccProfile, !icc.isEmpty {
                return icc.withUnsafeBytes { raw in
                    misaka_png_writer_create(
                        cPath, UInt32(width), UInt32(height), dpiX, dpiY,
                        format.rawValue, invertGray1 ? 1 : 0, inputLittleEndian ? 1 : 0,
                        raw.bindMemory(to: UInt8.self).baseAddress, icc.count,
                        overwrite ? 1 : 0, &ptr
                    )
                }
            } else {
                return misaka_png_writer_create(
                    cPath, UInt32(width), UInt32(height), dpiX, dpiY,
                    format.rawValue, invertGray1 ? 1 : 0, inputLittleEndian ? 1 : 0,
                    nil, 0, overwrite ? 1 : 0, &ptr
                )
            }
        }
        guard st == MISAKA_STATUS_OK, let ptr else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "png_writer_create")
        }
        self.handle = ptr
    }

    public func writeRow(_ row: UnsafeRawBufferPointer) throws {
        guard let h = handle else { throw ScannerError.ioError("PNG writer already closed") }
        let st = misaka_png_writer_write_row(h, row.bindMemory(to: UInt8.self).baseAddress, row.count)
        guard st == MISAKA_STATUS_OK else {
            throw ScannerError.coreFailure(Int32(st.rawValue), "png_writer_write_row")
        }
    }

    public func finish() throws {
        guard let h = handle else { return }
        handle = nil
        let st = misaka_png_writer_finish(h)
        guard st == MISAKA_STATUS_OK else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "png_writer_finish")
        }
    }

    public func cancel() {
        guard let h = handle else { return }
        handle = nil
        misaka_png_writer_cancel(h)
    }

    deinit {
        if let h = handle {
            misaka_png_writer_cancel(h)
        }
    }
}

public final class CoreTiffWriter {
    private var handle: OpaquePointer?
    private let filename: String

    public init(
        url: URL,
        width: Int,
        height: Int,
        dpiX: Double,
        dpiY: Double,
        format: ScanPixelFormat,
        compression: TiffCompressionOption = .lzw,
        forceBigTiff: Bool = false,
        iccProfile: Data? = nil,
        overwrite: Bool = false
    ) throws {
        filename = url.lastPathComponent
        var ptr: OpaquePointer?
        let st = url.path.withCString { cPath -> MisakaStatus in
            if let icc = iccProfile, !icc.isEmpty {
                return icc.withUnsafeBytes { raw in
                    misaka_tiff_writer_create(
                        cPath, UInt32(width), UInt32(height), dpiX, dpiY,
                        format.bitsPerSample, format.samplesPerPixel, compression.rawValue,
                        forceBigTiff ? 1 : 0,
                        raw.bindMemory(to: UInt8.self).baseAddress, icc.count,
                        overwrite ? 1 : 0, &ptr
                    )
                }
            } else {
                return misaka_tiff_writer_create(
                    cPath, UInt32(width), UInt32(height), dpiX, dpiY,
                    format.bitsPerSample, format.samplesPerPixel, compression.rawValue,
                    forceBigTiff ? 1 : 0,
                    nil, 0, overwrite ? 1 : 0, &ptr
                )
            }
        }
        guard st == MISAKA_STATUS_OK, let ptr else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "tiff_writer_create")
        }
        self.handle = ptr
    }

    public func writeRow(_ row: UnsafeRawBufferPointer) throws {
        guard let h = handle else { throw ScannerError.ioError("TIFF writer already closed") }
        let st = misaka_tiff_writer_write_row(h, row.bindMemory(to: UInt8.self).baseAddress, row.count)
        guard st == MISAKA_STATUS_OK else {
            throw ScannerError.coreFailure(Int32(st.rawValue), "tiff_writer_write_row")
        }
    }

    public func finish() throws -> String {
        guard let h = handle else { return "" }
        handle = nil
        var shaPtr: UnsafeMutablePointer<CChar>?
        let st = misaka_tiff_writer_finish(h, &shaPtr)
        defer { if let shaPtr { misaka_string_free(shaPtr) } }
        guard st == MISAKA_STATUS_OK else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "tiff_writer_finish")
        }
        return shaPtr.map { String(cString: $0) } ?? ""
    }

    public func cancel() {
        guard let h = handle else { return }
        handle = nil
        misaka_tiff_writer_cancel(h)
    }

    deinit {
        if let h = handle {
            misaka_tiff_writer_cancel(h)
        }
    }
}

public final class CoreBmpWriter {
    private var handle: OpaquePointer?
    private let filename: String

    public init(
        url: URL,
        width: Int,
        height: Int,
        dpiX: Double,
        dpiY: Double,
        format: ScanPixelFormat,
        invertGray1: Bool = false,
        overwrite: Bool = false
    ) throws {
        filename = url.lastPathComponent
        var ptr: OpaquePointer?
        let st = url.path.withCString { cPath in
            misaka_bmp_writer_create(
                cPath, UInt32(width), UInt32(height), dpiX, dpiY,
                format.rawValue, invertGray1 ? 1 : 0, overwrite ? 1 : 0, &ptr
            )
        }
        guard st == MISAKA_STATUS_OK, let ptr else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "bmp_writer_create")
        }
        self.handle = ptr
    }

    public func writeRow(_ row: UnsafeRawBufferPointer) throws {
        guard let h = handle else { throw ScannerError.ioError("BMP writer already closed") }
        let st = misaka_bmp_writer_write_row(h, row.bindMemory(to: UInt8.self).baseAddress, row.count)
        guard st == MISAKA_STATUS_OK else {
            throw ScannerError.coreFailure(Int32(st.rawValue), "bmp_writer_write_row")
        }
    }

    public func finish() throws {
        guard let h = handle else { return }
        handle = nil
        let st = misaka_bmp_writer_finish(h)
        guard st == MISAKA_STATUS_OK else {
            if st == MISAKA_STATUS_ALREADY_EXISTS { throw ScannerError.outputExists(filename) }
            throw ScannerError.coreFailure(Int32(st.rawValue), "bmp_writer_finish")
        }
    }

    public func cancel() {
        guard let h = handle else { return }
        handle = nil
        misaka_bmp_writer_cancel(h)
    }

    deinit {
        if let h = handle {
            misaka_bmp_writer_cancel(h)
        }
    }
}
