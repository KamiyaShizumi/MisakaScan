import CIOKitUSB
import Foundation

public struct V550ProbeReport: Codable {
    public let timestamp: String
    public let hostArchitecture: String
    public let osVersion: String
    public let vendorIDHex: String
    public let productIDHex: String
    public let devices: [UsbProbeDevice]
    public let bootStatusRawHex: [String]?
    public let bootStatusFlags: CoreBridge.DecodedBootStatus?
    public let firmwareLoaded: Bool?
    public let byoFirmwareChecked: Bool
    public let byoFirmwareUploaded: Bool
    public let postBootStatus9FHex: String?
    public let postBootStatus13Hex: String?
    public let identityAscii: String?
    public let postBootState53Hex: String?
    public let postBootFault65Hex: String?
    public let postBootFault65Fatal: Bool?
    public let postBootButtonA1Hex: String?
    public let notes: [String]
}

/// Safe user-space macOS IOKit USB transport for Epson Perfection V550 Photo (`04B8:013B`).
/// Never installs drivers, never uses kernel extensions, never weakens SIP, and never writes flash.
/// Wire prefixes verified against REA/Ghidra 12.1.4 analysis of `EsxuinEB.dll` and `esxw2ud.dll`.
public final class IOKitUSBTransport: ScannerBackend {
    public let kind: BackendKind = .rawUSBProbe
    public let displayName: String = "IOKit 用户态 USB 探测（04B8:013B）"
    public var isAvailable: Bool { !enumerateV550().isEmpty }

    public init() {}

    public func enumerateV550() -> [UsbProbeDevice] {
        var raw = [MisakaUsbDeviceInfo](repeating: MisakaUsbDeviceInfo(), count: 8)
        var count: Int = 0
        let rc = raw.withUnsafeMutableBufferPointer { buf in
            misaka_usb_enumerate(
                MisakaConstants.epsonVendorID,
                MisakaConstants.v550ProductID,
                buf.baseAddress,
                buf.count,
                &count
            )
        }
        guard rc == 0, count > 0 else { return [] }

        let limit = min(count, raw.count)
        return (0..<limit).map { i in
            var d = raw[i]
            let manufacturer = withUnsafePointer(to: &d.manufacturer) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }
            let product = withUnsafePointer(to: &d.product) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }
            let serial = withUnsafePointer(to: &d.serial) {
                $0.withMemoryRebound(to: CChar.self, capacity: 128) { String(cString: $0) }
            }
            let epCount = Int(min(d.num_endpoints, 16))
            var endpoints: [UsbEndpointSummary] = []
            withUnsafePointer(to: &d.endpoints) { epTuplePtr in
                let epPtr = UnsafeRawPointer(epTuplePtr).assumingMemoryBound(to: MisakaUsbEndpointInfo.self)
                for j in 0..<epCount {
                    let ep = epPtr[j]
                    endpoints.append(UsbEndpointSummary(
                        address: ep.address,
                        directionIn: ep.direction_in != 0,
                        transferType: ep.transfer_type,
                        maxPacketSize: ep.max_packet_size,
                        pipeRef: ep.pipe_ref
                    ))
                }
            }
            return UsbProbeDevice(
                vendorID: d.vendor_id,
                productID: d.product_id,
                locationID: d.location_id,
                manufacturer: manufacturer,
                product: product,
                serial: serial,
                interfaceClass: d.interface_class,
                interfaceSubclass: d.interface_subclass,
                interfaceProtocol: d.interface_protocol,
                endpoints: endpoints,
                currentConfiguration: d.current_configuration_known == 0 ? nil : d.current_configuration,
                advertisedConfiguration: d.advertised_configuration == 0 ? nil : d.advertised_configuration,
                advertisedBulkIn: d.advertised_bulk_in == 0 ? nil : d.advertised_bulk_in,
                advertisedBulkOut: d.advertised_bulk_out == 0 ? nil : d.advertised_bulk_out
            )
        }
    }

    /// Runs a safe read-only boot-status probe (`[0x1B, 0x03]`), bounded busy poll, and
    /// post-boot read-only probes (`[0x1E, 0x9F]`, `[0x1B, 0x13]`, `[0x1E, 0x53]`,
    /// `[0x1E, 0x65]`, and `[0x1E, 0xA1]` when idle). Optionally uploads user-supplied
    /// volatile RAM firmware only when explicitly requested by the caller.
    public func probe(
        byoFirmwarePath: String? = nil,
        allowVolatileRAMBoot: Bool = false,
        timeoutMS: UInt32 = 2000,
        maxReadyPolls: Int = 10
    ) -> V550ProbeReport {
        let devices = enumerateV550()
        var notes: [String] = []
        var bootHex: [String]?
        var bootFlags: CoreBridge.DecodedBootStatus?
        var fwLoaded: Bool?
        var fwChecked = false
        var fwUploaded = false
        var s9fHex: String?
        var s13Hex: String?
        var idAscii: String?
        var s53Hex: String?
        var s65Hex: String?
        var s65Fatal: Bool?
        var a1Hex: String?

        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif

        guard let first = devices.first else {
            notes.append("No USB 04B8:013B device enumerated via IOKit.")
            return makeReport(arch: arch, devices: devices, bootHex: nil, bootFlags: nil, fwLoaded: nil, fwChecked: false, fwUploaded: false, s9f: nil, s13: nil, idAscii: nil, s53: nil, s65: nil, s65Fatal: nil, a1: nil, notes: notes)
        }

        if first.currentConfiguration == 0 {
            notes.append("已识别 V550；当前 USB 配置为 0，系统尚未发布扫描接口。已读取配置描述符，未切换 USB 配置、未发送设备状态指令、未传输固件。")
            return makeReport(arch: arch, devices: devices, bootHex: nil, bootFlags: nil, fwLoaded: nil, fwChecked: false, fwUploaded: false, s9f: nil, s13: nil, idAscii: nil, s53: nil, s65: nil, s65Fatal: nil, a1: nil, notes: notes)
        }

        var handle: OpaquePointer?
        let openRc = misaka_usb_open(first.locationID, &handle)
        guard openRc == 0, let usb = handle else {
            notes.append("IOKit USBInterfaceOpen failed with IOReturn 0x\(String(UInt32(bitPattern: openRc), radix: 16)). The read-only probe did not change configuration or request exclusive access.")
            return makeReport(arch: arch, devices: devices, bootHex: nil, bootFlags: nil, fwLoaded: nil, fwChecked: false, fwUploaded: false, s9f: nil, s13: nil, idAscii: nil, s53: nil, s65: nil, s65Fatal: nil, a1: nil, notes: notes)
        }
        defer { misaka_usb_close(usb) }

        // Step 1: Safe [0x1B, 0x03] boot status query
        if let st = try? queryBootStatus(usb: usb, timeoutMS: timeoutMS) {
            let decoded = CoreBridge.decodeBootStatus(st[0], st[1])
            bootHex = st.map { String(format: "0x%02x", $0) }
            bootFlags = decoded
            fwLoaded = decoded.firmwareLoaded
            notes.append("ESC 0x03 boot status succeeded; firmwareLoaded=\(decoded.firmwareLoaded), busy=\(decoded.busy), fatal=\(decoded.fatalError).")
        } else {
            notes.append("ESC 0x03 boot status query failed or timed out.")
        }

        // Step 2: Optional BYO volatile RAM firmware boot (never writes flash, never modifies source file)
        if let path = byoFirmwarePath, allowVolatileRAMBoot, fwLoaded == false {
            let url = URL(fileURLWithPath: path)
            if let fwData = try? Data(contentsOf: url),
               let summary = try? CoreBridge.verifyBYOFirmware(fwData) {
                fwChecked = true
                notes.append("BYO firmware validated: sha256=\(summary.sha256Hex), matchesKnown=\(summary.matchesKnownV550Hash).")
                do {
                    try uploadVolatileFirmware(usb: usb, rawFile: fwData, checksum: summary.computedChecksum, timeoutMS: max(timeoutMS, 5000))
                    fwUploaded = true
                    if let ready = pollUntilReady(usb: usb, maxPolls: maxReadyPolls, timeoutMS: timeoutMS) {
                        let decoded = CoreBridge.decodeBootStatus(ready[0], ready[1])
                        bootHex = ready.map { String(format: "0x%02x", $0) }
                        bootFlags = decoded
                        fwLoaded = decoded.firmwareLoaded
                    }
                    notes.append("Volatile RAM firmware upload completed.")
                } catch {
                    notes.append("Volatile RAM firmware upload failed: \(error.localizedDescription)")
                }
            } else {
                notes.append("BYO firmware validation failed for path: \(path)")
            }
        }

        // Step 3: Safe post-boot read-only status queries (verified RS 0x1E vs ESC 0x1B prefixes)
        if fwLoaded == true, let ready = pollUntilReady(usb: usb, maxPolls: maxReadyPolls, timeoutMS: timeoutMS) {
            let decoded = CoreBridge.decodeBootStatus(ready[0], ready[1])
            bootHex = ready.map { String(format: "0x%02x", $0) }
            bootFlags = decoded

            if let s9f = try? writeAndRead(usb: usb, cmd: [0x1E, 0x9F], readLen: 1, timeoutMS: timeoutMS) {
                s9fHex = String(format: "0x%02x", s9f[0])
            }
            if let s13 = try? writeAndRead(usb: usb, cmd: [0x1B, 0x13], readLen: 28, timeoutMS: timeoutMS) {
                s13Hex = s13.map { String(format: "%02x", $0) }.joined()
                idAscii = CoreBridge.extractIdentityAscii(s13)
            }
            if let s53 = try? writeAndRead(usb: usb, cmd: [0x1E, 0x53], readLen: 42, timeoutMS: timeoutMS) {
                s53Hex = s53.map { String(format: "%02x", $0) }.joined()
            }
            if let s65 = try? writeAndRead(usb: usb, cmd: [0x1E, 0x65], readLen: 1, timeoutMS: timeoutMS) {
                s65Hex = String(format: "0x%02x", s65[0])
                s65Fatal = CoreBridge.decodeExtFault65(s65[0])
            }
            if (ready[0] & 0xC2) == 0,
               let a1 = try? writeAndRead(usb: usb, cmd: [0x1E, 0xA1], readLen: 1, timeoutMS: timeoutMS) {
                a1Hex = String(format: "0x%02x", a1[0] & 0x13)
            }
        }

        return makeReport(arch: arch, devices: devices, bootHex: bootHex, bootFlags: bootFlags, fwLoaded: fwLoaded, fwChecked: fwChecked, fwUploaded: fwUploaded, s9f: s9fHex, s13: s13Hex, idAscii: idAscii, s53: s53Hex, s65: s65Hex, s65Fatal: s65Fatal, a1: a1Hex, notes: notes)
    }

    public func streamScan(
        settings: ScanSettings,
        marquee: ScanMarquee,
        isPreview: Bool,
        onBand: @escaping (ScanBand) -> Void
    ) async throws -> CapturedImage {
        throw ScannerError.rawUsbScanProtocolPendingCapture
    }

    public func cancelActiveScan() {}

    private func pollUntilReady(usb: OpaquePointer, maxPolls: Int, timeoutMS: UInt32) -> [UInt8]? {
        for _ in 0..<max(1, maxPolls) {
            guard let st = try? queryBootStatus(usb: usb, timeoutMS: timeoutMS) else { return nil }
            let decoded = CoreBridge.decodeBootStatus(st[0], st[1])
            if decoded.fatalError || !decoded.busy {
                return st
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    private func writeBulk(usb: OpaquePointer, bytes: [UInt8], timeoutMS: UInt32) throws {
        var written: Int = 0
        let rc = bytes.withUnsafeBufferPointer { ptr in
            misaka_usb_write_bulk(usb, ptr.baseAddress, ptr.count, timeoutMS, &written)
        }
        guard rc == 0, written == bytes.count else {
            throw ScannerError.ioError("USB write failed rc=\(rc) written=\(written)/\(bytes.count)")
        }
    }

    private func readBulk(usb: OpaquePointer, count: Int, timeoutMS: UInt32) throws -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: count)
        var got: Int = 0
        let rc = buf.withUnsafeMutableBufferPointer { ptr in
            misaka_usb_read_bulk(usb, ptr.baseAddress, ptr.count, timeoutMS, &got)
        }
        guard rc == 0, got == count else {
            throw ScannerError.ioError("USB read failed rc=\(rc) got=\(got)/\(count)")
        }
        return buf
    }

    private func writeAndRead(usb: OpaquePointer, cmd: [UInt8], readLen: Int, timeoutMS: UInt32) throws -> [UInt8] {
        try writeBulk(usb: usb, bytes: cmd, timeoutMS: timeoutMS)
        return try readBulk(usb: usb, count: readLen, timeoutMS: timeoutMS)
    }

    private func queryBootStatus(usb: OpaquePointer, timeoutMS: UInt32) throws -> [UInt8] {
        try writeAndRead(usb: usb, cmd: [0x1B, 0x03], readLen: 2, timeoutMS: timeoutMS)
    }

    private func expectAck(usb: OpaquePointer, timeoutMS: UInt32) throws {
        let b = try readBulk(usb: usb, count: 1, timeoutMS: timeoutMS)
        guard b[0] == 0x06 else {
            throw ScannerError.ioError("Expected ACK 0x06, got 0x\(String(b[0], radix: 16))")
        }
    }

    private func uploadVolatileFirmware(usb: OpaquePointer, rawFile: Data, checksum: UInt8, timeoutMS: UInt32) throws {
        let payload = Array(rawFile.dropFirst(256))
        guard payload.count == 65_537 else {
            throw ScannerError.ioError("Unexpected firmware payload length: \(payload.count)")
        }
        try writeBulk(usb: usb, bytes: [0x1B, 0x06], timeoutMS: timeoutMS)
        try expectAck(usb: usb, timeoutMS: timeoutMS)
        let lenBytes: [UInt8] = [0x01, 0x00, 0x01, 0x00] // LE32(65537)
        try writeBulk(usb: usb, bytes: lenBytes, timeoutMS: timeoutMS)
        let body = Array(payload.prefix(65_536))
        var offset = 0
        while offset < body.count {
            let end = min(offset + 0xFFF0, body.count)
            try writeBulk(usb: usb, bytes: Array(body[offset..<end]), timeoutMS: timeoutMS)
            offset = end
        }
        try writeBulk(usb: usb, bytes: [checksum], timeoutMS: timeoutMS)
        try expectAck(usb: usb, timeoutMS: timeoutMS)
        try writeBulk(usb: usb, bytes: [0x1B, 0x16], timeoutMS: timeoutMS)
        try expectAck(usb: usb, timeoutMS: timeoutMS)
        try writeBulk(usb: usb, bytes: [0x80], timeoutMS: timeoutMS)
        try expectAck(usb: usb, timeoutMS: timeoutMS)
    }

    private func makeReport(
        arch: String,
        devices: [UsbProbeDevice],
        bootHex: [String]?,
        bootFlags: CoreBridge.DecodedBootStatus?,
        fwLoaded: Bool?,
        fwChecked: Bool,
        fwUploaded: Bool,
        s9f: String?,
        s13: String?,
        idAscii: String?,
        s53: String?,
        s65: String?,
        s65Fatal: Bool?,
        a1: String?,
        notes: [String]
    ) -> V550ProbeReport {
        V550ProbeReport(
            timestamp: ISO8601DateFormatter().string(from: Date()),
            hostArchitecture: arch,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            vendorIDHex: String(format: "0x%04x", MisakaConstants.epsonVendorID),
            productIDHex: String(format: "0x%04x", MisakaConstants.v550ProductID),
            devices: devices,
            bootStatusRawHex: bootHex,
            bootStatusFlags: bootFlags,
            firmwareLoaded: fwLoaded,
            byoFirmwareChecked: fwChecked,
            byoFirmwareUploaded: fwUploaded,
            postBootStatus9FHex: s9f,
            postBootStatus13Hex: s13,
            identityAscii: idAscii,
            postBootState53Hex: s53,
            postBootFault65Hex: s65,
            postBootFault65Fatal: s65Fatal,
            postBootButtonA1Hex: a1,
            notes: notes
        )
    }
}
