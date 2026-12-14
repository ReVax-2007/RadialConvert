import Foundation

/// Undo for a finished job: moves the files it made to the Trash, where they can still be put back.
enum OutputTrash {
    /// Returns a message saying how many files moved. Files already gone (trashed earlier, moved
    /// or deleted) are skipped rather than reported as failures.
    @discardableResult
    static func moveToTrash(_ urls: [URL], fileManager: FileManager = .default) -> (message: String, failed: Int) {
        let present = urls.filter { fileManager.fileExists(atPath: $0.path) }
        guard !present.isEmpty else { return ("Already removed", 0) }
        var moved = 0
        for url in present where (try? fileManager.trashItem(at: url, resultingItemURL: nil)) != nil { moved += 1 }
        let failed = present.count - moved
        let message = failed == 0
            ? "Moved \(moved) item\(moved == 1 ? "" : "s") to the Trash"
            : "Moved \(moved) to the Trash · \(failed) couldn't be moved"
        return (message, failed)
    }
}
