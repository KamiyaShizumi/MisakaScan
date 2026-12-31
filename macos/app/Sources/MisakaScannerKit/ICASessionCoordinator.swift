import CoreGraphics
import Foundation
import UniformTypeIdentifiers

public struct ICATimeoutConfig: Equatable {
    public var openSessionSeconds: Double
    public var readinessSeconds: Double
    public var scanInactivitySeconds: Double
    public var closeSessionSeconds: Double
    public var cancelDrainSeconds: Double
    public var readinessPollIntervalSeconds: Double
    public var readinessSettleDelaySeconds: Double

    public init(
        openSessionSeconds: Double = 15.0,
        readinessSeconds: Double = 15.0,
        scanInactivitySeconds: Double = 90.0,
        closeSessionSeconds: Double = 10.0,
        cancelDrainSeconds: Double = 1.5,
        readinessPollIntervalSeconds: Double = 0.05,
        readinessSettleDelaySeconds: Double = 0.08
    ) {
        self.openSessionSeconds = openSessionSeconds
        self.readinessSeconds = readinessSeconds
        self.scanInactivitySeconds = scanInactivitySeconds
        self.closeSessionSeconds = closeSessionSeconds
        self.cancelDrainSeconds = cancelDrainSeconds
        self.readinessPollIntervalSeconds = readinessPollIntervalSeconds
        self.readinessSettleDelaySeconds = readinessSettleDelaySeconds
    }
}

public struct ICAReadinessSnapshot: Equatable {
    public let hasOpenSession: Bool
    public let isFlatbedSelected: Bool
    public let isFlatbedStateReady: Bool
    public let isScanInProgress: Bool
    public let isOverviewScanInProgress: Bool
    public let flatbedPhysicalSizeInches: CGSize
    public let supportedResolutions: IndexSet
    public let supportedBitDepths: IndexSet

    public init(
        hasOpenSession: Bool,
        isFlatbedSelected: Bool,
        isFlatbedStateReady: Bool,
        isScanInProgress: Bool,
        isOverviewScanInProgress: Bool,
        flatbedPhysicalSizeInches: CGSize = CGSize(width: MisakaConstants.bedWidthInches, height: MisakaConstants.bedHeightInches),
        supportedResolutions: IndexSet = IndexSet([75, 150, 300, 600, 1200, 2400]),
        supportedBitDepths: IndexSet = IndexSet([1, 8, 16])
    ) {
        self.hasOpenSession = hasOpenSession
        self.isFlatbedSelected = isFlatbedSelected
        self.isFlatbedStateReady = isFlatbedStateReady
        self.isScanInProgress = isScanInProgress
        self.isOverviewScanInProgress = isOverviewScanInProgress
        self.flatbedPhysicalSizeInches = flatbedPhysicalSizeInches
        self.supportedResolutions = supportedResolutions
        self.supportedBitDepths = supportedBitDepths
    }

    public var isReadyForScan: Bool {
        hasOpenSession
            && isFlatbedSelected
            && isFlatbedStateReady
            && !isScanInProgress
            && !isOverviewScanInProgress
    }
}

public struct ICAFlatbedConfiguration {
    public let resolution: Int
    public let scanAreaInches: CGRect
    public let pixelFormat: ScanPixelFormat
    public let transferMode: ICATransferModePreference
    public let downloadsDirectory: URL?
    public let documentName: String
    public let documentUTI: String
    public let maxMemoryBandSize: UInt32

    public init(
        resolution: Int,
        scanAreaInches: CGRect,
        pixelFormat: ScanPixelFormat,
        transferMode: ICATransferModePreference,
        downloadsDirectory: URL?,
        documentName: String,
        documentUTI: String,
        maxMemoryBandSize: UInt32
    ) {
        self.resolution = resolution
        self.scanAreaInches = scanAreaInches
        self.pixelFormat = pixelFormat
        self.transferMode = transferMode
        self.downloadsDirectory = downloadsDirectory
        self.documentName = documentName
        self.documentUTI = documentUTI
        self.maxMemoryBandSize = maxMemoryBandSize
    }
}

public protocol ICADeviceDriver: AnyObject {
    func readinessSnapshot() -> ICAReadinessSnapshot
    func requestOpenSession()
    func requestSelectFlatbed()
    func configureFlatbed(_ config: ICAFlatbedConfiguration) -> Int
    func requestScan()
    func cancelScan()
    func requestCloseSession()
}

/// Non-reentrant ImageCaptureCore session coordinator.
///
/// Enforces the Basalt real-hardware readiness contract verified with Epson official ICA 5.8.23:
/// - NEVER invokes `requestSelectFlatbed()` or `requestScan()` synchronously inside delegate
///   callbacks (`didOpenSessionWithError`, `deviceDidBecomeReady`, `didSelect`).
/// - After cancel or timeout during an active scan, waits for stale completion (`.drainingPreviousScan`)
///   or recycles the session via close + reopen (`.recyclingSessionClose`) before starting a retry.
/// - In `.fileBasedImageIO`, rejects any delivered URL outside the active scan's unique temporary
///   directory without touching the foreign file.
public final class ICASessionCoordinator {
    private enum Phase: String {
        case idle
        case drainingPreviousScan
        case recyclingSessionClose
        case openingSession
        case waitingReadiness
        case settlingBeforeScan
        case scanning
        case closingSession
    }

    private let lock = NSLock()
    private let watchdogQueue = DispatchQueue(label: "dev.misakachey.misakascan.ica-watchdog")
    private var timeouts: ICATimeoutConfig
    private weak var driver: ICADeviceDriver?

    private var phase: Phase = .idle
    private var sessionOpen: Bool = false
    private var pendingStaleCompletionCount: Int = 0
    private var sessionEpoch: UInt64 = 0
    private var cumulativeIgnoredStaleCallbacks: Int = 0
    private var idleStaleCallbacksSinceLastScan: Int = 0
    private var idleStaleBandsSinceLastScan: Int = 0
    private var idleStaleCompletionsSinceLastScan: Int = 0
    private var selectFlatbedIssued: Bool = false
    private var scanRequestDispatched: Bool = false
    private var scanStartTime: Date = Date()
    private var activeGeneration: UInt64 = 0
    private var watchdogItem: DispatchWorkItem?
    private var settleItem: DispatchWorkItem?

    private var activeContinuation: CheckedContinuation<CapturedImage, Error>?
    private var closeContinuation: CheckedContinuation<Void, Never>?
    private var pendingSettings: ScanSettings?
    private var pendingMarquee: ScanMarquee?
    private var pendingIsPreview: Bool = false
    private var pendingOnBand: ((ScanBand) -> Void)?
    private var activeTransferMode: ICATransferModePreference = .fileBasedImageIO
    private var appliedDPI: Int = 75
    private var bandAssembler: ICABandAssembler?
    private var receivedFileURL: URL?
    private var tempDirectoryURL: URL?
    private var activeTempDirCanonicalPrefix: String?
    private var rejectedForeignFileInActiveScan: Bool = false
    private var trace = ICAScanTrace()

    public var onSessionStateChange: ((Bool) -> Void)?
    public var onPhaseChange: ((String) -> Void)?

    public init(timeouts: ICATimeoutConfig = ICATimeoutConfig()) {
        self.timeouts = timeouts
    }

    public func updateTimeouts(_ newTimeouts: ICATimeoutConfig) {
        lock.lock()
        timeouts = newTimeouts
        lock.unlock()
    }

    public var isSessionOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return sessionOpen
    }

    public var lastTrace: ICAScanTrace {
        lock.lock()
        defer { lock.unlock() }
        return trace
    }

    public var totalIgnoredStaleCallbacks: Int {
        lock.lock()
        defer { lock.unlock() }
        return cumulativeIgnoredStaleCallbacks
    }

    public var currentSessionEpoch: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return sessionEpoch
    }

    private func recordIgnoredStaleLocked(isBand: Bool = false, isCompletion: Bool = false) {
        cumulativeIgnoredStaleCallbacks += 1
        trace.ignoredStaleCallbacks += 1
        if isBand {
            trace.staleBandsDiscarded += 1
        }
        if isCompletion {
            trace.staleCompletionsDiscarded += 1
        }
        if phase == .idle || phase == .closingSession {
            idleStaleCallbacksSinceLastScan += 1
            if isBand {
                idleStaleBandsSinceLastScan += 1
            }
            if isCompletion {
                idleStaleCompletionsSinceLastScan += 1
            }
        }
    }

    private func setPhaseLocked(_ newPhase: Phase) -> String? {
        guard phase != newPhase else { return nil }
        phase = newPhase
        return newPhase.rawValue
    }

    private func notifyPhase(_ phaseName: String?) {
        guard let phaseName else { return }
        onPhaseChange?(phaseName)
    }

    public func attach(driver: ICADeviceDriver) {
        lock.lock()
        self.driver = driver
        lock.unlock()
    }

    public func detachIfMatching(_ candidate: ICADeviceDriver?) {
        lock.lock()
        let matches = (candidate == nil) || (driver === candidate)
        lock.unlock()
        if matches {
            handleDeviceRemoved()
        }
    }

    public func runScan(
        settings: ScanSettings,
        marquee: ScanMarquee,
        isPreview: Bool,
        onBand: @escaping (ScanBand) -> Void
    ) async throws -> CapturedImage {
        return try await withCheckedThrowingContinuation { continuation in
            var immediateError: Error?
            var driverToCall: ICADeviceDriver?
            var shouldOpenSession = false
            var shouldDrain = false
            var generation: UInt64 = 0
            var openTimeout: Double = 15.0
            var readinessTimeout: Double = 15.0
            var drainTimeout: Double = 1.5
            var pollInterval: Double = 0.05
            var phaseEvent: String?

            lock.lock()
            guard let drv = driver else {
                immediateError = ScannerError.deviceNotFound
                lock.unlock()
                continuation.resume(throwing: immediateError!)
                return
            }
            guard phase == .idle, activeContinuation == nil else {
                immediateError = ScannerError.ioError("另一个 ICA 扫描任务正在进行。")
                lock.unlock()
                continuation.resume(throwing: immediateError!)
                return
            }

            activeGeneration &+= 1
            generation = activeGeneration
            activeContinuation = continuation
            pendingSettings = settings
            pendingMarquee = marquee
            pendingIsPreview = isPreview
            pendingOnBand = onBand
            activeTransferMode = settings.icaTransferMode
            appliedDPI = isPreview ? settings.previewDPI : settings.dpi
            selectFlatbedIssued = false
            scanRequestDispatched = false
            bandAssembler = nil
            receivedFileURL = nil
            tempDirectoryURL = nil
            activeTempDirCanonicalPrefix = nil
            rejectedForeignFileInActiveScan = false
            scanStartTime = Date()
            trace = ICAScanTrace()
            trace.ignoredStaleCallbacks = idleStaleCallbacksSinceLastScan
            trace.staleBandsDiscarded = idleStaleBandsSinceLastScan
            trace.staleCompletionsDiscarded = idleStaleCompletionsSinceLastScan
            idleStaleCallbacksSinceLastScan = 0
            idleStaleBandsSinceLastScan = 0
            idleStaleCompletionsSinceLastScan = 0
            driverToCall = drv
            openTimeout = timeouts.openSessionSeconds
            readinessTimeout = timeouts.readinessSeconds
            drainTimeout = timeouts.cancelDrainSeconds
            pollInterval = timeouts.readinessPollIntervalSeconds

            if activeTransferMode == .fileBasedImageIO {
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("misaka-ica-xfer-\(UUID().uuidString)")
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    tempDirectoryURL = dir
                    activeTempDirCanonicalPrefix = Self.canonicalDirPrefix(dir)
                } catch {
                    clearActiveLocked()
                    immediateError = ScannerError.ioError("无法创建 ICA 临时目录: \(error.localizedDescription)")
                    lock.unlock()
                    continuation.resume(throwing: immediateError!)
                    return
                }
            }

            let snap = drv.readinessSnapshot()
            if pendingStaleCompletionCount > 0 {
                phaseEvent = setPhaseLocked(.drainingPreviousScan)
                shouldDrain = true
                armDrainWatchdogLocked(generation: generation, seconds: drainTimeout)
            } else if snap.hasOpenSession {
                sessionOpen = true
                phaseEvent = setPhaseLocked(.waitingReadiness)
                trace.openRepliedMs = 0
                armWatchdogLocked(generation: generation, seconds: readinessTimeout, phaseName: "readiness")
            } else {
                phaseEvent = setPhaseLocked(.openingSession)
                trace.openRequestedMs = 0
                shouldOpenSession = true
                armWatchdogLocked(generation: generation, seconds: openTimeout, phaseName: "openSession")
            }
            lock.unlock()

            notifyPhase(phaseEvent)
            if let drv = driverToCall {
                if shouldDrain {
                    // Drain stale completion on subsequent ticks; watchdog will recycle session if wedged.
                    scheduleReadinessEvaluation(generation: generation, delay: pollInterval)
                } else if shouldOpenSession {
                    onSessionStateChange?(false)
                    DispatchQueue.main.async { [weak self, weak drv] in
                        guard let self, let drv else { return }
                        if self.isGenerationActive(generation, expectedPhase: .openingSession) {
                            drv.requestOpenSession()
                        }
                    }
                } else {
                    onSessionStateChange?(true)
                    scheduleReadinessEvaluation(generation: generation, delay: pollInterval)
                }
            }
        }
    }

    // MARK: - Delegate Ingress (NEVER performs synchronous driver calls)

    public func handleDidOpenSession(error: Error?) {
        var failCont: CheckedContinuation<CapturedImage, Error>?
        var failErr: Error?
        var tempToRemove: URL?
        var generation: UInt64 = 0
        var shouldPoll = false
        var pollDelay: Double = 0.05
        var stateChangedTo: Bool?
        var phaseEvent: String?

        lock.lock()
        trace.openRepliedMs = elapsedMsLocked()
        if let error {
            sessionOpen = false
            stateChangedTo = false
            let formatted = Self.formatDriverError(error)
            trace.lastErrorDetail = formatted.localizedMessage(zh: false)
            if phase == .openingSession || activeContinuation != nil {
                failCont = activeContinuation
                failErr = formatted
                tempToRemove = tempDirectoryURL
                clearActiveLocked()
                phaseEvent = setPhaseLocked(.idle)
            }
        } else {
            sessionOpen = true
            stateChangedTo = true
            if phase == .openingSession {
                phaseEvent = setPhaseLocked(.waitingReadiness)
                generation = activeGeneration
                pollDelay = timeouts.readinessPollIntervalSeconds
                armWatchdogLocked(generation: generation, seconds: timeouts.readinessSeconds, phaseName: "readiness")
                shouldPoll = true
            }
        }
        lock.unlock()

        notifyPhase(phaseEvent)
        cleanupDirectory(tempToRemove)
        if let stateChangedTo {
            onSessionStateChange?(stateChangedTo)
        }
        if let failCont, let failErr {
            failCont.resume(throwing: failErr)
        } else if shouldPoll {
            scheduleReadinessEvaluation(generation: generation, delay: pollDelay)
        }
    }

    public func handleDeviceDidBecomeReady() {
        var generation: UInt64 = 0
        var shouldPoll = false
        var pollDelay: Double = 0.05

        lock.lock()
        trace.deviceReadyMs = elapsedMsLocked()
        if phase == .openingSession || phase == .waitingReadiness {
            if phase == .openingSession {
                sessionOpen = true
                phase = .waitingReadiness
                armWatchdogLocked(generation: activeGeneration, seconds: timeouts.readinessSeconds, phaseName: "readiness")
            }
            generation = activeGeneration
            pollDelay = timeouts.readinessPollIntervalSeconds
            shouldPoll = true
        }
        lock.unlock()

        if shouldPoll {
            scheduleReadinessEvaluation(generation: generation, delay: pollDelay)
        }
    }

    public func handleDidSelectFlatbed(isFlatbed: Bool, error: Error?) {
        var failCont: CheckedContinuation<CapturedImage, Error>?
        var failErr: Error?
        var tempToRemove: URL?
        var generation: UInt64 = 0
        var shouldPoll = false
        var pollDelay: Double = 0.05

        lock.lock()
        if let error {
            let formatted = Self.formatDriverError(error)
            trace.lastErrorDetail = formatted.localizedMessage(zh: false)
            if activeContinuation != nil && phase != .drainingPreviousScan && phase != .recyclingSessionClose {
                failCont = activeContinuation
                failErr = formatted
                tempToRemove = tempDirectoryURL
                clearActiveLocked()
                phase = .idle
            } else {
                recordIgnoredStaleLocked()
            }
        } else if !isFlatbed {
            let err = ScannerError.ioError("所选设备未提供平板反射扫描单元。")
            trace.lastErrorDetail = err.localizedMessage(zh: false)
            if activeContinuation != nil && phase != .drainingPreviousScan && phase != .recyclingSessionClose {
                failCont = activeContinuation
                failErr = err
                tempToRemove = tempDirectoryURL
                clearActiveLocked()
                phase = .idle
            } else {
                recordIgnoredStaleLocked()
            }
        } else {
            trace.flatbedSelectedMs = elapsedMsLocked()
            if phase == .waitingReadiness || phase == .openingSession {
                generation = activeGeneration
                pollDelay = timeouts.readinessPollIntervalSeconds
                shouldPoll = true
            }
        }
        lock.unlock()

        cleanupDirectory(tempToRemove)
        if let failCont, let failErr {
            failCont.resume(throwing: failErr)
        } else if shouldPoll {
            scheduleReadinessEvaluation(generation: generation, delay: pollDelay)
        }
    }

    public func handleDidReceiveBand(_ band: ICABandDescriptor) {
        var callback: ((ScanBand) -> Void)?
        var emittedBand: ScanBand?
        var failCont: CheckedContinuation<CapturedImage, Error>?
        var failErr: Error?
        var tempToRemove: URL?

        lock.lock()
        guard phase == .scanning, activeContinuation != nil, scanRequestDispatched else {
            recordIgnoredStaleLocked(isBand: true)
            lock.unlock()
            return
        }
        if trace.firstDataMs == nil {
            trace.firstDataMs = elapsedMsLocked()
        }
        let assembler = bandAssembler ?? ICABandAssembler(appliedDPI: appliedDPI)
        bandAssembler = assembler
        do {
            emittedBand = try assembler.append(band)
            callback = pendingOnBand
            armWatchdogLocked(generation: activeGeneration, seconds: timeouts.scanInactivitySeconds, phaseName: "scanInactivity")
        } catch {
            let err = (error as? ScannerError) ?? ScannerError.ioError(error.localizedDescription)
            trace.lastErrorDetail = err.localizedMessage(zh: false)
            failCont = activeContinuation
            failErr = err
            tempToRemove = tempDirectoryURL
            clearActiveLocked()
            phase = .idle
        }
        lock.unlock()

        if let failCont, let failErr {
            cleanupDirectory(tempToRemove)
            failCont.resume(throwing: failErr)
        } else if let emittedBand {
            callback?(emittedBand)
        }
    }

    public func handleDidReceiveFile(url: URL) {
        lock.lock()
        guard phase == .scanning, activeContinuation != nil, scanRequestDispatched else {
            recordIgnoredStaleLocked()
            lock.unlock()
            return
        }
        guard activeTransferMode == .fileBasedImageIO, let expectedPrefix = activeTempDirCanonicalPrefix else {
            trace.rejectedForeignFiles += 1
            rejectedForeignFileInActiveScan = true
            trace.lastErrorDetail = "Unexpected file callback outside active fileBased scan."
            lock.unlock()
            return
        }
        let candidatePath = url.resolvingSymlinksInPath().standardizedFileURL.path
        guard candidatePath.hasPrefix(expectedPrefix) else {
            // Never accept or delete a file delivered outside this scan's unique temporary directory.
            trace.rejectedForeignFiles += 1
            rejectedForeignFileInActiveScan = true
            trace.lastErrorDetail = "Rejected file delivered outside active scan temporary directory."
            lock.unlock()
            return
        }
        if trace.firstDataMs == nil {
            trace.firstDataMs = elapsedMsLocked()
        }
        receivedFileURL = url
        armWatchdogLocked(generation: activeGeneration, seconds: timeouts.scanInactivitySeconds, phaseName: "scanInactivity")
        lock.unlock()
    }

    public func handleDidCompleteScan(error: Error?) {
        var cont: CheckedContinuation<CapturedImage, Error>?
        var result: Result<CapturedImage, Error>?
        var tempToRemove: URL?
        var mode: ICATransferModePreference = .fileBasedImageIO
        var fileURL: URL?
        var assembler: ICABandAssembler?
        var fallbackDPI: Int = 75
        var foreignRejected = false
        var snapshotTrace = ICAScanTrace()
        var resumeAfterDrainGeneration: UInt64?
        var shouldOpenAfterDrain = false
        var drainPollDelay: Double = 0.05
        var drvToOpen: ICADeviceDriver?
        var phaseEvent: String?

        lock.lock()
        if phase == .drainingPreviousScan {
            pendingStaleCompletionCount = max(0, pendingStaleCompletionCount - 1)
            recordIgnoredStaleLocked(isCompletion: true)
            if pendingStaleCompletionCount == 0, let drv = driver {
                let snap = drv.readinessSnapshot()
                if snap.hasOpenSession {
                    sessionOpen = true
                    phaseEvent = setPhaseLocked(.waitingReadiness)
                    armWatchdogLocked(generation: activeGeneration, seconds: timeouts.readinessSeconds, phaseName: "readiness")
                    resumeAfterDrainGeneration = activeGeneration
                    drainPollDelay = timeouts.readinessPollIntervalSeconds
                } else {
                    sessionOpen = false
                    phaseEvent = setPhaseLocked(.openingSession)
                    trace.openRequestedMs = elapsedMsLocked()
                    armWatchdogLocked(generation: activeGeneration, seconds: timeouts.openSessionSeconds, phaseName: "openSession")
                    shouldOpenAfterDrain = true
                    resumeAfterDrainGeneration = activeGeneration
                    drvToOpen = drv
                }
            }
            lock.unlock()
            notifyPhase(phaseEvent)
            if let gen = resumeAfterDrainGeneration {
                if shouldOpenAfterDrain, let drv = drvToOpen {
                    onSessionStateChange?(false)
                    DispatchQueue.main.async { [weak self, weak drv] in
                        guard let self, let drv else { return }
                        if self.isGenerationActive(gen, expectedPhase: .openingSession) {
                            drv.requestOpenSession()
                        }
                    }
                } else {
                    scheduleReadinessEvaluation(generation: gen, delay: drainPollDelay)
                }
            }
            return
        }

        guard phase == .scanning, activeContinuation != nil, scanRequestDispatched else {
            pendingStaleCompletionCount = max(0, pendingStaleCompletionCount - 1)
            recordIgnoredStaleLocked(isCompletion: true)
            if let error {
                trace.lastErrorDetail = Self.formatDriverError(error).localizedMessage(zh: false)
            }
            lock.unlock()
            return
        }

        trace.scanCompletedMs = elapsedMsLocked()
        snapshotTrace = trace
        cont = activeContinuation
        mode = activeTransferMode
        fileURL = receivedFileURL
        assembler = bandAssembler
        fallbackDPI = appliedDPI
        foreignRejected = rejectedForeignFileInActiveScan
        tempToRemove = tempDirectoryURL
        clearActiveLocked()
        phaseEvent = setPhaseLocked(.idle)
        lock.unlock()

        notifyPhase(phaseEvent)
        defer { cleanupDirectory(tempToRemove) }

        if let error {
            let formatted = Self.formatDriverError(error)
            lock.lock()
            trace.lastErrorDetail = formatted.localizedMessage(zh: false)
            lock.unlock()
            result = .failure(formatted)
        } else {
            switch mode {
            case .fileBasedImageIO:
                if let fileURL {
                    do {
                        let decoded = try ICAFileDecoder.decode(fileURL: fileURL, fallbackDPI: fallbackDPI)
                        let enriched = Self.attachTrace(snapshotTrace, to: decoded)
                        result = .success(enriched)
                    } catch {
                        result = .failure(error)
                    }
                } else if foreignRejected {
                    result = .failure(ScannerError.ioError("ICA delivered file outside active scan temporary directory."))
                } else {
                    result = .failure(ScannerError.incompleteImage(receivedRows: 0, expectedRows: 0))
                }
            case .memoryBasedStrict:
                if let assembler {
                    do {
                        let decoded = try assembler.finalize()
                        let enriched = Self.attachTrace(snapshotTrace, to: decoded)
                        result = .success(enriched)
                    } catch {
                        result = .failure(error)
                    }
                } else {
                    result = .failure(ScannerError.incompleteImage(receivedRows: 0, expectedRows: 0))
                }
            }
        }

        if let cont, let result {
            cont.resume(with: result)
        }
    }

    public func handleDidCloseSession(error: Error?) {
        var cCont: CheckedContinuation<Void, Never>?
        var sCont: CheckedContinuation<CapturedImage, Error>?
        var tempToRemove: URL?
        var reopenGen: UInt64?
        var drvToOpen: ICADeviceDriver?
        var phaseEvent: String?

        lock.lock()
        trace.closeCompletedMs = elapsedMsLocked()
        sessionOpen = false
        sessionEpoch &+= 1
        // Preserve pendingStaleCompletionCount across session close so any late
        // Session #1 callback cannot leak into Session #2 after close + immediate retry.

        if phase == .recyclingSessionClose {
            watchdogItem?.cancel()
            watchdogItem = nil
            if let drv = driver, activeContinuation != nil {
                phaseEvent = setPhaseLocked(.openingSession)
                trace.openRequestedMs = elapsedMsLocked()
                armWatchdogLocked(generation: activeGeneration, seconds: timeouts.openSessionSeconds, phaseName: "openSession")
                reopenGen = activeGeneration
                drvToOpen = drv
            } else {
                phaseEvent = setPhaseLocked(.idle)
            }
            lock.unlock()
            notifyPhase(phaseEvent)
            onSessionStateChange?(false)
            if let gen = reopenGen, let drv = drvToOpen {
                DispatchQueue.main.async { [weak self, weak drv] in
                    guard let self, let drv else { return }
                    if self.isGenerationActive(gen, expectedPhase: .openingSession) {
                        drv.requestOpenSession()
                    }
                }
            }
            return
        }

        cCont = closeContinuation
        closeContinuation = nil
        if phase == .closingSession {
            watchdogItem?.cancel()
            watchdogItem = nil
            phaseEvent = setPhaseLocked(.idle)
        } else if activeContinuation != nil {
            sCont = activeContinuation
            tempToRemove = tempDirectoryURL
            clearActiveLocked()
            phaseEvent = setPhaseLocked(.idle)
        }
        lock.unlock()

        notifyPhase(phaseEvent)
        cleanupDirectory(tempToRemove)
        onSessionStateChange?(false)
        sCont?.resume(throwing: ScannerError.deviceDisconnected)
        cCont?.resume()
    }

    public func handleDeviceError(_ error: Error) {
        let formatted = Self.formatDriverError(error)
        var sCont: CheckedContinuation<CapturedImage, Error>?
        var tempToRemove: URL?
        var shouldCancelDriver = false
        var drv: ICADeviceDriver?
        var phaseEvent: String?

        lock.lock()
        trace.lastErrorDetail = formatted.localizedMessage(zh: false)
        if phase == .drainingPreviousScan || phase == .recyclingSessionClose {
            recordIgnoredStaleLocked()
            lock.unlock()
            return
        }
        if activeContinuation != nil {
            sCont = activeContinuation
            tempToRemove = tempDirectoryURL
            shouldCancelDriver = (phase == .scanning && scanRequestDispatched)
            if shouldCancelDriver {
                pendingStaleCompletionCount += 1
            }
            drv = driver
            clearActiveLocked()
            phaseEvent = setPhaseLocked(.idle)
        }
        lock.unlock()

        notifyPhase(phaseEvent)
        if shouldCancelDriver, let drv {
            DispatchQueue.main.async { [weak drv] in drv?.cancelScan() }
        }
        cleanupDirectory(tempToRemove)
        sCont?.resume(throwing: formatted)
    }

    public func handleDeviceRemoved() {
        var sCont: CheckedContinuation<CapturedImage, Error>?
        var cCont: CheckedContinuation<Void, Never>?
        var tempToRemove: URL?
        var phaseEvent: String?

        lock.lock()
        driver = nil
        sessionOpen = false
        pendingStaleCompletionCount = 0
        sessionEpoch &+= 1
        sCont = activeContinuation
        cCont = closeContinuation
        closeContinuation = nil
        tempToRemove = tempDirectoryURL
        clearActiveLocked()
        phaseEvent = setPhaseLocked(.idle)
        lock.unlock()

        notifyPhase(phaseEvent)
        cleanupDirectory(tempToRemove)
        onSessionStateChange?(false)
        sCont?.resume(throwing: ScannerError.deviceDisconnected)
        cCont?.resume()
    }

    public func cancelActiveScan() {
        var sCont: CheckedContinuation<CapturedImage, Error>?
        var tempToRemove: URL?
        var drv: ICADeviceDriver?
        var shouldCancelDriver = false
        var phaseEvent: String?

        lock.lock()
        if activeContinuation != nil {
            sCont = activeContinuation
            tempToRemove = tempDirectoryURL
            shouldCancelDriver = (phase == .scanning && scanRequestDispatched)
            if shouldCancelDriver {
                pendingStaleCompletionCount += 1
            }
            drv = driver
            clearActiveLocked()
            phaseEvent = setPhaseLocked(.idle)
        }
        lock.unlock()

        notifyPhase(phaseEvent)
        if shouldCancelDriver, let drv {
            DispatchQueue.main.async { [weak drv] in drv?.cancelScan() }
        }
        cleanupDirectory(tempToRemove)
        sCont?.resume(throwing: ScannerError.cancelled)
    }

    public func closeSession() async {
        cancelActiveScan()
        await withCheckedContinuation { continuation in
            var drvToClose: ICADeviceDriver?
            var closeTimeout: Double = 10.0
            var phaseEvent: String?

            lock.lock()
            guard sessionOpen, let drv = driver else {
                sessionOpen = false
                lock.unlock()
                onSessionStateChange?(false)
                continuation.resume()
                return
            }
            phaseEvent = setPhaseLocked(.closingSession)
            // Keep pendingStaleCompletionCount intact across closeSession so late callbacks
            // from a cancelled scan in Session #1 are drained before Session #2 begins.
            closeContinuation = continuation
            drvToClose = drv
            closeTimeout = timeouts.closeSessionSeconds
            activeGeneration &+= 1
            let gen = activeGeneration
            watchdogItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.handleCloseTimeout(generation: gen)
            }
            watchdogItem = item
            watchdogQueue.asyncAfter(deadline: .now() + max(0.02, closeTimeout), execute: item)
            lock.unlock()

            notifyPhase(phaseEvent)
            if let drvToClose {
                DispatchQueue.main.async { [weak drvToClose] in
                    drvToClose?.requestCloseSession()
                }
            }
        }
    }

    // MARK: - Non-Reentrant Readiness & Drain Scheduling

    private func scheduleReadinessEvaluation(generation: UInt64, delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, delay)) { [weak self] in
            self?.evaluateReadiness(generation: generation)
        }
    }

    private func evaluateReadiness(generation: UInt64) {
        var drvToSelect: ICADeviceDriver?
        var nextPollDelay: Double?
        var scheduleSettleDelay: Double?

        lock.lock()
        guard activeGeneration == generation, let drv = driver else {
            lock.unlock()
            return
        }
        let pollInterval = timeouts.readinessPollIntervalSeconds

        if phase == .drainingPreviousScan {
            // Wait for stale completion callback or drain watchdog to recycle the session.
            nextPollDelay = pollInterval
            lock.unlock()
            if let nextPollDelay {
                scheduleReadinessEvaluation(generation: generation, delay: nextPollDelay)
            }
            return
        }

        guard phase == .waitingReadiness else {
            lock.unlock()
            return
        }

        trace.readinessPolls += 1
        let snap = drv.readinessSnapshot()

        if !snap.hasOpenSession {
            nextPollDelay = pollInterval
        } else if !snap.isFlatbedSelected {
            if !selectFlatbedIssued {
                selectFlatbedIssued = true
                drvToSelect = drv
            }
            nextPollDelay = pollInterval
        } else if snap.isReadyForScan {
            phase = .settlingBeforeScan
            scheduleSettleDelay = timeouts.readinessSettleDelaySeconds
        } else {
            nextPollDelay = pollInterval
        }
        lock.unlock()

        if let drvToSelect {
            drvToSelect.requestSelectFlatbed()
        }
        if let scheduleSettleDelay {
            let item = DispatchWorkItem { [weak self] in
                self?.confirmReadyAndDispatchScan(generation: generation)
            }
            lock.lock()
            settleItem?.cancel()
            settleItem = item
            lock.unlock()
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.01, scheduleSettleDelay), execute: item)
        } else if let nextPollDelay {
            scheduleReadinessEvaluation(generation: generation, delay: nextPollDelay)
        }
    }

    private func confirmReadyAndDispatchScan(generation: UInt64) {
        var drvToScan: ICADeviceDriver?
        var config: ICAFlatbedConfiguration?
        var retryPollDelay: Double?

        lock.lock()
        guard activeGeneration == generation,
              phase == .settlingBeforeScan,
              let drv = driver,
              let settings = pendingSettings,
              let marquee = pendingMarquee else {
            lock.unlock()
            return
        }
        let snap = drv.readinessSnapshot()
        guard snap.isReadyForScan else {
            phase = .waitingReadiness
            retryPollDelay = timeouts.readinessPollIntervalSeconds
            lock.unlock()
            if let retryPollDelay {
                scheduleReadinessEvaluation(generation: generation, delay: retryPollDelay)
            }
            return
        }

        trace.readinessSettledMs = elapsedMsLocked()
        let requestedDPI = pendingIsPreview ? settings.previewDPI : settings.dpi
        let clampedDPI = Self.nearestResolution(requestedDPI, in: snap.supportedResolutions)
        let phys = snap.flatbedPhysicalSizeInches
        let maxW = phys.width > 0 ? Double(phys.width) : MisakaConstants.bedWidthInches
        let maxH = phys.height > 0 ? Double(phys.height) : MisakaConstants.bedHeightInches
        let x = max(0, min(marquee.x, maxW - 0.05))
        let y = max(0, min(marquee.y, maxH - 0.05))
        let w = max(0.05, min(marquee.width, maxW - x))
        let h = max(0.05, min(marquee.height, maxH - y))
        let area = CGRect(x: x, y: y, width: w, height: h)

        config = ICAFlatbedConfiguration(
            resolution: clampedDPI,
            scanAreaInches: area,
            pixelFormat: pendingIsPreview ? .rgb8 : settings.pixelFormat,
            transferMode: activeTransferMode,
            downloadsDirectory: tempDirectoryURL,
            documentName: "misaka-scan-\(UUID().uuidString.prefix(8))",
            documentUTI: UTType.tiff.identifier,
            maxMemoryBandSize: 262_144
        )
        phase = .scanning
        scanRequestDispatched = true
        let phaseEvent = Phase.scanning.rawValue
        armWatchdogLocked(generation: generation, seconds: timeouts.scanInactivitySeconds, phaseName: "scanInactivity")
        drvToScan = drv
        lock.unlock()

        notifyPhase(phaseEvent)
        if let drvToScan, let config {
            let applied = drvToScan.configureFlatbed(config)
            lock.lock()
            guard activeGeneration == generation, phase == .scanning else {
                lock.unlock()
                return
            }
            appliedDPI = applied
            trace.appliedDPI = applied
            trace.scanRequestedMs = elapsedMsLocked()
            lock.unlock()
            drvToScan.requestScan()
        }
    }

    // MARK: - Timeouts, Recycling & Cleanup

    private func armDrainWatchdogLocked(generation: UInt64, seconds: Double) {
        watchdogItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.handleDrainExpired(generation: generation)
        }
        watchdogItem = item
        watchdogQueue.asyncAfter(deadline: .now() + max(0.02, seconds), execute: item)
    }

    private func handleDrainExpired(generation: UInt64) {
        var drvToClose: ICADeviceDriver?
        var drvToOpen: ICADeviceDriver?
        var closeTimeout: Double = 10.0
        var phaseEvent: String?

        lock.lock()
        guard activeGeneration == generation, phase == .drainingPreviousScan, let drv = driver else {
            lock.unlock()
            return
        }
        pendingStaleCompletionCount = 0
        if sessionOpen {
            // Stale scan did not finish cleanly within cancelDrainSeconds: recycle the session.
            trace.sessionRecycled = true
            phaseEvent = setPhaseLocked(.recyclingSessionClose)
            closeTimeout = timeouts.closeSessionSeconds
            drvToClose = drv
            watchdogItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.handleRecycleCloseTimeout(generation: generation)
            }
            watchdogItem = item
            watchdogQueue.asyncAfter(deadline: .now() + max(0.02, closeTimeout), execute: item)
        } else {
            // Session is already closed: reopen cleanly without sending a redundant close.
            phaseEvent = setPhaseLocked(.openingSession)
            trace.openRequestedMs = elapsedMsLocked()
            armWatchdogLocked(generation: generation, seconds: timeouts.openSessionSeconds, phaseName: "openSession")
            drvToOpen = drv
        }
        lock.unlock()

        notifyPhase(phaseEvent)
        if let drvToClose {
            DispatchQueue.main.async { [weak drvToClose] in
                drvToClose?.requestCloseSession()
            }
        } else if let drvToOpen {
            onSessionStateChange?(false)
            DispatchQueue.main.async { [weak self, weak drvToOpen] in
                guard let self, let drvToOpen else { return }
                if self.isGenerationActive(generation, expectedPhase: .openingSession) {
                    drvToOpen.requestOpenSession()
                }
            }
        }
    }

    private func handleRecycleCloseTimeout(generation: UInt64) {
        var drvToOpen: ICADeviceDriver?
        var phaseEvent: String?
        lock.lock()
        guard activeGeneration == generation, phase == .recyclingSessionClose, let drv = driver else {
            lock.unlock()
            return
        }
        sessionOpen = false
        pendingStaleCompletionCount = 0
        sessionEpoch &+= 1
        phaseEvent = setPhaseLocked(.openingSession)
        trace.openRequestedMs = elapsedMsLocked()
        armWatchdogLocked(generation: generation, seconds: timeouts.openSessionSeconds, phaseName: "openSession")
        drvToOpen = drv
        lock.unlock()

        notifyPhase(phaseEvent)
        onSessionStateChange?(false)
        if let drvToOpen {
            DispatchQueue.main.async { [weak self, weak drvToOpen] in
                guard let self, let drvToOpen else { return }
                if self.isGenerationActive(generation, expectedPhase: .openingSession) {
                    drvToOpen.requestOpenSession()
                }
            }
        }
    }

    private func armWatchdogLocked(generation: UInt64, seconds: Double, phaseName: String) {
        watchdogItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.handleWatchdogTimeout(generation: generation, phaseName: phaseName)
        }
        watchdogItem = item
        watchdogQueue.asyncAfter(deadline: .now() + max(0.02, seconds), execute: item)
    }

    private func handleWatchdogTimeout(generation: UInt64, phaseName: String) {
        var cont: CheckedContinuation<CapturedImage, Error>?
        var tempToRemove: URL?
        var shouldCancelDriver = false
        var drv: ICADeviceDriver?
        var phaseEvent: String?

        lock.lock()
        guard activeGeneration == generation, activeContinuation != nil else {
            lock.unlock()
            return
        }
        let err = ScannerError.timeout(phaseName)
        trace.lastErrorDetail = err.localizedMessage(zh: false)
        cont = activeContinuation
        tempToRemove = tempDirectoryURL
        shouldCancelDriver = (phase == .scanning && scanRequestDispatched)
        if shouldCancelDriver {
            pendingStaleCompletionCount += 1
        }
        drv = driver
        clearActiveLocked()
        phaseEvent = setPhaseLocked(.idle)
        lock.unlock()

        notifyPhase(phaseEvent)
        if shouldCancelDriver, let drv {
            DispatchQueue.main.async { [weak drv] in drv?.cancelScan() }
        }
        cleanupDirectory(tempToRemove)
        cont?.resume(throwing: err)
    }

    private func handleCloseTimeout(generation: UInt64) {
        var cCont: CheckedContinuation<Void, Never>?
        var phaseEvent: String?
        lock.lock()
        guard activeGeneration == generation, phase == .closingSession else {
            lock.unlock()
            return
        }
        sessionOpen = false
        sessionEpoch &+= 1
        phaseEvent = setPhaseLocked(.idle)
        cCont = closeContinuation
        closeContinuation = nil
        watchdogItem = nil
        lock.unlock()

        notifyPhase(phaseEvent)
        onSessionStateChange?(false)
        cCont?.resume()
    }

    private func isGenerationActive(_ generation: UInt64, expectedPhase: Phase) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeGeneration == generation && phase == expectedPhase
    }

    private func clearActiveLocked() {
        watchdogItem?.cancel()
        watchdogItem = nil
        settleItem?.cancel()
        settleItem = nil
        activeContinuation = nil
        pendingSettings = nil
        pendingMarquee = nil
        pendingIsPreview = false
        pendingOnBand = nil
        selectFlatbedIssued = false
        scanRequestDispatched = false
        bandAssembler = nil
        receivedFileURL = nil
        tempDirectoryURL = nil
        activeTempDirCanonicalPrefix = nil
        rejectedForeignFileInActiveScan = false
    }

    private func elapsedMsLocked() -> Int {
        Int((Date().timeIntervalSince(scanStartTime) * 1000.0).rounded())
    }

    private func cleanupDirectory(_ url: URL?) {
        guard let url else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func canonicalDirPrefix(_ dir: URL) -> String {
        let p = dir.resolvingSymlinksInPath().standardizedFileURL.path
        return p.hasSuffix("/") ? p : (p + "/")
    }

    private static func attachTrace(_ trace: ICAScanTrace, to image: CapturedImage) -> CapturedImage {
        let meta = CaptureSourceMetadata(
            backendKind: image.metadata.backendKind,
            transferMode: image.metadata.transferMode,
            actualBytesPerRow: image.metadata.actualBytesPerRow,
            originalBitsPerPixel: image.metadata.originalBitsPerPixel,
            isBigEndian: image.metadata.isBigEndian,
            appliedDPI: image.metadata.appliedDPI,
            sourceUTI: image.metadata.sourceUTI,
            sourceFileBytes: image.metadata.sourceFileBytes,
            trace: trace
        )
        return CapturedImage(
            width: image.width,
            height: image.height,
            dpiX: image.dpiX,
            dpiY: image.dpiY,
            pixelFormat: image.pixelFormat,
            rawPixels: image.rawPixels,
            iccProfile: image.iccProfile,
            metadata: meta
        )
    }

    private static func nearestResolution(_ target: Int, in supported: IndexSet) -> Int {
        guard !supported.isEmpty else { return max(50, target) }
        if supported.contains(target) { return target }
        return supported.min(by: { abs($0 - target) < abs($1 - target) }) ?? target
    }

    private static func formatDriverError(_ error: Error) -> ScannerError {
        if let se = error as? ScannerError { return se }
        let ns = error as NSError
        return .icaDriverError(domain: ns.domain, code: ns.code, message: ns.localizedDescription)
    }
}
