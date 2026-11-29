import Foundation
import PDFKit
import AppKit

enum PdfToEpubConverter {
    static func buildTempEpub(from pdfURL: URL) async throws -> (epubURL: URL, pageCount: Int, charCount: Int) {
        try await Task.detached(priority: .userInitiated) {
            guard let doc = PDFDocument(url: pdfURL) else {
                throw ToolRunnerError.conversionFailed(1, "Could not open PDF: \(pdfURL.lastPathComponent)")
            }

            let pageCount = doc.pageCount
            let title = (doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bookTitle = (title?.isEmpty == false) ? title! : pdfURL.deletingPathExtension().lastPathComponent
            let author = (doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"

            var extractedPages: [(index: Int, text: String)] = []
            var totalChars = 0
            for i in 0..<pageCount {
                let raw = doc.page(at: i)?.string ?? ""
                let cleaned = sanitizeXMLString(raw)
                totalChars += cleaned.trimmingCharacters(in: .whitespacesAndNewlines).count
                extractedPages.append((i, cleaned))
            }

            guard totalChars > 40 else {
                throw ToolRunnerError.conversionFailed(
                    1,
                    "Scanned/image PDF (no selectable text). Switch PDF Format to PDF (6\")."
                )
            }

            let workDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("KindleConvert_EPUB_\(UUID().uuidString)", isDirectory: true)
            let metaInf = workDir.appendingPathComponent("META-INF", isDirectory: true)
            let oebps = workDir.appendingPathComponent("OEBPS", isDirectory: true)
            try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)

            defer {
                try? FileManager.default.removeItem(at: workDir)
            }

            // 1. mimetype (must be uncompressed first entry)
            try "application/epub+zip".write(to: workDir.appendingPathComponent("mimetype"), atomically: true, encoding: .utf8)

            // 2. container.xml
            let containerXML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/package.opf" media-type="application/xhtml+xml"/>
              </rootfiles>
            </container>
            """
            // Fix standard media-type for OPF:
            let fixedContainerXML = containerXML.replacingOccurrences(
                of: "application/xhtml+xml",
                with: "application/oebps-package+xml"
            )
            try fixedContainerXML.write(to: metaInf.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)

            // 3. Optional cover image if page 1 is mostly visual (< 40 chars)
            var hasCover = false
            var startPage = 0
            if let firstPage = doc.page(at: 0),
               extractedPages[0].text.trimmingCharacters(in: .whitespacesAndNewlines).count < 40,
               let jpegData = renderCoverJPEG(page: firstPage) {
                try jpegData.write(to: oebps.appendingPathComponent("cover.jpg"))
                hasCover = true
                startPage = 1
            }

            // 4. Stylesheet
            let css = """
            body { font-family: serif; line-height: 1.45; margin: 4%; }
            h1, h2 { font-family: sans-serif; margin-top: 1.2em; margin-bottom: 0.5em; }
            p { margin: 0 0 0.7em 0; text-indent: 0; }
            .cover { text-align: center; margin: 0; padding: 0; }
            .cover img { max-width: 100%; max-height: 100%; }
            """
            try css.write(to: oebps.appendingPathComponent("style.css"), atomically: true, encoding: .utf8)

            // 5. Build sections (chunk every 12 pages, or use cover first)
            struct SectionInfo {
                let id: String
                let filename: String
                let title: String
            }
            var sections: [SectionInfo] = []

            if hasCover {
                let coverXHTML = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE html>
                <html xmlns="http://www.w3.org/1999/xhtml">
                <head><title>Cover</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
                <body><div class="cover"><img src="cover.jpg" alt="Cover"/></div></body>
                </html>
                """
                try coverXHTML.write(to: oebps.appendingPathComponent("cover.xhtml"), atomically: true, encoding: .utf8)
                sections.append(SectionInfo(id: "cover-page", filename: "cover.xhtml", title: "Cover"))
            }

            let pagesPerChunk = 12
            var chunkIndex = 1
            var cursor = startPage
            while cursor < pageCount {
                let end = min(pageCount, cursor + pagesPerChunk)
                var bodyHTML = ""
                for p in cursor..<end {
                    let paragraphs = formatParagraphs(from: extractedPages[p].text)
                    for para in paragraphs {
                        bodyHTML += "<p>\(escapeXML(para))</p>\n"
                    }
                }
                if !bodyHTML.isEmpty {
                    let filename = String(format: "sec_%04d.xhtml", chunkIndex)
                    let secTitle = "Pages \(cursor + 1)–\(end)"
                    let xhtml = """
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE html>
                    <html xmlns="http://www.w3.org/1999/xhtml">
                    <head><title>\(escapeXML(secTitle))</title><link rel="stylesheet" type="text/css" href="style.css"/></head>
                    <body>
                    \(bodyHTML)
                    </body>
                    </html>
                    """
                    try xhtml.write(to: oebps.appendingPathComponent(filename), atomically: true, encoding: .utf8)
                    sections.append(SectionInfo(id: "sec_\(chunkIndex)", filename: filename, title: secTitle))
                    chunkIndex += 1
                }
                cursor = end
            }

            // 6. nav.xhtml
            let navItems = sections.map { "<li><a href=\"\($0.filename)\">\(escapeXML($0.title))</a></li>" }.joined(separator: "\n")
            let navXHTML = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head><title>Contents</title></head>
            <body>
              <nav epub:type="toc" id="toc">
                <h1>Contents</h1>
                <ol>
                  \(navItems)
                </ol>
              </nav>
            </body>
            </html>
            """
            try navXHTML.write(to: oebps.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)

            // 7. package.opf
            let coverManifest = hasCover ? "<item id=\"cover-img\" href=\"cover.jpg\" media-type=\"image/jpeg\" properties=\"cover-image\"/>\n" : ""
            let sectionManifest = sections.map { "<item id=\"\($0.id)\" href=\"\($0.filename)\" media-type=\"application/xhtml+xml\"/>" }.joined(separator: "\n    ")
            let spineItems = sections.map { "<itemref idref=\"\($0.id)\"/>" }.joined(separator: "\n    ")
            let uuid = UUID().uuidString
            let opf = """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="pub-id">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="pub-id">urn:uuid:\(uuid)</dc:identifier>
                <dc:title>\(escapeXML(bookTitle))</dc:title>
                <dc:creator>\(escapeXML(author))</dc:creator>
                <dc:language>en</dc:language>
                <meta property="dcterms:modified">2026-01-01T00:00:00Z</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="css" href="style.css" media-type="text/css"/>
                \(coverManifest)\(sectionManifest)
              </manifest>
              <spine>
                \(spineItems)
              </spine>
            </package>
            """
            try opf.write(to: oebps.appendingPathComponent("package.opf"), atomically: true, encoding: .utf8)

            // 8. Package EPUB zip archive
            let tempEpubURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("KindleConvert_\(UUID().uuidString).epub")
            if FileManager.default.fileExists(atPath: tempEpubURL.path) {
                try? FileManager.default.removeItem(at: tempEpubURL)
            }

            try runZip(args: ["-0", "-X", tempEpubURL.path, "mimetype"], cwd: workDir)
            try runZip(args: ["-r", "-X", tempEpubURL.path, "META-INF", "OEBPS"], cwd: workDir)

            return (tempEpubURL, pageCount, totalChars)
        }.value
    }

    private static func runZip(args: [String], cwd: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        proc.standardOutput = Pipe()
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(data: errData, encoding: .utf8) ?? "zip failed"
            throw ToolRunnerError.conversionFailed(proc.terminationStatus, msg)
        }
    }

    private static func renderCoverJPEG(page: PDFPage) -> Data? {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let targetW: CGFloat = 800
        let scale = targetW / bounds.width
        let targetH = bounds.height * scale
        let image = NSImage(size: NSSize(width: targetW, height: targetH))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: targetW, height: targetH).fill()
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .cropBox, to: ctx)
            ctx.restoreGState()
        }
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    private static func formatParagraphs(from pageText: String) -> [String] {
        let lines = pageText.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var paragraphs: [String] = []
        var buffer = ""

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !buffer.isEmpty {
                    paragraphs.append(buffer)
                    buffer = ""
                }
                continue
            }
            if buffer.isEmpty {
                buffer = line
            } else if buffer.hasSuffix("-") && !buffer.hasSuffix("—") {
                buffer = String(buffer.dropLast()) + line
            } else {
                buffer += " " + line
            }
            // Start a new paragraph after sentence-ending punctuation if line is short
            if line.count < 55 && (line.hasSuffix(".") || line.hasSuffix("?") || line.hasSuffix("!") || line.hasSuffix("\"") || line.hasSuffix("”")) {
                paragraphs.append(buffer)
                buffer = ""
            }
        }
        if !buffer.isEmpty {
            paragraphs.append(buffer)
        }
        return paragraphs
    }

    private static func sanitizeXMLString(_ input: String) -> String {
        String(input.unicodeScalars.filter { scalar in
            let v = scalar.value
            return v == 0x09 || v == 0x0A || v == 0x0D || (v >= 0x20 && v <= 0xD7FF) || (v >= 0xE000 && v <= 0xFFFD) || (v >= 0x10000 && v <= 0x10FFFF)
        })
    }

    private static func escapeXML(_ input: String) -> String {
        input
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
