import AppKit
import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import RadialConvert

/// A fresh temporary folder per test, removed afterwards.
private final class Sandbox {
    let folder: URL
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("RadialConvertTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: folder) }
    func url(_ name: String) -> URL { folder.appendingPathComponent(name) }
}

private func writeImage(_ url: URL, type: UTType, size: CGSize = CGSize(width: 40, height: 20), frames: Int = 1, properties: [CFString: Any] = [:]) {
    let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil)!
    for frame in 0..<frames {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: CGFloat(frame) / CGFloat(max(frames - 1, 1)), green: 0.3, blue: 0.8, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    }
    precondition(CGImageDestinationFinalize(destination))
}

private func imageInfo(_ url: URL) -> (width: Int, height: Int, frames: Int, properties: [CFString: Any]) {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    return (image.width, image.height, CGImageSourceGetCount(source), properties)
}

/// A single-page PDF whose visible (crop) area and rotation can differ from its media box.
private func writePDF(_ url: URL, media: CGRect, crop: CGRect? = nil, rotation: Int = 0) {
    var mediaBox = media
    let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil)!
    var info: [CFString: Any] = [:]
    if var crop { info[kCGPDFContextCropBox] = Data(bytes: &crop, count: MemoryLayout<CGRect>.size) }
    context.beginPDFPage(info as CFDictionary)
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill((crop ?? media).insetBy(dx: 10, dy: 10))
    context.endPDFPage()
    context.closePDF()
    if rotation != 0 {
        let document = PDFKitDocument(url: url)
        document.rotateFirstPage(by: rotation)
    }
}

/// Minimal 16-bit mono PCM WAV, enough for AVFoundation to read and export.
private func writeWAV(_ url: URL, seconds: Double = 0.5, sampleRate: Int = 8000) throws {
    let samples = (0..<Int(seconds * Double(sampleRate))).map { Int16(sin(Double($0) * 2 * .pi * 440 / Double(sampleRate)) * 8000) }
    var data = Data()
    func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let byteCount = samples.count * 2
    data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + byteCount)); data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
    append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); append(UInt32(byteCount))
    samples.forEach { append($0) }
    try data.write(to: url)
}

@Suite struct OutputNamingTests {
    @Test func stepsAsideInsteadOfOverwriting() throws {
        let sandbox = try Sandbox()
        let source = sandbox.url("photo.jpg")
        #expect(OutputNamer.uniqueURL(for: source, extension: "png").lastPathComponent == "photo.png")
        try Data().write(to: sandbox.url("photo.png"))
        #expect(OutputNamer.uniqueURL(for: source, extension: "png").lastPathComponent == "photo 2.png")
    }
}

@Suite struct OfferedActionTests {
    private let hasFFmpeg = CLIToolResolver.executable("ffmpeg") != nil

    @Test func imageTargetsOnlyIncludeWritableFormats() {
        let titles = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/a.jpg")).flatMap(\.leaves).map(\.title)
        #expect(titles.contains("PNG") && titles.contains("AVIF"))
        #expect(titles.contains("WEBP") == hasFFmpeg) // ImageIO can't write WebP; it needs ffmpeg.
    }

    @Test func videoAudioTargetExportsM4A() {
        let actions = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/clip.mov"))
        #expect(actions.first { $0.title == "Audio" }?.kind == .convert("m4a"))
        #expect(actions.contains { $0.title == "WEBM" } == hasFFmpeg)
    }

    @Test func textTargetsSkipTheSourceFormat() {
        #expect(ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/notes.txt")).map(\.title) == ["RTF", "HTML", "PDF"])
    }

    @Test func appInspectionActionsDoNotBatch() {
        #expect(!ConversionRouter.isBatchable(.copyBundleID))
        #expect(ConversionRouter.isBatchable(.convert("png")))
        #expect(ConversionRouter.isBatchable(.pdfPages("png")))
    }
}

@Suite struct ImageConversionTests {
    @Test func rotatedPhotoComesOutUprightWithMetadata() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("photo.jpg")
        writeImage(photo, type: .jpeg, properties: [
            kCGImagePropertyOrientation: 6, // stored sideways; viewers rotate 90°
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:11:30 10:00:00"]
        ])
        for format in ["png", "heic", "avif", "jpeg"] {
            let result = try await ConversionRouter.perform(.convert(format), on: photo)
            let output = try #require(result.outputs.first)
            let info = imageInfo(output)
            #expect(info.width == 20 && info.height == 40, "\(format) should be rotated upright")
            #expect(info.properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1, "\(format) orientation")
            let exif = info.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:11:30 10:00:00", "\(format) keeps capture date")
        }
    }

    @Test func animatedGIFKeepsFramesOnlyForAnimatedTargets() async throws {
        let sandbox = try Sandbox()
        let gif = sandbox.url("anim.gif")
        writeImage(gif, type: .gif, frames: 3)
        let asGIF = try await ConversionRouter.perform(.convert("gif"), on: gif)
        #expect(imageInfo(try #require(asGIF.outputs.first)).frames == 3)
        let asPNG = try await ConversionRouter.perform(.convert("png"), on: gif)
        #expect(imageInfo(try #require(asPNG.outputs.first)).frames == 1)
    }
}

@Suite struct PDFRenderingTests {
    @Test(arguments: [
        (media: CGRect(x: 0, y: 0, width: 612, height: 792), crop: CGRect?.none, rotation: 0, expected: CGSize(width: 1224, height: 1584)),
        (media: CGRect(x: 0, y: 0, width: 1200, height: 2000), crop: CGRect(x: 300, y: 600, width: 400, height: 500), rotation: 0, expected: CGSize(width: 800, height: 1000)),
        (media: CGRect(x: 0, y: 0, width: 612, height: 792), crop: CGRect?.none, rotation: 90, expected: CGSize(width: 1584, height: 1224))
    ])
    func rendersVisibleAreaAtDoubleScale(media: CGRect, crop: CGRect?, rotation: Int, expected: CGSize) throws {
        let sandbox = try Sandbox()
        let url = sandbox.url("page.pdf")
        writePDF(url, media: media, crop: crop, rotation: rotation)
        let page = try #require(CGPDFDocument(url as CFURL)?.page(at: 1))
        let rep = try #require(NSBitmapImageRep(data: try ConversionRouter.renderPNG(page, scale: 2)))
        #expect(CGSize(width: rep.pixelsWide, height: rep.pixelsHigh) == expected)
        // Content fills the frame: the centre is the page's blue fill, the corner is the white margin.
        #expect(rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.blueComponent ?? 0 > 0.9)
        #expect(rep.colorAt(x: 2, y: 2)?.redComponent ?? 0 > 0.99)
    }
}

@Suite struct MediaAndBatchTests {
    @Test func audioExportsNatively() async throws {
        let sandbox = try Sandbox()
        let wav = sandbox.url("tone.wav")
        try writeWAV(wav)
        let result = try await ConversionRouter.perform(.convert("m4a"), on: wav)
        let output = try #require(result.outputs.first)
        #expect(output.pathExtension == "m4a")
        let tracks = try await AVURLAsset(url: output).loadTracks(withMediaType: .audio)
        #expect(tracks.count == 1)
    }

    @Test func batchReportsPartialSuccess() async throws {
        let sandbox = try Sandbox()
        let good = [sandbox.url("a.jpg"), sandbox.url("b.jpg")]
        good.forEach { writeImage($0, type: .jpeg) }
        let broken = sandbox.url("broken.jpg")
        try Data("not an image".utf8).write(to: broken)
        let progress = ProgressLog()
        let result = try await ConversionRouter.performBatch(.convert("png"), on: good + [broken]) { progress.record($0) }
        #expect(result.outputs.count == 2)
        #expect(result.failures == 1)
        #expect(result.message.hasPrefix("2 of 3 done · broken.jpg"))
        #expect(progress.last == 1)
    }

    @Test func batchThrowsWhenEverythingFails() async throws {
        let sandbox = try Sandbox()
        let broken = [sandbox.url("x.jpg"), sandbox.url("y.jpg")]
        try broken.forEach { try Data("nope".utf8).write(to: $0) }
        await #expect(throws: ConversionError.self) {
            _ = try await ConversionRouter.performBatch(.convert("png"), on: broken)
        }
    }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func record(_ value: Double) { lock.withLock { values.append(value) } }
    var last: Double? { lock.withLock { values.last } }
    var count: Int { lock.withLock { values.count } }
    var isNonDecreasing: Bool { lock.withLock { zip(values, values.dropFirst()).allSatisfy { $0 <= $1 } } }
}

import PDFKit
private struct PDFKitDocument {
    let url: URL
    init(url: URL) { self.url = url }
    func rotateFirstPage(by degrees: Int) {
        guard let document = PDFDocument(url: url) else { return }
        document.page(at: 0)?.rotation = degrees
        document.write(to: url)
    }
}

/// Preferences of their own, so no archive format has been used yet and the wheel keeps its default order.
func freshPreferences() -> UserDefaults { UserDefaults(suiteName: "RadialConvertTests-\(UUID().uuidString)")! }

@Suite struct SelectionActionTests {
    private func targets(_ names: [String]) -> [WheelAction] {
        ArchiveTools.$preferences.withValue(freshPreferences()) { ConversionRouter.targets(for: names.map { URL(fileURLWithPath: "/tmp/\($0)") }) }
    }
    private func titles(_ names: [String]) -> [String] { targets(names).map(\.title) }
    private let archiveLeaves = ArchiveTools.availableFormats.map { $0.uppercased() }
    /// Every runnable action, with groups opened.
    private func leafTitles(_ names: [String]) -> [String] { targets(names).flatMap(\.leaves).map(\.title) }

    @Test func sameTypeSelectionKeepsAllActions() {
        #expect(leafTitles(["a.jpg", "b.jpg"]) == ["Combine PDF"] + leafTitles(["a.jpg"]).dropLast(archiveLeaves.count) + archiveLeaves)
    }

    @Test func mixedSelectionOffersOnlySharedActions() {
        #expect(titles(["notes.txt", "letter.rtf"]) == ["HTML", "PDF", "Archive All"])
        #expect(leafTitles(["photo.png", "photo.jpg"]).contains("HEIC"))
        #expect(titles(["photo.jpg", "doc.pdf"]) == ["Combine PDF", "Extract Text", "Archive All"]) // works on both
        // Video to GIF needs ffmpeg; with it, the image Convert group keeps only GIF.
        if CLIToolResolver.executable("ffmpeg") != nil {
            #expect(leafTitles(["photo.jpg", "clip.mp4"]) == ["GIF"] + archiveLeaves)
            #expect(titles(["photo.jpg", "clip.mp4"]) == ["Convert", "Archive All"])
        } else {
            #expect(titles(["photo.jpg", "clip.mp4"]) == ["Archive All"])
        }
        #expect(titles(["song.mp3", "photo.jpg"]) == ["Archive All"]) // nothing else in common, but anything can be archived
    }

    @Test func singleBundleAppActionsNeedASingleSelection() {
        #expect(titles(["A.app"]).contains("Copy Bundle ID"))
        #expect(!titles(["A.app", "B.app"]).contains("Copy Bundle ID"))
        #expect(titles(["A.app", "B.app"]) == ["Extract Icon", "Archive All"])
    }
}

@Suite struct WheelPlacementTests {
    private let size = CGSize(width: 310, height: 310)
    private let screen = CGRect(x: 0, y: 80, width: 1440, height: 795) // visible frame below the menu bar, above the Dock

    @Test func centersOnThePointerAwayFromEdges() {
        #expect(RadialPanelController.wheelOrigin(centeredAt: CGPoint(x: 700, y: 400), size: size, within: screen) == CGPoint(x: 545, y: 245))
    }

    @Test(arguments: [
        (CGPoint(x: 5, y: 400), CGPoint(x: 0, y: 245)),          // left edge
        (CGPoint(x: 1435, y: 400), CGPoint(x: 1130, y: 245)),    // right edge
        (CGPoint(x: 700, y: 870), CGPoint(x: 545, y: 565)),      // under the menu bar
        (CGPoint(x: 700, y: 20), CGPoint(x: 545, y: 80)),        // over the Dock
        (CGPoint(x: 1439, y: 874), CGPoint(x: 1130, y: 565))     // top-right corner
    ])
    func staysInsideTheVisibleFrame(pointer: CGPoint, expected: CGPoint) {
        #expect(RadialPanelController.wheelOrigin(centeredAt: pointer, size: size, within: screen) == expected)
    }

    @Test func multiDisplayCoordinatesAreRespected() {
        let leftScreen = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        #expect(RadialPanelController.wheelOrigin(centeredAt: CGPoint(x: -1915, y: 540), size: size, within: leftScreen) == CGPoint(x: -1920, y: 385))
    }
}

@Suite struct ToolErrorTests {
    @Test func summarizesTheLastMeaningfulLines() {
        #expect(ConversionRouter.failureSummary(tool: "ffmpeg", output: "") == "ffmpeg failed")
        #expect(ConversionRouter.failureSummary(tool: "ffmpeg", output: "a\n\n  b  \nc\nd\n") == "ffmpeg: b · c · d")
    }

    @Test(.enabled(if: CLIToolResolver.executable("ffmpeg") != nil, "needs ffmpeg"))
    func ffmpegFailureShowsItsOwnReason() async throws {
        let sandbox = try Sandbox()
        let broken = sandbox.url("broken.mkv") // AVFoundation can't read MKV, so this goes to ffmpeg.
        try Data("not a video".utf8).write(to: broken)
        do {
            _ = try await ConversionRouter.perform(.convert("mp4"), on: broken)
            Issue.record("Expected the conversion to fail")
        } catch {
            #expect(error.localizedDescription.hasPrefix("ffmpeg: "))
            #expect(error.localizedDescription.contains("Invalid data"))
        }
        #expect(!FileManager.default.fileExists(atPath: sandbox.url("broken.mp4").path), "partial output removed")
    }
}

@Suite struct SVGTests {
    private func writeSVG(_ url: URL, width: Int = 120, height: Int = 60) throws {
        try Data("""
        <svg xmlns="http://www.w3.org/2000/svg" width="\(width)" height="\(height)" viewBox="0 0 120 60">\
        <circle cx="60" cy="30" r="25" fill="#ff0000"/></svg>
        """.utf8).write(to: url)
    }

    @Test func offersRasterFormatsAndVectorPDF() {
        let titles = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/logo.svg")).map(\.title)
        #expect(titles.contains("PNG") && titles.contains("PDF"))
        #expect(!titles.contains("WEBP"))
    }

    @Test func smallSVGRastersCrisplyWithTransparency() async throws {
        let sandbox = try Sandbox()
        let svg = sandbox.url("logo.svg")
        try writeSVG(svg)
        let result = try await ConversionRouter.perform(.convert("png"), on: svg)
        let output = try #require(result.outputs.first)
        let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: output)))
        #expect(rep.pixelsWide == 1024 && rep.pixelsHigh == 512) // longest side scaled up to 1024
        #expect((rep.colorAt(x: 512, y: 256)?.redComponent ?? 0) > 0.95) // circle centre
        #expect((rep.colorAt(x: 2, y: 2)?.alphaComponent ?? 1) < 0.01)   // transparent background
    }

    @Test func jpegGetsAWhiteBackground() async throws {
        let sandbox = try Sandbox()
        let svg = sandbox.url("logo.svg")
        try writeSVG(svg)
        let result = try await ConversionRouter.perform(.convert("jpeg"), on: svg)
        let output = try #require(result.outputs.first)
        let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: output)))
        let corner = try #require(rep.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        #expect(corner.redComponent > 0.97 && corner.greenComponent > 0.97 && corner.blueComponent > 0.97)
    }

    @Test func pdfStaysVector() async throws {
        let sandbox = try Sandbox()
        let svg = sandbox.url("logo.svg")
        try writeSVG(svg)
        let result = try await ConversionRouter.perform(.convert("pdf"), on: svg)
        let output = try #require(result.outputs.first)
        let page = try #require(CGPDFDocument(output as CFURL)?.page(at: 1))
        #expect(page.getBoxRect(.mediaBox).size == CGSize(width: 120, height: 60))
        // A vector page has no image XObjects in its resources.
        var resources: CGPDFDictionaryRef?
        var xObjects: CGPDFDictionaryRef?
        if let dictionary = page.dictionary, CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
            _ = CGPDFDictionaryGetDictionary(resources, "XObject", &xObjects)
        }
        var imageCount = 0
        if let xObjects {
            CGPDFDictionaryApplyBlock(xObjects, { _, object, _ in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) {
                    var subtype: UnsafePointer<Int8>?
                    if CGPDFDictionaryGetName(dict, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" { imageCount += 1 }
                }
                return true
            }, nil)
        }
        #expect(imageCount == 0)
    }
}

@Suite struct OutputLocationTests {
    @Test func writesBesideTheSourceWhenPossible() throws {
        let sandbox = try Sandbox()
        #expect(OutputNamer.outputFolder(for: sandbox.url("a.jpg")).standardizedFileURL == sandbox.folder.standardizedFileURL)
    }

    @Test func fallsBackWhenTheSourceFolderIsReadOnly() throws {
        let sandbox = try Sandbox()
        let locked = sandbox.url("locked")
        let fallback = sandbox.url("fallback")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(OutputNamer.outputFolder(for: locked.appendingPathComponent("a.jpg"), fallback: fallback) == fallback)
    }

    @Test func messageSaysWhereAFallbackFileWent() {
        let result = ConversionResult.saved(URL(fileURLWithPath: "/Users/me/Downloads/a.png"), source: URL(fileURLWithPath: "/Volumes/Disk/a.jpg"))
        #expect(result.message == "Saved a.png in Downloads (source folder is read-only)")
        #expect(ConversionResult.saved(URL(fileURLWithPath: "/tmp/a.png"), source: URL(fileURLWithPath: "/tmp/a.jpg")).message == "Saved a.png")
    }
}

@Suite struct MarkdownTests {
    private let sample = """
    # Title

    Hello **bold**, *italic* and [a link](https://example.com).

    - one
    - two

    1. first
    2. second

    ```
    let x = 1
    ```
    """

    @Test func keepsBlockStructure() throws {
        let rendered = try MarkdownRenderer.render(sample)
        #expect(MarkdownRenderer.plainText(of: rendered) == "Title\nHello bold, italic and a link.\n• one\n• two\n1. first\n2. second\nlet x = 1\n")
    }

    @Test func stylesHeadingsEmphasisLinksAndCode() throws {
        let rendered = try MarkdownRenderer.render(sample)
        let text = rendered.string as NSString
        func font(_ word: String) -> NSFont? { rendered.attribute(.font, at: text.range(of: word).location, effectiveRange: nil) as? NSFont }
        #expect((font("Title")?.pointSize ?? 0) > 20)
        #expect(font("Title")?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font("bold")?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font("italic")?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect(font("let x")?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        #expect(rendered.attribute(.link, at: text.range(of: "a link").location, effectiveRange: nil) != nil)
    }

    @Test func markdownToHTMLAndPlainText() async throws {
        let sandbox = try Sandbox()
        let md = sandbox.url("notes.md")
        try Data(sample.utf8).write(to: md)
        let html = try String(contentsOf: try #require(try await ConversionRouter.perform(.convert("html"), on: md).outputs.first), encoding: .utf8)
        #expect(html.contains("•") && html.contains("one") && html.contains("https://example.com") && !html.contains("**"))
        let txt = try String(contentsOf: try #require(try await ConversionRouter.perform(.convert("txt"), on: md).outputs.first), encoding: .utf8)
        #expect(txt.hasPrefix("Title\nHello bold") && txt.contains("\n• one\n") && !txt.contains("#"))
    }
}

/// Block-level Markdown: headings, lists, quotes, code, dividers, tables, images and line breaks.
@Suite struct MarkdownBlockTests {
    private func style(_ rendered: NSAttributedString, at word: String) -> NSParagraphStyle? {
        let location = (rendered.string as NSString).range(of: word).location
        return rendered.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
    }

    private func font(_ rendered: NSAttributedString, at word: String) -> NSFont? {
        rendered.attribute(.font, at: (rendered.string as NSString).range(of: word).location, effectiveRange: nil) as? NSFont
    }

    @Test func headingsShrinkByLevelAndKeepWithTheirText() throws {
        let rendered = try MarkdownRenderer.render("Setext One\n===\n\nSetext Two\n---\n\n# H1\n## H2\n### H3\n#### H4\n##### H5\n###### H6\n\nBody text")
        let sizes = ["H1", "H2", "H3", "H4", "H5", "H6"].map { font(rendered, at: $0)?.pointSize ?? 0 }
        #expect(sizes == sizes.sorted(by: >) && Set(sizes).count == 6)
        #expect(font(rendered, at: "Setext One")?.pointSize == sizes[0] && font(rendered, at: "Setext Two")?.pointSize == sizes[1])
        #expect(sizes[5] < font(rendered, at: "Body")!.pointSize * 1.0 + 0.01)
        let text = rendered.string as NSString
        #expect(rendered.attribute(.keepWithNext, at: text.range(of: "H3").location, effectiveRange: nil) != nil)
        #expect(rendered.attribute(.keepWithNext, at: text.range(of: "Body").location, effectiveRange: nil) == nil)
        // Levels 1 and 2 are underlined with a rule.
        let underline = try #require(style(rendered, at: "H2")?.textBlocks.last)
        #expect(underline.width(for: .border, edge: .maxY) > 0)
        #expect(style(rendered, at: "H3")?.textBlocks.isEmpty == true)
    }

    @Test func nestedOrderedAndTaskLists() throws {
        let markdown = """
        1. first
        2. second
           - inner
             - deepest
        3. third

        - [ ] open task
        - [x] done task

        - item

          second paragraph
        """
        let rendered = try MarkdownRenderer.render(markdown)
        let plain = MarkdownRenderer.plainText(of: rendered)
        #expect(plain.contains("1. first\n2. second\n    • inner\n        ◦ deepest\n3. third\n"))
        #expect(plain.contains("☐ open task\n☑ done task\n") && !plain.contains("[ ]") && !plain.contains("[x]"))
        // Deeper levels indent further; the marker hangs in the indent.
        let outer = try #require(style(rendered, at: "first")), inner = try #require(style(rendered, at: "inner"))
        #expect(inner.headIndent > outer.headIndent && outer.firstLineHeadIndent < outer.headIndent)
        // A later paragraph of an item has no marker of its own but lines up with the item's text.
        let item = try #require(style(rendered, at: "item")), continuation = try #require(style(rendered, at: "second paragraph"))
        #expect(plain.contains("\nsecond paragraph") && continuation.firstLineHeadIndent == item.headIndent)
    }

    @Test func quotesAndCodeBlocksAreBoxes() throws {
        let rendered = try MarkdownRenderer.render("> outer quote\n>\n> > inner quote\n\n```swift\nlet a = 1\nlet b = 2\n```\n\n    indented code")
        let outer = try #require(style(rendered, at: "outer")?.textBlocks)
        let inner = try #require(style(rendered, at: "inner")?.textBlocks)
        #expect(outer.count == 1 && inner.count == 2 && inner.first === outer.first)
        #expect(outer[0].width(for: .border, edge: .minX) > 0)
        // Every line of a code block shares one box, drawn with a background and full width.
        let first = try #require(style(rendered, at: "let a")?.textBlocks.last)
        let second = try #require(style(rendered, at: "let b")?.textBlocks.last)
        #expect(first === second && first.backgroundColor != nil && first.contentWidthValueType == .percentageValueType)
        #expect(font(rendered, at: "let a")?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
        #expect(style(rendered, at: "indented code")?.textBlocks.last?.backgroundColor != nil)
        #expect(MarkdownRenderer.plainText(of: rendered).contains("let a = 1\nlet b = 2\n"))
    }

    @Test func thematicBreakIsARule() throws {
        let rendered = try MarkdownRenderer.render("above\n\n---\n\nbelow")
        let rule = try #require(style(rendered, at: "⸻")?.textBlocks.last)
        #expect(rule.width(for: .border, edge: .maxY) > 0 && rule.width(for: .border, edge: .minY) == 0)
        #expect(MarkdownRenderer.plainText(of: rendered) == "above\n⸻\nbelow\n")
    }

    @Test func tablesKeepHeaderAlignmentAndEmptyCells() throws {
        let markdown = """
        | Left | Center | Right |
        |:-----|:------:|------:|
        | a    |        | 1     |
        | b    | middle | 22    |
        """
        let rendered = try MarkdownRenderer.render(markdown)
        var cells: [NSTextTableBlock] = []
        rendered.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
            if let cell = (value as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock, !cells.contains(where: { $0 === cell }) { cells.append(cell) }
        }
        #expect(cells.count == 9 && cells.allSatisfy { $0.table === cells[0].table } && cells[0].table.numberOfColumns == 3)
        #expect(cells.map(\.startingRow) == [0, 0, 0, 1, 1, 1, 2, 2, 2] && cells.map(\.startingColumn) == [0, 1, 2, 0, 1, 2, 0, 1, 2])
        #expect(font(rendered, at: "Left")?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        #expect(font(rendered, at: "middle")?.fontDescriptor.symbolicTraits.contains(.bold) == false)
        #expect(style(rendered, at: "middle")?.alignment == .center && style(rendered, at: "22")?.alignment == .right)
        #expect(style(rendered, at: "Left")?.alignment == .natural)
        #expect(cells[0].backgroundColor != nil && cells.allSatisfy { $0.width(for: .border, edge: .minY) > 0 })
        #expect(MarkdownRenderer.plainText(of: rendered) == "Left\tCenter\tRight\na\t\t1\nb\tmiddle\t22\n")
    }

    @Test func tableColumnsFitTheirContent() {
        // Everything fits: natural widths.
        #expect(MarkdownRenderer.columnWidths(natural: [50, 100], minimum: [20, 40], available: 400) == [50, 100])
        // Too wide: each keeps its longest word and the rest is shared by how much more it wants.
        let shared = MarkdownRenderer.columnWidths(natural: [60, 400], minimum: [60, 50], available: 300)
        #expect(shared[0] == 60 && abs(shared.reduce(0, +) - 300) < 0.01)
        // Even the longest words don't fit: scaled down to the space there is.
        let squeezed = MarkdownRenderer.columnWidths(natural: [300, 300], minimum: [200, 200], available: 100)
        #expect(squeezed == [50, 50])
    }

    @Test func localImagesEmbedAndRemoteOnesShowTheirDescription() throws {
        let sandbox = try Sandbox()
        writeImage(sandbox.url("wide.png"), type: .png, size: CGSize(width: 2000, height: 500))
        let rendered = try MarkdownRenderer.render("![Wide](wide.png)\n\n![Remote logo](https://example.com/logo.png)", baseURL: sandbox.folder)
        let attachments = NSMutableArray()
        rendered.enumerateAttribute(.attachment, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in if let value { attachments.add(value) } }
        let image = try #require(attachments.firstObject as? NSTextAttachment)
        #expect(attachments.count == 1 && image.bounds.width <= PDFBuilder.textContentSize.width && image.bounds.width > 100)
        #expect(abs(image.bounds.width / image.bounds.height - 4) < 0.01)
        #expect(rendered.string.contains("Remote logo") && font(rendered, at: "Remote logo")?.fontDescriptor.symbolicTraits.contains(.italic) == true)
        #expect(!MarkdownRenderer.plainText(of: rendered).contains("\u{FFFC}"))
    }

    @Test func hardBreaksStayInTheParagraph() throws {
        let rendered = try MarkdownRenderer.render("first line  \nsecond line\nsoft continued")
        #expect(rendered.string == "first line\u{2028}second line soft continued\n")
        #expect(MarkdownRenderer.plainText(of: rendered) == "first line\nsecond line soft continued\n")
    }
}

/// Markdown laid out on PDF pages.
@Suite struct MarkdownPDFTests {
    private func pdf(_ markdown: String) async throws -> PDFDocument {
        let sandbox = try Sandbox()
        let md = sandbox.url("doc.md")
        try Data(markdown.utf8).write(to: md)
        let url = try #require(try await ConversionRouter.perform(.convert("pdf"), on: md).outputs.first)
        return try #require(PDFDocument(url: url))
    }

    private func pageTexts(_ document: PDFDocument) -> [String] {
        (0..<document.pageCount).map { document.page(at: $0)?.string ?? "" }
    }

    /// TextKit's own multi-page layout never finished on boxes crossing a page; these must complete.
    @Test func codeBlocksAndQuotesCrossPages() async throws {
        let filler = (1...30).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let code = "```\n" + (1...150).map { "line \($0)" }.joined(separator: "\n") + "\n```"
        let quote = (1...60).map { "> quoted \($0)\n>" }.joined(separator: "\n")
        let document = try await pdf(filler + "\n\n" + code + "\n\n" + quote + "\n\nThe end.")
        let pages = pageTexts(document)
        #expect(document.pageCount >= 4)
        #expect(pages.first?.contains("Paragraph 1.") == true && pages.last?.contains("The end.") == true)
        // Each code line appears exactly once: nothing lost or repeated between pages.
        for number in [1, 75, 150] {
            #expect(pages.filter { $0.contains("line \(number)\n") || $0.hasSuffix("line \(number)") }.count == 1)
        }
    }

    @Test func tableRowsAreNeverSplitAndPagesAreNumbered() async throws {
        let rows = (1...80).map { "| Row \($0) | Value \($0) |" }.joined(separator: "\n")
        let document = try await pdf("| Name | Value |\n|---|---|\n" + rows)
        let pages = pageTexts(document)
        #expect(document.pageCount > 1)
        for row in 1...80 {
            #expect(pages.filter { $0.contains("Row \(row)\n") || $0.contains("Row \(row) ") || $0.contains("Row \(row)\t") }.count >= 1)
            #expect(pages.contains { $0.contains("Row \(row)") && $0.contains("Value \(row)") })
        }
        for (index, text) in pages.enumerated() { #expect(text.contains("\(index + 1) / \(pages.count)")) }
    }

    @Test func headingsAreNotLeftAtTheFootOfAPage() async throws {
        let sections = (1...40).map { "## Section \($0)\n\n" + (1...($0 % 4 + 1)).map { "Body \($0) of a section." }.joined(separator: "\n\n") }
        let document = try await pdf(sections.joined(separator: "\n\n"))
        #expect(document.pageCount > 2)
        for index in 0..<document.pageCount - 1 {
            let lines = (document.page(at: index)?.string ?? "").split(separator: "\n").map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.contains(" / ") }
            #expect(lines.last?.hasPrefix("Section") == false, "page \(index + 1) ends with \(lines.last ?? "")")
        }
    }

    @Test func linksAreClickable() async throws {
        let document = try await pdf("Read [the docs](https://example.com/docs) today.")
        let urls = document.page(at: 0)?.annotations.compactMap { $0.url?.absoluteString } ?? []
        #expect(urls.contains("https://example.com/docs"))
    }
}

@Suite struct PDFCompressionTests {
    /// A PDF holding one large photo-like image: lots to gain from JPEG at screen resolution.
    private func writeImageHeavyPDF(_ url: URL) throws {
        let side = 2400
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        // Smooth gradients and soft overlapping shapes, like a photo or scan (sharp pixel noise
        // would compress better losslessly, and the compressor rightly refuses to keep a bigger file).
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
        for index in 0..<200 {
            context.setFillColor(CGColor(red: Double(index % 7) / 7, green: 0.5, blue: Double(index % 3) / 3, alpha: 0.5))
            context.fillEllipse(in: CGRect(x: (index * 37) % side, y: (index * 91) % side, width: 150, height: 150))
        }
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 612)
        let pdf = CGContext(url as CFURL, mediaBox: &mediaBox, nil)!
        pdf.beginPDFPage(nil)
        pdf.draw(context.makeImage()!, in: mediaBox)
        pdf.endPDFPage()
        pdf.closePDF()
    }

    @Test func shrinksImageHeavyPDFs() async throws {
        let sandbox = try Sandbox()
        let source = sandbox.url("scan.pdf")
        try writeImageHeavyPDF(source)
        let result = try await ConversionRouter.perform(.compressPDF, on: source)
        let output = try #require(result.outputs.first)
        let before = try #require(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let after = try #require(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after < before / 2)
        #expect(PDFKitPageCount(output) == 1)
        #expect(result.message.contains("smaller"))
    }

    @Test func leavesAlreadySmallPDFsAlone() async throws {
        let sandbox = try Sandbox()
        let source = sandbox.url("text.pdf")
        writePDF(source, media: CGRect(x: 0, y: 0, width: 200, height: 200))
        let result = try await ConversionRouter.perform(.compressPDF, on: source)
        #expect(result.outputs.isEmpty)
        #expect(result.message.contains("already as small"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path) == ["text.pdf"])
    }
}

private func PDFKitPageCount(_ url: URL) -> Int { PDFDocument(url: url)?.pageCount ?? 0 }

@Suite struct ResizeAndQualityTests {
    @Test func imageWheelOffersSameFormatEdits() {
        let jpg = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/a.jpg")).flatMap(\.leaves).map(\.kind)
        #expect(jpg.contains(.resize(.half)) && jpg.contains(.resize(.fit(2048))) && jpg.contains(.compressImage))
        let png = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/a.png")).flatMap(\.leaves).map(\.kind)
        #expect(png.contains(.resize(.half)) && !png.contains(.compressImage)) // PNG is lossless: nothing to trade
    }

    @Test func halfSizeBakesRotationAndKeepsFormat() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("photo.jpg")
        writeImage(photo, type: .jpeg, size: CGSize(width: 400, height: 200), properties: [kCGImagePropertyOrientation: 6])
        let result = try await ConversionRouter.perform(.resize(.half), on: photo)
        let output = try #require(result.outputs.first)
        #expect(output.lastPathComponent == "photo-half.jpg")
        let info = imageInfo(output)
        #expect(info.width == 100 && info.height == 200)
        #expect(info.properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
    }

    @Test func fitNeverUpscales() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("small.png")
        writeImage(photo, type: .png)
        let result = try await ConversionRouter.perform(.resize(.fit(2048)), on: photo)
        #expect(result.outputs.isEmpty && result.message.contains("already fits"))
    }

    @Test func resizingAGIFKeepsEveryFrame() async throws {
        let sandbox = try Sandbox()
        let gif = sandbox.url("anim.gif")
        writeImage(gif, type: .gif, size: CGSize(width: 200, height: 100), frames: 4)
        let output = try #require(try await ConversionRouter.perform(.resize(.half), on: gif).outputs.first)
        let info = imageInfo(output)
        #expect(info.frames == 4 && info.width == 100 && info.height == 50)
    }

    @Test func compressShrinksAHighQualityJPEG() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("photo.jpg")
        let side = 1200
        let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                  colors: [CGColor(red: 1, green: 0.5, blue: 0, alpha: 1), CGColor(red: 0, green: 0.3, blue: 1, alpha: 1)] as CFArray, locations: nil)!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
        for index in 0..<120 {
            context.setFillColor(CGColor(red: Double(index % 5) / 5, green: 0.6, blue: Double(index % 4) / 4, alpha: 0.6))
            context.fillEllipse(in: CGRect(x: (index * 53) % side, y: (index * 97) % side, width: 90, height: 90))
        }
        let destination = CGImageDestinationCreateWithURL(photo as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let result = try await ConversionRouter.perform(.compressImage, on: photo)
        let output = try #require(result.outputs.first)
        let before = try #require(try photo.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let after = try #require(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after < before)
        #expect(output.lastPathComponent == "photo-compressed.jpg")
    }

    @Test(.enabled(if: CLIToolResolver.executable("ffmpeg") != nil, "needs ffmpeg"))
    func videoToGIFUsesAPaletteAndCapsTheSize() async throws {
        let sandbox = try Sandbox()
        let clip = sandbox.url("clip.mp4")
        let ffmpeg = try #require(CLIToolResolver.executable("ffmpeg"))
        let maker = Process()
        maker.executableURL = ffmpeg
        maker.arguments = ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=1280x720:rate=30:duration=1", "-pix_fmt", "yuv420p", clip.path]
        try maker.run(); maker.waitUntilExit()
        #expect(maker.terminationStatus == 0)
        let output = try #require(try await ConversionRouter.perform(.convert("gif"), on: clip).outputs.first)
        let info = imageInfo(output)
        #expect(info.width == 640 && info.height == 360) // scaled down to 640 wide
        #expect(info.frames >= 10 && info.frames <= 13)  // ~12 fps for one second
    }
}

@Suite struct VisionTests {
    /// Black text on white, rendered to pixels (no text layer).
    private func textImage(_ lines: [String]) -> CGImage {
        let width = 900, height = 140 * lines.count + 40
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: CGPoint(x: 40, y: height - 140 * (index + 1)), withAttributes: [.font: NSFont.systemFont(ofSize: 64)])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    @Test func imageWheelOffersTextAndCutout() {
        let kinds = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/a.heic")).map(\.kind)
        #expect(kinds.contains(.extractText) && kinds.contains(.removeBackground))
    }

    @Test func extractsTextFromAnImage() async throws {
        let sandbox = try Sandbox()
        let url = sandbox.url("sign.png")
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, textImage(["Hello Radial", "Second line 42"]), nil)
        #expect(CGImageDestinationFinalize(destination))
        let output = try #require(try await ConversionRouter.perform(.extractText, on: url).outputs.first)
        #expect(try String(contentsOf: output, encoding: .utf8) == "Hello Radial\nSecond line 42")
    }

    @Test func scannedPDFPagesFallBackToRecognition() async throws {
        let sandbox = try Sandbox()
        let url = sandbox.url("scan.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 900, height: 320)
        let pdf = CGContext(url as CFURL, mediaBox: &mediaBox, nil)!
        pdf.beginPDFPage(nil)
        pdf.draw(textImage(["Scanned page", "Invoice 1234"]), in: mediaBox)
        pdf.endPDFPage()
        pdf.closePDF()
        #expect(PDFDocument(url: url)?.page(at: 0)?.string?.isEmpty ?? true) // really no text layer
        let output = try #require(try await ConversionRouter.perform(.extractText, on: url).outputs.first)
        let text = try String(contentsOf: output, encoding: .utf8)
        #expect(text.contains("Scanned page") && text.contains("Invoice 1234"))
    }

    @Test func removesTheBackgroundAroundASubject() async throws {
        let sandbox = try Sandbox()
        let url = sandbox.url("ball.jpg")
        let context = CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.85, green: 0.9, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 600, height: 600))
        context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); context.fillEllipse(in: CGRect(x: 180, y: 180, width: 240, height: 240))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        let output = try #require(try await ConversionRouter.perform(.removeBackground, on: url).outputs.first)
        #expect(output.lastPathComponent == "ball-cutout.png")
        let rep = try #require(NSBitmapImageRep(data: try Data(contentsOf: output)))
        #expect((rep.colorAt(x: 300, y: 300)?.alphaComponent ?? 0) > 0.9) // subject kept
        #expect((rep.colorAt(x: 5, y: 5)?.alphaComponent ?? 1) < 0.1)     // background removed
    }

    @Test func reportsWhenThereIsNoSubject() async throws {
        let sandbox = try Sandbox()
        let url = sandbox.url("blank.png")
        writeImage(url, type: .png, size: CGSize(width: 300, height: 300))
        let result = try await ConversionRouter.perform(.removeBackground, on: url)
        #expect(result.outputs.isEmpty && result.message.hasPrefix("No subject found"))
    }
}

@Suite struct WheelGeometryTests {
    private let geometry = WheelGeometry()

    @Test(arguments: 1...8)
    func everySlotCenterHitsItsOwnSlice(count: Int) {
        for index in 0..<count {
            #expect(geometry.sector(at: geometry.slotCenter(index, count: count), count: count) == index)
        }
    }

    @Test func firstSliceIsAtTheTopAndOrderIsClockwise() {
        let top = geometry.slotCenter(0, count: 4), right = geometry.slotCenter(1, count: 4)
        #expect(abs(top.x - 155) < 0.001 && top.y < 155)
        #expect(right.x > 155 && abs(right.y - 155) < 0.001) // y grows downward, so clockwise goes right next
    }

    @Test func centerAndOutsideAreNotSlices() {
        #expect(geometry.sector(at: geometry.center, count: 8) == nil)                     // Close button
        #expect(geometry.sector(at: CGPoint(x: 155, y: 155 - 47), count: 8) == nil)        // just inside the button
        #expect(geometry.sector(at: CGPoint(x: 155, y: 155 - 48), count: 8) == 0)          // just outside it
        #expect(geometry.sector(at: CGPoint(x: 155, y: -1), count: 8) == nil)              // past the rim
        #expect(geometry.sector(at: CGPoint(x: 5, y: 5), count: 8) == nil)                 // square corner, outside the circle
        #expect(geometry.sector(at: CGPoint(x: 155, y: 50), count: 0) == nil)
    }

    @Test func sectorBoundariesSplitHalfwayBetweenSlots() {
        // With 4 slices, top and right meet at 45°. Just either side of that line belongs to each.
        let radius: CGFloat = 100
        func point(degreesClockwiseFromTop degrees: Double) -> CGPoint {
            let angle = degrees * .pi / 180 - .pi / 2
            return CGPoint(x: 155 + cos(angle) * radius, y: 155 + sin(angle) * radius)
        }
        #expect(geometry.sector(at: point(degreesClockwiseFromTop: 44), count: 4) == 0)
        #expect(geometry.sector(at: point(degreesClockwiseFromTop: 46), count: 4) == 1)
        #expect(geometry.sector(at: point(degreesClockwiseFromTop: 359), count: 4) == 0)   // wraps past the top
    }

    @Test func globalPointsMapIntoTheWheelWindow() {
        // Wheel window at AppKit (100, 200), 310 tall, on a 1000-pt-tall primary display:
        // its top edge sits at CG y = 1000 - 510 = 490.
        let frame = CGRect(x: 100, y: 200, width: 310, height: 310)
        #expect(WheelGeometry.localPoint(CGPoint(x: 100, y: 490), panelFrame: frame, primaryScreenHeight: 1000) == .zero)
        #expect(WheelGeometry.localPoint(CGPoint(x: 255, y: 645), panelFrame: frame, primaryScreenHeight: 1000) == CGPoint(x: 155, y: 155))
    }
}

private let hasFFmpeg = CLIToolResolver.executable("ffmpeg") != nil

/// Makes a test video with ffmpeg's built-in test pattern (fast to encode as H.264).
private func makeClip(_ url: URL, seconds: Int, size: String = "640x480") throws {
    let maker = Process()
    maker.executableURL = CLIToolResolver.executable("ffmpeg")
    maker.arguments = ["-loglevel", "error", "-f", "lavfi", "-i", "testsrc=size=\(size):rate=30:duration=\(seconds)",
                       "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", url.path]
    try maker.run(); maker.waitUntilExit()
    precondition(maker.terminationStatus == 0, "ffmpeg couldn't make the test clip")
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<ConversionResult, Error>?
    func set(_ task: Task<ConversionResult, Error>) { lock.withLock { self.task = task } }
    func cancel() { lock.withLock { task }?.cancel() }
}

@Suite struct CancellationAndProgressTests {
    @Test func parsesFFmpegProgressLines() {
        #expect(ConversionRouter.ffmpegProgress("out_time_us=1500000", duration: 3) == 0.5)
        #expect(ConversionRouter.ffmpegProgress("out_time_us=9000000", duration: 3) == 1)   // clamped
        #expect(ConversionRouter.ffmpegProgress("out_time_us=-50", duration: 3) == 0)       // clamped
        #expect(ConversionRouter.ffmpegProgress("frame=12", duration: 3) == nil)
        #expect(ConversionRouter.ffmpegProgress("out_time_us=N/A", duration: 3) == nil)
    }

    @Test func cancellingABatchStopsItAndThrows() async throws {
        let sandbox = try Sandbox()
        let photos = (0..<40).map { sandbox.url("p\($0).jpg") }
        photos.forEach { writeImage($0, type: .jpeg, size: CGSize(width: 600, height: 400)) }
        let box = TaskBox()
        let task = Task { try await ConversionRouter.performBatch(.convert("png"), on: photos) { _ in box.cancel() } }
        box.set(task)
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        let written = try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).filter { $0.hasSuffix(".png") }
        #expect(written.count < photos.count) // stopped early
    }

    @Test(.enabled(if: hasFFmpeg, "needs ffmpeg"))
    func ffmpegReportsRealProgress() async throws {
        let sandbox = try Sandbox()
        let clip = sandbox.url("clip.mp4")
        try makeClip(clip, seconds: 3)
        let log = ProgressLog()
        let result = try await ConversionRouter.perform(.convert("webm"), on: clip) { log.record($0) }
        #expect(result.outputs.first?.pathExtension == "webm")
        #expect(log.count >= 2)                        // several updates, not just the end
        #expect(log.isNonDecreasing && (log.last ?? 0) > 0.9)
    }

    @Test(.enabled(if: hasFFmpeg, "needs ffmpeg"))
    func cancellingFFmpegStopsItAndRemovesThePartialFile() async throws {
        let sandbox = try Sandbox()
        let clip = sandbox.url("long.mp4")
        try makeClip(clip, seconds: 30)
        let box = TaskBox()
        // Cancel as soon as ffmpeg reports any progress: the WebM encode is far from done by then.
        let task = Task { try await ConversionRouter.perform(.convert("webm"), on: clip) { _ in box.cancel() } }
        box.set(task)
        let started = Date()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(Date().timeIntervalSince(started) < 20)
        #expect(!FileManager.default.fileExists(atPath: sandbox.url("long.webm").path))
    }
}

@Suite struct ShortcutTests {
    @Test func matchesExactlyTheChosenModifiers() {
        let shortcut = ShortcutModifiers.controlCommand
        #expect(shortcut.matches([.maskControl, .maskCommand]))
        #expect(shortcut.matches([.maskControl, .maskCommand, .maskAlphaShift]))   // Caps Lock doesn't matter
        #expect(!shortcut.matches([.maskControl, .maskCommand, .maskAlternate]))   // ⌃⌥⌘ is a different shortcut
        #expect(!shortcut.matches([.maskCommand]))
        #expect(ShortcutModifiers.optionCommand.matches([.maskAlternate, .maskCommand]))
    }
}

/// Where the red marker sits in an image, relative to the non-white content: (x, y) in 0...1, y from the top.
private func redMarker(in image: CGImage) -> (center: CGPoint, landscape: Bool)? {
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
        guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard drawn else { return nil }
    var minX = width, minY = height, maxX = 0, maxY = 0
    var redX = 0.0, redY = 0.0, redCount = 0.0
    for y in 0..<height {
        for x in 0..<width {
            let i = (y * width + x) * 4
            let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
            if r < 235 || g < 235 || b < 235 { minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) }
            if r > 170, g < 100, b < 100 { redX += Double(x); redY += Double(y); redCount += 1 }
        }
    }
    guard redCount > 0, maxX > minX, maxY > minY else { return nil }
    let w = Double(maxX - minX), h = Double(maxY - minY)
    return (CGPoint(x: (redX / redCount - Double(minX)) / w, y: (redY / redCount - Double(minY)) / h), w > h)
}

@Suite struct PDFMakingTests {
    /// A 200×100 stored image, blue with a red square in its stored top-left corner, saved with an EXIF orientation.
    private func writeMarkedJPEG(_ url: URL, orientation: Int, size: CGSize = CGSize(width: 200, height: 100), quality: Double = 0.9) {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.9, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: size.height * 0.6, width: size.width * 0.25, height: size.height * 0.4)) // stored top-left
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation,
                                                                       kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
    }

    private func firstPage(_ url: URL) throws -> CGPDFPage { try #require(CGPDFDocument(url as CFURL)?.page(at: 1)) }

    @Test(arguments: 1...8)
    func imagePagesMatchMacOSOrientation(orientation: Int) async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("photo.jpg")
        writeMarkedJPEG(photo, orientation: orientation)
        // Reference: macOS's own upright rendering of the same file.
        let source = try #require(CGImageSourceCreateWithURL(photo as CFURL, nil))
        let upright = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                                                                    kCGImageSourceThumbnailMaxPixelSize: 200] as CFDictionary))
        let expected = try #require(redMarker(in: upright))

        let output = try #require(try await ConversionRouter.perform(.convert("pdf"), on: photo).outputs.first)
        let actual = try #require(redMarker(in: try ConversionRouter.renderImage(try firstPage(output), scale: 1)))
        #expect(actual.landscape == expected.landscape, "orientation \(orientation): aspect")
        #expect(abs(actual.center.x - expected.center.x) < 0.1 && abs(actual.center.y - expected.center.y) < 0.1,
                "orientation \(orientation): marker at \(actual.center), expected \(expected.center)")
    }

    @Test func pageFollowsPaperAndImageShapeWithoutUpscaling() async throws {
        let sandbox = try Sandbox()
        let small = sandbox.url("wide.jpg")
        writeMarkedJPEG(small, orientation: 1) // 200×100: landscape, smaller than the page
        let page = try firstPage(try #require(try await ConversionRouter.perform(.convert("pdf"), on: small).outputs.first))
        let box = page.getBoxRect(.mediaBox)
        let paper = PDFBuilder.paperSize
        #expect(box.size == CGSize(width: paper.height, height: paper.width)) // landscape paper
        let marker = try #require(redMarker(in: try ConversionRouter.renderImage(page, scale: 1)))
        _ = marker
        // Drawn at its natural 200×100, not blown up to fill the page.
        let rendered = try ConversionRouter.renderImage(page, scale: 1)
        let rep = NSBitmapImageRep(cgImage: rendered)
        #expect((rep.colorAt(x: Int(box.width / 2), y: Int(box.height / 2))?.blueComponent ?? 0) > 0.7) // image at the centre
        #expect((rep.colorAt(x: Int(box.width / 2) - 120, y: Int(box.height / 2))?.blueComponent ?? 0) > 0.95 &&
                (rep.colorAt(x: Int(box.width / 2) - 120, y: Int(box.height / 2))?.redComponent ?? 0) > 0.95) // white beyond 100 pt
    }

    @Test func largePhotosAreEmbeddedWithoutReencoding() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("big.jpg")
        writeMarkedJPEG(photo, orientation: 6, size: CGSize(width: 3000, height: 2000), quality: 0.8)
        let output = try #require(try await ConversionRouter.perform(.convert("pdf"), on: photo).outputs.first)
        let jpegSize = try #require(try photo.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let pdfSize = try #require(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(Double(pdfSize) < Double(jpegSize) * 1.2 + 20_000, "PDF \(pdfSize) bytes vs JPEG \(jpegSize) bytes")
        let box = try firstPage(output).getBoxRect(.mediaBox)
        #expect(box.height > box.width) // orientation 6: portrait once upright
    }

    @Test func multiPageTIFFBecomesOnePagePerFrame() async throws {
        let sandbox = try Sandbox()
        let tiff = sandbox.url("scan.tiff")
        writeImage(tiff, type: .tiff, size: CGSize(width: 300, height: 400), frames: 3)
        let output = try #require(try await ConversionRouter.perform(.convert("pdf"), on: tiff).outputs.first)
        #expect(PDFKitPageCount(output) == 3)
    }

    @Test func combinesImagesAndPDFsInFinderOrderKeepingLinks() async throws {
        let sandbox = try Sandbox()
        writeMarkedJPEG(sandbox.url("img10.jpg"), orientation: 1)
        writeMarkedJPEG(sandbox.url("img2.jpg"), orientation: 1, size: CGSize(width: 100, height: 200))
        // A two-page PDF with a link on its first page.
        let pdfURL = sandbox.url("doc.pdf")
        writePDF(pdfURL, media: CGRect(x: 0, y: 0, width: 300, height: 300))
        let document = try #require(PDFDocument(url: pdfURL))
        document.insert(try #require(document.page(at: 0)?.copy() as? PDFPage), at: 1)
        let link = PDFAnnotation(bounds: CGRect(x: 20, y: 20, width: 100, height: 20), forType: .link, withProperties: nil)
        link.url = URL(string: "https://example.com")
        document.page(at: 0)?.addAnnotation(link)
        #expect(document.write(to: pdfURL))

        let selection = [sandbox.url("img10.jpg"), pdfURL, sandbox.url("img2.jpg")]
        let result = try await ConversionRouter.performBatch(.combinePDF, on: selection)
        let output = try #require(result.outputs.first)
        #expect(output.lastPathComponent == sandbox.folder.lastPathComponent + ".pdf") // named after the folder
        let combined = try #require(PDFDocument(url: output))
        #expect(combined.pageCount == 4)
        // Finder order: doc.pdf (2 pages), img2 (portrait), img10 (landscape).
        let sizes = (0..<4).compactMap { combined.page(at: $0)?.bounds(for: .mediaBox).size }
        #expect(sizes[0] == CGSize(width: 300, height: 300) && sizes[1] == CGSize(width: 300, height: 300))
        #expect(sizes[2].height > sizes[2].width && sizes[3].width > sizes[3].height)
        #expect(combined.page(at: 0)?.annotations.contains { $0.url?.absoluteString == "https://example.com" } == true)
        #expect(result.message.contains("3 files") && result.message.contains("4 pages"))
    }

    @Test func passwordProtectedPDFsAreReportedClearly() async throws {
        let sandbox = try Sandbox()
        let locked = sandbox.url("secret.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try #require(CGContext(locked as CFURL, mediaBox: &mediaBox, [kCGPDFContextUserPassword: "pw", kCGPDFContextOwnerPassword: "pw"] as CFDictionary))
        context.beginPDFPage(nil); context.endPDFPage(); context.closePDF()
        writeMarkedJPEG(sandbox.url("a.jpg"), orientation: 1)
        do {
            _ = try await ConversionRouter.performBatch(.combinePDF, on: [sandbox.url("a.jpg"), locked])
            Issue.record("Expected a failure")
        } catch {
            #expect(error.localizedDescription == "secret.pdf is password-protected")
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).filter { $0.hasSuffix(".pdf") } == ["secret.pdf"])
    }

    @Test func textAndMarkdownBecomePaginatedPDFs() async throws {
        let sandbox = try Sandbox()
        let long = sandbox.url("long.txt")
        try Data((1...400).map { "Line \($0) of a long plain text document." }.joined(separator: "\n").utf8).write(to: long)
        let longPDFURL = try #require(try await ConversionRouter.perform(.convert("pdf"), on: long).outputs.first)
        let longPDF = try #require(PDFDocument(url: longPDFURL))
        #expect(longPDF.pageCount > 3)
        #expect(longPDF.page(at: 0)?.string?.contains("Line 1 of a long") == true)
        #expect(longPDF.page(at: longPDF.pageCount - 1)?.string?.contains("Line 400") == true)
        #expect(longPDF.page(at: 0)?.bounds(for: .mediaBox).size == PDFBuilder.paperSize)

        let md = sandbox.url("notes.md")
        try Data("# Title\n\n- one\n- two\n\nSome **bold** text.".utf8).write(to: md)
        let mdPDFURL = try #require(try await ConversionRouter.perform(.convert("pdf"), on: md).outputs.first)
        let mdPDF = try #require(PDFDocument(url: mdPDFURL))
        let text = try #require(mdPDF.string)
        #expect(text.contains("Title") && text.contains("•") && text.contains("one") && !text.contains("**") && !text.contains("#"))
    }

    /// A photo-like image (soft overlapping shapes) of the given type.
    private func writePhoto(_ url: URL, type: UTType, size: CGSize, dpi: Double? = nil, text: String? = nil) {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(.white); context.fill(CGRect(origin: .zero, size: size))
        if let text {
            let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size.height / 6, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: CGColor.black]))
            context.textPosition = CGPoint(x: size.width * 0.05, y: size.height * 0.6)
            CTLineDraw(line, context)
        } else {
            for i in 0..<120 {
                let red = CGFloat(i % 7) / 7, green = CGFloat(i % 11) / 11, blue = CGFloat(i % 5) / 5
                context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
                let x = CGFloat((i * 137) % Int(size.width)), y = CGFloat((i * 251) % Int(size.height))
                context.fillEllipse(in: CGRect(x: x, y: y, width: size.width / 6, height: size.height / 8))
            }
        }
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        if let dpi { properties[kCGImagePropertyDPIWidth] = dpi; properties[kCGImagePropertyDPIHeight] = dpi }
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
    }

    @Test func heicPhotosStaySmallInPDFs() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("phone.heic")
        writePhoto(photo, type: .heic, size: CGSize(width: 3024, height: 4032))
        let output = try #require(try await ConversionRouter.perform(.convert("pdf"), on: photo).outputs.first)
        let photoSize = try #require(try photo.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let pdfSize = try #require(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        // Raw pixels would be ~13× the photo; JPEG embedding keeps it within a few times.
        #expect(pdfSize < photoSize * 4, "PDF \(pdfSize) bytes vs HEIC \(photoSize) bytes")
    }

    @Test func imagePagesCarrySearchableText() async throws {
        let sandbox = try Sandbox()
        let scan = sandbox.url("receipt.png")
        writePhoto(scan, type: .png, size: CGSize(width: 1600, height: 600), text: "Invoice 4821 Paid")
        let output = try #require(try await ConversionRouter.perform(.convert("pdf"), on: scan).outputs.first)
        let document = try #require(PDFDocument(url: output))
        let text = try #require(document.string)
        #expect(text.contains("Invoice") && text.contains("4821"), "found: \(text)")
        // The invisible word sits over the drawn word: upper half of the page content, left side.
        let match = try #require(document.findString("Invoice", withOptions: .caseInsensitive).first)
        let page = try #require(match.pages.first)
        let bounds = match.bounds(for: page), media = page.bounds(for: .mediaBox)
        #expect(bounds.midY > media.midY && bounds.midX < media.midX, "selection at \(bounds) on \(media)")
    }

    @Test func noMarginPagesMatchTheImageAtItsResolution() async throws {
        let sandbox = try Sandbox()
        let retina = sandbox.url("shot.png")
        writePhoto(retina, type: .png, size: CGSize(width: 800, height: 400), dpi: 144)
        let plain = sandbox.url("plain.jpg")
        writeMarkedJPEG(plain, orientation: 6, size: CGSize(width: 300, height: 200))
        let shotPage = try firstPage(try #require(try await ConversionRouter.perform(.imageSizedPDF, on: retina).outputs.first))
        #expect(shotPage.getBoxRect(.mediaBox).size == CGSize(width: 400, height: 200))
        let plainOutput = try #require(try await ConversionRouter.perform(.imageSizedPDF, on: plain).outputs.first)
        let plainPage = try firstPage(plainOutput)
        #expect(plainPage.getBoxRect(.mediaBox).size == CGSize(width: 200, height: 300)) // rotated upright, 72 dpi
        // Edge to edge: no white margin at the corners.
        let rep = NSBitmapImageRep(cgImage: try ConversionRouter.renderImage(plainPage, scale: 1))
        func isWhite(_ x: Int, _ y: Int) -> Bool {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return true }
            return color.redComponent > 0.95 && color.greenComponent > 0.95 && color.blueComponent > 0.95
        }
        #expect(!isWhite(2, 2) && !isWhite(197, 2) && !isWhite(2, 297) && !isWhite(197, 297))
    }

    @Test func wheelOffersPDFActions() {
        func kinds(_ names: [String]) -> [WheelAction.Kind] { ConversionRouter.targets(for: names.map { URL(fileURLWithPath: "/tmp/\($0)") }).map(\.kind) }
        #expect(kinds(["a.jpg"]).firstIndex(of: .convert("pdf")) == 1)            // right after the Convert group
        #expect(kinds(["a.jpg"]).firstIndex(of: .imageSizedPDF) == 2)
        #expect(kinds(["a.txt"]).contains(.convert("pdf")) && kinds(["a.md"]).contains(.convert("pdf")))
        #expect(kinds(["a.jpg", "b.png"]).first == .combinePDF)                    // combine first for a multi-selection
        #expect(kinds(["a.jpg", "b.pdf"]) == [.combinePDF, .extractText, .group("Archive All")])
        #expect(kinds(["a.pdf", "b.pdf"]).first == .combinePDF)
        #expect(!kinds(["a.jpg", "b.mp4"]).contains(.combinePDF))
        #expect(!kinds(["a.jpg"]).contains(.combinePDF))
    }
}


@Suite struct PDFPageActionTests {
    private func threePagePDF(_ sandbox: Sandbox) throws -> URL {
        let base = sandbox.url("base.pdf"), url = sandbox.url("report.pdf")
        writePDF(base, media: CGRect(x: 0, y: 0, width: 300, height: 400))
        let document = try #require(PDFDocument(url: base))
        for index in 1...2 { document.insert(try #require(document.page(at: 0)?.copy() as? PDFPage), at: index) }
        #expect(document.write(to: url))
        return url
    }

    @Test func wheelOffersPageActionsForPDFs() {
        let kinds = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/a.pdf")).map(\.kind)
        #expect(kinds == [.pdfPages("png"), .pdfPages("jpeg"), .splitPDF, .rotatePDF, .compressPDF, .extractText])
    }

    @Test func jpegPagesAreOneJPEGPerPage() async throws {
        let sandbox = try Sandbox()
        let result = try await ConversionRouter.perform(.pdfPages("jpeg"), on: try threePagePDF(sandbox))
        #expect(result.outputs.map(\.lastPathComponent) == ["report-1.jpg", "report-2.jpg", "report-3.jpg"])
        let source = try #require(CGImageSourceCreateWithURL(result.outputs[0] as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    @Test func splitMakesOneSinglePagePDFPerPage() async throws {
        let sandbox = try Sandbox()
        let result = try await ConversionRouter.perform(.splitPDF, on: try threePagePDF(sandbox))
        #expect(result.outputs.map(\.lastPathComponent) == ["report-1.pdf", "report-2.pdf", "report-3.pdf"])
        #expect(result.outputs.allSatisfy { PDFKitPageCount($0) == 1 })

        let single = sandbox.url("one.pdf")
        writePDF(single, media: CGRect(x: 0, y: 0, width: 100, height: 100))
        await #expect(throws: ConversionError.self) { try await ConversionRouter.perform(.splitPDF, on: single) }
    }

    @Test func rotateTurnsEveryPageClockwise() async throws {
        let sandbox = try Sandbox()
        let source = try threePagePDF(sandbox)
        let output = try #require(try await ConversionRouter.perform(.rotatePDF, on: source).outputs.first)
        #expect(output.lastPathComponent == "report-rotated.pdf")
        let rotated = try #require(PDFDocument(url: output))
        #expect((0..<rotated.pageCount).compactMap { rotated.page(at: $0)?.rotation } == [90, 90, 90])
        #expect(PDFDocument(url: source)?.page(at: 0)?.rotation == 0) // original untouched
    }

    @Test func combinedPDFsAreNamedAfterTheirFolder() throws {
        let desktop = try #require(FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first)
        #expect(ConversionRouter.combinedName(for: desktop) == "Combined")
        #expect(ConversionRouter.combinedName(for: desktop.appendingPathComponent("Receipts")) == "Receipts")
        #expect(ConversionRouter.combinedName(for: URL(fileURLWithPath: "/")) == "Combined")
    }
}

@Suite struct OutputFolderTests {
    @Test func chosenFolderWinsWhenWritable() throws {
        let sources = try Sandbox(), chosen = try Sandbox()
        #expect(OutputNamer.outputFolder(for: sources.url("a.jpg"), preferred: chosen.folder) == chosen.folder)
        #expect(OutputNamer.outputFolder(for: sources.url("a.jpg"), preferred: nil).path == sources.folder.path)
        let missing = chosen.folder.appendingPathComponent("gone")
        #expect(OutputNamer.outputFolder(for: sources.url("a.jpg"), preferred: missing).path == sources.folder.path)
    }
}

@Suite struct ClipboardTests {
    private func pasteboard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("RadialConvertTests-\(UUID().uuidString)"))
        board.clearContents()
        return board
    }

    @Test func copiedImageIsSavedAsPNG() throws {
        let sandbox = try Sandbox()
        let board = pasteboard()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 10, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.setData(rep.tiffRepresentation, forType: .tiff) // what screenshots to the clipboard provide
        let files = try ClipboardImporter.files(from: board, savingImagesIn: sandbox.folder)
        #expect(files.map(\.lastPathComponent) == ["Pasted Image.png"])
        #expect(NSImage(contentsOf: files[0])?.size == CGSize(width: 20, height: 10))
        let again = try ClipboardImporter.files(from: board, savingImagesIn: sandbox.folder)
        #expect(again.map(\.lastPathComponent) == ["Pasted Image 2.png"]) // never overwrites
    }

    @Test func copiedFilesAreUsedAsTheyAre() throws {
        let sandbox = try Sandbox()
        let board = pasteboard()
        let file = sandbox.url("photo.jpg")
        board.writeObjects([file as NSURL])
        #expect(try ClipboardImporter.files(from: board, savingImagesIn: sandbox.folder) == [file])
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).isEmpty)
    }

    @Test func textOnlyClipboardIsReported() throws {
        let sandbox = try Sandbox()
        let board = pasteboard()
        board.setString("hello", forType: .string)
        #expect(throws: ConversionError.self) { try ClipboardImporter.files(from: board, savingImagesIn: sandbox.folder) }
    }
}

@Suite struct UpdateCheckTests {
    @Test func comparesVersionsNumerically() {
        #expect(UpdateChecker.isNewer("0.2.0", than: "0.1.10"))
        #expect(UpdateChecker.isNewer("0.1.10", than: "0.1.9"))
        #expect(!UpdateChecker.isNewer("1.0", than: "1.0.0"))
        #expect(!UpdateChecker.isNewer("0.1.0", than: "0.1.0"))
        #expect(!UpdateChecker.isNewer("0.0.9", than: "0.1"))
    }

    @Test func readsGitHubReleaseJSON() throws {
        let json = #"{"tag_name": "v0.2.0", "html_url": "https://github.com/ReVax-2007/RadialConvert/releases/tag/v0.2.0", "name": "x"}"#
        let release = try JSONDecoder().decode(UpdateChecker.Release.self, from: Data(json.utf8))
        #expect(release.version == "0.2.0")
        #expect(release.htmlURL.lastPathComponent == "v0.2.0")
    }
}

@Suite struct WheelGroupTests {
    @Test func imageActionsFitOnOnePage() {
        let actions = ConversionRouter.targets(for: [URL(fileURLWithPath: "/tmp/a.jpg")])
        #expect(actions.count <= 8, "\(actions.map(\.title))")
        #expect(actions.first?.title == "Convert" && actions.first?.children.map(\.kind).contains(.convert("png")) == true)
        #expect(actions.first { $0.title == "Shrink" }?.children.map(\.kind) == [.resize(.half), .resize(.fit(2048)), .compressImage])
        #expect(!ConversionRouter.isBatchable(.group("Convert")))
    }

    @Test func everyKindOfFileOffersEveryArchiveFormat() {
        for name in ["a.jpg", "a.pdf", "a.mp4", "a.txt", "A.app", "a.mp3", "folder/", "unknown.xyz"] {
            let last = ArchiveTools.$preferences.withValue(freshPreferences()) { ConversionRouter.targets(for: [URL(fileURLWithPath: "/tmp/\(name)")]).last }
            #expect(last?.kind == .group("Archive"), "\(name)")
            #expect(last?.children.map(\.kind) == ArchiveTools.availableFormats.map { .archive($0) }, "\(name)")
        }
        for name in ["a.zip", "a.7z", "a.rar", "a.dmg", "a.iso", "a.tar", "a.tar.gz", "a.TGZ", "a.tar.bz2", "a.tar.xz", "a.tar.zst", "a.tar.lz4",
                     "a.tar.lz", "a.tar.lzma", "a.tar.Z", "a.cpgz", "a.xar", "a.pkg", "a.cab", "a.lzh", "a.deb", "a.rpm", "a.jar", "a.apk", "a.epub",
                     "notes.txt.gz", "a.bz2", "a.xz", "a.Z", "a.zst", "a.lz4", "a.lz", "a.lzma",
                     // The Unarchiver's extra formats, split archives and comic books.
                     "a.sit", "a.sitx", "a.hqx", "a.ace", "a.arj", "a.zoo", "a.alz", "a.msi", "a.nrg", "a.adf", "a.xip",
                     "movie.r00", "photos.z01", "backup.001", "a.7z.001", "comic.cbz", "comic.cbr"] {
            #expect(ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/\(name)")).map(\.kind) == [.extractArchive], "\(name)")
        }
        #expect(!ArchiveTools.canExtract(URL(fileURLWithPath: "/tmp/a.txt")) && !ArchiveTools.canExtract(URL(fileURLWithPath: "/tmp/folder/")))
        #expect(ArchiveTools.stem(of: URL(fileURLWithPath: "/tmp/my.photos.tar.gz")) == "my.photos")
    }
}

@Suite struct LocationTests {
    private func writeGeotaggedJPEG(_ url: URL) {
        let context = CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.8584, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 2.2945, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 12:00:00"],
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
    }
    private func properties(_ url: URL) -> [CFString: Any] {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
    }

    @Test func removeLocationDropsGPSAndKeepsTheRest() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("paris.jpg")
        writeGeotaggedJPEG(photo)
        #expect(properties(photo)[kCGImagePropertyGPSDictionary] != nil)
        let output = try #require(try await ConversionRouter.perform(.removeLocation, on: photo).outputs.first)
        #expect(output.lastPathComponent == "paris-no-location.jpg")
        let cleaned = properties(output)
        #expect(cleaned[kCGImagePropertyGPSDictionary] == nil)
        #expect((cleaned[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:07:14 12:00:00")
        #expect(properties(photo)[kCGImagePropertyGPSDictionary] != nil) // original untouched

        let again = try await ConversionRouter.perform(.removeLocation, on: output)
        #expect(again.outputs.isEmpty && again.message.contains("no location"))
    }

    @Test func conversionsDropGPSOnlyWhenAsked() async throws {
        let sandbox = try Sandbox()
        let photo = sandbox.url("trip.jpg")
        writeGeotaggedJPEG(photo)
        let kept = try #require(try await ConversionRouter.$removesLocationOverride.withValue(false) {
            try await ConversionRouter.perform(.convert("png"), on: photo).outputs.first
        })
        #expect(properties(kept)[kCGImagePropertyGPSDictionary] != nil)
        let stripped = try #require(try await ConversionRouter.$removesLocationOverride.withValue(true) {
            try await ConversionRouter.perform(.convert("heic"), on: photo).outputs.first
        })
        #expect(properties(stripped)[kCGImagePropertyGPSDictionary] == nil)
        let half = try #require(try await ConversionRouter.$removesLocationOverride.withValue(true) {
            try await ConversionRouter.perform(.resize(.half), on: photo).outputs.first
        })
        #expect(properties(half)[kCGImagePropertyGPSDictionary] == nil)
    }
}

@Suite struct ArchiveTests {
    private func listing(_ zip: URL) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo")
        process.arguments = ["-1", zip.path]
        let pipe = Pipe(); process.standardOutput = pipe
        try process.run(); process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map(String.init).sorted()
    }

    @Test func zipsOneItemOrSeveralNamedAfterTheFolder() async throws {
        let sandbox = try Sandbox()
        try Data("a".utf8).write(to: sandbox.url("a.txt"))
        try Data("b".utf8).write(to: sandbox.url("b.txt"))
        let single = try #require(try await ConversionRouter.performBatch(.archive("zip"), on: [sandbox.url("a.txt")]).outputs.first)
        #expect(single.lastPathComponent == "a.zip")
        #expect(try listing(single) == ["a.txt"])
        let both = try #require(try await ConversionRouter.performBatch(.archive("zip"), on: [sandbox.url("b.txt"), sandbox.url("a.txt")]).outputs.first)
        #expect(both.lastPathComponent == sandbox.folder.lastPathComponent + ".zip")
        #expect(try listing(both) == ["a.txt", "b.txt"])
    }

    @Test func extractsLikeArchiveUtility() async throws {
        let sandbox = try Sandbox()
        // Two loose files come out in a folder named after the archive.
        try Data("a".utf8).write(to: sandbox.url("a.txt"))
        try Data("b".utf8).write(to: sandbox.url("b.txt"))
        let pair = try #require(try await ConversionRouter.performBatch(.archive("zip"), on: [sandbox.url("a.txt"), sandbox.url("b.txt")]).outputs.first)
        let renamed = sandbox.url("pair.zip")
        try FileManager.default.moveItem(at: pair, to: renamed)
        let folder = try #require(try await ConversionRouter.perform(.extractArchive, on: renamed).outputs.first)
        #expect(folder.lastPathComponent == "pair")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.txt", "b.txt"])

        // A zipped folder comes out as that folder, beside the existing one ("photos 2").
        let photos = sandbox.url("photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: photos.appendingPathComponent("x.jpg"))
        let zipped = try #require(try await ConversionRouter.performBatch(.archive("zip"), on: [photos]).outputs.first)
        let extracted = try #require(try await ConversionRouter.perform(.extractArchive, on: zipped).outputs.first)
        #expect(extracted.lastPathComponent == "photos 2")
        #expect(try String(contentsOf: extracted.appendingPathComponent("x.jpg"), encoding: .utf8) == "x")
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).allSatisfy { !$0.hasPrefix(".RadialConvert") })
    }

    @Test func everyFormatRoundTripsAFolder() async throws {
        let sandbox = try Sandbox()
        let photos = sandbox.url("photos")
        try FileManager.default.createDirectory(at: photos.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: photos.appendingPathComponent("x.txt"))
        try Data("y".utf8).write(to: photos.appendingPathComponent("sub/y.txt"))
        try Data().write(to: photos.appendingPathComponent(".DS_Store"))
        // RAR, Zstandard and LZ4 need tools from outside macOS.
        let missing = [("rar", "rar"), ("tar.zst", "zstd"), ("tar.lz4", "lz4")].filter { CLIToolResolver.executable($0.1) == nil }.map(\.0)
        for format in ArchiveTools.writableFormats where !missing.contains(format) {
            let archive = try #require(try await ConversionRouter.performBatch(.archive(format), on: [photos]).outputs.first, "\(format)")
            #expect(archive.lastPathComponent == "photos.\(format)")
            let extracted = try #require(try await ConversionRouter.perform(.extractArchive, on: archive).outputs.first, "\(format)")
            #expect(extracted.lastPathComponent == "photos 2", "\(format)")
            #expect(try String(contentsOf: extracted.appendingPathComponent("sub/y.txt"), encoding: .utf8) == "y", "\(format)")
            // No .DS_Store and no "._" AppleDouble files come along.
            #expect(try FileManager.default.contentsOfDirectory(atPath: extracted.path).sorted() == ["sub", "x.txt"], "\(format)")
            try FileManager.default.removeItem(at: extracted)
            try FileManager.default.removeItem(at: archive)
        }
    }

    @Test func severalItemsGoIntoOneArchiveOfAnyFormat() async throws {
        let sandbox = try Sandbox()
        try Data("a".utf8).write(to: sandbox.url("a.txt"))
        try Data("b".utf8).write(to: sandbox.url("b.txt"))
        let archive = try #require(try await ConversionRouter.performBatch(.archive("tar.xz"), on: [sandbox.url("a.txt"), sandbox.url("b.txt")]).outputs.first)
        #expect(archive.lastPathComponent == sandbox.folder.lastPathComponent + ".tar.xz")
        let renamed = sandbox.url("pair.tar.xz")
        try FileManager.default.moveItem(at: archive, to: renamed)
        let folder = try #require(try await ConversionRouter.perform(.extractArchive, on: renamed).outputs.first)
        #expect(folder.lastPathComponent == "pair")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a.txt", "b.txt"])
    }

    @Test func singleCompressedFilesUnpackAndKeepTheOriginal() async throws {
        let sandbox = try Sandbox()
        // zstd and lz4 come from Homebrew, so they're checked only where installed.
        for (tool, ext) in [("gzip", "gz"), ("bzip2", "bz2"), ("xz", "xz"), ("zstd", "zst"), ("lz4", "lz4")] {
            guard let executable = CLIToolResolver.executable(tool) else { continue }
            let source = sandbox.url("notes-\(ext).txt")
            try Data("hello \(ext)".utf8).write(to: source)
            let process = Process(); process.executableURL = executable; process.arguments = ["-q", source.path]
            try process.run(); process.waitUntilExit()
            try? FileManager.default.removeItem(at: source) // zstd and lz4 keep the original
            let compressed = sandbox.url("notes-\(ext).txt.\(ext)")
            let output = try #require(try await ConversionRouter.perform(.extractArchive, on: compressed).outputs.first)
            #expect(output.lastPathComponent == "notes-\(ext).txt")
            #expect(try String(contentsOf: output, encoding: .utf8) == "hello \(ext)")
            #expect(FileManager.default.fileExists(atPath: compressed.path))
        }
    }

    @Test func formatsWithoutTheirToolAreHidden() {
        let available = ArchiveTools.availableFormats
        #expect(available.contains("rar") == (CLIToolResolver.executable("rar") != nil))
        #expect(available.contains("tar.zst") == (CLIToolResolver.executable("zstd") != nil))
        #expect(available.contains("tar.lz4") == (CLIToolResolver.executable("lz4") != nil))
        // Everything built into macOS is always offered, in wheel order.
        #expect(Array(available.prefix(2)) == ["zip", "7z"] && available.contains("dmg") && available.contains("iso"))
    }

    @Test func missingToolsSayHowToGetThem() async throws {
        guard CLIToolResolver.executable("rar") == nil else { return }
        let sandbox = try Sandbox()
        try Data("a".utf8).write(to: sandbox.url("a.txt"))
        let error = await #expect(throws: ConversionError.self) { try await ArchiveTools.compress([sandbox.url("a.txt")], as: "rar") }
        #expect(error?.localizedDescription.contains("rarlab.com") == true)
        #expect(!FileManager.default.fileExists(atPath: sandbox.url("a.rar").path))
    }

    @Test func unarFormatsSayHowToGetUnar() async throws {
        guard CLIToolResolver.executable("unar") == nil else { return }
        let sandbox = try Sandbox()
        try Data("StuffIt".utf8).write(to: sandbox.url("old.sit"))
        let error = await #expect(throws: ConversionError.self) { try await ConversionRouter.perform(.extractArchive, on: sandbox.url("old.sit")) }
        #expect(error?.localizedDescription.contains("brew install unar") == true)
    }

    @Test func extractedFilesKeepTheDownloadWarningAndTheFolderKeepsTheArchiveDate() async throws {
        let sandbox = try Sandbox()
        try Data("a".utf8).write(to: sandbox.url("a.txt"))
        try Data("b".utf8).write(to: sandbox.url("b.txt"))
        let archive = try #require(try await ConversionRouter.performBatch(.archive("tar.gz"), on: [sandbox.url("a.txt"), sandbox.url("b.txt")]).outputs.first)
        let downloaded = sandbox.url("download.tar.gz")
        try FileManager.default.moveItem(at: archive, to: downloaded)
        let flag = Array("0081;67890abc;Safari;".utf8)
        #expect(setxattr(downloaded.path, "com.apple.quarantine", flag, flag.count, 0, 0) == 0)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: downloaded.path)

        let folder = try #require(try await ConversionRouter.perform(.extractArchive, on: downloaded).outputs.first)
        #expect(getxattr(folder.appendingPathComponent("a.txt").path, "com.apple.quarantine", nil, 0, 0, 0) == flag.count)
        let folderDate = try folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        #expect(folderDate.map { abs($0.timeIntervalSince(date)) < 1 } == true)
    }

    private func shell(_ tool: String, _ arguments: [String], in directory: URL) throws {
        let process = Process(); process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
        process.currentDirectoryURL = directory; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
    }

    @Test func splitArchivesOpenFromTheirFirstPart() async throws {
        guard CLIToolResolver.executable("unar") != nil else { return }
        let sandbox = try Sandbox()
        let photos = sandbox.url("photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
        try Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }).write(to: photos.appendingPathComponent("big.bin"))
        try Data("x".utf8).write(to: photos.appendingPathComponent("x.txt"))
        // A 7-Zip archive cut into .001/.002/... pieces, and a split ZIP (.z01, .z02, .zip).
        try shell("/usr/bin/bsdtar", ["-a", "-c", "-f", "set.7z", "photos"], in: sandbox.folder)
        try shell("/usr/bin/split", ["-b", "100000", "-a", "3", "-d", "set.7z", "set.7z."], in: sandbox.folder)
        try FileManager.default.removeItem(at: sandbox.url("set.7z"))
        // split numbers from 000; renumber from 001, last piece first so names never collide.
        for (index, name) in try FileManager.default.contentsOfDirectory(atPath: sandbox.folder.path).filter({ $0.hasPrefix("set.7z.") }).sorted().enumerated().reversed() {
            try FileManager.default.moveItem(at: sandbox.url(name), to: sandbox.url(String(format: "set.7z.%03d", index + 1)))
        }
        try shell("/usr/bin/zip", ["-q", "-r", "-s", "100k", "split.zip", "photos"], in: sandbox.folder)
        try FileManager.default.moveItem(at: photos, to: sandbox.url("original"))
        for first in ["set.7z.001", "split.z01"] {
            let extracted = try #require(try await ConversionRouter.perform(.extractArchive, on: sandbox.url(first)).outputs.first, "\(first)")
            #expect(extracted.lastPathComponent == "photos", "\(first)")
            #expect(try Data(contentsOf: extracted.appendingPathComponent("big.bin")) == Data(contentsOf: sandbox.url("original/big.bin")), "\(first)")
            try FileManager.default.removeItem(at: extracted)
        }
    }

    @Test func opensClassicMacFormatsWithUnar() async throws {
        guard CLIToolResolver.executable("unar") != nil else { return }
        let sandbox = try Sandbox()
        // A BinHex 4.0 file holding hello.txt, a format only XADMaster reads.
        let hqx = "KFRoaXMgZmlsZSBtdXN0IGJlIGNvbnZlcnRlZCB3aXRoIEJpbkhleCA0LjApCjojQEtQRSdhWyxSNGlHISI4NDlLOEcoNGlHISEhISEhISQzISEhISNMMGZLUEUnYVspJypURVFLUEghVmVtSiEhOgo="
        try #require(Data(base64Encoded: hqx)).write(to: sandbox.url("hello.hqx"))
        let hello = try #require(try await ConversionRouter.perform(.extractArchive, on: sandbox.url("hello.hqx")).outputs.first)
        #expect(hello.lastPathComponent == "hello.txt")
        #expect(try String(contentsOf: hello, encoding: .utf8) == "hello binhex\n")
    }

    @Test func passwordProtectedArchivesSaySo() async throws {
        let sandbox = try Sandbox()
        try Data("secret".utf8).write(to: sandbox.url("a.txt"))
        try shell("/usr/bin/zip", ["-q", "-P", "pw", "locked.zip", "a.txt"], in: sandbox.folder)
        let error = await #expect(throws: ConversionError.self) { try await ConversionRouter.perform(.extractArchive, on: sandbox.url("locked.zip")) }
        #expect(error?.localizedDescription == "locked.zip is password-protected. Open it with The Unarchiver or Archive Utility to enter the password.")
    }

    @Test func readsRARArchives() async throws {
        let sandbox = try Sandbox()
        // A RAR 4 archive holding docs/hello.txt, stored uncompressed.
        let rar = "UmFyIRoHAM+QcwAADQAAAAAAAADqTnQAgC4ACgAAAAoAAAADndKAsQAAIVoUMA4ApIEAAGRvY3MvaGVsbG8udHh0aGVsbG8gcmFyCsQ9ewBABwA="
        try #require(Data(base64Encoded: rar)).write(to: sandbox.url("docs.rar"))
        let docs = try #require(try await ConversionRouter.perform(.extractArchive, on: sandbox.url("docs.rar")).outputs.first)
        #expect(docs.lastPathComponent == "docs")
        #expect(try String(contentsOf: docs.appendingPathComponent("hello.txt"), encoding: .utf8) == "hello rar\n")
    }

    @Test func archivesCantWriteOutsideTheirFolder() async throws {
        let sandbox = try Sandbox()
        let inner = sandbox.url("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: false)
        try Data("evil".utf8).write(to: inner.appendingPathComponent("evil.txt"))
        // bsdtar -s rewrites the stored name to "../evil.txt", as a malicious archive would have it.
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-c", "-z", "-f", sandbox.url("bad.tar.gz").path, "-s", ",^,../,", "evil.txt"]
        process.currentDirectoryURL = inner
        try process.run(); process.waitUntilExit()
        let target = sandbox.url("deep")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: sandbox.url("bad.tar.gz"), to: target.appendingPathComponent("bad.tar.gz"))
        _ = try? await ConversionRouter.perform(.extractArchive, on: target.appendingPathComponent("bad.tar.gz"))
        #expect(!FileManager.default.fileExists(atPath: sandbox.url("evil.txt").path))
    }

    @Test func theLastFormatUsedComesFirst() async throws {
        let preferences = freshPreferences()
        try await ArchiveTools.$preferences.withValue(preferences) {
            #expect(ArchiveTools.wheelFormats == ArchiveTools.availableFormats)
            let sandbox = try Sandbox()
            try Data("a".utf8).write(to: sandbox.url("a.txt"))
            _ = try await ConversionRouter.perform(.archive("tar.xz"), on: sandbox.url("a.txt"))
            #expect(ArchiveTools.wheelFormats.first == "tar.xz")
            #expect(Set(ArchiveTools.wheelFormats) == Set(ArchiveTools.availableFormats))
            let group = ConversionRouter.targets(for: [sandbox.url("a.txt")]).last
            #expect(group?.children.first?.kind == .archive("tar.xz"))
            // A remembered format whose tool has since gone away is simply not offered.
            ArchiveTools.lastFormat = "nonsense"
            #expect(ArchiveTools.wheelFormats == ArchiveTools.availableFormats)
        }
    }

    /// A ZIP holding one file whose stored name is these bytes, without the UTF-8 flag, the way
    /// Windows writes names in its local code page.
    private func zip(named raw: [UInt8], in sandbox: Sandbox) throws -> URL {
        let placeholder = String(repeating: "X", count: raw.count - 4) + ".txt"
        try Data("hello".utf8).write(to: sandbox.url(placeholder))
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        process.arguments = ["-c", "--format", "zip", "-f", "legacy.zip", placeholder]
        process.currentDirectoryURL = sandbox.url("")
        try process.run(); process.waitUntilExit()
        try FileManager.default.removeItem(at: sandbox.url(placeholder))
        var bytes = [UInt8](try Data(contentsOf: sandbox.url("legacy.zip")))
        let needle = Array(placeholder.utf8)
        var i = 0
        while i <= bytes.count - needle.count {
            if Array(bytes[i..<(i + needle.count)]) == needle { bytes.replaceSubrange(i..<(i + needle.count), with: raw); i += needle.count } else { i += 1 }
        }
        try Data(bytes).write(to: sandbox.url("legacy.zip"))
        return sandbox.url("legacy.zip")
    }

    @Test(arguments: [("日本語のファイル.txt", String.Encoding.shiftJIS, "CP932"),
                      ("中文文件名称.txt", String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))), "GB18030"),
                      ("臺灣報告.txt", String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))), "BIG5"),
                      ("Ölbild Übersicht.txt", String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))), "CP437"),
                      ("café résumé.txt", String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue))), "CP437")])
    func zipsFromWindowsKeepTheirFileNames(name: String, encoding: String.Encoding, charset: String) async throws {
        let sandbox = try Sandbox()
        let archive = try zip(named: Array(name.data(using: encoding)!), in: sandbox)
        #expect(ArchiveTools.legacyNameCharset(of: archive) == charset)
        let output = try #require(try await ConversionRouter.perform(.extractArchive, on: archive).outputs.first)
        #expect(output.lastPathComponent.precomposedStringWithCanonicalMapping == name.precomposedStringWithCanonicalMapping)
        #expect(try String(contentsOf: output, encoding: .utf8) == "hello")
    }

    @Test func koreanAndChineseNamesFollowTheMacsLanguage() {
        let korean = Array("한국어 문서.txt".data(using: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.EUC_KR.rawValue))))!)
        #expect(ArchiveTools.nameCharset(for: korean, preferredLanguages: ["ko-KR", "en-US"]) == "CP949")
        // The same bytes are also common Chinese characters; without a hint Chinese is the likelier reading.
        #expect(ArchiveTools.nameCharset(for: korean, preferredLanguages: ["en-US"]) == "GB18030")
        // Japanese with kana is never mistaken, whatever the Mac's language.
        let japanese = Array("アイ.txt".data(using: .shiftJIS)!)
        #expect(ArchiveTools.nameCharset(for: japanese, preferredLanguages: ["ko-KR"]) == "CP932")
    }

    @Test func utf8ZipsStillGoThroughDitto() async throws {
        let sandbox = try Sandbox()
        let archive = try zip(named: Array("日本語.txt".utf8), in: sandbox)
        #expect(ArchiveTools.legacyNameCharset(of: archive) == nil)
        try Data("not a zip".utf8).write(to: sandbox.url("fake.zip"))
        #expect(ArchiveTools.legacyNameCharset(of: sandbox.url("fake.zip")) == nil)
        let output = try #require(try await ConversionRouter.perform(.extractArchive, on: archive).outputs.first)
        #expect(output.lastPathComponent.precomposedStringWithCanonicalMapping == "日本語.txt")
    }

    @Test func everyToolAFormatNeedsIsInTheHelperList() async throws {
        for tool in ["rar", "zstd", "lz4", "lzip", "xz", "unar", "ffmpeg"] { #expect(HelperTool.named(tool) != nil, "\(tool)") }
        #expect(HelperTool.named("rar")?.brewCommand == nil && HelperTool.named("rar")?.installHint.contains("rarlab.com") == true)
        #expect(HelperTool.named("zstd")?.installHint == "Install it with Homebrew: brew install zstd")
    }
}

@Suite struct AudioTests {
    private func duration(_ url: URL) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        return Double(file.length) / file.fileFormat.sampleRate
    }

    @Test(arguments: ["flac", "aiff", "m4a"])
    func wavConvertsNatively(format: String) async throws {
        let sandbox = try Sandbox()
        let wav = sandbox.url("tone.wav")
        try writeWAV(wav, seconds: 1, sampleRate: 44_100)
        let output = try #require(try await ConversionRouter.perform(.convert(format), on: wav).outputs.first)
        #expect(output.pathExtension == format)
        #expect(abs(try duration(output) - 1) < 0.1)
    }

    @Test func audioWheelSkipsTheSourceFormat() {
        let titles = ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/song.flac")).map(\.title)
        #expect(titles.starts(with: ["M4A", "WAV", "AIFF"]) && !titles.contains("FLAC"))
        #expect(titles.contains("MP3") == hasFFmpeg && titles.contains("Trim Silence") == hasFFmpeg)
        #expect(!ConversionRouter.targets(for: URL(fileURLWithPath: "/tmp/memo.m4a")).map(\.title).contains("MP4")) // audio, not video
    }

    @Test(.enabled(if: hasFFmpeg)) func trimSilenceCutsQuietEdges() async throws {
        let sandbox = try Sandbox()
        let padded = sandbox.url("padded.wav")
        // 1 s silence, 1 s tone, 1 s silence.
        let rate = 8000
        let samples = (0..<(3 * rate)).map { i -> Int16 in (rate..<(2 * rate)).contains(i) ? Int16(sin(Double(i) * 0.3) * 9000) : 0 }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + samples.count * 2)); data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(rate)); append(UInt32(rate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(UInt32(samples.count * 2)); samples.forEach { append($0) }
        try data.write(to: padded)
        let output = try #require(try await ConversionRouter.perform(.trimSilence, on: padded).outputs.first)
        #expect(output.lastPathComponent == "padded-trimmed.wav")
        let trimmed = try duration(output)
        #expect(abs(trimmed - 1) < 0.2, "trimmed to \(trimmed) s")
    }

    @Test(.enabled(if: hasFFmpeg)) func mp3ComesFromFFmpeg() async throws {
        let sandbox = try Sandbox()
        let wav = sandbox.url("tone.wav")
        try writeWAV(wav, seconds: 1, sampleRate: 44_100)
        let output = try #require(try await ConversionRouter.perform(.convert("mp3"), on: wav).outputs.first)
        #expect(abs(try duration(output) - 1) < 0.15)
    }
}

@Suite(.enabled(if: hasFFmpeg)) struct VideoStillTests {
    @Test func extractFrameSavesAJPEG() async throws {
        let sandbox = try Sandbox()
        let clip = sandbox.url("clip.mp4")
        try makeClip(clip, seconds: 3, size: "320x240")
        let frame = try #require(try await ConversionRouter.perform(.extractFrame, on: clip).outputs.first)
        #expect(frame.lastPathComponent == "clip-frame.jpg")
        #expect(NSImage(contentsOf: frame)?.size == CGSize(width: 320, height: 240))
    }

    @Test func contactSheetIsAFourByThreeGrid() async throws {
        let sandbox = try Sandbox()
        let clip = sandbox.url("clip.mp4")
        try makeClip(clip, seconds: 4, size: "320x240")
        let sheet = try #require(try await ConversionRouter.perform(.contactSheet, on: clip).outputs.first)
        let source = try #require(CGImageSourceCreateWithURL(sheet as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 4 * 320 + 5 * 8 && image.height == 3 * 240 + 4 * 8)
    }

    @Test func webmFramesComeFromFFmpeg() async throws {
        let sandbox = try Sandbox()
        let mp4 = sandbox.url("clip.mp4"), webm = sandbox.url("clip.webm")
        try makeClip(mp4, seconds: 2, size: "320x240")
        _ = try await ConversionRouter.perform(.convert("webm"), on: mp4)
        let frame = try #require(try await ConversionRouter.perform(.extractFrame, on: webm).outputs.first)
        #expect(NSImage(contentsOf: frame)?.size == CGSize(width: 320, height: 240))
    }
}
