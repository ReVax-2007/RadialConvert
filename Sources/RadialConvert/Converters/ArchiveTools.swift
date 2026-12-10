import Foundation

/// Archives with the tools built into macOS: `bsdtar` (libarchive) writes and reads most formats,
/// `ditto` (what Archive Utility uses) unpacks ZIPs, `hdiutil` makes and opens disk images, and
/// Apple's `gunzip` undoes single-file gzip, bzip2, xz and compress (.Z). RAR archives are made with
/// RARLAB's `rar`; Zstandard and LZ4 need Homebrew's `zstd` and `lz4`.
///
/// Extraction follows The Unarchiver, whose engine (XADMaster, LGPL) ships as the `unar` tool:
/// the same format list, split archives, a lone item without an extra folder, the archive's
/// date on the folder it makes, and the download warning (quarantine) passed on to what came out.
enum ArchiveTools {
    /// Formats offered under Archive, in wheel order (the wheel shows eight per page).
    static let writableFormats = ["zip", "7z", "rar", "dmg", "tar.gz", "tar.xz", "tar.bz2", "tar",
                                  "tar.zst", "tar.lz4", "tar.lz", "tar.lzma", "tar.Z", "cpio", "xar", "iso"]

    /// The formats the wheel offers: those whose tool is on this Mac. RAR appears once RARLAB's rar is
    /// installed, Zstandard and LZ4 once Homebrew's zstd and lz4 are, so no slice is a dead end.
    static var availableFormats: [String] {
        writableFormats.filter { requiredTools[$0].map { CLIToolResolver.executable($0) != nil } ?? true }
    }

    /// availableFormats with the last one used first, so a regular choice sits on the first page.
    static var wheelFormats: [String] {
        let formats = availableFormats
        guard let last = lastFormat, formats.contains(last) else { return formats }
        return [last] + formats.filter { $0 != last }
    }

    /// Where the last format is kept; tests swap in their own so parallel runs don't reorder each other.
    @TaskLocal static var preferences: UserDefaults = .standard
    static var lastFormat: String? {
        get { preferences.string(forKey: "lastArchiveFormat") }
        set { preferences.set(newValue, forKey: "lastArchiveFormat") }
    }

    /// Command-line tools (see HelperTool) a format needs beyond macOS.
    private static let requiredTools = ["rar": "rar", "tar.zst": "zstd", "tar.lz4": "lz4",
                                        "zst": "zstd", "lz4": "lz4", "lz": "lzip", "lzma": "xz", "unar": "unar"]

    /// Archive extensions that can be unpacked, multi-part ones first so "tar.gz" wins over "gz".
    /// ZIP-based packages (JAR, APK, IPA, EPUB…) and installer packages (PKG is XAR) count too.
    private static let archiveSuffixes = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst", "tar.lz4", "tar.lzma", "tar.lz", "tar.z",
                                          "tgz", "tbz", "tbz2", "txz", "tzst", "tlz", "taz",
                                          "tar", "zip", "zipx", "7z", "rar", "dmg", "cpio", "cpgz", "xar", "pkg", "pax", "iso",
                                          "cab", "lha", "lzh", "ar", "a", "deb", "rpm", "warc",
                                          "jar", "war", "ear", "apk", "ipa", "xpi", "epub", "whl",
                                          "cbz", "cbr", "gtar", "tar-gz", "tar-z", "xip"] + unarSuffixes
    /// Formats only XADMaster (`unar`) reads: classic Mac (StuffIt, BinHex, Compact Pro…), DOS and
    /// Windows (ACE, ARJ, ARC, ZOO, ALZip, MSI), disc images (NRG, MDF, CDI), Amiga disks and more.
    /// These are the formats The Unarchiver registers that libarchive doesn't handle.
    private static let unarSuffixes = ["sit", "sitx", "hqx", "macbin", "sea", "cpt", "pit", "now", "dd",
                                       "ace", "arj", "arc", "spk", "zoo", "lbr", "lqr", "lzr", "pma", "ha", "alz", "msi",
                                       "nrg", "mdf", "cdi", "adf", "adz", "dms", "lzx", "dcs", "pkd", "xms", "zom", "pp",
                                       "nsa", "sar", "gzip", "bzip2", "bz"]
    /// Single compressed files (not archives): "notes.txt.gz" unpacks to "notes.txt".
    private static let compressedSuffixes = ["gz", "bz2", "xz", "z", "zst", "lz4", "lz", "lzma"]

    private static func archiveSuffix(of url: URL) -> String? {
        let name = url.lastPathComponent.lowercased()
        if isLaterVolume(url) { return url.pathExtension.lowercased() }
        return archiveSuffixes.first { name.count > $0.count + 1 && name.hasSuffix("." + $0) }
    }

    /// The first part of a split archive in the old naming schemes ("movie.r00", "photos.z01",
    /// "backup.001"); only `unar` follows these to the other parts.
    private static func isLaterVolume(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext.range(of: "^([rza][0-9]{2}|[0-9]{3})$", options: .regularExpression) != nil && !url.deletingPathExtension().lastPathComponent.isEmpty
    }

    static func canExtract(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true else { return false } // a .pkg or .app bundle
        return archiveSuffix(of: url) != nil || compressedSuffixes.contains(url.pathExtension.lowercased())
    }

    /// The name without its archive extension: "photos.tar.gz" → "photos".
    static func stem(of url: URL) -> String {
        let name = url.lastPathComponent
        guard let suffix = archiveSuffix(of: url) else { return url.deletingPathExtension().lastPathComponent }
        return String(name.dropLast(suffix.count + 1))
    }

    private static func tool(for format: String) throws -> URL? {
        guard let required = requiredTools[format] else { return nil }
        guard let url = CLIToolResolver.executable(required) else {
            throw ConversionError.failed(".\(format) needs the \(required) tool. \(HelperTool.named(required)?.installHint ?? "Install \(required)").")
        }
        return url
    }

    /// One item becomes "<name>.<format>"; several become one archive named after their folder
    /// ("Archive.zip" when they're loose on the Desktop or in Downloads).
    static func compress(_ urls: [URL], as format: String) async throws -> ConversionResult {
        guard writableFormats.contains(format) else { throw ConversionError.failed("Can't create .\(format) archives") }
        let items = urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let first = items.first else { throw ConversionError.failed("Choose files to compress") }
        let folder = first.deletingLastPathComponent()
        guard items.allSatisfy({ $0.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }) else {
            throw ConversionError.failed("Select items from one folder to compress them together")
        }
        let helper = try tool(for: format)
        let name = items.count == 1 ? first.deletingPathExtension().lastPathComponent : ConversionRouter.combinedName(for: folder, fallback: "Archive")
        // uniqueURL drops one extension from the source, so give it a placeholder rather than "name.tar".
        let output = OutputNamer.uniqueURL(for: folder.appendingPathComponent(name).appendingPathExtension("archive"), extension: format)
        let names = items.map(\.lastPathComponent)
        try await ConversionRouter.runWritingOutput(output) {
            // Relative names from the shared folder, so the archive holds the items (a folder keeps its
            // own name), not their full paths.
            switch format {
            case "rar":
                _ = try await ConversionRouter.run(helper!, arguments: ["a", "-r", "-idq", "-x*.DS_Store", output.path] + names, directory: folder)
            case "dmg":
                // A compressed, read-only disk image; one folder becomes the volume itself.
                _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/hdiutil"),
                                                   arguments: ["create", "-quiet", "-format", "UDZO", "-volname", name]
                                                   + items.flatMap { ["-srcfolder", $0.path] } + [output.path])
            default:
                // bsdtar picks the format from the extension. --no-mac-metadata leaves out the "._"
                // AppleDouble files that other systems show as clutter.
                _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                                   arguments: ["-a", "-c", "--no-mac-metadata", "--exclude", ".DS_Store", "-f", output.path] + names,
                                                   directory: folder)
            }
        }
        lastFormat = format
        let size = ByteCountFormatter.string(fromByteCount: Int64((try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0), countStyle: .file)
        return ConversionResult(message: "Compressed \(items.count) item\(items.count == 1 ? "" : "s") · \(output.lastPathComponent) · \(size)", outputs: [output])
    }

    /// Unpacks an archive beside it, like Archive Utility: a single top-level item comes out as itself,
    /// several go into a folder named after the archive. `ditto`, `bsdtar` and the fallback tools keep
    /// entries such as "../x" or "/etc/x" inside the extraction folder, and bsdtar won't write through
    /// symlinks, so an archive can't write elsewhere.
    static func extract(_ source: URL) async throws -> ConversionResult {
        guard canExtract(source) else { throw ConversionError.failed("\(source.lastPathComponent) isn't an archive") }
        let folder = OutputNamer.outputFolder(for: source)
        let staging = folder.appendingPathComponent(".RadialConvert-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: staging) }
        do {
            switch archiveSuffix(of: source) {
            case "zip"? where legacyNameCharset(of: source) != nil:
                // ditto reads names that aren't UTF-8 as Mac Roman, garbling ZIPs made on Japanese,
                // Chinese or Korean Windows; bsdtar can be told their real encoding.
                _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/bsdtar"),
                                                   arguments: ["-x", "--options", "hdrcharset=" + legacyNameCharset(of: source)!, "-f", source.path, "-C", staging.path])
            case "zip"?:
                // ditto turns "._" entries back into extended attributes instead of leaving them as files.
                _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", source.path, staging.path])
            case "dmg"?:
                try await copyDiskImage(source, into: staging)
            case "xip"?:
                // Apple's own format for signed archives (Xcode ships as one); xip checks the signature.
                _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/xip"), arguments: ["--expand", source.path], directory: staging)
            case let suffix? where unarSuffixes.contains(suffix) || isLaterVolume(source):
                try await unpackWithUnar(source, into: staging)
            case _?:
                try await unpackWithBSDTar(source, into: staging)
            case nil:
                try await decompress(source, into: staging)
            }
        } catch let error as ConversionError where error.localizedDescription.localizedCaseInsensitiveContains("password") {
            // ditto, bsdtar and unar all stop at a password; there's no prompt here to enter one.
            throw ConversionError.failed("\(source.lastPathComponent) is password-protected. Open it with The Unarchiver or Archive Utility to enter the password.")
        }
        try propagateQuarantine(from: source, into: staging)
        // ISOs, disk images and some tars hold read-only folders, which can't be moved out of
        // staging, and would leave the user unable to tidy up what they unpacked.
        _ = try await ConversionRouter.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+w", staging.path])
        let items = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil)
            .filter { !["__MACOSX", ".DS_Store", ".Trashes", ".fseventsd", ".Spotlight-V100"].contains($0.lastPathComponent) }
        guard !items.isEmpty else { throw ConversionError.failed("\(source.lastPathComponent) is empty") }
        let destination: URL
        if items.count == 1, let item = items.first {
            destination = OutputNamer.uniqueURL(for: folder.appendingPathComponent(item.lastPathComponent), extension: item.pathExtension)
            try FileManager.default.moveItem(at: item, to: destination)
        } else {
            destination = OutputNamer.uniqueURL(for: folder.appendingPathComponent(stem(of: source)).appendingPathExtension("archive"), extension: "")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            for item in items { try FileManager.default.moveItem(at: item, to: destination.appendingPathComponent(item.lastPathComponent)) }
            // Like The Unarchiver, the folder it makes carries the archive's date, not today's.
            if let date = try? source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
            }
        }
        return ConversionResult(message: "Extracted · \(destination.lastPathComponent)", outputs: [destination])
    }

    /// bsdtar reads RAR (4 and 5), 7Z, CAB, ISO and the rest. For what it can't (some RAR 5 and 7Z
    /// features, encrypted headers), The Unarchiver's `unar`, 7-Zip or `unrar` take over if installed.
    private static func unpackWithBSDTar(_ source: URL, into staging: URL) async throws {
        do {
            _ = try await ConversionRouter.run(URL(fileURLWithPath: "/usr/bin/bsdtar"), arguments: ["-x", "-f", source.path, "-C", staging.path])
        } catch {
            let fallbacks: [(tool: String, arguments: [String])] = [
                ("unar", ["-q", "-f", "-D", "-o", staging.path, source.path]),
                ("7zz", ["x", "-y", "-o" + staging.path, source.path]),
                ("7z", ["x", "-y", "-o" + staging.path, source.path]),
                ("unrar", ["x", "-y", "-idq", source.path, staging.path + "/"]),
            ]
            guard let fallback = fallbacks.first(where: { CLIToolResolver.executable($0.tool) != nil }),
                  let executable = CLIToolResolver.executable(fallback.tool) else { throw error }
            // Start clean: bsdtar may have written part of the archive before it stopped.
            for item in try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) { try FileManager.default.removeItem(at: item) }
            _ = try await ConversionRouter.run(executable, arguments: fallback.arguments)
        }
    }

    /// The encoding of a ZIP's file names when they aren't UTF-8, as an iconv name for bsdtar, or nil
    /// when they're ASCII or UTF-8 (ditto's default is right). Windows writes names in its code page
    /// without saying which, so it's guessed from the bytes; see nameCharset(for:).
    static func legacyNameCharset(of url: URL) -> String? {
        guard let names = zipEntryNames(of: url) else { return nil }
        let legacy = names.filter { !$0.utf8Flag && $0.bytes.contains { $0 >= 0x80 } }.map(\.bytes)
        guard !legacy.isEmpty, legacy.contains(where: { String(bytes: $0, encoding: .utf8) == nil }) else { return nil }
        return nameCharset(for: Array(legacy.joined(separator: [0x0A])))
    }

    /// Picks the code page that reads these name bytes as believable text: Japanese with kana or
    /// kanji, Korean in Hangul, Chinese in common GB2312 characters or Big5, else DOS Latin (CP437,
    /// the ZIP default) when that gives accented letters. Korean and Chinese bytes overlap entirely,
    /// so a tie goes to the language the Mac is set to, then Chinese.
    static func nameCharset(for bytes: [UInt8], preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        func encoding(_ cf: CFStringEncodings) -> String.Encoding {
            String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
        }
        let candidates: [(charset: String, encoding: String.Encoding, language: String)] = [
            ("CP932", .shiftJIS, "ja"), ("GB18030", encoding(.GB_18030_2000), "zh-Hans"),
            ("CP949", encoding(.EUC_KR), "ko"), ("BIG5", encoding(.big5), "zh-Hant"), ("CP437", encoding(.dosLatinUS), ""),
        ]
        let preferred = preferredLanguages.first { language in candidates.contains { !$0.language.isEmpty && language.hasPrefix($0.language) } }
        var best: (charset: String, score: Int)?
        for candidate in candidates {
            guard let text = String(bytes: bytes, encoding: candidate.encoding) else { continue }
            var score = plausibility(of: text, as: candidate.charset, simplifiedChinese: encoding(.EUC_CN))
            if score > 0, let preferred, !candidate.language.isEmpty, preferred.hasPrefix(candidate.language) { score += 5 }
            if score > (best?.score ?? 0) { best = (candidate.charset, score) }
        }
        return best?.charset ?? "CP437"
    }

    /// How believable a decoding is (0 = not at all). A lone CJK character glued to Latin letters is
    /// really an accented letter read as the first byte of a pair ("naïve" seen as "na久e").
    private static func plausibility(of text: String, as charset: String, simplifiedChinese: String.Encoding) -> Int {
        func isHan(_ v: UInt32) -> Bool { (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || (0xF900...0xFAFF).contains(v) }
        func isKana(_ v: UInt32) -> Bool { (0x3040...0x30FF).contains(v) }
        func isHangul(_ v: UInt32) -> Bool { (0xAC00...0xD7A3).contains(v) }
        func isCJK(_ v: UInt32) -> Bool { isHan(v) || isKana(v) || isHangul(v) }
        let scalars = Array(text.unicodeScalars)
        let wide = scalars.map(\.value).filter { $0 >= 0x80 }
        if charset == "CP437" {
            return scalars.allSatisfy { $0.isASCII || ((0xC0...0x24F).contains($0.value) && $0.properties.isAlphabetic) } ? 25 : 0
        }
        guard wide.allSatisfy({ isCJK($0) || (0x3000...0x303F).contains($0) || (0xFF01...0xFF60).contains($0) }) else { return 0 }
        func isLetter(_ i: Int) -> Bool { scalars.indices.contains(i) && scalars[i].isASCII && scalars[i].properties.isAlphabetic }
        var i = 0
        while i < scalars.count {
            guard isCJK(scalars[i].value) else { i += 1; continue }
            var j = i
            while j < scalars.count, isCJK(scalars[j].value) { j += 1 }
            if j - i == 1, isLetter(i - 1) || isLetter(j) { return 0 }
            i = j
        }
        let hasKana = wide.contains(where: isKana), hasHangul = wide.contains(where: isHangul), hasHan = wide.contains(where: isHan)
        switch charset {
        case "CP932": return hasKana ? 30 : hasHan ? 10 : 0
        case "CP949": return hasHangul && !hasHan ? 30 : 0
        case "GB18030": return !hasKana && !hasHangul && text.data(using: simplifiedChinese) != nil ? 30 : 0
        case "BIG5": return !hasKana && !hasHangul ? 10 : 0
        default: return 0
        }
    }

    /// Raw entry names from a ZIP's central directory, with whether each is flagged as UTF-8 (bit 11).
    /// nil if it can't be read (not a ZIP, ZIP64, or a directory too large to bother with).
    private static func zipEntryNames(of url: URL) -> [(bytes: [UInt8], utf8Flag: Bool)]? {
        guard let handle = try? FileHandle(forReadingFrom: url), let size = try? handle.seekToEnd(), size >= 22 else { return nil }
        defer { try? handle.close() }
        // The end-of-central-directory record is in the last 22 bytes plus up to 64 KB of comment.
        let tailStart = size - min(size, 22 + 65_535)
        guard (try? handle.seek(toOffset: tailStart)) != nil, let tail = try? handle.readToEnd().map(Array.init), tail.count >= 22 else { return nil }
        func u16(_ b: [UInt8], _ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ b: [UInt8], _ i: Int) -> Int { u16(b, i) | u16(b, i + 2) << 16 }
        guard let end = stride(from: tail.count - 22, through: 0, by: -1).first(where: { u32(tail, $0) == 0x0605_4B50 }) else { return nil }
        let count = u16(tail, end + 10), length = u32(tail, end + 12), offset = u32(tail, end + 16)
        guard offset != 0xFFFF_FFFF, length <= 16 << 20, UInt64(offset + length) <= size,
              (try? handle.seek(toOffset: UInt64(offset))) != nil,
              let directory = try? handle.read(upToCount: length).map(Array.init), directory.count == length else { return nil }
        var names: [(bytes: [UInt8], utf8Flag: Bool)] = []
        var i = 0
        for _ in 0..<count {
            guard i + 46 <= directory.count, u32(directory, i) == 0x0201_4B50 else { return nil }
            let nameLength = u16(directory, i + 28)
            guard i + 46 + nameLength <= directory.count else { return nil }
            names.append((Array(directory[(i + 46)..<(i + 46 + nameLength)]), u16(directory, i + 8) & 0x0800 != 0))
            i += 46 + nameLength + u16(directory, i + 30) + u16(directory, i + 32)
        }
        return names
    }

    /// XADMaster's command-line tool. It follows split archives to their other parts.
    private static func unpackWithUnar(_ source: URL, into staging: URL) async throws {
        _ = try await ConversionRouter.run(try tool(for: "unar")!, arguments: ["-q", "-f", "-D", "-o", staging.path, source.path])
    }

    /// Archive Utility and The Unarchiver pass a downloaded archive's quarantine flag on to every
    /// extracted file, so Gatekeeper still checks an app that arrived inside a ZIP. bsdtar, unar and
    /// copying out of a disk image don't, so it's done here.
    private static func propagateQuarantine(from source: URL, into staging: URL) throws {
        let name = "com.apple.quarantine"
        let size = getxattr(source.path, name, nil, 0, 0, 0)
        guard size > 0 else { return }
        var value = [UInt8](repeating: 0, count: size)
        guard getxattr(source.path, name, &value, size, 0, 0) == size else { return }
        var paths = [staging.path]
        if let enumerator = FileManager.default.enumerator(atPath: staging.path) {
            while let relative = enumerator.nextObject() as? String { paths.append(staging.appendingPathComponent(relative).path) }
        }
        for path in paths.dropFirst() { _ = setxattr(path, name, value, size, 0, XATTR_NOFOLLOW) }
    }

    /// Mounts the image read-only and out of sight, copies its contents and ejects it again.
    private static func copyDiskImage(_ source: URL, into staging: URL) async throws {
        let mountPoint = FileManager.default.temporaryDirectory.appendingPathComponent("RadialConvert-mount-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mountPoint) }
        let hdiutil = URL(fileURLWithPath: "/usr/bin/hdiutil")
        _ = try await ConversionRouter.run(hdiutil, arguments: ["attach", "-quiet", "-nobrowse", "-readonly", "-noverify", "-noautoopen",
                                                                "-mountpoint", mountPoint.path, source.path])
        do {
            for item in try FileManager.default.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil) {
                try FileManager.default.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
            }
        } catch {
            _ = try? await ConversionRouter.run(hdiutil, arguments: ["detach", "-quiet", "-force", mountPoint.path])
            throw error
        }
        _ = try await ConversionRouter.run(hdiutil, arguments: ["detach", "-quiet", mountPoint.path])
    }

    /// A copy (an instant clone on APFS) is decompressed in place, so the original stays.
    private static func decompress(_ source: URL, into staging: URL) async throws {
        let ext = source.pathExtension.lowercased()
        let copy = staging.appendingPathComponent(source.lastPathComponent)
        let output = copy.deletingPathExtension()
        let command: (URL, [String])
        switch ext {
        case "zst": command = (try tool(for: ext)!, ["-d", "-q", "-f", copy.path, "-o", output.path])
        case "lz4": command = (try tool(for: ext)!, ["-d", "-q", "-f", copy.path, output.path])
        case "lz", "lzma": command = (try tool(for: ext)!, ["-d", "-f", copy.path])
        default: command = (URL(fileURLWithPath: "/usr/bin/gunzip"), ["-f", copy.path]) // gz, bz2, xz, Z
        }
        try FileManager.default.copyItem(at: source, to: copy)
        _ = try await ConversionRouter.run(command.0, arguments: command.1)
        try? FileManager.default.removeItem(at: copy) // zstd and lz4 keep their input
    }
}
