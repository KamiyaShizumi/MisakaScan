import Combine
import Foundation

public protocol ScannerBackend: AnyObject {
    var kind: BackendKind { get }
    var displayName: String { get }
    var isAvailable: Bool { get }

    func streamScan(
        settings: ScanSettings,
        marquee: ScanMarquee,
        isPreview: Bool,
        onBand: @escaping (ScanBand) -> Void
    ) async throws -> CapturedImage

    func cancelActiveScan()
    func closeSession() async
}

public extension ScannerBackend {
    func closeSession() async {}
}

@MainActor
public final class ScannerManager: ObservableObject {
    /// Default to real hardware Apple `ImageCaptureCore` backend.
    /// Offline `virtualV550` simulation must be explicitly selected by the user.
    @Published public var selectedBackendKind: BackendKind = .imageCapture
    @Published public var usbDevices: [UsbProbeDevice] = []
    @Published public var icaDeviceNames: [String] = []
    @Published public var icaSessionOpen: Bool = false
    @Published public var isBusy: Bool = false
    @Published public var statusMessage: String = "就绪"
    @Published public var lastError: String?

    public let virtualBackend = VirtualV550Backend()
    public let icaBackend = ImageCaptureBackend()
    public let usbTransport = IOKitUSBTransport()
    private var activeScanBackend: ScannerBackend?

    public init(automaticallyDiscoverDevices: Bool = true) {
        icaBackend.onSessionStateChange = { [weak self] isOpen in
            Task { @MainActor in
                self?.icaSessionOpen = isOpen
            }
        }
        if automaticallyDiscoverDevices {
            refreshDevices()
        }
    }

    deinit {
        icaBackend.stopDiscovery()
    }

    public func stopDiscovery() {
        icaBackend.stopDiscovery()
    }

    public func shutdown() async {
        cancel(zhCN: false)
        await icaBackend.closeSession()
        icaBackend.stopDiscovery()
        icaSessionOpen = false
    }

    public var activeBackend: ScannerBackend {
        switch selectedBackendKind {
        case .virtualV550: return virtualBackend
        case .imageCapture: return icaBackend
        case .rawUSBProbe: return usbTransport
        }
    }

    public func selectBackend(_ kind: BackendKind) {
        guard !isBusy else { return }
        selectedBackendKind = kind
    }

    public func beginScanTracking(_ backend: ScannerBackend) {
        activeScanBackend = backend
    }

    public func endScanTracking() {
        activeScanBackend = nil
    }

    public func refreshDevices() {
        usbDevices = usbTransport.enumerateV550()
        icaBackend.startDiscovery { [weak self] names in
            Task { @MainActor in
                self?.icaDeviceNames = names
            }
        }
    }

    public func closeICASession(zhCN: Bool = true) {
        guard !isBusy else { return }
        statusMessage = zhCN ? "正在关闭 ICA 会话..." : "Closing ICA session..."
        Task {
            await icaBackend.closeSession()
            await MainActor.run {
                self.icaSessionOpen = false
                self.statusMessage = zhCN ? "ICA 会话已关闭" : "ICA session closed"
            }
        }
    }

    public func cancel(zhCN: Bool = true) {
        let target = activeScanBackend ?? activeBackend
        target.cancelActiveScan()
        activeScanBackend = nil
        isBusy = false
        statusMessage = zhCN ? "已请求取消" : "Cancellation requested"
    }
}
