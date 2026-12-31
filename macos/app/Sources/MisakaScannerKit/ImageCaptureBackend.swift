import CoreGraphics
import Foundation
import ImageCaptureCore

private final class LiveICScannerDriver: ICADeviceDriver {
    weak var scanner: ICScannerDevice?

    init(scanner: ICScannerDevice) {
        self.scanner = scanner
    }

    func readinessSnapshot() -> ICAReadinessSnapshot {
        guard let scanner else {
            return ICAReadinessSnapshot(
                hasOpenSession: false,
                isFlatbedSelected: false,
                isFlatbedStateReady: false,
                isScanInProgress: false,
                isOverviewScanInProgress: false
            )
        }
        let hasOpen = scanner.hasOpenSession
        guard let flatbed = scanner.selectedFunctionalUnit as? ICScannerFunctionalUnitFlatbed else {
            return ICAReadinessSnapshot(
                hasOpenSession: hasOpen,
                isFlatbedSelected: false,
                isFlatbedStateReady: false,
                isScanInProgress: false,
                isOverviewScanInProgress: false
            )
        }
        let rawState = flatbed.state.rawValue
        let readyBit = ICScannerFunctionalUnitState.ready.rawValue
        let scanBit = ICScannerFunctionalUnitState.scanInProgress.rawValue
        let overviewBit = ICScannerFunctionalUnitState.overviewScanInProgress.rawValue
        let isStateReady = (rawState & readyBit) != 0 && (rawState & (scanBit | overviewBit)) == 0
        flatbed.measurementUnit = .inches
        let phys = flatbed.physicalSize
        return ICAReadinessSnapshot(
            hasOpenSession: hasOpen,
            isFlatbedSelected: true,
            isFlatbedStateReady: isStateReady,
            isScanInProgress: flatbed.scanInProgress,
            isOverviewScanInProgress: flatbed.overviewScanInProgress,
            flatbedPhysicalSizeInches: phys,
            supportedResolutions: flatbed.supportedResolutions,
            supportedBitDepths: flatbed.supportedBitDepths
        )
    }

    func requestOpenSession() {
        scanner?.requestOpenSession()
    }

    func requestSelectFlatbed() {
        scanner?.requestSelect(.flatbed)
    }

    func configureFlatbed(_ config: ICAFlatbedConfiguration) -> Int {
        guard let scanner,
              let flatbed = scanner.selectedFunctionalUnit as? ICScannerFunctionalUnitFlatbed else {
            return config.resolution
        }

        flatbed.measurementUnit = .inches

        let supportedRes = flatbed.supportedResolutions
        let appliedDPI: Int
        if supportedRes.isEmpty || supportedRes.contains(config.resolution) {
            appliedDPI = config.resolution
        } else {
            appliedDPI = supportedRes.min(by: { abs($0 - config.resolution) < abs($1 - config.resolution) }) ?? config.resolution
        }
        flatbed.resolution = appliedDPI

        switch config.pixelFormat {
        case .gray1:
            flatbed.pixelDataType = .BW
            flatbed.bitDepth = chooseBitDepth(preferred: .depth1Bit, supported: flatbed.supportedBitDepths)
        case .gray8:
            flatbed.pixelDataType = .gray
            flatbed.bitDepth = chooseBitDepth(preferred: .depth8Bits, supported: flatbed.supportedBitDepths)
        case .gray16:
            flatbed.pixelDataType = .gray
            flatbed.bitDepth = chooseBitDepth(preferred: .depth16Bits, supported: flatbed.supportedBitDepths)
        case .rgb8:
            flatbed.pixelDataType = .RGB
            flatbed.bitDepth = chooseBitDepth(preferred: .depth8Bits, supported: flatbed.supportedBitDepths)
        case .rgb16:
            flatbed.pixelDataType = .RGB
            flatbed.bitDepth = chooseBitDepth(preferred: .depth16Bits, supported: flatbed.supportedBitDepths)
        }

        flatbed.scanArea = config.scanAreaInches

        switch config.transferMode {
        case .fileBasedImageIO:
            scanner.transferMode = .fileBased
            if let dir = config.downloadsDirectory {
                scanner.downloadsDirectory = dir
            }
            scanner.documentName = config.documentName
            scanner.documentUTI = config.documentUTI
        case .memoryBasedStrict:
            scanner.transferMode = .memoryBased
            scanner.maxMemoryBandSize = config.maxMemoryBandSize
        }

        return appliedDPI
    }

    func requestScan() {
        scanner?.requestScan()
    }

    func cancelScan() {
        scanner?.cancelScan()
    }

    func requestCloseSession() {
        scanner?.requestCloseSession()
    }

    private func chooseBitDepth(preferred: ICScannerBitDepth, supported: IndexSet) -> ICScannerBitDepth {
        if supported.isEmpty || supported.contains(Int(preferred.rawValue)) {
            return preferred
        }
        if supported.contains(Int(ICScannerBitDepth.depth8Bits.rawValue)) {
            return .depth8Bits
        }
        if let first = supported.first, let depth = ICScannerBitDepth(rawValue: UInt(first)) {
            return depth
        }
        return preferred
    }
}

/// Native Apple `ImageCaptureCore` backend for flatbed reflective scanning.
/// Uses the official signed Epson ICA driver already installed by the user; never installs
/// drivers, never modifies vendor software, and never calls `requestScan()` re-entrantly
/// inside delegate callbacks (fixing the real-hardware `IC -9922 InvalidParam` race).
public final class ImageCaptureBackend: NSObject, ScannerBackend, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    public let kind: BackendKind = .imageCapture
    public let displayName: String = "ImageCaptureCore（系统 ICA 扫描接口）"
    public var isAvailable: Bool { scannerDevice != nil }
    public var isDiscovering: Bool { browser != nil }
    public var isSessionOpen: Bool { coordinator.isSessionOpen }
    public var lastTrace: ICAScanTrace { coordinator.lastTrace }

    public var onSessionStateChange: ((Bool) -> Void)? {
        get { coordinator.onSessionStateChange }
        set { coordinator.onSessionStateChange = newValue }
    }

    private let coordinator = ICASessionCoordinator()
    private var browser: ICDeviceBrowser?
    private var scannerDevice: ICScannerDevice?
    private var liveDriver: LiveICScannerDriver?
    private var discoveredCallback: (([String]) -> Void)?
    private var discoveredNames: [String] = []

    deinit {
        discoveredCallback = nil
        if let b = browser {
            b.delegate = nil
            b.stop()
            browser = nil
        }
        if let s = scannerDevice {
            s.delegate = nil
            scannerDevice = nil
        }
        liveDriver = nil
        coordinator.cancelActiveScan()
    }

    public func startDiscovery(onChange: @escaping ([String]) -> Void) {
        discoveredCallback = onChange
        if browser != nil {
            onChange(discoveredNames)
            return
        }
        let b = ICDeviceBrowser()
        b.delegate = self
        // Use KVC so assignment stays compatible whether the CLT SDK bridges ICDeviceTypeMask
        // as NS_ENUM (optional init) or NS_OPTIONS (non-optional init).
        let combinedMask = ICDeviceTypeMask.scanner.rawValue | ICDeviceLocationTypeMask.local.rawValue
        b.setValue(NSNumber(value: combinedMask), forKey: "browsedDeviceTypeMask")
        browser = b
        b.start()
    }

    public func stopDiscovery() {
        discoveredCallback = nil
        discoveredNames = []
        if let s = scannerDevice {
            s.delegate = nil
            scannerDevice = nil
        }
        let oldDrv = liveDriver
        liveDriver = nil
        coordinator.detachIfMatching(oldDrv)
        if let b = browser {
            b.delegate = nil
            b.stop()
            browser = nil
        }
    }

    public func streamScan(
        settings: ScanSettings,
        marquee: ScanMarquee,
        isPreview: Bool,
        onBand: @escaping (ScanBand) -> Void
    ) async throws -> CapturedImage {
        guard scannerDevice != nil else {
            throw ScannerError.deviceNotFound
        }
        return try await coordinator.runScan(
            settings: settings,
            marquee: marquee,
            isPreview: isPreview,
            onBand: onBand
        )
    }

    public func cancelActiveScan() {
        coordinator.cancelActiveScan()
    }

    public func closeSession() async {
        await coordinator.closeSession()
    }

    // MARK: - ICDeviceBrowserDelegate

    public func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let scanner = device as? ICScannerDevice,
              scanner.usbVendorID == Int32(MisakaConstants.epsonVendorID),
              scanner.usbProductID == Int32(MisakaConstants.v550ProductID) else { return }
        let name = scanner.name ?? "Epson Perfection V550 Photo"
        if !discoveredNames.contains(name) {
            discoveredNames.append(name)
        }
        if scannerDevice == nil || scannerDevice === scanner {
            scannerDevice = scanner
            scanner.delegate = self
            let drv = LiveICScannerDriver(scanner: scanner)
            liveDriver = drv
            coordinator.attach(driver: drv)
        }
        discoveredCallback?(discoveredNames)
    }

    public func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        if let name = device.name {
            discoveredNames.removeAll { $0 == name }
        }
        if device == scannerDevice {
            scannerDevice = nil
            let oldDrv = liveDriver
            liveDriver = nil
            coordinator.detachIfMatching(oldDrv)
        }
        discoveredCallback?(discoveredNames)
    }

    // MARK: - ICDeviceDelegate / ICScannerDeviceDelegate

    public func didRemove(_ device: ICDevice) {
        if device == scannerDevice {
            if let name = device.name {
                discoveredNames.removeAll { $0 == name }
            }
            scannerDevice = nil
            let oldDrv = liveDriver
            liveDriver = nil
            coordinator.detachIfMatching(oldDrv)
            discoveredCallback?(discoveredNames)
        }
    }

    public func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        coordinator.handleDidOpenSession(error: error)
    }

    public func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
        coordinator.handleDidCloseSession(error: error)
    }

    public func deviceDidBecomeReady(_ device: ICDevice) {
        coordinator.handleDeviceDidBecomeReady()
    }

    public func device(_ device: ICDevice, didEncounterError error: Error?) {
        guard let error else { return }
        coordinator.handleDeviceError(error)
    }

    public func scannerDevice(_ scanner: ICScannerDevice, didSelect functionalUnit: ICScannerFunctionalUnit, error: Error?) {
        coordinator.handleDidSelectFlatbed(
            isFlatbed: functionalUnit is ICScannerFunctionalUnitFlatbed,
            error: error
        )
    }

    public func scannerDevice(_ scanner: ICScannerDevice, didScanTo bandData: ICScannerBandData) {
        guard let descriptor = ICABandDescriptor(bandData: bandData) else { return }
        coordinator.handleDidReceiveBand(descriptor)
    }

    public func scannerDevice(_ scanner: ICScannerDevice, didScanTo url: URL) {
        coordinator.handleDidReceiveFile(url: url)
    }

    public func scannerDevice(_ scanner: ICScannerDevice, didCompleteOverviewScanWithError error: Error?) {
        coordinator.handleDidCompleteScan(error: error)
    }

    public func scannerDevice(_ scanner: ICScannerDevice, didCompleteScanWithError error: Error?) {
        coordinator.handleDidCompleteScan(error: error)
    }
}
