import XCTest
@testable import MisakaScannerKit

final class MisakaScannerKitTests: XCTestCase {
    func testFlowerRotationWrapsMod11() {
        let first = CoreBridge.advanceFlower(storedIndex: 0)
        XCTAssertEqual(first.index, 0)
        XCTAssertEqual(first.nextIndex, 1)
        XCTAssertEqual(first.slug, "01-rose")

        let last = CoreBridge.advanceFlower(storedIndex: 10)
        XCTAssertEqual(last.index, 10)
        XCTAssertEqual(last.nextIndex, 0)
        XCTAssertEqual(last.slug, "11-cherry-blossom")
    }

    func testLegacyFormatAndTiffCompressionFallback() {
        XCTAssertEqual(SaveFormat.allCases.map(\.fileExtension), ["tif", "bmp", "png", "jpg", "pdf"])
        XCTAssertEqual(CoreBridge.normalizeLegacyFormat("Epmtf"), .tiff)
        XCTAssertEqual(CoreBridge.normalizeLegacyFormat("EpPng"), .png)
        XCTAssertEqual(CoreBridge.sanitizeTiffCompression(7), 1)
        XCTAssertEqual(CoreBridge.sanitizeTiffCompression(5), 5)
    }

    func testVirtualScannerAndExporters() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("misaka-swift-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var settings = ScanSettings()
        settings.dpi = 100
        settings.pixelFormat = .rgb8
        let marquee = ScanMarquee(x: 0, y: 0, width: 1.2, height: 1.0)
        let backend = VirtualV550Backend()
        let cap = try await backend.streamScan(settings: settings, marquee: marquee, isPreview: false) { _ in }
        XCTAssertEqual(cap.width, 120)
        XCTAssertEqual(cap.height, 100)
        XCTAssertEqual(cap.rawPixels.count, 120 * 100 * 3)

        for fmt in SaveFormat.allCases {
            let outURL = tempDir.appendingPathComponent("sample.\(fmt.fileExtension)")
            try NativeImageExporter.export(
                rawPixels: cap.rawPixels,
                width: cap.width,
                height: cap.height,
                dpiX: cap.dpiX,
                dpiY: cap.dpiY,
                pixelFormat: cap.pixelFormat,
                saveFormat: fmt,
                overwrite: true,
                to: outURL
            )
            XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path))
        }
    }
}
