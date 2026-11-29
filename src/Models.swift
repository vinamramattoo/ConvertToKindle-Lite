import Foundation

enum InputKind: String, Codable, Sendable {
    case epub
    case pdf
    case unsupported

    static func detect(url: URL) -> InputKind {
        switch url.pathExtension.lowercased() {
        case "epub": return .epub
        case "pdf": return .pdf
        default: return .unsupported
        }
    }
}

enum EpubOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case azw3 = "azw3"
    case mobi = "mobi"

    var id: String { rawValue }
    var label: String { rawValue.uppercased() }
}

enum PdfOutputFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case azw3 = "azw3"
    case mobi = "mobi"
    case pdf6 = "pdf"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .azw3: return "AZW3"
        case .mobi: return "MOBI"
        case .pdf6: return "PDF (6\")"
        }
    }
}

enum PdfReflowMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case fitWidth = "fw"
    case twoColumn = "2col"
    case copy = "copy"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .fitWidth: return "Fit Screen"
        case .twoColumn: return "2-Column"
        case .copy: return "Trim Margins"
        }
    }
}

enum JobStatus: Equatable, Sendable {
    case queued
    case converting
    case converted(URL)
    case sent(String)
    case failed(String)

    var badgeText: String {
        switch self {
        case .queued: return "Queued"
        case .converting: return "Converting…"
        case .converted: return "Ready"
        case .sent(let dest): return "Sent → \(dest)"
        case .failed: return "Failed"
        }
    }

    var isDone: Bool {
        switch self {
        case .converted, .sent: return true
        default: return false
        }
    }
}

struct ConversionJob: Identifiable, Sendable {
    let id = UUID()
    let inputURL: URL
    let kind: InputKind
    var status: JobStatus = .queued
    var outputURL: URL?
    var log: String = ""

    var fileName: String { inputURL.lastPathComponent }

    var fileSizeText: String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: inputURL.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value else {
            return ""
        }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

struct ConversionSettings: Sendable {
    var epubFormat: EpubOutputFormat = .azw3
    var pdfOutputFormat: PdfOutputFormat = .azw3
    var pdfMode: PdfReflowMode = .fitWidth
    var pdfMarginInches: Double = 0.25
    var pdfLandscape: Bool = false

    var saveNextToSource: Bool = true
    var customOutputDir: URL?
    var autoSendToKindle: Bool = false
    var deleteLocalAfterSend: Bool = true
}

enum ToolKind: String, CaseIterable, Sendable {
    case epub3Kindle = "epub3-kindle"
    case k2pdfopt = "k2pdfopt"

    var displayName: String {
        switch self {
        case .epub3Kindle: return "Epub3-Kindle"
        case .k2pdfopt: return "k2pdfopt"
        }
    }
}

struct ToolStatus: Sendable {
    var path: String?
    var isExecutable: Bool = false

    var isReady: Bool { path != nil && isExecutable }
}
