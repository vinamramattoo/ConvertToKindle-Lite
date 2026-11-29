import Foundation
import AppKit

enum KindleConnectionState: Equatable, Sendable {
    case disconnected
    case usbMounted(volumeURL: URL, documentsURL: URL, name: String, freeSpaceText: String)
    case mtpDetected(deviceName: String, hasMtpSendfile: Bool)

    var isConnected: Bool {
        switch self {
        case .disconnected: return false
        case .usbMounted, .mtpDetected: return true
        }
    }

    var canDirectCopy: Bool {
        if case .usbMounted = self { return true }
        return false
    }
}

enum KindleTransferError: LocalizedError {
    case noKindleConnected
    case mtpRequiresHelper(String)
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .noKindleConnected:
            return "No Kindle detected. Connect via USB and unlock your Kindle."
        case .mtpRequiresHelper(let name):
            return "\(name) uses MTP (2024+ Kindle). Use Send to Kindle USB File Manager or OpenMTP, or install libmtp."
        case .copyFailed(let msg):
            return "Transfer failed: \(msg)"
        }
    }
}

@MainActor
final class KindleDeviceManager: ObservableObject {
    @Published var state: KindleConnectionState = .disconnected
    @Published var isScanning: Bool = false

    func refresh() {
        isScanning = true
        Task.detached(priority: .utility) {
            let detected = Self.detectKindle()
            await MainActor.run {
                self.state = detected
                self.isScanning = false
            }
        }
    }

    nonisolated private static func detectKindle() -> KindleConnectionState {
        let fm = FileManager.default
        let volumesURL = URL(fileURLWithPath: "/Volumes", isDirectory: true)

        if let volumes = try? fm.contentsOfDirectory(
            at: volumesURL,
            includingPropertiesForKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeNameKey],
            options: [.skipsHiddenFiles]
        ) {
            for vol in volumes {
                let name = vol.lastPathComponent
                let docsURL = vol.appendingPathComponent("documents", isDirectory: true)
                let systemURL = vol.appendingPathComponent("system", isDirectory: true)

                let looksLikeKindle = name.localizedCaseInsensitiveContains("kindle")
                    || (fm.fileExists(atPath: docsURL.path) && fm.fileExists(atPath: systemURL.path))

                if looksLikeKindle {
                    if !fm.fileExists(atPath: docsURL.path) {
                        try? fm.createDirectory(at: docsURL, withIntermediateDirectories: true)
                    }
                    let freeBytes = (try? vol.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                        .volumeAvailableCapacityForImportantUsage ?? 0
                    let freeText = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
                    return .usbMounted(volumeURL: vol, documentsURL: docsURL, name: name, freeSpaceText: freeText)
                }
            }
        }

        // Check USB bus for MTP Kindles (e.g., 12th gen Paperwhite, Colorsoft, Scribe)
        if let usbKindleName = detectUSBKindleViaIOReg() {
            let hasMtp = findExecutable(named: "mtp-sendfile") != nil
            return .mtpDetected(deviceName: usbKindleName, hasMtpSendfile: hasMtp)
        }

        return .disconnected
    }

    nonisolated private static func detectUSBKindleViaIOReg() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        proc.arguments = ["-p", "IOUSB", "-l", "-w", "0"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()

        guard (try? proc.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else { return nil }
        for line in output.split(separator: "\n") {
            let lower = line.lowercased()
            if lower.contains("kindle") && (lower.contains("product name") || lower.contains("usb product name") || lower.contains("+-o")) {
                if let quoteStart = line.lastIndex(of: "\"") {
                    let prefix = line[..<quoteStart]
                    if let prevQuote = prefix.lastIndex(of: "\"") {
                        let candidate = String(line[line.index(after: prevQuote)..<quoteStart])
                        if candidate.localizedCaseInsensitiveContains("kindle") {
                            return candidate
                        }
                    }
                }
                return "Amazon Kindle (MTP)"
            }
        }
        return nil
    }

    nonisolated private static func findExecutable(named name: String) -> String? {
        let fm = FileManager.default
        for dir in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
            let path = "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: path) {
                return path
            }
        }
        return nil
    }

    func sendFile(_ fileURL: URL, deleteLocalAfterSend: Bool) async throws -> String {
        switch state {
        case .disconnected:
            throw KindleTransferError.noKindleConnected

        case .usbMounted(_, let documentsURL, let name, _):
            let destURL = documentsURL.appendingPathComponent(fileURL.lastPathComponent)
            try await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                if fm.fileExists(atPath: destURL.path) {
                    try fm.removeItem(at: destURL)
                }
                try fm.copyItem(at: fileURL, to: destURL)
                if deleteLocalAfterSend {
                    try? fm.removeItem(at: fileURL)
                }
            }.value
            refresh()
            return name

        case .mtpDetected(let name, let hasMtpSendfile):
            if hasMtpSendfile, let mtpBin = Self.findExecutable(named: "mtp-sendfile") {
                try await Task.detached(priority: .userInitiated) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: mtpBin)
                    proc.arguments = [fileURL.path, "documents/\(fileURL.lastPathComponent)"]
                    let pipe = Pipe()
                    proc.standardOutput = pipe
                    proc.standardError = pipe
                    try proc.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    if proc.terminationStatus != 0 {
                        let msg = String(data: data, encoding: .utf8) ?? "mtp-sendfile exited with \(proc.terminationStatus)"
                        throw KindleTransferError.copyFailed(msg)
                    }
                    if deleteLocalAfterSend {
                        try? FileManager.default.removeItem(at: fileURL)
                    }
                }.value
                return "\(name) (MTP)"
            } else {
                throw KindleTransferError.mtpRequiresHelper(name)
            }
        }
    }

    func ejectKindle() {
        if case .usbMounted(let volumeURL, _, _, _) = state {
            try? NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                self.refresh()
            }
        }
    }

    func openSendToKindleOrOpenMTP() {
        let workspace = NSWorkspace.shared
        let candidates = [
            "/Applications/Send to Kindle.app",
            "/Applications/OpenMTP.app"
        ]
        for appPath in candidates {
            if FileManager.default.fileExists(atPath: appPath) {
                workspace.open(URL(fileURLWithPath: appPath))
                return
            }
        }
        workspace.open(URL(string: "https://www.amazon.com/sendtokindle/mac")!)
    }
}
