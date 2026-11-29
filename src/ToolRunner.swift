import Foundation

struct ToolExecutionResult: Sendable {
    let exitCode: Int32
    let outputURL: URL
    let log: String
}

enum ToolRunnerError: LocalizedError {
    case binaryMissing(ToolKind)
    case binaryNotExecutable(String)
    case unsupportedInput(URL)
    case conversionFailed(Int32, String)

    var errorDescription: String? {
        switch self {
        case .binaryMissing(let tool):
            return "\(tool.displayName) binary not found."
        case .binaryNotExecutable(let path):
            return "Binary at \(path) is not executable."
        case .unsupportedInput(let url):
            return "Unsupported file type: \(url.lastPathComponent)"
        case .conversionFailed(let code, let log):
            let tail = log.split(separator: "\n").suffix(4).joined(separator: "\n")
            return "Exited with code \(code)\(tail.isEmpty ? "" : ": \(tail)")"
        }
    }
}

enum ToolRunner {
    private static let maxLogBytes: Int64 = 256 * 1024

    static let logFileURL: URL = {
        let fm = FileManager.default
        let logsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs", isDirectory: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
        if fm.isWritableFile(atPath: logsDir.path) {
            return logsDir.appendingPathComponent("ConvertToKindleLite.log")
        }
        return URL(fileURLWithPath: "/tmp/ConvertToKindleLite.log")
    }()

    static func appendLog(_ message: String) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
           let size = (attrs[.size] as? NSNumber)?.int64Value,
           size > maxLogBytes {
            try? fm.removeItem(at: logFileURL)
        }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        guard let data = "[\(timestamp)] \(message)\n".data(using: .utf8) else { return }
        if fm.fileExists(atPath: logFileURL.path),
           let handle = try? FileHandle(forWritingTo: logFileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: logFileURL)
        }
    }

    static func candidatePaths(for tool: ToolKind) -> [String] {
        var candidates: [String] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("bin/\(tool.rawValue)").path)
        }
        let bundleDir = Bundle.main.bundleURL.deletingLastPathComponent()
        candidates.append(bundleDir.appendingPathComponent("bin/\(tool.rawValue)").path)
        candidates.append(bundleDir.deletingLastPathComponent().appendingPathComponent("bin/\(tool.rawValue)").path)

        let cwd = FileManager.default.currentDirectoryPath
        candidates.append((cwd as NSString).appendingPathComponent("bin/\(tool.rawValue)"))

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates.append("\(home)/.local/bin/\(tool.rawValue)")
        candidates.append("/opt/homebrew/bin/\(tool.rawValue)")
        candidates.append("/usr/local/bin/\(tool.rawValue)")
        return candidates
    }

    static func detectStatus(for tool: ToolKind) -> ToolStatus {
        let fm = FileManager.default
        for path in candidatePaths(for: tool) {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue {
                return ToolStatus(path: path, isExecutable: fm.isExecutableFile(atPath: path))
            }
        }
        return ToolStatus()
    }

    static func destinationURL(for inputURL: URL, kind: InputKind, settings: ConversionSettings) -> URL {
        let baseName = inputURL.deletingPathExtension().lastPathComponent
        let outputDir: URL
        if settings.autoSendToKindle && settings.deleteLocalAfterSend {
            outputDir = FileManager.default.temporaryDirectory.appendingPathComponent("ConvertToKindleLite", isDirectory: true)
            try? FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } else if !settings.saveNextToSource, let custom = settings.customOutputDir {
            outputDir = custom
        } else {
            outputDir = inputURL.deletingLastPathComponent()
        }

        switch kind {
        case .epub:
            return outputDir.appendingPathComponent("\(baseName).\(settings.epubFormat.rawValue)")
        case .pdf:
            switch settings.pdfOutputFormat {
            case .azw3: return outputDir.appendingPathComponent("\(baseName).azw3")
            case .mobi: return outputDir.appendingPathComponent("\(baseName).mobi")
            case .pdf6: return outputDir.appendingPathComponent("\(baseName)_k2opt.pdf")
            }
        case .unsupported:
            return outputDir.appendingPathComponent(inputURL.lastPathComponent)
        }
    }

    static func convert(job: ConversionJob, settings: ConversionSettings) async throws -> ToolExecutionResult {
        switch job.kind {
        case .epub:
            let outputURL = destinationURL(for: job.inputURL, kind: .epub, settings: settings)
            return try await runEpub3Kindle(inputURL: job.inputURL, outputURL: outputURL)
        case .pdf:
            switch settings.pdfOutputFormat {
            case .azw3, .mobi:
                return try await convertPdfToKindleBook(inputURL: job.inputURL, settings: settings)
            case .pdf6:
                return try await runK2pdfopt(inputURL: job.inputURL, settings: settings)
            }
        case .unsupported:
            throw ToolRunnerError.unsupportedInput(job.inputURL)
        }
    }

    private static func convertPdfToKindleBook(inputURL: URL, settings: ConversionSettings) async throws -> ToolExecutionResult {
        let built = try await PdfToEpubConverter.buildTempEpub(from: inputURL)
        defer { try? FileManager.default.removeItem(at: built.epubURL) }

        let outputURL = destinationURL(for: inputURL, kind: .pdf, settings: settings)
        let res = try await runEpub3Kindle(inputURL: built.epubURL, outputURL: outputURL)
        let header = "Extracted \(built.pageCount) PDF pages (\(built.charCount) chars) -> EPUB -> \(settings.pdfOutputFormat.label)\n"
        return ToolExecutionResult(exitCode: res.exitCode, outputURL: res.outputURL, log: header + res.log)
    }

    private static func runEpub3Kindle(inputURL: URL, outputURL: URL) async throws -> ToolExecutionResult {
        let status = detectStatus(for: .epub3Kindle)
        guard let binPath = status.path else {
            throw ToolRunnerError.binaryMissing(.epub3Kindle)
        }
        guard status.isExecutable else {
            throw ToolRunnerError.binaryNotExecutable(binPath)
        }

        return try await executeProcess(
            executablePath: binPath,
            arguments: [inputURL.path, "-o", outputURL.path, "-c1"],
            outputURL: outputURL
        )
    }

    private static func runK2pdfopt(inputURL: URL, settings: ConversionSettings) async throws -> ToolExecutionResult {
        let outputURL = destinationURL(for: inputURL, kind: .pdf, settings: settings)
        let status = detectStatus(for: .k2pdfopt)
        guard let binPath = status.path, status.isExecutable else {
            return try await NativePdfOptimizer.optimize(inputURL: inputURL, outputURL: outputURL, settings: settings)
        }

        let args = [
            "-ui-", "-x",
            "-dev", "kp3",
            "-mode", settings.pdfMode.rawValue,
            "-m", String(format: "%.2f", settings.pdfMarginInches),
            "-n",
            settings.pdfLandscape ? "-ls" : "-ls-",
            "-o", outputURL.path,
            inputURL.path
        ]
        return try await executeProcess(executablePath: binPath, arguments: args, outputURL: outputURL)
    }

    private static func executeProcess(executablePath: String, arguments: [String], outputURL: URL) async throws -> ToolExecutionResult {
        appendLog("RUN: \(executablePath) \(arguments.joined(separator: " "))")
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            if fm.fileExists(atPath: outputURL.path) {
                try? fm.removeItem(at: outputURL)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = arguments

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            let log = String(data: data, encoding: .utf8) ?? ""
            appendLog("EXIT \(process.terminationStatus): \(log.trimmingCharacters(in: .whitespacesAndNewlines))")

            // KindleGen-compatible tools (like epub3-kindle) return exit code 1 for non-fatal warnings
            // while still writing a valid non-empty output file.
            let outputSize = ((try? fm.attributesOfItem(atPath: outputURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let succeededWithWarnings = (process.terminationStatus == 1 && outputSize > 0)

            if process.terminationStatus != 0 && !succeededWithWarnings {
                throw ToolRunnerError.conversionFailed(process.terminationStatus, log)
            }
            return ToolExecutionResult(exitCode: process.terminationStatus, outputURL: outputURL, log: log)
        }.value
    }
}
