import Foundation

/// Links people share from streaming apps and websites, in the form the Apple TV takes.
///
/// tvOS opens a link only if an installed app claims that exact kind, and an app's website often
/// uses another kind than the app. What works was found by trying links on an Apple TV.
public enum SharedLink {
    public static func forAppleTV(_ link: URL) -> URL {
        youTube(link) ?? primeVideo(link) ?? link
    }

    /// The first web link in a shared message.
    public static func first(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let matches = detector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        return matches.lazy.compactMap(\.url).first { ["http", "https"].contains($0.scheme?.lowercased()) }
    }

    /// The Apple TV app takes `youtube://` links only.
    private static func youTube(_ link: URL) -> URL? {
        guard var parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased() else { return nil }
        let path = link.pathComponents.filter { $0 != "/" }
        let video: String?
        if host == "youtu.be" {
            video = path.first
        } else if host == "youtube.com" || host == "www.youtube.com" || host == "m.youtube.com" {
            let isVideoPath = path.count > 1 && ["shorts", "live", "embed"].contains(path[0])
            video = isVideoPath ? path[1] : parts.queryItems?.first { $0.name == "v" }?.value
        } else {
            return nil
        }
        if let video {
            parts = URLComponents()
            parts.path = "/watch"
            parts.queryItems = [URLQueryItem(name: "v", value: video)]
        }
        parts.scheme = "youtube"
        parts.host = "www.youtube.com"
        return parts.url
    }

    /// The website's pages name a title by the ID the app's own links carry (`gti`).
    private static func primeVideo(_ link: URL) -> URL? {
        guard let host = link.host?.lowercased(),
              host.hasSuffix("primevideo.com") || host.contains("amazon."),
              let title = link.pathComponents.first(where: { $0.hasPrefix("amzn1.dv.gti.") }) else { return nil }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "watch.amazon.com"
        parts.path = "/detail"
        parts.queryItems = [URLQueryItem(name: "gti", value: title)]
        return parts.url
    }
}
