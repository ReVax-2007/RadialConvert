import Foundation

/// Optional command-line tools that unlock more actions, with what each adds and how to get it.
/// The menu lists them, and actions that need a missing one say how to install it.
struct HelperTool: Identifiable, Equatable {
    let name: String
    let unlocks: String
    /// A Homebrew formula, or nil when the tool isn't in Homebrew.
    let formula: String?
    let downloadURL: URL?
    var manualSteps: String? = nil

    var id: String { name }
    var isInstalled: Bool { CLIToolResolver.executable(name) != nil }
    var brewCommand: String? { formula.map { "brew install \($0)" } }
    /// One sentence for error messages: "Install it with Homebrew: brew install zstd".
    var installHint: String {
        if let brewCommand { return "Install it with Homebrew: \(brewCommand)" }
        return manualSteps ?? "Download it from \(downloadURL?.host ?? "its website")"
    }

    static let all = [
        HelperTool(name: "ffmpeg", unlocks: "MP3, WebM, GIF, Trim Silence and more video formats", formula: "ffmpeg", downloadURL: nil),
        HelperTool(name: "unar", unlocks: "Extract StuffIt, ACE, ARJ, MSI and split archives", formula: "unar", downloadURL: nil),
        HelperTool(name: "zstd", unlocks: "TAR.ZST archives and .zst files", formula: "zstd", downloadURL: nil),
        HelperTool(name: "lz4", unlocks: "TAR.LZ4 archives and .lz4 files", formula: "lz4", downloadURL: nil),
        HelperTool(name: "lzip", unlocks: "Single .lz files", formula: "lzip", downloadURL: nil),
        HelperTool(name: "xz", unlocks: "Single .lzma files", formula: "xz", downloadURL: nil),
        // Homebrew's rar cask is disabled: its binary fails Gatekeeper.
        HelperTool(name: "rar", unlocks: "Create RAR archives", formula: nil, downloadURL: URL(string: "https://www.rarlab.com/download.htm"),
                   manualSteps: "Download RAR for macOS from rarlab.com and put its rar file in /usr/local/bin"),
    ]

    static func named(_ name: String) -> HelperTool? { all.first { $0.name == name } }
}
