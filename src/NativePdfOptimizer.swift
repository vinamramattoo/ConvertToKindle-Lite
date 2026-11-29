import Foundation
import PDFKit
import CoreGraphics
import AppKit

enum NativePdfOptimizer {
    static func optimize(inputURL: URL, outputURL: URL, settings: ConversionSettings) async throws -> ToolExecutionResult {
        try await Task.detached(priority: .userInitiated) {
            guard let sourceDoc = PDFDocument(url: inputURL) else {
                throw ToolRunnerError.conversionFailed(1, "Could not open PDF: \(inputURL.lastPathComponent)")
            }

            let outputDoc = PDFDocument()
            let pageCount = sourceDoc.pageCount
            var logLines: [String] = [
                "Built-in Native PDF Optimizer (PDFKit + CoreGraphics)",
                "Input: \(inputURL.lastPathComponent) (\(pageCount) pages)",
                "Mode: \(settings.pdfMode.label), Margin padding: \(String(format: "%.2f", settings.pdfMarginInches)) in"
            ]

            let paddingPts = CGFloat(settings.pdfMarginInches * 72.0 * 0.25) // keep slight breathing room

            for i in 0..<pageCount {
                guard let page = sourceDoc.page(at: i) else { continue }
                let mediaBox = page.bounds(for: .cropBox)
                let contentRect = detectContentBounds(for: page, in: mediaBox)
                let paddedRect = contentRect.insetBy(dx: -paddingPts, dy: -paddingPts).intersection(mediaBox)
                let finalCrop = paddedRect.isNull || paddedRect.width < 20 || paddedRect.height < 20 ? mediaBox : paddedRect

                switch settings.pdfMode {
                case .copy:
                    if let copyPage = page.copy() as? PDFPage {
                        copyPage.setBounds(finalCrop, for: .cropBox)
                        copyPage.setBounds(finalCrop, for: .mediaBox)
                        outputDoc.insert(copyPage, at: outputDoc.pageCount)
                    }

                case .twoColumn:
                    // Split cropped content into left and right columns for 6-inch Kindle readability
                    let midX = finalCrop.midX
                    let leftRect = CGRect(x: finalCrop.minX, y: finalCrop.minY, width: midX - finalCrop.minX + 6, height: finalCrop.height)
                    let rightRect = CGRect(x: midX - 6, y: finalCrop.minY, width: finalCrop.maxX - midX + 6, height: finalCrop.height)

                    for rect in [leftRect, rightRect] {
                        if let splitPage = page.copy() as? PDFPage {
                            splitPage.setBounds(rect, for: .cropBox)
                            splitPage.setBounds(rect, for: .mediaBox)
                            outputDoc.insert(splitPage, at: outputDoc.pageCount)
                        }
                    }

                case .fitWidth:
                    // If page is tall/dense (> 1.15x Kindle 3:4 aspect ratio after cropping), split into top & bottom overlapping halves
                    let kindleAspect: CGFloat = settings.pdfLandscape ? (4.0 / 3.0) : (3.0 / 4.0)
                    let targetSliceHeight = finalCrop.width / kindleAspect
                    if finalCrop.height > targetSliceHeight * 1.25 {
                        let overlap: CGFloat = 24.0
                        let topRect = CGRect(
                            x: finalCrop.minX,
                            y: finalCrop.maxY - targetSliceHeight,
                            width: finalCrop.width,
                            height: targetSliceHeight
                        ).intersection(finalCrop)
                        let bottomRect = CGRect(
                            x: finalCrop.minX,
                            y: finalCrop.minY,
                            width: finalCrop.width,
                            height: min(targetSliceHeight, finalCrop.height - targetSliceHeight + overlap)
                        ).intersection(finalCrop)

                        for rect in [topRect, bottomRect] where !rect.isNull && rect.height > 20 {
                            if let slicePage = page.copy() as? PDFPage {
                                slicePage.setBounds(rect, for: .cropBox)
                                slicePage.setBounds(rect, for: .mediaBox)
                                outputDoc.insert(slicePage, at: outputDoc.pageCount)
                            }
                        }
                    } else if let copyPage = page.copy() as? PDFPage {
                        copyPage.setBounds(finalCrop, for: .cropBox)
                        copyPage.setBounds(finalCrop, for: .mediaBox)
                        outputDoc.insert(copyPage, at: outputDoc.pageCount)
                    }
                }
            }

            guard outputDoc.write(to: outputURL) else {
                throw ToolRunnerError.conversionFailed(1, "Failed to write optimized PDF to \(outputURL.path)")
            }

            logLines.append("Output: \(outputURL.lastPathComponent) (\(outputDoc.pageCount) pages)")
            return ToolExecutionResult(exitCode: 0, outputURL: outputURL, log: logLines.joined(separator: "\n"))
        }.value
    }

    private static func detectContentBounds(for page: PDFPage, in box: CGRect) -> CGRect {
        let scale: CGFloat = 1.0 // 72 dpi is plenty for margin detection
        let width = max(1, Int(box.width * scale))
        let height = max(1, Int(box.height * scale))

        var pixels = [UInt8](repeating: 255, count: width * height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray),
              let ctx = CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
              ) else {
            return box
        }

        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.saveGState()
        ctx.translateBy(x: -box.minX * scale, y: -box.minY * scale)
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()

        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1
        let threshold: UInt8 = 245

        for y in 0..<height {
            let rowOffset = y * width
            for x in 0..<width {
                if pixels[rowOffset + x] < threshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else {
            return box
        }

        // CGContext top-down vs PDF bottom-up coordinates
        let pdfMinX = box.minX + CGFloat(minX) / scale
        let pdfMaxX = box.minX + CGFloat(maxX + 1) / scale
        let pdfMinY = box.minY + CGFloat(height - 1 - maxY) / scale
        let pdfMaxY = box.minY + CGFloat(height - minY) / scale

        return CGRect(x: pdfMinX, y: pdfMinY, width: pdfMaxX - pdfMinX, height: pdfMaxY - pdfMinY)
    }
}
