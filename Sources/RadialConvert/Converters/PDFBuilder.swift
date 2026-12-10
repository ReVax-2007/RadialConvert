import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

/// Makes PDFs from images, SVGs, other PDFs and styled text.
enum PDFBuilder {
    /// How image pages are sized: on paper with a margin, or exactly the image's size.
    enum PageLayout { case paper, image }

    /// Letter where the region uses US measurements, A4 elsewhere.
    static var paperSize: CGSize {
        Locale.current.measurementSystem == .us ? CGSize(width: 612, height: 792) : CGSize(width: 595.28, height: 841.89)
    }

    /// Combines files into one PDF, in the given order: PDFs keep their pages (with links and text),
    /// SVGs stay vector, and each image (or TIFF page) gets its own page. Returns the page count.
    @discardableResult
    static func combine(_ urls: [URL], into output: URL, layout: PageLayout = .paper, progress: ProgressHandler? = nil) async throws -> Int {
        // Laying out pages (with text recognition for images) runs four files at a time; pages are
        // then assembled in the given order.
        var laidOut = [Data?](repeating: nil, count: urls.count)
        var finished = 0
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            var pending = urls.enumerated().makeIterator()
            func next() { if let (index, url) = pending.next() { group.addTask { (index, try await pdfData(for: url, layout: layout)) } } }
            for _ in 0..<4 { next() }
            while let (index, data) = try await group.next() {
                try Task.checkCancellation()
                laidOut[index] = data
                finished += 1
                progress?(Double(finished) / Double(urls.count))
                next()
            }
        }
        let combined = PDFDocument()
        for (url, data) in zip(urls, laidOut) {
            guard let data, let pages = PDFDocument(data: data) else { throw ConversionError.failed("Unable to lay out \(url.lastPathComponent)") }
            guard !pages.isLocked else { throw ConversionError.failed("\(url.lastPathComponent) is password-protected") }
            for pageIndex in 0..<pages.pageCount {
                guard let page = pages.page(at: pageIndex)?.copy() as? PDFPage else { continue }
                combined.insert(page, at: combined.pageCount)
            }
        }
        guard combined.pageCount > 0 else { throw ConversionError.failed("Nothing to put in the PDF") }
        guard combined.write(to: output) else {
            try? FileManager.default.removeItem(at: output)
            throw ConversionError.failed("Could not write \(output.lastPathComponent)")
        }
        return combined.pageCount
    }

    /// Whether a file can become PDF pages.
    static func canMakePages(from url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .pdf) || type.conforms(to: .image)
    }

    /// One file as PDF data: a PDF as it is, anything else laid out as pages.
    private static func pdfData(for url: URL, layout: PageLayout) async throws -> Data {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .pdf) == true {
            guard let data = try? Data(contentsOf: url), PDFDocument(data: data) != nil else { throw ConversionError.failed("Unable to open \(url.lastPathComponent)") }
            return data
        }
        let data: Data
        if type?.conforms(to: .svg) == true {
            guard let image = NSImage(contentsOf: url), image.size.width > 0, image.size.height > 0 else {
                throw ConversionError.failed("Unable to read \(url.lastPathComponent)")
            }
            data = svgPDF(image)
        } else if type?.conforms(to: .image) == true {
            data = try await imagePDF(url, layout: layout)
        } else {
            throw ConversionError.unsupported("\(url.lastPathComponent) can't go into a PDF")
        }
        return data
    }

    // MARK: Images

    /// One page per image (every page of a multi-page TIFF). On paper, the page turns to match the
    /// image and the image is scaled down to fit inside an 18 pt margin, never up; otherwise the page is
    /// the image's own size at its resolution. JPEGs are embedded as-is, and HEIC/AVIF photos as JPEG,
    /// so pages stay close to the photo's size. Recognized text is added as an invisible layer, so
    /// scans and photos of documents can be searched, selected and copied.
    private static func imagePDF(_ url: URL, layout: PageLayout) async throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw ConversionError.failed("Unable to read \(url.lastPathComponent)")
        }
        let type = UTType(filenameExtension: url.pathExtension)
        let frames = type?.conforms(to: .tiff) == true ? CGImageSourceGetCount(source) : 1
        // Read and recognize every frame first, so the drawing below runs in one go without
        // suspending (and possibly changing threads) while the PDF context is open.
        var pages: [(image: CGImage, orientation: Int, properties: [CFString: Any], lines: [RecognizedTextObservation])] = []
        for index in 0..<frames {
            try Task.checkCancellation()
            guard let decoded = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let image = compactForPDF(decoded, type: type)
            let lines = (try? await RecognizeTextRequest().perform(on: image, orientation: CGImagePropertyOrientation(rawValue: UInt32(orientation)))) ?? []
            pages.append((image, orientation, properties, lines))
        }
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw ConversionError.failed("Could not create PDF") }
        for (image, orientation, properties, lines) in pages {
            let swapsSides = (5...8).contains(orientation)
            let upright = swapsSides ? CGSize(width: image.height, height: image.width) : CGSize(width: image.width, height: image.height)

            var mediaBox: CGRect
            let frame: CGRect
            switch layout {
            case .paper:
                let paper = paperSize
                mediaBox = CGRect(origin: .zero, size: upright.width > upright.height ? CGSize(width: paper.height, height: paper.width) : paper)
                let content = mediaBox.insetBy(dx: 18, dy: 18)
                let scale = min(1, content.width / upright.width, content.height / upright.height)
                let size = CGSize(width: upright.width * scale, height: upright.height * scale)
                frame = CGRect(x: content.midX - size.width / 2, y: content.midY - size.height / 2, width: size.width, height: size.height)
            case .image:
                // Pixels at the image's DPI (72 when unset), so a 144 dpi Retina screenshot keeps its on-screen size.
                let dpi = (properties[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
                mediaBox = CGRect(origin: .zero, size: CGSize(width: upright.width * 72 / dpi, height: upright.height * 72 / dpi))
                frame = mediaBox
            }

            context.beginPage(mediaBox: &mediaBox)
            draw(image, orientation: orientation, in: frame, context: context)
            drawInvisibleText(lines, in: frame, context: context)
            context.endPage()
        }
        context.closePDF()
        return data as Data
    }

    /// HEIC and AVIF photos have no PDF encoding, so drawing them would store raw pixels, often ten
    /// times the photo's size. Re-encoding as high-quality JPEG lets the PDF embed compressed data.
    /// Images with transparency are left alone, since JPEG would flatten it.
    static func compactForPDF(_ image: CGImage, type: UTType?) -> CGImage {
        guard let type, type.conforms(to: .heic) || type.conforms(to: .heif) || type.conforms(to: UTType("public.avif") ?? .heif),
              [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        let jpeg = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(jpeg as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return image }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let reencoded = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return image }
        return reencoded
    }

    /// Lays each recognized line over its place in the image as invisible text, stretched to the
    /// line's width, so selecting text in a PDF viewer highlights the words in the picture.
    private static func drawInvisibleText(_ lines: [RecognizedTextObservation], in frame: CGRect, context: CGContext) {
        guard !lines.isEmpty else { return }
        context.saveGState()
        context.setTextDrawingMode(.invisible)
        for line in lines {
            guard let text = line.topCandidates(1).first?.string, !text.isEmpty else { continue }
            let box = line.boundingBox.cgRect // normalized, lower-left origin, upright image
            let rect = CGRect(x: frame.minX + box.minX * frame.width, y: frame.minY + box.minY * frame.height,
                              width: box.width * frame.width, height: box.height * frame.height)
            guard rect.width > 1, rect.height > 1 else { continue }
            let font = CTFontCreateWithName("Helvetica" as CFString, rect.height * 0.85, nil)
            let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            guard width > 0 else { continue }
            context.textMatrix = CGAffineTransform(scaleX: rect.width / width, y: 1)
            context.textPosition = CGPoint(x: rect.minX, y: rect.minY + CTFontGetDescent(font))
            CTLineDraw(ctLine, context)
        }
        context.restoreGState()
    }

    /// Draws an image so it appears upright in `frame`, applying its EXIF orientation as a transform
    /// (rather than re-rendering the pixels) so the original encoded data can be embedded.
    static func draw(_ image: CGImage, orientation: Int, in frame: CGRect, context: CGContext) {
        let width = frame.width, height = frame.height
        context.saveGState()
        context.translateBy(x: frame.minX, y: frame.minY)
        switch orientation {
        case 3, 4: // rotated 180°
            context.translateBy(x: width, y: height)
            context.rotate(by: .pi)
        case 5, 8: // stored rotated 90° clockwise; turn it back counterclockwise
            context.translateBy(x: width, y: 0)
            context.rotate(by: .pi / 2)
        case 6, 7: // stored rotated 90° counterclockwise; turn it back clockwise
            context.translateBy(x: 0, y: height)
            context.rotate(by: -.pi / 2)
        default:
            break
        }
        let drawSize = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        // Mirrored orientations (2, 4, 5, 7) also flip the stored image horizontally, inside the rotation.
        if [2, 4, 5, 7].contains(orientation) {
            context.translateBy(x: drawSize.width, y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: drawSize))
        context.restoreGState()
    }

    // MARK: SVG

    /// A vector PDF page the size of the SVG, drawn by AppKit's native SVG renderer.
    static func svgPDF(_ image: NSImage) -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(origin: .zero, size: image.size)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return Data() }
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: mediaBox)
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    // MARK: Text

    /// Paginates styled text onto paper with 1-inch margins using TextKit, so fonts, colors, lists,
    /// tables and links from RTF, HTML or rendered Markdown carry over. Returns the page count.
    @discardableResult
    static func textPDF(_ text: NSAttributedString, to output: URL) throws -> Int {
        let paper = paperSize
        let margin: CGFloat = 72
        let contentSize = CGSize(width: paper.width - margin * 2, height: paper.height - margin * 2)
        let storage = NSTextStorage(attributedString: text)
        // Plain text has no font of its own; give it a readable one instead of TextKit's 12 pt Helvetica default.
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value == nil { storage.addAttribute(.font, value: NSFont.systemFont(ofSize: 11), range: range) }
        }
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var containers: [NSTextContainer] = []
        repeat {
            let container = NSTextContainer(size: contentSize)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            containers.append(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 || NSMaxRange(range) >= layout.numberOfGlyphs { break }
        } while containers.count < 10_000

        var mediaBox = CGRect(origin: .zero, size: paper)
        guard let context = CGContext(output as CFURL, mediaBox: &mediaBox, nil) else { throw ConversionError.failed("Could not create PDF") }
        for container in containers {
            context.beginPDFPage(nil)
            // TextKit lays out top-down; flip so page coordinates match.
            context.translateBy(x: 0, y: paper.height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let glyphs = layout.glyphRange(for: container)
            let origin = CGPoint(x: margin, y: margin)
            layout.drawBackground(forGlyphRange: glyphs, at: origin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
        }
        context.closePDF()
        return containers.count
    }
}
