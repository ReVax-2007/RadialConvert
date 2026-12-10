import Foundation

struct CLIToolResolver {
    private static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
    static func executable(_ name: String) -> URL? {
        searchPaths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// A PATH that also finds Homebrew tools. Apps launched from Finder get only the system folders,
    /// and bsdtar runs zstd, lz4 and lrzip by name for those formats.
    static var path: String {
        (searchPaths + (ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []))
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
    }
}
