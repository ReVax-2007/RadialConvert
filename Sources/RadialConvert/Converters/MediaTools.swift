import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Audio conversions and video stills. Native AVFoundation first; ffmpeg (when installed) for what
/// macOS can't do on its own: MP3 output, silence trimming, and frames from WebM/MKV.
enum MediaTools {
    /// Audio formats macOS reads and writes itself.
    static let nativeAudioFormats = ["m4a", "wav", "aiff", "flac"]

    /// Audio-only files (M4A counts, even though it's also an MPEG-4 container).
    static func isAudio(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true
    }

    private static func audioSettings(_ format: String, from file: AVAudioFormat, bitDepth: Int) -> [String: Any] {
        let channels = Int(file.channelCount)
        switch format {
        case "m4a":
            // AAC tops out at 48 kHz. High-quality VBR rather than a fixed bitrate, which low sample rates can't take.
            return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: min(file.sampleRate, 48_000), AVNumberOfChannelsKey: channels,
                    AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue]
        case "flac":
            return [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: file.sampleRate, AVNumberOfChannelsKey: channels]
        default: // WAV and AIFF: uncompressed PCM at the source's bit depth (16-bit from compressed sources).
            return [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: file.sampleRate, AVNumberOfChannelsKey: channels,
                    AVLinearPCMBitDepthKey: bitDepth, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: format == "aiff"]
        }
    }

    static func convertAudio(_ source: URL, to format: String, output: URL, progress: ProgressHandler?) async throws -> ConversionResult {
        let input: AVAudioFile
        do { input = try AVAudioFile(forReading: source) } catch { throw ConversionError.failed("Unable to read \(source.lastPathComponent)") }
        let sourceDepth = input.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? 16
        let settings = audioSettings(format, from: input.fileFormat, bitDepth: [16, 24, 32].contains(sourceDepth) ? sourceDepth : 16)
        try await ConversionRouter.runWritingOutput(output) {
            let writer = try AVAudioFile(forWriting: output, settings: settings, commonFormat: input.processingFormat.commonFormat,
                                         interleaved: input.processingFormat.isInterleaved)
            defer { writer.close() }
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 32_768) else {
                throw ConversionError.failed("Could not convert \(source.lastPathComponent)")
            }
            while input.framePosition < input.length {
                try Task.checkCancellation()
                try input.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try writer.write(from: buffer)
                progress?(Double(input.framePosition) / Double(max(input.length, 1)))
            }
        }
        return .saved(output, source: source)
    }

    /// Cuts silence from the start and end (quieter than -50 dB), keeping the format.
    static func trimSilence(_ source: URL) async throws -> ConversionResult {
        guard let ffmpeg = CLIToolResolver.executable("ffmpeg") else { throw ConversionError.unsupported("Trim Silence needs ffmpeg (brew install ffmpeg)") }
        let ext = source.pathExtension.lowercased()
        let output = ConversionRouter.suffixedOutput(for: source, suffix: "trimmed", extension: ext)
        let edge = "silenceremove=start_periods=1:start_silence=0.05:start_threshold=-50dB"
        try await ConversionRouter.runWritingOutput(output) {
            _ = try await ConversionRouter.run(ffmpeg, arguments: ["-nostats", "-loglevel", "error", "-n", "-i", source.path,
                                                                   "-af", "\(edge),areverse,\(edge),areverse", output.path])
        }
        return .saved(output, source: source)
    }

    // MARK: Video stills

    private static func generator(for source: URL) async -> (AVAssetImageGenerator, Double)? {
        let asset = AVURLAsset(url: source)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let duration = try? await asset.load(.duration).seconds, duration > 0 else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)
        return (generator, duration)
    }

    private static func writeJPEG(_ image: CGImage, to url: URL) throws {
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            throw ConversionError.failed("Unable to encode JPEG")
        }
        try data.write(to: url, options: .withoutOverwriting)
    }

    /// A poster frame a tenth of the way in (past fade-ins and black leaders), as JPEG.
    static func extractFrame(_ source: URL) async throws -> ConversionResult {
        let output = ConversionRouter.suffixedOutput(for: source, suffix: "frame", extension: "jpg")
        if let (generator, duration) = await generator(for: source) {
            let (image, _) = try await generator.image(at: CMTime(seconds: duration * 0.1, preferredTimescale: 600))
            try writeJPEG(image, to: output)
            return .saved(output, source: source)
        }
        guard let ffmpeg = CLIToolResolver.executable("ffmpeg") else { throw ConversionError.unsupported("This video format needs ffmpeg (brew install ffmpeg)") }
        let at = (await ConversionRouter.mediaDuration(source) ?? 10) * 0.1
        try await ConversionRouter.runWritingOutput(output) {
            _ = try await ConversionRouter.run(ffmpeg, arguments: ["-nostats", "-loglevel", "error", "-n", "-ss", String(format: "%.2f", at), "-i", source.path,
                                                                   "-frames:v", "1", "-q:v", "2", output.path])
        }
        return .saved(output, source: source)
    }

    /// Twelve evenly spaced frames in a 4 × 3 grid with their timestamps, as one JPEG.
    static func contactSheet(_ source: URL, progress: ProgressHandler? = nil) async throws -> ConversionResult {
        let output = ConversionRouter.suffixedOutput(for: source, suffix: "contact-sheet", extension: "jpg")
        let columns = 4, rows = 3, count = columns * rows
        guard let (generator, duration) = await generator(for: source) else {
            guard let ffmpeg = CLIToolResolver.executable("ffmpeg") else { throw ConversionError.unsupported("This video format needs ffmpeg (brew install ffmpeg)") }
            let seconds = await ConversionRouter.mediaDuration(source) ?? 60
            try await ConversionRouter.runWritingOutput(output) {
                _ = try await ConversionRouter.run(ffmpeg, arguments: ["-nostats", "-loglevel", "error", "-n", "-i", source.path, "-vf",
                                                                       "fps=\(Double(count) / seconds),scale=480:-2,tile=\(columns)x\(rows):padding=8:margin=8",
                                                                       "-frames:v", "1", "-q:v", "3", output.path])
            }
            return .saved(output, source: source)
        }
        generator.maximumSize = CGSize(width: 480, height: 480)
        var frames: [(CGImage, Double)] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let time = duration * (Double(index) + 0.5) / Double(count)
            frames.append((try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image, time))
            progress?(Double(index + 1) / Double(count))
        }
        guard let size = frames.first.map({ CGSize(width: $0.0.width, height: $0.0.height) }) else { throw ConversionError.failed("No frames found") }
        let gap = 8, width = columns * Int(size.width) + (columns + 1) * gap, height = rows * Int(size.height) + (rows + 1) * gap
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ConversionError.failed("Could not draw the contact sheet")
        }
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, max(11, size.height / 14), nil)
        for (index, (image, time)) in frames.enumerated() {
            let column = index % columns, row = index / columns
            let rect = CGRect(x: gap + column * (Int(size.width) + gap), y: height - (row + 1) * (Int(size.height) + gap),
                              width: Int(size.width), height: Int(size.height))
            context.draw(image, in: rect)
            let stamp = String(format: "%d:%02d", Int(time) / 60, Int(time) % 60)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: stamp, attributes: [.font: font, .foregroundColor: CGColor.white]))
            let bounds = CTLineGetBoundsWithOptions(line, [])
            context.setFillColor(CGColor(gray: 0, alpha: 0.6))
            context.fill(CGRect(x: rect.minX + 4, y: rect.minY + 4, width: bounds.width + 8, height: bounds.height + 6))
            context.textPosition = CGPoint(x: rect.minX + 8, y: rect.minY + 7 - bounds.minY)
            CTLineDraw(line, context)
        }
        guard let sheet = context.makeImage() else { throw ConversionError.failed("Could not draw the contact sheet") }
        try writeJPEG(sheet, to: output)
        return .saved(output, source: source)
    }
}
