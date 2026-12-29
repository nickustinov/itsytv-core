import Foundation

public struct NowPlayingState {
    public var title: String?
    public var artist: String?
    public var album: String?
    /// Length in seconds. Nil when unknown, or when there is no fixed length (a live stream).
    public var duration: TimeInterval?
    public var elapsedTime: TimeInterval?
    public var playbackRate: Float
    public var timestamp: Date
    public var artworkData: Data?

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        duration: TimeInterval? = nil,
        elapsedTime: TimeInterval? = nil,
        playbackRate: Float,
        timestamp: Date,
        artworkData: Data? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        // The Apple TV reports a live stream's duration as NaN, which traps in `Int(_:)`.
        self.duration = duration.flatMap { $0.isFinite ? $0 : nil }
        self.elapsedTime = elapsedTime
        self.playbackRate = playbackRate
        self.timestamp = timestamp
        self.artworkData = artworkData
    }

    public var isPlaying: Bool { playbackRate > 0 }

    public var currentPosition: TimeInterval {
        guard let elapsed = elapsedTime else { return 0 }
        let position = elapsed + Date().timeIntervalSince(timestamp) * Double(playbackRate)
        guard position.isFinite else { return 0 }
        return max(0, position)
    }
}
