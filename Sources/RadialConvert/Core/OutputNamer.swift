import Foundation

enum OutputNamer {
    private static let customFolderKey = "outputFolder"

    /// A folder the user chose for every output, or nil to save beside each original.
    static var customFolder: URL? {
        get {
            guard let path = UserDefaults.standard.string(forKey: customFolderKey) else { return nil }
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? URL(fileURLWithPath: path) : nil
        }
        set { UserDefaults.standard.set(newValue?.path, forKey: customFolderKey) }
    }

    /// Outputs go to the chosen folder if one is set, otherwise beside the source, or to Downloads
    /// when that folder is read-only (a mounted disk image, a locked share, a system folder).
    static func outputFolder(for source: URL, fallback: URL? = nil, preferred: URL? = customFolder) -> URL {
        if let preferred, FileManager.default.isWritableFile(atPath: preferred.path) { return preferred }
        let folder = source.deletingLastPathComponent()
        if FileManager.default.isWritableFile(atPath: folder.path) { return folder }
        return fallback ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    static func uniqueURL(for source: URL, extension ext: String) -> URL {
        let folder = outputFolder(for: source)
        let stem = source.deletingPathExtension().lastPathComponent
        // An empty extension names a folder (an extracted archive).
        func named(_ name: String) -> URL { ext.isEmpty ? folder.appendingPathComponent(name) : folder.appendingPathComponent(name).appendingPathExtension(ext) }
        var candidate = named(stem)
        var index = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = named("\(stem) \(index)")
            index += 1
        }
        return candidate
    }
}
