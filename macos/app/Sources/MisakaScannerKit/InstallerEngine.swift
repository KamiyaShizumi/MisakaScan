import Foundation

public enum InstallerConstants {
    public static let officialICAAppPath = "/Library/Image Capture/Devices/EPSON Scanner.app"
    public static let officialICARequiredVersion = "5.8.23"
    public static let officialICATeamID = "TXAEAV5RN4"
    public static let officialICAReceiptID = "com.epson.pkg.EpsonScannerICADriver.arm"
    public static let officialICADmgFilename = "ESICA_5.8.23.dmg"
    public static let officialICADmgSHA256 = "3dee4cd767cb069e2dbe84397f91aebd12061a2181f517a59a28efa52ed0b1e2"
    public static let officialEpsonDownloadURL = "https://epson.com/Support/Scanners/Perfection-Series/Epson-Perfection-V550-Photo/s/SPT_B11B210201"
    public static let appInstallPath = "/Applications/MISAKA Scan.app"
    public static let receiptRelativePath = "Library/Application Support/MISAKA Scan/install-manifest.json"
}

public enum InstallerDistributionMode: String, Codable, Equatable {
    case publicSourceOnly = "public"
    case privateLocalOnly = "private-local-only"
}

public struct InstallerManifest: Codable, Equatable {
    public let appVersion: String
    public let distributionMode: InstallerDistributionMode
    public let bundledAppRelPath: String
    public let vendorDmgRelPath: String?
    public let expectedVendorDmgSHA256: String?
    public let officialDownloadURL: String

    public init(
        appVersion: String,
        distributionMode: InstallerDistributionMode,
        bundledAppRelPath: String = "Payload/MISAKA Scan.app",
        vendorDmgRelPath: String? = nil,
        expectedVendorDmgSHA256: String? = InstallerConstants.officialICADmgSHA256,
        officialDownloadURL: String = InstallerConstants.officialEpsonDownloadURL
    ) {
        self.appVersion = appVersion
        self.distributionMode = distributionMode
        self.bundledAppRelPath = bundledAppRelPath
        self.vendorDmgRelPath = vendorDmgRelPath
        self.expectedVendorDmgSHA256 = expectedVendorDmgSHA256
        self.officialDownloadURL = officialDownloadURL
    }
}

public struct InstallerDriverProbe: Equatable, Codable {
    public let bundleExists: Bool
    public let bundleVersion: String?
    public let codesignStrictOK: Bool
    public let teamIdentifier: String?
    public let receiptPresent: Bool

    public init(
        bundleExists: Bool,
        bundleVersion: String?,
        codesignStrictOK: Bool,
        teamIdentifier: String?,
        receiptPresent: Bool
    ) {
        self.bundleExists = bundleExists
        self.bundleVersion = bundleVersion
        self.codesignStrictOK = codesignStrictOK
        self.teamIdentifier = teamIdentifier
        self.receiptPresent = receiptPresent
    }
}

public enum InstallerDriverDecision: Equatable {
    case skipAlreadyInstalled(version: String)
    case installOfficialRequired
    case upgradeOfficialRecommended(currentVersion: String)
    case refuseUnknownOrTampered(reason: String)

    public var label: String {
        switch self {
        case .skipAlreadyInstalled(let v):
            return "skip_already_installed:\(v)"
        case .installOfficialRequired:
            return "install_official_required"
        case .upgradeOfficialRecommended(let v):
            return "upgrade_official_recommended:\(v)"
        case .refuseUnknownOrTampered(let reason):
            return "refuse_unknown_or_tampered:\(reason)"
        }
    }
}

public enum OfficialICAInstallResult: Equatable {
    case completed
    case userCancelled
    case signatureRejected(String)
    case failed(String)
}

public struct MisakaInstallReceipt: Codable, Equatable {
    public let product: String
    public let version: String
    public let distributionMode: String
    public let appInstallPath: String
    public let installedAtISO8601: String
    public let officialICAStatus: String
    public let preservedSharedOfficialICA: Bool
}

public struct InstallerLogEntry: Codable, Equatable {
    public let timestamp: String
    public let stage: String
    public let message: String

    public init(stage: String, message: String) {
        self.timestamp = ISO8601DateFormatter().string(from: Date())
        self.stage = stage
        self.message = message
    }
}

public struct InstallerOutcome: Codable, Equatable {
    public let ok: Bool
    public let cancelled: Bool
    public let skippedDriverInstall: Bool
    public let installedOfficialICA: Bool
    public let installedApp: Bool
    public let rolledBackApp: Bool
    public let preservedSharedOfficialICA: Bool
    public let needsOfficialDownloadGuidance: Bool
    public let decisionLabel: String
    public let summary: String
    public let removedPaths: [String]
    public let logs: [InstallerLogEntry]

    public init(
        ok: Bool,
        cancelled: Bool,
        skippedDriverInstall: Bool,
        installedOfficialICA: Bool,
        installedApp: Bool,
        rolledBackApp: Bool,
        preservedSharedOfficialICA: Bool,
        needsOfficialDownloadGuidance: Bool,
        decisionLabel: String,
        summary: String,
        removedPaths: [String],
        logs: [InstallerLogEntry]
    ) {
        self.ok = ok
        self.cancelled = cancelled
        self.skippedDriverInstall = skippedDriverInstall
        self.installedOfficialICA = installedOfficialICA
        self.installedApp = installedApp
        self.rolledBackApp = rolledBackApp
        self.preservedSharedOfficialICA = preservedSharedOfficialICA
        self.needsOfficialDownloadGuidance = needsOfficialDownloadGuidance
        self.decisionLabel = decisionLabel
        self.summary = summary
        self.removedPaths = removedPaths
        self.logs = logs
    }
}

public protocol InstallerSystemAdapter: AnyObject {
    func probeOfficialICA() -> InstallerDriverProbe
    func verifyDmgSHA256(at url: URL) -> String?
    func runOfficialICAInstaller(dmgURL: URL, expectedTeamID: String) async -> OfficialICAInstallResult
    func installMisakaApp(from bundledAppURL: URL, to destinationURL: URL) throws
    func writeInstallReceipt(_ receipt: MisakaInstallReceipt) throws
    func removeMisakaAppAndReceipt() throws -> [String]
}

/// Pure-logic decision helper mirroring `macos/core/src/installer_plan.rs`.
public enum InstallerVersionLogic {
    public static func compareDotted(_ a: String, _ b: String) -> ComparisonResult? {
        func parse(_ s: String) -> [UInt64]? {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            var out: [UInt64] = []
            for part in trimmed.split(separator: ".", omittingEmptySubsequences: false) {
                guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let v = UInt64(part) else { return nil }
                out.append(v)
            }
            return out
        }
        guard let va = parse(a), let vb = parse(b) else { return nil }
        let n = max(va.count, vb.count)
        for i in 0..<n {
            let na = i < va.count ? va[i] : 0
            let nb = i < vb.count ? vb[i] : 0
            if na < nb { return .orderedAscending }
            if na > nb { return .orderedDescending }
        }
        return .orderedSame
    }

    public static func evaluate(probe: InstallerDriverProbe) -> InstallerDriverDecision {
        guard probe.bundleExists else {
            return .installOfficialRequired
        }
        guard probe.codesignStrictOK else {
            return .refuseUnknownOrTampered(reason: "Existing EPSON Scanner.app failed strict code signature verification.")
        }
        guard let team = probe.teamIdentifier else {
            return .refuseUnknownOrTampered(reason: "Missing TeamIdentifier on existing EPSON Scanner.app.")
        }
        guard team == InstallerConstants.officialICATeamID else {
            return .refuseUnknownOrTampered(reason: "Unexpected TeamIdentifier '\(team)' (expected \(InstallerConstants.officialICATeamID)).")
        }
        guard let version = probe.bundleVersion else {
            return .refuseUnknownOrTampered(reason: "Missing CFBundleShortVersionString in existing EPSON Scanner.app.")
        }
        guard let ord = compareDotted(version, InstallerConstants.officialICARequiredVersion) else {
            return .refuseUnknownOrTampered(reason: "Unparseable version '\(version)' on existing EPSON Scanner.app.")
        }
        if ord == .orderedAscending {
            return .upgradeOfficialRecommended(currentVersion: version)
        }
        return .skipAlreadyInstalled(version: version)
    }
}

public final class InstallerEngine {
    private let adapter: InstallerSystemAdapter
    private let appVersion: String
    private let destinationURL: URL

    public init(
        adapter: InstallerSystemAdapter = LiveInstallerSystemAdapter(),
        appVersion: String = CoreBridge.version(),
        destinationURL: URL = URL(fileURLWithPath: InstallerConstants.appInstallPath)
    ) {
        self.adapter = adapter
        self.appVersion = appVersion
        self.destinationURL = destinationURL
    }

    public func evaluate() -> InstallerDriverDecision {
        InstallerVersionLogic.evaluate(probe: adapter.probeOfficialICA())
    }

    public func runInstall(
        bundledAppURL: URL,
        dmgURL: URL?,
        distributionMode: InstallerDistributionMode,
        onLog: ((InstallerLogEntry) -> Void)? = nil
    ) async -> InstallerOutcome {
        var logs: [InstallerLogEntry] = []
        func log(_ stage: String, _ message: String) {
            let entry = InstallerLogEntry(stage: stage, message: message)
            logs.append(entry)
            onLog?(entry)
        }

        let probe = adapter.probeOfficialICA()
        let decision = InstallerVersionLogic.evaluate(probe: probe)
        log("probe", "Official ICA decision: \(decision.label) (receipt=\(probe.receiptPresent))")

        var skippedDriver = false
        var installedDriver = false

        switch decision {
        case .refuseUnknownOrTampered(let reason):
            log("error", reason)
            return InstallerOutcome(
                ok: false, cancelled: false, skippedDriverInstall: false,
                installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                decisionLabel: decision.label,
                summary: "Refused to overwrite unknown or tampered Epson ICA driver: \(reason)",
                removedPaths: [], logs: logs
            )

        case .skipAlreadyInstalled(let version):
            skippedDriver = true
            log("driver", "Verified official Epson ICA \(version) already installed; skipping driver install.")

        case .installOfficialRequired, .upgradeOfficialRecommended:
            guard let dmgURL else {
                log("driver", "No verified official ESICA_5.8.23.dmg provided. Guiding user to official Epson download.")
                return InstallerOutcome(
                    ok: false, cancelled: false, skippedDriverInstall: false,
                    installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                    preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: true,
                    decisionLabel: decision.label,
                    summary: "Official Epson ICA 5.8.23 is required. Download ESICA_5.8.23.dmg from Epson Support and select it here.",
                    removedPaths: [], logs: logs
                )
            }
            guard let actualSHA = adapter.verifyDmgSHA256(at: dmgURL),
                  actualSHA.lowercased() == InstallerConstants.officialICADmgSHA256 else {
                let msg = "Official ESICA_5.8.23.dmg SHA-256 verification failed. Refusing to run unverified package."
                log("error", msg)
                return InstallerOutcome(
                    ok: false, cancelled: false, skippedDriverInstall: false,
                    installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                    preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: true,
                    decisionLabel: decision.label, summary: msg, removedPaths: [], logs: logs
                )
            }
            log("driver", "Verified unmodified official ESICA_5.8.23.dmg SHA-256. Launching macOS Installer (standard admin auth + Epson EULA required)...")
            let res = await adapter.runOfficialICAInstaller(
                dmgURL: dmgURL,
                expectedTeamID: InstallerConstants.officialICATeamID
            )
            switch res {
            case .userCancelled:
                let msg = "Official Epson ICA installation was cancelled by user. MISAKA Scan app installation halted."
                log("cancel", msg)
                return InstallerOutcome(
                    ok: false, cancelled: true, skippedDriverInstall: false,
                    installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                    preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                    decisionLabel: decision.label, summary: msg, removedPaths: [], logs: logs
                )
            case .signatureRejected(let reason):
                let msg = "Vendor package signature rejected: \(reason)"
                log("error", msg)
                return InstallerOutcome(
                    ok: false, cancelled: false, skippedDriverInstall: false,
                    installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                    preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                    decisionLabel: decision.label, summary: msg, removedPaths: [], logs: logs
                )
            case .failed(let reason):
                let msg = "Official Epson ICA installation failed: \(reason)"
                log("error", msg)
                return InstallerOutcome(
                    ok: false, cancelled: false, skippedDriverInstall: false,
                    installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                    preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                    decisionLabel: decision.label, summary: msg, removedPaths: [], logs: logs
                )
            case .completed:
                let postProbe = adapter.probeOfficialICA()
                let postDecision = InstallerVersionLogic.evaluate(probe: postProbe)
                guard case .skipAlreadyInstalled(let installedVersion) = postDecision else {
                    let msg = "Official Epson ICA installer exited without producing a verified \(InstallerConstants.officialICARequiredVersion)+ driver (\(postDecision.label))."
                    log("error", msg)
                    return InstallerOutcome(
                        ok: false, cancelled: false, skippedDriverInstall: false,
                        installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                        preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                        decisionLabel: postDecision.label, summary: msg, removedPaths: [], logs: logs
                    )
                }
                installedDriver = true
                log("driver", "Post-install verification passed: official Epson ICA \(installedVersion) (TeamIdentifier=\(InstallerConstants.officialICATeamID)).")
            }
        }

        // Install MISAKA Scan.app atomically (adapter backs up and rolls back on failure).
        log("app", "Installing MISAKA Scan.app to \(destinationURL.path)...")
        do {
            try adapter.installMisakaApp(from: bundledAppURL, to: destinationURL)
        } catch {
            let msg = "Failed to install MISAKA Scan.app (previous installation restored if present): \(error.localizedDescription)"
            log("error", msg)
            return InstallerOutcome(
                ok: false, cancelled: false, skippedDriverInstall: skippedDriver,
                installedOfficialICA: installedDriver, installedApp: false, rolledBackApp: true,
                preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                decisionLabel: decision.label, summary: msg, removedPaths: [], logs: logs
            )
        }

        let receipt = MisakaInstallReceipt(
            product: MisakaConstants.productName,
            version: appVersion,
            distributionMode: distributionMode.rawValue,
            appInstallPath: destinationURL.path,
            installedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            officialICAStatus: skippedDriver ? "reused-existing-verified" : "installed-official-verified",
            preservedSharedOfficialICA: true
        )
        do {
            try adapter.writeInstallReceipt(receipt)
            log("receipt", "Wrote MISAKA Scan install receipt.")
        } catch {
            log("warning", "App installed, but receipt write failed: \(error.localizedDescription)")
        }

        let summary = skippedDriver
            ? "Installed MISAKA Scan \(appVersion). Reused verified official Epson ICA driver."
            : "Installed official Epson ICA 5.8.23 and MISAKA Scan \(appVersion)."
        log("done", summary)
        return InstallerOutcome(
            ok: true, cancelled: false, skippedDriverInstall: skippedDriver,
            installedOfficialICA: installedDriver, installedApp: true, rolledBackApp: false,
            preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
            decisionLabel: decision.label, summary: summary, removedPaths: [], logs: logs
        )
    }

    public func runUninstall(onLog: ((InstallerLogEntry) -> Void)? = nil) -> InstallerOutcome {
        var logs: [InstallerLogEntry] = []
        func log(_ stage: String, _ message: String) {
            let entry = InstallerLogEntry(stage: stage, message: message)
            logs.append(entry)
            onLog?(entry)
        }

        log("uninstall", "Removing MISAKA Scan app and receipt only; shared official Epson ICA driver will NOT be removed.")
        do {
            let removed = try adapter.removeMisakaAppAndReceipt()
            let summary = "Uninstalled MISAKA Scan (\(removed.count) item(s) removed). Shared official Epson ICA driver preserved untouched."
            log("done", summary)
            return InstallerOutcome(
                ok: true, cancelled: false, skippedDriverInstall: false,
                installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                decisionLabel: "uninstall_safe_preserve_ica",
                summary: summary, removedPaths: removed, logs: logs
            )
        } catch {
            let msg = "Uninstall failed: \(error.localizedDescription)"
            log("error", msg)
            return InstallerOutcome(
                ok: false, cancelled: false, skippedDriverInstall: false,
                installedOfficialICA: false, installedApp: false, rolledBackApp: false,
                preservedSharedOfficialICA: true, needsOfficialDownloadGuidance: false,
                decisionLabel: "uninstall_failed",
                summary: msg, removedPaths: [], logs: logs
            )
        }
    }
}

public final class LiveInstallerSystemAdapter: InstallerSystemAdapter {
    public init() {}

    public func probeOfficialICA() -> InstallerDriverProbe {
        let fm = FileManager.default
        let appURL = URL(fileURLWithPath: InstallerConstants.officialICAAppPath)
        let exists = fm.fileExists(atPath: appURL.path)
        let receiptRes = runProcess("/usr/sbin/pkgutil", ["--pkg-info", InstallerConstants.officialICAReceiptID])
        let receiptPresent = (receiptRes.exitCode == 0)

        guard exists else {
            return InstallerDriverProbe(
                bundleExists: false, bundleVersion: nil,
                codesignStrictOK: false, teamIdentifier: nil,
                receiptPresent: receiptPresent
            )
        }

        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        var version: String?
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            version = (plist["CFBundleShortVersionString"] as? String)
                ?? (plist["CFBundleVersion"] as? String)
        }

        let verifyRes = runProcess("/usr/bin/codesign", ["--verify", "--deep", "--strict", appURL.path])
        let codesignOK = (verifyRes.exitCode == 0)

        let infoRes = runProcess("/usr/bin/codesign", ["-dvv", appURL.path])
        let combined = infoRes.stdout + "\n" + infoRes.stderr
        var teamID: String?
        for line in combined.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces)
            if s.hasPrefix("TeamIdentifier=") {
                let value = String(s.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value != "not set" {
                    teamID = value
                }
                break
            }
        }

        return InstallerDriverProbe(
            bundleExists: true,
            bundleVersion: version,
            codesignStrictOK: codesignOK,
            teamIdentifier: teamID,
            receiptPresent: receiptPresent
        )
    }

    public func verifyDmgSHA256(at url: URL) -> String? {
        CoreBridge.sha256File(url: url)
    }

    public func runOfficialICAInstaller(dmgURL: URL, expectedTeamID: String) async -> OfficialICAInstallResult {
        let attach = runProcess("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path])
        guard attach.exitCode == 0,
              let plistData = attach.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]] else {
            return .failed("Failed to mount official Epson ICA DMG read-only.")
        }

        guard let mountPath = entities.compactMap({ $0["mount-point"] as? String }).first else {
            return .failed("Mounted DMG did not report a mount point.")
        }
        defer {
            _ = runProcess("/usr/bin/hdiutil", ["detach", mountPath, "-quiet"])
        }

        let fm = FileManager.default
        let mountURL = URL(fileURLWithPath: mountPath)
        guard let entries = try? fm.contentsOfDirectory(at: mountURL, includingPropertiesForKeys: nil),
              let pkgURL = entries.first(where: { $0.pathExtension.lowercased() == "pkg" }) else {
            return .failed("No .pkg found inside mounted official Epson ICA DMG.")
        }

        let sigCheck = runProcess("/usr/sbin/pkgutil", ["--check-signature", pkgURL.path])
        let sigText = sigCheck.stdout + "\n" + sigCheck.stderr
        guard sigCheck.exitCode == 0,
              (sigText.contains(expectedTeamID) || sigText.localizedCaseInsensitiveContains("Seiko Epson")) else {
            return .signatureRejected("Package failed Seiko Epson signature check (\(expectedTeamID)).")
        }

        // Launch macOS standard Installer.app so the user reviews the official Epson EULA
        // and provides standard administrator authentication. Never bypasses OS prompts.
        let openRes = runProcess("/usr/bin/open", ["-W", "-a", "Installer", pkgURL.path])
        if openRes.exitCode != 0 {
            return .userCancelled
        }
        return .completed
    }

    public func installMisakaApp(from bundledAppURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundledAppURL.path) else {
            throw ScannerError.ioError("Bundled MISAKA Scan.app not found at \(bundledAppURL.path)")
        }

        let parent = destinationURL.deletingLastPathComponent()
        let stageURL = parent.appendingPathComponent(".MISAKA-Scan-stage-\(UUID().uuidString).app")
        let backupURL = parent.appendingPathComponent(".MISAKA-Scan-backup-\(UUID().uuidString).app")

        try fm.copyItem(at: bundledAppURL, to: stageURL)
        var movedOldToBackup = false
        do {
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.moveItem(at: destinationURL, to: backupURL)
                movedOldToBackup = true
            }
            try fm.moveItem(at: stageURL, to: destinationURL)
            if movedOldToBackup {
                try? fm.removeItem(at: backupURL)
            }
        } catch {
            try? fm.removeItem(at: stageURL)
            if movedOldToBackup && !fm.fileExists(atPath: destinationURL.path) {
                try? fm.moveItem(at: backupURL, to: destinationURL)
            }
            throw error
        }
    }

    public func writeInstallReceipt(_ receipt: MisakaInstallReceipt) throws {
        let receiptURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(InstallerConstants.receiptRelativePath)
        try FileManager.default.createDirectory(
            at: receiptURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(receipt)
        try data.write(to: receiptURL, options: .atomic)
    }

    public func removeMisakaAppAndReceipt() throws -> [String] {
        let fm = FileManager.default
        var removed: [String] = []

        // Strictly remove ONLY MISAKA Scan's own app and receipt.
        // Shared official Epson ICA driver and its receipts are NEVER touched.
        let appURL = URL(fileURLWithPath: InstallerConstants.appInstallPath)
        if fm.fileExists(atPath: appURL.path) {
            try fm.removeItem(at: appURL)
            removed.append(appURL.path)
        }
        let receiptURL = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(InstallerConstants.receiptRelativePath)
        if fm.fileExists(atPath: receiptURL.path) {
            try fm.removeItem(at: receiptURL)
            removed.append(receiptURL.path)
        }
        return removed
    }

    private func runProcess(_ executable: String, _ arguments: [String]) -> (exitCode: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, out, err)
        } catch {
            return (-1, "", error.localizedDescription)
        }
    }
}
