import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers
import Vision
import CoreImage

enum ConversionError: LocalizedError {
    case unsupported(String), failed(String)
    var errorDescription: String? { switch self { case .unsupported(let s), .failed(let s): s } }
}

/// What a finished action reports: a message for the user and any files it wrote (for Reveal in Finder).
struct ConversionResult: Sendable {
    var message: String
    var outputs: [URL] = []
    /// Items that failed in an otherwise successful batch.
    var failures = 0
    /// Says where the file went when it couldn't be written beside the source.
    static func saved(_ url: URL, source: URL) -> ConversionResult {
        let elsewhere = url.deletingLastPathComponent().standardizedFileURL != source.deletingLastPathComponent().standardizedFileURL
        let location = elsewhere ? " in \(url.deletingLastPathComponent().lastPathComponent) (source folder is read-only)" : ""
        return ConversionResult(message: "Saved \(url.lastPathComponent)\(location)", outputs: [url])
    }
}

typealias ProgressHandler = @Sendable (Double) -> Void

struct ConversionRouter {
    static func targets(for url: URL) -> [WheelAction] {
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .svg) == true {
            // ImageIO can't read SVG; AppKit renders it, so offer what that path writes.
            return ["PNG", "JPEG", "HEIC", "TIFF", "AVIF"].filter { imageType($0.lowercased()) != nil }
                .map { WheelAction(title: $0, symbol: "photo", kind: .convert($0.lowercased())) }
                + [WheelAction(title: "PDF", symbol: "doc.richtext", kind: .convert("pdf"))]
        }
        if type?.conforms(to: .image) == true {
            let hasFFmpeg = CLIToolResolver.executable("ffmpeg") != nil
            let ext = url.pathExtension.lowercased()
            // Formats sit in one "Convert" slice so the rest of the image actions fit on one page.
            let formats = ["PNG", "JPEG", "HEIC", "TIFF", "BMP", "GIF", "WEBP", "AVIF"]
                .filter { imageType($0.lowercased()) != nil || hasFFmpeg }
                .map { WheelAction(title: $0, symbol: "photo", kind: .convert($0.lowercased())) }
            var actions = [WheelAction.group("Convert", symbol: "photo.on.rectangle.angled", formats),
                           WheelAction(title: "PDF", symbol: "doc.richtext", kind: .convert("pdf")),
                           WheelAction(title: "PDF No Margin", symbol: "doc.richtext.fill", kind: .imageSizedPDF),
                           WheelAction(title: "Extract Text", symbol: "text.viewfinder", kind: .extractText),
                           WheelAction(title: "Remove BG", symbol: "person.and.background.dotted", kind: .removeBackground)]
            // Same-format edits need ImageIO to write the source's own format.
            if imageType(ext) != nil {
                actions.append(WheelAction(title: "Remove Location", symbol: "location.slash", kind: .removeLocation))
                var shrink = [WheelAction(title: "Half Size", symbol: "arrow.down.right.and.arrow.up.left", kind: .resize(.half)),
                              WheelAction(title: "Fit 2048 px", symbol: "aspectratio", kind: .resize(.fit(2048)))]
                if ["jpg", "jpeg", "heic", "avif"].contains(ext) {
                    shrink.append(WheelAction(title: "Compress", symbol: "rectangle.compress.vertical", kind: .compressImage))
                }
                actions.append(.group("Shrink", symbol: "arrow.down.right.and.arrow.up.left", shrink))
            }
            return actions
        }
        if type?.conforms(to: .pdf) == true {
            return [WheelAction(title: "PNG Pages", symbol: "photo.stack", kind: .pdfPages("png")),
                    WheelAction(title: "JPEG Pages", symbol: "photo.on.rectangle", kind: .pdfPages("jpeg")),
                    WheelAction(title: "Split Pages", symbol: "square.split.2x1", kind: .splitPDF),
                    WheelAction(title: "Rotate", symbol: "rotate.right", kind: .rotatePDF),
                    WheelAction(title: "Compress", symbol: "arrow.down.right.and.arrow.up.left", kind: .compressPDF),
                    WheelAction(title: "Extract Text", symbol: "text.viewfinder", kind: .extractText)]
        }
        if MediaTools.isAudio(url) {
            let hasFFmpeg = CLIToolResolver.executable("ffmpeg") != nil
            let ext = url.pathExtension.lowercased()
            let formats = MediaTools.nativeAudioFormats + (hasFFmpeg ? ["mp3"] : [])
            return formats.filter { $0 != ext && !(ext == "aif" && $0 == "aiff") }
                .map { WheelAction(title: $0.uppercased(), symbol: "waveform", kind: .convert($0)) }
                + (hasFFmpeg ? [WheelAction(title: "Trim Silence", symbol: "scissors", kind: .trimSilence)] : [])
        }
        if ArchiveTools.canExtract(url) {
            return [WheelAction(title: "Extract", symbol: "arrow.up.bin", kind: .extractArchive)]
        }
        if ["mp4", "mov", "m4v", "mkv", "webm", "avi"].contains(url.pathExtension.lowercased()) {
            // MP4, MOV and M4A export natively via AVFoundation; WebM and GIF need ffmpeg.
            let hasFFmpeg = CLIToolResolver.executable("ffmpeg") != nil
            let formats: [(title: String, format: String)] = [("MP4", "mp4"), ("MOV", "mov"), ("WEBM", "webm"), ("GIF", "gif"), ("Audio", "m4a")]
            return formats.filter { hasFFmpeg || avFileType($0.format) != nil }
                .map { WheelAction(title: $0.title, symbol: $0.format == "m4a" ? "waveform" : "film", kind: .convert($0.format)) }
                + [WheelAction(title: "Extract Frame", symbol: "photo", kind: .extractFrame),
                   WheelAction(title: "Contact Sheet", symbol: "square.grid.3x3", kind: .contactSheet)]
        }
        let textExtension = url.pathExtension.lowercased()
        if ["txt", "md", "rtf", "html"].contains(textExtension) {
            return ["txt", "rtf", "html", "pdf"].filter { $0 != textExtension }.map {
                WheelAction(title: $0.uppercased(), symbol: $0 == "pdf" ? "doc.richtext" : "doc.text", kind: .convert($0))
            }
        }
        if url.pathExtension.lowercased() == "app" { return appActions }
        return []
    }

    /// Actions that work for every item in a selection, in the order the first item offers them.
    /// A JPEG and an MP4 share only GIF; a TXT and an RTF share only HTML. Single-bundle app actions
    /// are offered only when exactly one item is selected.
    static func targets(for urls: [URL]) -> [WheelAction] {
        guard let first = urls.first else { return [] }
        // Anything, or any mix of things (folders too), can go into an archive.
        let compress = WheelAction.group(urls.count > 1 ? "Archive All" : "Archive", symbol: "doc.zipper",
                                         ArchiveTools.wheelFormats.map { WheelAction(title: $0.uppercased(), symbol: "doc.zipper", kind: .archive($0)) })
        let firstActions = targets(for: first)
        guard urls.count > 1 else { return firstActions + [compress] }
        // Several images and/or PDFs: offer to combine them into one PDF, first since it's the likely intent.
        let combine = urls.allSatisfy(PDFBuilder.canMakePages)
            ? [WheelAction(title: "Combine PDF", symbol: "doc.on.doc.fill", kind: .combinePDF)] : []
        var shared = Set(firstActions.flatMap(\.leaves).map(\.kind).filter(isBatchable))
        // Items of the same type offer the same actions, so check each extension once.
        for ext in Set(urls.dropFirst().map { $0.pathExtension.lowercased() }) where !shared.isEmpty {
            let sample = urls.first { $0.pathExtension.lowercased() == ext }!
            shared.formIntersection(targets(for: sample).flatMap(\.leaves).map(\.kind))
        }
        // Groups keep only their shared children, and disappear if none are left.
        let kept: [WheelAction] = firstActions.compactMap { action in
            guard !action.children.isEmpty else { return shared.contains(action.kind) ? action : nil }
            let children = action.children.filter { shared.contains($0.kind) }
            return children.isEmpty ? nil : WheelAction(title: action.title, symbol: action.symbol, kind: action.kind, children: children)
        }
        return combine + kept + [compress]
    }

    static let appActions: [WheelAction] = [
        WheelAction(title: "Show Contents", symbol: "shippingbox", kind: .showContents),
        WheelAction(title: "Copy Bundle ID", symbol: "doc.on.doc", kind: .copyBundleID),
        WheelAction(title: "Extract Icon", symbol: "app.dashed", kind: .extractIcon),
        WheelAction(title: "Signature", symbol: "checkmark.seal", kind: .signature)
    ]

    static func perform(_ action: WheelAction.Kind, on source: URL, progress: ProgressHandler? = nil) async throws -> ConversionResult {
        switch action {
        case .chooseFile:
            throw ConversionError.failed("Choose a file before starting a conversion.")
        case .convert(let format):
            let output = OutputNamer.uniqueURL(for: source, extension: format)
            if ["txt", "md", "rtf", "html"].contains(source.pathExtension.lowercased()) {
                guard ["txt", "md", "rtf", "html", "pdf"].contains(format) else {
                    throw ConversionError.unsupported("Text to \(format.uppercased()) conversion isn't available yet.")
                }
                return try convertText(source: source, format: format, output: output)
            }
            if UTType(filenameExtension: source.pathExtension)?.conforms(to: .svg) == true {
                return try convertSVG(source, format: format, output: output)
            }
            if MediaTools.isAudio(source), MediaTools.nativeAudioFormats.contains(format) {
                return try await MediaTools.convertAudio(source, to: format, output: output, progress: progress)
            }
            if format == "pdf", PDFBuilder.canMakePages(from: source) {
                let pages = try await PDFBuilder.combine([source], into: output, progress: progress)
                return ConversionResult(message: "Saved \(output.lastPathComponent)\(pages > 1 ? " · \(pages) pages" : "")", outputs: [output])
            }
            if let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil),
               CGImageSourceGetCount(imageSource) > 0,
               let destinationType = imageType(format) {
                // Animated GIFs and multi-page TIFFs keep every frame; other targets take the first.
                let frameCount = ["gif", "tiff"].contains(format) ? CGImageSourceGetCount(imageSource) : 1
                guard let destination = CGImageDestinationCreateWithURL(output as CFURL, destinationType, frameCount, nil) else {
                    throw ConversionError.failed("Could not create \(format.uppercased())")
                }
                if let containerProperties = CGImageSourceCopyProperties(imageSource, nil) {
                    CGImageDestinationSetProperties(destination, containerProperties) // e.g. GIF loop count
                }
                if frameCount == 1, let upright = uprightImage(from: imageSource) {
                    // Some writers (AVIF) drop the orientation tag, so bake the rotation into the pixels
                    // and keep the remaining metadata with orientation reset to "up".
                    var properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any] ?? [:]
                    properties[kCGImagePropertyOrientation] = 1
                    if removesLocation { properties[kCGImagePropertyGPSDictionary] = nil }
                    if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                        tiff[kCGImagePropertyTIFFOrientation] = 1
                        properties[kCGImagePropertyTIFFDictionary] = tiff
                    }
                    CGImageDestinationAddImage(destination, upright, properties as CFDictionary)
                } else {
                    // Copying from the source carries each frame's metadata: EXIF, GPS, color profile, frame delay.
                    for index in 0..<frameCount { CGImageDestinationAddImageFromSource(destination, imageSource, index, locationRemoval) }
                }
                guard CGImageDestinationFinalize(destination) else {
                    try? FileManager.default.removeItem(at: output)
                    throw ConversionError.failed("Could not write \(format.uppercased())")
                }
                return .saved(output, source: source)
            }
            if let fileType = avFileType(format), try await exportWithAVFoundation(source, to: output, as: fileType, progress: progress) {
                return .saved(output, source: source)
            }
            if let tool = CLIToolResolver.executable("ffmpeg"), ["mp4", "mov", "webm", "gif", "mp3", "wav", "m4a", "webp", "avif", "ico"].contains(format) {
                var options: [String] = []
                if ["mp3", "wav", "m4a"].contains(format) { options = ["-vn"] } // drop the video stream for audio targets
                if format == "gif" {
                    // Two-pass palette: a palette built from the clip itself avoids ffmpeg's banded default GIFs.
                    options = ["-filter_complex", "fps=12,scale='min(640,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4", "-loop", "0"]
                }
                // Machine-readable progress on stdout, turned into a fraction using ffprobe's duration.
                let duration = await mediaDuration(source)
                let onProgress: (@Sendable (String) -> Void)? = duration.flatMap { duration in
                    progress.map { report in { @Sendable line in if let fraction = ffmpegProgress(line, duration: duration) { report(fraction) } } }
                }
                try await runWritingOutput(output) {
                    _ = try await run(tool, arguments: ["-nostats", "-loglevel", "error", "-n", "-i", source.path] + options
                                      + (onProgress == nil ? [] : ["-progress", "pipe:1"]) + [output.path],
                                      onOutputLine: onProgress)
                }
                return .saved(output, source: source)
            }
            throw ConversionError.unsupported("\(format.uppercased()) conversion isn't available for this file yet.")
        case .pdfPages(let format):
            let document = try openPDF(source)
            let stem = source.deletingPathExtension().lastPathComponent
            let ext = format == "jpeg" ? "jpg" : "png"
            var outputs: [URL] = []
            for pageIndex in 0..<document.pageCount {
                try Task.checkCancellation()
                progress?(Double(pageIndex) / Double(document.pageCount))
                guard let page = document.page(at: pageIndex)?.pageRef else { continue }
                let rep = NSBitmapImageRep(cgImage: try renderImage(page, scale: 2))
                guard let data = format == "jpeg" ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
                                                  : rep.representation(using: .png, properties: [:]) else {
                    throw ConversionError.failed("Unable to encode page \(pageIndex + 1)")
                }
                // Name pages "<name>-<n>.<ext>", stepping aside instead of overwriting earlier exports.
                let out = OutputNamer.uniqueURL(for: source.deletingLastPathComponent().appendingPathComponent("\(stem)-\(pageIndex + 1).pdf"), extension: ext)
                try data.write(to: out, options: .withoutOverwriting)
                outputs.append(out)
            }
            return ConversionResult(message: "Exported \(outputs.count) page\(outputs.count == 1 ? "" : "s")", outputs: outputs)
        case .splitPDF:
            let document = try openPDF(source)
            guard document.pageCount > 1 else { throw ConversionError.failed("This PDF has only one page") }
            let stem = source.deletingPathExtension().lastPathComponent
            var outputs: [URL] = []
            for pageIndex in 0..<document.pageCount {
                try Task.checkCancellation()
                progress?(Double(pageIndex) / Double(document.pageCount))
                guard let page = document.page(at: pageIndex)?.copy() as? PDFPage else { continue }
                let single = PDFDocument()
                single.insert(page, at: 0)
                let out = OutputNamer.uniqueURL(for: source.deletingLastPathComponent().appendingPathComponent("\(stem)-\(pageIndex + 1).pdf"), extension: "pdf")
                guard single.write(to: out) else { throw ConversionError.failed("Could not write \(out.lastPathComponent)") }
                outputs.append(out)
            }
            return ConversionResult(message: "Split into \(outputs.count) PDFs", outputs: outputs)
        case .rotatePDF:
            // A quarter turn clockwise for every page; links and text stay intact.
            let document = try openPDF(source)
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex) else { continue }
                page.rotation = (page.rotation + 90) % 360
            }
            let out = suffixedOutput(for: source, suffix: "rotated", extension: "pdf")
            guard document.write(to: out) else { throw ConversionError.failed("Could not write the rotated PDF") }
            return .saved(out, source: source)
        case .compressPDF:
            // The system's "Reduce File Size" Quartz filter (the one Preview uses) scales images to 144 dpi and
            // recompresses opaque ones as JPEG. PDFKit's own JPEG and screen options are ignored on recent macOS,
            // so they're only a fallback for a system without the filter.
            guard let document = PDFDocument(url: source) else { throw ConversionError.failed("Unable to open PDF") }
            let out = OutputNamer.uniqueURL(for: source, extension: "pdf")
            var options: [PDFDocumentWriteOption: Any] = [.saveImagesAsJPEGOption: true, .optimizeImagesForScreenOption: true]
            if let filter = QuartzFilter(url: URL(fileURLWithPath: "/System/Library/Filters/Reduce File Size.qfilter")) {
                options[PDFDocumentWriteOption(rawValue: "QuartzFilter")] = filter
            }
            guard document.write(to: out, withOptions: options) else {
                try? FileManager.default.removeItem(at: out)
                throw ConversionError.failed("Could not write the compressed PDF")
            }
            let before = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let after = (try? out.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard after > 0, after < before else {
                try? FileManager.default.removeItem(at: out) // Never leave a "compressed" copy that's bigger.
                return ConversionResult(message: "\(source.lastPathComponent) is already as small as it gets")
            }
            let saved = ByteCountFormatter.string(fromByteCount: Int64(before - after), countStyle: .file)
            return ConversionResult(message: "Compressed · \(out.lastPathComponent) · \(saved) smaller", outputs: [out])
        case .group:
            throw ConversionError.failed("Choose one of the options in this group")
        case .removeLocation:
            return try removeLocation(from: source)
        case .archive(let format):
            return try await ArchiveTools.compress([source], as: format)
        case .extractArchive:
            return try await ArchiveTools.extract(source)
        case .trimSilence:
            return try await MediaTools.trimSilence(source)
        case .extractFrame:
            return try await MediaTools.extractFrame(source)
        case .contactSheet:
            return try await MediaTools.contactSheet(source, progress: progress)
        case .resize(let mode):
            return try resizeImage(source, mode: mode)
        case .compressImage:
            return try compressImage(source)
        case .removeBackground:
            return try await removeBackground(source)
        case .combinePDF:
            return try await combinePDF([source], progress: progress)
        case .imageSizedPDF:
            let output = OutputNamer.uniqueURL(for: source, extension: "pdf")
            let pages = try await PDFBuilder.combine([source], into: output, layout: .image, progress: progress)
            return ConversionResult(message: "Saved \(output.lastPathComponent)\(pages > 1 ? " · \(pages) pages" : "")", outputs: [output])
        case .extractText:
            // PDFs use their text layer; pages without one (scans) and images go through on-device text recognition.
            var pages: [String] = []
            if let document = PDFDocument(url: source) {
                for index in 0..<document.pageCount {
                    try Task.checkCancellation()
                    progress?(Double(index) / Double(document.pageCount))
                    guard let page = document.page(at: index) else { continue }
                    if let text = page.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { pages.append(text); continue }
                    if let pageRef = page.pageRef { pages.append(try await recognizeText(in: try renderImage(pageRef, scale: 2))) }
                }
            } else if let image = fullImage(at: source) {
                pages.append(try await recognizeText(in: image))
            } else {
                throw ConversionError.failed("Unable to open \(source.lastPathComponent)")
            }
            let text = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return ConversionResult(message: "No text found in \(source.lastPathComponent)") }
            let out = OutputNamer.uniqueURL(for: source, extension: "txt")
            try Data(text.utf8).write(to: out, options: .withoutOverwriting)
            return .saved(out, source: source)
        case .showContents:
            NSWorkspace.shared.open(source.appendingPathComponent("Contents", isDirectory: true))
            return ConversionResult(message: "Opened package contents")
        case .copyBundleID:
            let id = Bundle(url: source)?.bundleIdentifier ?? "Unknown bundle ID"
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(id, forType: .string)
            return ConversionResult(message: "Copied \(id)")
        case .extractIcon:
            let out = OutputNamer.uniqueURL(for: source, extension: "png")
            guard let image = NSWorkspace.shared.icon(forFile: source.path).cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ConversionError.failed("Could not extract icon") }
            CGImageDestinationAddImage(destination, image, nil); guard CGImageDestinationFinalize(destination) else { throw ConversionError.failed("Could not write icon") }
            return ConversionResult(message: "Extracted app icon", outputs: [out])
        case .signature:
            return ConversionResult(message: try await run(CLIToolResolver.executable("codesign") ?? URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["-dv", "--verbose=2", source.path], captureOutput: true))
        }
    }

    /// The ImageIO type for a format, only when this Mac can write it natively.
    private static func imageType(_ format: String) -> CFString? {
        guard let identifier = UTType(filenameExtension: format)?.identifier,
              (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(identifier) == true else { return nil }
        return identifier as CFString
    }

    /// The first frame, rotated upright.
    private static func fullImage(at url: URL) -> CGImage? {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(imageSource) > 0 else { return nil }
        return uprightImage(from: imageSource) ?? CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    }

    /// On-device text recognition, lines in reading order.
    private static func recognizeText(in image: CGImage) async throws -> String {
        try await RecognizeTextRequest().perform(on: image).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Cuts the main subject out onto transparency with Vision's on-device subject lifting.
    private static func removeBackground(_ source: URL) async throws -> ConversionResult {
        guard let image = fullImage(at: source) else { throw ConversionError.failed("Unable to read this image") }
        let handler = ImageRequestHandler(image)
        guard let mask = try await handler.perform(GenerateForegroundInstanceMaskRequest()), !mask.allInstances.isEmpty else {
            return ConversionResult(message: "No subject found in \(source.lastPathComponent)")
        }
        let buffer = try mask.generateMaskedImage(for: mask.allInstances, imageFrom: handler, croppedToInstancesExtent: false)
        let masked = CIImage(cvPixelBuffer: buffer)
        guard let cutout = CIContext().createCGImage(masked, from: masked.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
              let data = NSBitmapImageRep(cgImage: cutout).representation(using: .png, properties: [:])
        else { throw ConversionError.failed("Could not create the cutout") }
        let output = suffixedOutput(for: source, suffix: "cutout", extension: "png")
        try data.write(to: output, options: .withoutOverwriting)
        return .saved(output, source: source)
    }

    /// An output beside the source (or in the fallback folder) named "<stem>-<suffix>.<ext>".
    static func suffixedOutput(for source: URL, suffix: String, extension ext: String) -> URL {
        let stem = source.deletingPathExtension().lastPathComponent
        return OutputNamer.uniqueURL(for: source.deletingLastPathComponent().appendingPathComponent("\(stem)-\(suffix).\(ext)"), extension: ext)
    }

    /// Scales an image down in its own format, never up. Rotation is baked in, metadata kept,
    /// and every frame of an animated GIF or multi-page TIFF is resized.
    private static func resizeImage(_ source: URL, mode: WheelAction.ResizeMode) throws -> ConversionResult {
        let ext = source.pathExtension.lowercased()
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(imageSource) > 0,
              let destinationType = imageType(ext),
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ConversionError.failed("Unable to read this image") }
        let longest = max(width, height)
        let (target, suffix): (Int, String) = switch mode {
        case .half: (max(1, longest / 2), "half")
        case .fit(let limit): (min(limit, longest), "\(limit)px")
        }
        guard target < longest else { return ConversionResult(message: "\(source.lastPathComponent) already fits within \(target) px") }
        let output = suffixedOutput(for: source, suffix: suffix, extension: ext)
        let frameCount = ["gif", "tiff", "tif"].contains(ext) ? CGImageSourceGetCount(imageSource) : 1
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, destinationType, frameCount, nil) else {
            throw ConversionError.failed("Could not create \(ext.uppercased())")
        }
        if let containerProperties = CGImageSourceCopyProperties(imageSource, nil) { CGImageDestinationSetProperties(destination, containerProperties) }
        for index in 0..<frameCount {
            guard let frame = CGImageSourceCreateThumbnailAtIndex(imageSource, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: target
            ] as CFDictionary) else { continue }
            var frameProperties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? [CFString: Any] ?? [:]
            frameProperties[kCGImagePropertyOrientation] = 1
            frameProperties[kCGImagePropertyTIFFDictionary] = nil // holds a second orientation tag
            if removesLocation { frameProperties[kCGImagePropertyGPSDictionary] = nil }
            CGImageDestinationAddImage(destination, frame, frameProperties as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw ConversionError.failed("Could not write \(ext.uppercased())")
        }
        return .saved(output, source: source)
    }

    /// Re-encodes a lossy image (JPEG, HEIC, AVIF) at quality 0.7, keeping metadata. Kept only if smaller.
    private static func compressImage(_ source: URL) throws -> ConversionResult {
        let ext = source.pathExtension.lowercased()
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil), CGImageSourceGetCount(imageSource) > 0,
              let destinationType = imageType(ext) else { throw ConversionError.failed("Unable to read this image") }
        let output = suffixedOutput(for: source, suffix: "compressed", extension: ext)
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, destinationType, 1, nil) else {
            throw ConversionError.failed("Could not create \(ext.uppercased())")
        }
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.7]
        if removesLocation { options[kCGImagePropertyGPSDictionary] = kCFNull }
        CGImageDestinationAddImageFromSource(destination, imageSource, 0, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw ConversionError.failed("Could not write \(ext.uppercased())")
        }
        let before = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let after = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard after > 0, after < before else {
            try? FileManager.default.removeItem(at: output)
            return ConversionResult(message: "\(source.lastPathComponent) is already as small as it gets")
        }
        let saved = ByteCountFormatter.string(fromByteCount: Int64(before - after), countStyle: .file)
        return ConversionResult(message: "Compressed · \(output.lastPathComponent) · \(saved) smaller", outputs: [output])
    }

    /// SVG through AppKit's native SVG renderer: PDF stays vector; raster formats render with the
    /// longest side at least 1024 px (and at least 2×), so small icon-sized SVGs come out crisp.
    private static func convertSVG(_ source: URL, format: String, output: URL) throws -> ConversionResult {
        guard let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else {
            throw ConversionError.failed("Unable to read this SVG")
        }
        let size = image.size
        let draw: (CGContext, CGRect) -> Void = { context, rect in
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        if format == "pdf" {
            try PDFBuilder.svgPDF(image).write(to: output, options: .withoutOverwriting)
            return .saved(output, source: source)
        }
        guard let destinationType = imageType(format) else {
            throw ConversionError.unsupported("SVG to \(format.uppercased()) isn't available.")
        }
        let longest = max(size.width, size.height)
        let scale = min(max(2, 1024 / longest), 8192 / longest)
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.failed("Unable to allocate an image for this SVG") }
        if ["jpeg", "jpg", "bmp"].contains(format) { // No alpha channel: composite onto white rather than black.
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.interpolationQuality = .high
        draw(context, CGRect(x: 0, y: 0, width: width, height: height))
        guard let raster = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, destinationType, 1, nil) else {
            throw ConversionError.failed("Could not create \(format.uppercased())")
        }
        CGImageDestinationAddImage(destination, raster, nil)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: output)
            throw ConversionError.failed("Could not write \(format.uppercased())")
        }
        return .saved(output, source: source)
    }

    /// The first frame rotated upright, or nil when the image has no rotation to apply.
    private static func uprightImage(from source: CGImageSource) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation != 1,
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ] as CFDictionary)
    }

    private static func avFileType(_ format: String) -> AVFileType? {
        ["mp4": AVFileType.mp4, "mov": .mov, "m4a": .m4a][format]
    }

    /// Exports with AVFoundation. Returns false when AVFoundation can't read the source
    /// (for example MKV or WebM), so the caller can fall back to ffmpeg.
    private static func exportWithAVFoundation(_ source: URL, to output: URL, as fileType: AVFileType, progress: ProgressHandler?) async throws -> Bool {
        let asset = AVURLAsset(url: source)
        guard (try? await asset.load(.isReadable)) == true else { return false }
        let preset = fileType == .m4a ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
        guard await AVAssetExportSession.compatibility(ofExportPreset: preset, with: asset, outputFileType: fileType),
              let session = AVAssetExportSession(asset: asset, presetName: preset) else { return false }
        let observer = Task {
            for await state in session.states(updateInterval: 0.2) {
                if case .exporting(let exportProgress) = state { progress?(exportProgress.fractionCompleted) }
            }
        }
        defer { observer.cancel() }
        do {
            try await session.export(to: output, as: fileType) // Cancels with the calling task.
        } catch {
            try? FileManager.default.removeItem(at: output)
            if Task.isCancelled { throw CancellationError() }
            throw ConversionError.failed("Export failed: \(error.localizedDescription)")
        }
        return true
    }

    private static func convertText(source: URL, format: String, output: URL) throws -> ConversionResult {
        let sourceExtension = source.pathExtension.lowercased()
        let sourceData = try Data(contentsOf: source)
        let attributed: NSAttributedString
        if sourceExtension == "rtf" || sourceExtension == "html" {
            let type: NSAttributedString.DocumentType = sourceExtension == "rtf" ? .rtf : .html
            attributed = try NSAttributedString(data: sourceData, options: [.documentType: type], documentAttributes: nil)
        } else {
            guard let text = String(data: sourceData, encoding: .utf8) else {
                throw ConversionError.failed("This text file isn't valid UTF-8.")
            }
            // Markdown is rendered (headings, lists, quotes, code, tables, images); TXT output then drops the markup symbols.
            attributed = sourceExtension == "md"
                ? try MarkdownRenderer.render(text, baseURL: source.deletingLastPathComponent())
                : NSAttributedString(string: text)
        }

        let data: Data
        switch format {
        case "txt", "md": data = Data((sourceExtension == "md" ? MarkdownRenderer.plainText(of: attributed) : attributed.string).utf8)
        case "rtf":
            data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        case "html":
            data = try attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.html])
        case "pdf":
            let pages = try PDFBuilder.textPDF(attributed, to: output)
            return ConversionResult(message: "Saved \(output.lastPathComponent) · \(pages) page\(pages == 1 ? "" : "s")", outputs: [output])
        default: throw ConversionError.unsupported("Text to \(format.uppercased()) conversion isn't available.")
        }
        try data.write(to: output, options: .withoutOverwriting)
        return .saved(output, source: source)
    }

    /// Removes a partly written output if the tool fails or is cancelled.
    static func runWritingOutput(_ output: URL, _ body: () async throws -> Void) async throws {
        do { try await body() } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
    }

    /// Runs a tool. With `captureOutput`, returns everything it printed (and never throws on a non-zero exit);
    /// otherwise stdout is discarded and a failure throws the tool's last error lines.
    /// With `onOutputLine`, stdout is streamed to it line by line instead (used for ffmpeg's progress feed).
    static func run(_ executable: URL, arguments: [String], captureOutput: Bool = false, directory: URL? = nil,
                            onOutputLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": CLIToolResolver.path]) { $1 }
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    // Read as output arrives so a chatty tool (ffmpeg) can't fill the pipe and stall. A reader
                    // thread drains to end-of-file, and the result waits for it, so the tool's last lines (its
                    // error message) can't be lost to a race with the exit notification.
                    let pipe = Pipe()
                    let collected = OutputTail()
                    let drained = DispatchGroup()
                    drained.enter()
                    let reader = pipe.fileHandleForReading
                    Thread.detachNewThread {
                        while case let chunk = reader.availableData, !chunk.isEmpty { collected.append(chunk) }
                        drained.leave()
                    }
                    process.standardOutput = captureOutput ? pipe : FileHandle.nullDevice
                    process.standardError = pipe
                    let lines = Pipe()
                    if let onOutputLine {
                        let splitter = LineSplitter(onLine: onOutputLine)
                        lines.fileHandleForReading.readabilityHandler = { handle in splitter.append(handle.availableData) }
                        process.standardOutput = lines
                    }
                    process.terminationHandler = { task in
                        lines.fileHandleForReading.readabilityHandler = nil
                        // A helper the tool started (hdiutil's, say) can keep the pipe open after it exits;
                        // don't wait on that forever.
                        _ = drained.wait(timeout: .now() + 2)
                        let output = collected.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if captureOutput { continuation.resume(returning: output.isEmpty ? "Completed" : output) }
                        else if task.terminationStatus == 0 { continuation.resume(returning: "Completed") }
                        else { continuation.resume(throwing: ConversionError.failed(failureSummary(tool: executable.lastPathComponent, output: output))) }
                    }
                    do { try process.run() } catch {
                        try? pipe.fileHandleForWriting.close() // ends the reader thread
                        continuation.resume(throwing: error)
                    }
                }
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    /// A media file's duration in seconds, from ffprobe (installed with ffmpeg), or nil if unknown.
    static func mediaDuration(_ source: URL) async -> Double? {
        guard let ffprobe = CLIToolResolver.executable("ffprobe"),
              let output = try? await run(ffprobe, arguments: ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", source.path], captureOutput: true),
              let seconds = Double(output.trimmingCharacters(in: .whitespacesAndNewlines)), seconds > 0 else { return nil }
        return seconds
    }

    /// Fraction done from one line of ffmpeg's `-progress` feed ("out_time_us=1500000"), or nil for other lines.
    static func ffmpegProgress(_ line: String, duration: Double) -> Double? {
        guard line.hasPrefix("out_time_us="), let microseconds = Double(line.dropFirst("out_time_us=".count)), duration > 0 else { return nil }
        return min(max(microseconds / 1_000_000 / duration, 0), 1)
    }

    /// The last few meaningful lines a tool printed, e.g. "ffmpeg: clip.mkv: Invalid data found when processing input".
    static func failureSummary(tool: String, output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return "\(tool) failed" }
        return "\(tool): " + lines.suffix(3).joined(separator: " · ")
    }
}

/// Splits streamed output into lines, holding a partial line until the rest arrives.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let onLine: @Sendable (String) -> Void
    init(onLine: @escaping @Sendable (String) -> Void) { self.onLine = onLine }
    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let complete: [String] = lock.withLock {
            pending.append(chunk)
            guard let lastNewline = pending.lastIndex(of: 0x0A) else { return [] }
            let text = String(decoding: pending[..<lastNewline], as: UTF8.self)
            pending.removeSubrange(...lastNewline)
            return text.split(separator: "\n").map(String.init)
        }
        complete.forEach(onLine)
    }
}

/// Thread-safe tail of a process's output, capped so a long encode can't grow memory without bound.
private final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit = 64 * 1024
    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        lock.withLock {
            data.append(chunk)
            if data.count > limit { data.removeFirst(data.count - limit) }
        }
    }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
}

extension ConversionRouter {
    /// Rasterizes the visible (crop box) area of a page onto white, honoring box origin and page rotation.
    static func renderPNG(_ page: CGPDFPage, scale: CGFloat) throws -> Data {
        guard let data = NSBitmapImageRep(cgImage: try renderImage(page, scale: scale)).representation(using: .png, properties: [:])
        else { throw ConversionError.failed("Unable to encode PNG") }
        return data
    }

    static func renderImage(_ page: CGPDFPage, scale: CGFloat) throws -> CGImage {
        let box = page.getBoxRect(.cropBox)
        let quarterTurns = ((page.rotationAngle % 360) + 360) % 360 / 90
        let pointSize = quarterTurns % 2 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        let width = Int((pointSize.width * scale).rounded()), height = Int((pointSize.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ConversionError.failed("Unable to allocate an image for this page") }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        // Maps the crop box (any origin, any rotation) onto the output rect in points.
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pointSize), rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw ConversionError.failed("Unable to render this page") }
        return image
    }
}

extension ConversionRouter {
    /// App inspection actions act on one bundle; everything else writes files and can run per item.
    /// How many items of a batch run at once.
    static var batchWidth: Int { max(1, min(ProcessInfo.processInfo.activeProcessorCount, 4)) }

    static func isBatchable(_ kind: WheelAction.Kind) -> Bool {
        switch kind {
        case .chooseFile, .showContents, .copyBundleID, .signature, .combinePDF, .archive, .group: false
        default: true
        }
    }

    /// Runs an action over a selection with bounded concurrency. One failure doesn't stop the rest:
    /// the result reports how many succeeded and why the others failed. Throws only if every item
    /// failed or the task was cancelled.
    static func performBatch(_ kind: WheelAction.Kind, on urls: [URL], progress: ProgressHandler? = nil) async throws -> ConversionResult {
        do {
            let result = try await runBatch(kind, on: urls, progress: progress)
            if result.failures > 0 {
                Log.conversion.error("\(String(describing: kind), privacy: .public): \(result.failures) of \(urls.count) failed · \(result.message, privacy: .private)")
            }
            return result
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.conversion.error("\(String(describing: kind), privacy: .public) failed on \(urls.map(\.lastPathComponent).joined(separator: ", "), privacy: .private): \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    private static func runBatch(_ kind: WheelAction.Kind, on urls: [URL], progress: ProgressHandler?) async throws -> ConversionResult {
        if case .combinePDF = kind { return try await combinePDF(urls, progress: progress) }
        if case .archive(let format) = kind { return try await ArchiveTools.compress(urls, as: format) }
        let items = isBatchable(kind) ? urls : Array(urls.prefix(1))
        guard items.count > 1 else {
            guard let url = items.first else { throw ConversionError.failed("Choose a file before starting a conversion.") }
            return try await perform(kind, on: url, progress: progress)
        }
        var outputs: [URL] = []
        var failures: [(name: String, reason: String)] = []
        var finished = 0
        let width = batchWidth
        try await withThrowingTaskGroup(of: (URL, Result<ConversionResult, Error>).self) { group in
            var pending = items.makeIterator()
            func attempt(_ url: URL) -> @Sendable () async -> (URL, Result<ConversionResult, Error>) {
                { do { return (url, .success(try await perform(kind, on: url))) } catch { return (url, .failure(error)) } }
            }
            for _ in 0..<width { if let url = pending.next() { group.addTask(operation: attempt(url)) } }
            while let (url, result) = try await group.next() {
                try Task.checkCancellation()
                finished += 1
                progress?(Double(finished) / Double(items.count))
                switch result {
                case .success(let item): outputs += item.outputs
                case .failure(let error): failures.append((url.lastPathComponent, error.localizedDescription))
                }
                if let url = pending.next() { group.addTask(operation: attempt(url)) }
            }
        }
        let succeeded = items.count - failures.count
        guard let firstFailure = failures.first else {
            return ConversionResult(message: "Done · \(items.count) files", outputs: outputs)
        }
        let others = failures.count > 1 ? " (+\(failures.count - 1) more)" : ""
        let message = "\(succeeded) of \(items.count) done · \(firstFailure.name): \(firstFailure.reason)\(others)"
        if succeeded == 0 { throw ConversionError.failed(message) }
        return ConversionResult(message: message, outputs: outputs, failures: failures.count)
    }
}

extension ConversionRouter {
    /// A readable, unlocked PDF.
    private static func openPDF(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw ConversionError.failed("Unable to open PDF") }
        guard !document.isLocked else { throw ConversionError.failed("\(url.lastPathComponent) is password-protected") }
        return document
    }

    /// A combined PDF is named after the folder its files came from ("Receipts.pdf"), or "Combined"
    /// when that folder is a catch-all such as Desktop or Downloads.
    static func combinedName(for folder: URL, fallback: String = "Combined") -> String {
        let fileManager = FileManager.default
        let catchAll = [FileManager.SearchPathDirectory.desktopDirectory, .downloadsDirectory, .documentDirectory, .picturesDirectory]
            .compactMap { fileManager.urls(for: $0, in: .userDomainMask).first?.standardizedFileURL.path }
            + [fileManager.homeDirectoryForCurrentUser.standardizedFileURL.path, "/"]
        let name = folder.lastPathComponent
        return catchAll.contains(folder.standardizedFileURL.path) || name.isEmpty || name == "/" ? fallback : name
    }

    /// All selected images and PDFs as one PDF, in Finder's filename order (img2 before img10),
    /// named after their folder (see combinedName) beside the first file.
    static func combinePDF(_ urls: [URL], progress: ProgressHandler?) async throws -> ConversionResult {
        let ordered = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = ordered.first else { throw ConversionError.failed("Choose files to combine.") }
        let folder = first.deletingLastPathComponent()
        let output = OutputNamer.uniqueURL(for: folder.appendingPathComponent(combinedName(for: folder)).appendingPathExtension("pdf"), extension: "pdf")
        let pages = try await PDFBuilder.combine(ordered, into: output, progress: progress)
        return ConversionResult(message: "Combined \(ordered.count) file\(ordered.count == 1 ? "" : "s") · \(output.lastPathComponent) · \(pages) page\(pages == 1 ? "" : "s")",
                                outputs: [output])
    }
}

extension ConversionRouter {
    /// Set to remove GPS data from photos when converting, resizing or compressing them
    /// (the "Remove Location When Converting" menu option). Tests override it per task.
    @TaskLocal static var removesLocationOverride: Bool?
    static var removesLocation: Bool { removesLocationOverride ?? UserDefaults.standard.bool(forKey: "removeLocationWhenConverting") }
    /// ImageIO options that drop GPS data from a copied image, when that's wanted.
    private static var locationRemoval: CFDictionary? {
        removesLocation ? [kCGImagePropertyGPSDictionary: kCFNull] as CFDictionary : nil
    }

    /// A copy of a photo without its GPS location, keeping everything else (pixels untouched where the
    /// format allows). Photos with no location are left alone.
    static func removeLocation(from source: URL) throws -> ConversionResult {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, nil), let type = CGImageSourceGetType(imageSource) else {
            throw ConversionError.failed("Unable to read this image")
        }
        let count = CGImageSourceGetCount(imageSource)
        let hasLocation = (0..<count).contains {
            (CGImageSourceCopyPropertiesAtIndex(imageSource, $0, nil) as? [CFString: Any])?[kCGImagePropertyGPSDictionary] != nil
        }
        guard hasLocation else { return ConversionResult(message: "\(source.lastPathComponent) has no location data") }
        let ext = source.pathExtension.lowercased()
        let output = suffixedOutput(for: source, suffix: "no-location", extension: ext)
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, type, count, nil) else {
            throw ConversionError.failed("Could not create \(ext.uppercased())")
        }
        // Lossless metadata rewrite where ImageIO supports it (JPEG, PNG, TIFF); otherwise copy each frame without GPS.
        // The source's own metadata has to be passed in, or the copy keeps none of it.
        var options: [CFString: Any] = [kCGImageMetadataShouldExcludeGPS: true, kCGImageDestinationMergeMetadata: true]
        options[kCGImageDestinationMetadata] = CGImageSourceCopyMetadataAtIndex(imageSource, 0, nil)
        if !CGImageDestinationCopyImageSource(destination, imageSource, options as CFDictionary, nil) {
            guard let fallback = CGImageDestinationCreateWithURL(output as CFURL, type, count, nil) else {
                throw ConversionError.failed("Could not create \(ext.uppercased())")
            }
            for index in 0..<count {
                CGImageDestinationAddImageFromSource(fallback, imageSource, index, [kCGImagePropertyGPSDictionary: kCFNull] as CFDictionary)
            }
            guard CGImageDestinationFinalize(fallback) else {
                try? FileManager.default.removeItem(at: output)
                throw ConversionError.failed("Could not write \(ext.uppercased())")
            }
        }
        return .saved(output, source: source)
    }
}
