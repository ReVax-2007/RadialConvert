import AppIntents
import Foundation

/// Formats offered to the Shortcuts app's "Convert Files" action.
enum ConvertFormat: String, AppEnum {
    case png, jpeg, heic, pdf, pdfNoMargin, tiff, gif, mp4, mov, m4a, mp3, wav, txt, html, rtf

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Format"
    static let caseDisplayRepresentations: [ConvertFormat: DisplayRepresentation] = [
        .png: "PNG", .jpeg: "JPEG", .heic: "HEIC", .pdf: "PDF", .pdfNoMargin: "PDF (No Margin)", .tiff: "TIFF", .gif: "GIF",
        .mp4: "MP4", .mov: "MOV", .m4a: "M4A", .mp3: "MP3", .wav: "WAV", .txt: "Plain Text", .html: "HTML", .rtf: "RTF",
    ]

    var kind: WheelAction.Kind { self == .pdfNoMargin ? .imageSizedPDF : .convert(rawValue) }
}

/// Files handed over by Shortcuts as local URLs. Files that exist only as data (from another action)
/// are written to a temporary folder first, and their results land beside them there.
private func localURLs(for files: [IntentFile]) throws -> [URL] {
    try files.map { file in
        if let url = file.fileURL { return url }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RadialConvert-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(file.filename)
        try file.data.write(to: url)
        return url
    }
}

private func run(_ kind: WheelAction.Kind, on files: [IntentFile]) async throws -> [IntentFile] {
    let urls = try localURLs(for: files)
    guard !urls.isEmpty else { throw ConversionError.failed("No files were given") }
    let result = try await ConversionRouter.performBatch(kind, on: urls)
    guard !result.outputs.isEmpty else { throw ConversionError.failed(result.message) }
    return result.outputs.map { IntentFile(fileURL: $0, filename: $0.lastPathComponent) }
}

struct ConvertFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Convert Files"
    static let description = IntentDescription("Converts files to another format with RadialConvert. Results are saved beside the originals, or in the folder chosen in RadialConvert's menu.")

    @Parameter(title: "Files", supportedContentTypes: [.item])
    var files: [IntentFile]

    @Parameter(title: "Format", default: .pdf)
    var format: ConvertFormat

    static var parameterSummary: some ParameterSummary { Summary("Convert \(\.$files) to \(\.$format)") }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await run(format.kind, on: files))
    }
}

struct CombinePDFIntent: AppIntent {
    static let title: LocalizedStringResource = "Combine into PDF"
    static let description = IntentDescription("Combines images and PDFs into one PDF, in filename order, with searchable text for scans and photos.")

    @Parameter(title: "Files", supportedContentTypes: [.image, .pdf])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Combine \(\.$files) into a PDF") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let pdf = try await run(.combinePDF, on: files).first else { throw ConversionError.failed("Nothing to combine") }
        return .result(value: pdf)
    }
}

struct RemoveLocationIntent: AppIntent {
    static let title: LocalizedStringResource = "Remove Location from Photos"
    static let description = IntentDescription("Saves copies of photos without the GPS location, keeping the rest of their details.")

    @Parameter(title: "Photos", supportedContentTypes: [.image])
    var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await run(.removeLocation, on: files))
    }
}

/// Archive formats offered to the Shortcuts app's "Compress Files" action.
enum ArchiveFormat: String, AppEnum {
    case zip, sevenZip, rar, dmg, tarGz, tarXz, tarBz2, tar, tarZst, tarLz4, tarLz, tarLzma, tarZ, cpio, xar, iso

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Archive Format"
    static let caseDisplayRepresentations: [ArchiveFormat: DisplayRepresentation] = [
        .zip: "ZIP", .sevenZip: "7Z", .rar: "RAR", .dmg: "Disk Image (DMG)", .tarGz: "TAR.GZ", .tarXz: "TAR.XZ", .tarBz2: "TAR.BZ2",
        .tar: "TAR", .tarZst: "TAR.ZST", .tarLz4: "TAR.LZ4", .tarLz: "TAR.LZ", .tarLzma: "TAR.LZMA", .tarZ: "TAR.Z",
        .cpio: "CPIO", .xar: "XAR", .iso: "ISO",
    ]

    var fileExtension: String {
        switch self {
        case .sevenZip: "7z"
        case .tarGz: "tar.gz"
        case .tarXz: "tar.xz"
        case .tarBz2: "tar.bz2"
        case .tarZst: "tar.zst"
        case .tarLz4: "tar.lz4"
        case .tarLz: "tar.lz"
        case .tarLzma: "tar.lzma"
        case .tarZ: "tar.Z"
        default: rawValue
        }
    }
}

struct CompressFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Compress Files"
    static let description = IntentDescription("Puts files and folders into one archive: ZIP, 7Z, RAR, DMG, TAR (gz, xz, bz2, zst, lz4, lz, lzma, Z), CPIO, XAR or ISO.")

    @Parameter(title: "Files", supportedContentTypes: [.item])
    var files: [IntentFile]

    @Parameter(title: "Format", default: .zip)
    var format: ArchiveFormat

    static var parameterSummary: some ParameterSummary { Summary("Compress \(\.$files) as \(\.$format)") }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        guard let archive = try await run(.archive(format.fileExtension), on: files).first else { throw ConversionError.failed("Nothing to compress") }
        return .result(value: archive)
    }
}

struct ExtractArchiveIntent: AppIntent {
    static let title: LocalizedStringResource = "Extract Archives"
    static let description = IntentDescription("Unpacks ZIP, 7Z, RAR, DMG, ISO, TAR in any compression, CPIO, XAR, PKG, CAB, LHA, DEB, RPM, JAR/APK/IPA/EPUB and single GZ, BZ2, XZ, Z, ZST, LZ4, LZ or LZMA files beside them.")

    @Parameter(title: "Archives", supportedContentTypes: [.item])
    var files: [IntentFile]

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        .result(value: try await run(.extractArchive, on: files))
    }
}

struct RadialConvertShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ConvertFilesIntent(), phrases: ["Convert files with \(.applicationName)"],
                    shortTitle: "Convert Files", systemImageName: "arrow.triangle.2.circlepath")
        AppShortcut(intent: CombinePDFIntent(), phrases: ["Make a PDF with \(.applicationName)"],
                    shortTitle: "Combine into PDF", systemImageName: "doc.on.doc")
    }
}
