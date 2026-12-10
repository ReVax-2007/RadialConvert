import Foundation

/// Looks for a newer release on the RadialConvert repository's Releases page. Fails quietly when offline.
enum UpdateChecker {
    struct Release: Decodable, Equatable {
        let tagName: String
        let htmlURL: URL
        enum CodingKeys: String, CodingKey { case tagName = "tag_name", htmlURL = "html_url" }
        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }
    }

    static let latestReleaseURL = URL(string: "https://api.github.com/repos/ReVax-2007/RadialConvert/releases/latest")!

    static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    /// "0.2.0" is newer than "0.1.10"; missing parts count as zero, so "1.0" equals "1.0.0".
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }, b = current.split(separator: ".").map { Int($0) ?? 0 }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// The latest release, or nil when it couldn't be read.
    static func latestRelease() async -> Release? {
        var request = URLRequest(url: latestReleaseURL, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(Release.self, from: data)
    }
}
