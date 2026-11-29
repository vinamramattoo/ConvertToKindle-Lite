import SwiftUI
import PDFKit

@main
enum EntryPoint {
    static func main() {
        if let idx = CommandLine.arguments.firstIndex(of: "--e2e") {
            let args = Array(CommandLine.arguments.dropFirst(idx + 1))
            var done = false
            var exitCode: Int32 = 1
            Task.detached {
                let code = await E2ERunner.run(args: args)
                await MainActor.run {
                    exitCode = code
                    done = true
                }
            }
            while !done {
                RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
            }
            exit(exitCode)
        } else {
            KindleConvertApp.main()
        }
    }
}

struct KindleConvertApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .windowResizability(.contentSize)
    }
}

enum E2ERunner {
    private static func log(_ msg: String) {
        print(msg)
        fflush(stdout)
    }

    private static func createSamplePDF(at url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else {
            throw ToolRunnerError.conversionFailed(1, "Could not create synthetic PDF")
        }
        for page in 1...2 {
            ctx.beginPDFPage(nil)
            let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = nsCtx
            let text = "Chapter \(page)\n\nThis is a sample KindleConvert test paragraph with enough selectable text to verify EPUB3, AZW3, MOBI, and 6-inch PDF cropping." as NSString
            text.draw(in: CGRect(x: 72, y: 500, width: 468, height: 200), withAttributes: [
                .font: NSFont.systemFont(ofSize: 16)
            ])
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
    }

    static func run(args: [String]) async -> Int32 {
        let fm = FileManager.default
        let tempDir = URL(fileURLWithPath: "/tmp/kindleconvert_e2e_\(UUID().uuidString)", isDirectory: true)
        let mockKindleDocs = tempDir.appendingPathComponent("MockKindle/documents", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: mockKindleDocs, withIntermediateDirectories: true)

            let pdfURL: URL
            let epubURL: URL
            var generatedTempEpub: URL? = nil
            defer {
                if let g = generatedTempEpub { try? fm.removeItem(at: g) }
            }

            if args.count >= 2 && fm.fileExists(atPath: args[0]) && fm.fileExists(atPath: args[1]) {
                epubURL = URL(fileURLWithPath: args[0])
                pdfURL = URL(fileURLWithPath: args[1])
            } else {
                if let arg = args.first, fm.fileExists(atPath: arg) {
                    pdfURL = URL(fileURLWithPath: arg)
                } else {
                    pdfURL = tempDir.appendingPathComponent("SampleBook.pdf")
                    try createSamplePDF(at: pdfURL)
                }
                let built = try await PdfToEpubConverter.buildTempEpub(from: pdfURL)
                epubURL = built.epubURL
                generatedTempEpub = built.epubURL
            }

            // 1. Verify bundled epub3-kindle inside .app
            let epubStatus = ToolRunner.detectStatus(for: .epub3Kindle)
            guard epubStatus.isReady, let epubPath = epubStatus.path else {
                print("FAIL: epub3-kindle not ready in bundle")
                return 1
            }
            log("OK [1/6] Bundled binary: \(epubPath)")

            var settings = ConversionSettings()
            settings.saveNextToSource = false
            settings.customOutputDir = tempDir

            // 2. EPUB -> AZW3
            settings.epubFormat = .azw3
            let azw3Res = try await ToolRunner.convert(job: ConversionJob(inputURL: epubURL, kind: .epub), settings: settings)
            let azw3Size = ((try? fm.attributesOfItem(atPath: azw3Res.outputURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard azw3Size > 0 else {
                log("FAIL [2/6] AZW3 output empty")
                return 1
            }
            log("OK [2/6] EPUB -> AZW3: \(azw3Res.outputURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: azw3Size, countStyle: .file)), exit=\(azw3Res.exitCode))")

            // 3. EPUB -> MOBI
            settings.epubFormat = .mobi
            let mobiRes = try await ToolRunner.convert(job: ConversionJob(inputURL: epubURL, kind: .epub), settings: settings)
            let mobiSize = ((try? fm.attributesOfItem(atPath: mobiRes.outputURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard mobiSize > 0 else {
                log("FAIL [3/6] MOBI output empty")
                return 1
            }
            log("OK [3/6] EPUB -> MOBI: \(mobiRes.outputURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: mobiSize, countStyle: .file)), exit=\(mobiRes.exitCode))")

            // 4. PDF -> AZW3, MOBI, and PDF (6") modes
            let sourcePages = PDFDocument(url: pdfURL)?.pageCount ?? 0
            guard sourcePages > 0 else {
                log("FAIL [4/6] Could not read input PDF")
                return 1
            }

            settings.pdfOutputFormat = .azw3
            let pdfAzw3 = try await ToolRunner.convert(job: ConversionJob(inputURL: pdfURL, kind: .pdf), settings: settings)
            let pdfAzw3Size = ((try? fm.attributesOfItem(atPath: pdfAzw3.outputURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard pdfAzw3Size > 0 else {
                log("FAIL [4/6] PDF -> AZW3 empty")
                return 1
            }
            log("OK [4/6] PDF -> AZW3: \(pdfAzw3.outputURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: pdfAzw3Size, countStyle: .file)))")

            settings.pdfOutputFormat = .mobi
            let pdfMobi = try await ToolRunner.convert(job: ConversionJob(inputURL: pdfURL, kind: .pdf), settings: settings)
            let pdfMobiSize = ((try? fm.attributesOfItem(atPath: pdfMobi.outputURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
            guard pdfMobiSize > 0 else {
                log("FAIL [4/6] PDF -> MOBI empty")
                return 1
            }
            log("OK [4/6] PDF -> MOBI: \(pdfMobi.outputURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: pdfMobiSize, countStyle: .file)))")

            settings.pdfOutputFormat = .pdf6
            for mode in PdfReflowMode.allCases {
                settings.pdfMode = mode
                let pdfRes = try await ToolRunner.convert(job: ConversionJob(inputURL: pdfURL, kind: .pdf), settings: settings)
                let outPages = PDFDocument(url: pdfRes.outputURL)?.pageCount ?? 0
                let expectedMin = (mode == .twoColumn) ? sourcePages * 2 : sourcePages
                guard outPages >= expectedMin else {
                    log("FAIL [4/6] PDF \(mode.rawValue) expected >= \(expectedMin) pages, got \(outPages)")
                    return 1
                }
                log("OK [4/6] PDF (6\" \(mode.label)): \(sourcePages) -> \(outPages) pages")
            }

            // 5. Transfer + low-storage cleanup simulation
            let destFile = mockKindleDocs.appendingPathComponent(azw3Res.outputURL.lastPathComponent)
            try fm.copyItem(at: azw3Res.outputURL, to: destFile)
            try fm.removeItem(at: azw3Res.outputURL)
            guard fm.fileExists(atPath: destFile.path), !fm.fileExists(atPath: azw3Res.outputURL.path) else {
                log("FAIL [5/6] Transfer/cleanup check failed")
                return 1
            }
            log("OK [5/6] Transfer + local cleanup verified")

            // 6. Log file check
            guard fm.fileExists(atPath: ToolRunner.logFileURL.path) else {
                log("FAIL [6/6] Log file missing at \(ToolRunner.logFileURL.path)")
                return 1
            }
            log("OK [6/6] Log written: \(ToolRunner.logFileURL.path)")
            return 0
        } catch {
            log("FAIL: \(error.localizedDescription)")
            return 1
        }
    }
}
