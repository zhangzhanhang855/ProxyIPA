import Foundation

struct Track: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var artist: String
    var album: String
    var cover: URL? = nil
    var duration: Double = 0
    var fileExtension: String? = nil
    var lyric: String = ""

    var isLocal: Bool { id.hasPrefix("local:") }
    var remoteID: String? {
        guard id.hasPrefix("net:") else { return nil }
        let value = String(id.dropFirst(4))
        return value.range(of: "^[0-9]+$", options: .regularExpression) == nil ? nil : value
    }
}

enum Quality: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, exhigh, lossless, hires, sky, jyeffect, jymaster, dolby
    var id: String { rawValue }
    var title: String {
        switch self {
        case .standard: "标准 128K"
        case .exhigh: "极高 320K"
        case .lossless: "无损 FLAC"
        case .hires: "Hi-Res"
        case .sky: "沉浸环绕声"
        case .jyeffect: "高清环绕声"
        case .jymaster: "超清母带"
        case .dolby: "杜比全景声"
        }
    }
}

enum PlaybackMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case sequential, repeatAll, repeatOne, shuffle
    var id: String { rawValue }
    var title: String {
        switch self {
        case .sequential: "顺序播放"
        case .repeatAll: "列表循环"
        case .repeatOne: "单曲循环"
        case .shuffle: "随机播放"
        }
    }
    var symbol: String {
        switch self {
        case .sequential: "list.bullet"
        case .repeatAll: "repeat"
        case .repeatOne: "repeat.1"
        case .shuffle: "shuffle"
        }
    }
}

struct MusicList: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var tracks: [String] = []
}

struct LibraryState: Codable, Sendable {
    var version = 1
    var tracks: [String: Track] = [:]
    var favorites: [String] = []
    var history: [String] = []
    var queue: [String] = []
    var lists: [MusicList] = []
    var counts: [String: Int] = [:]
    var current: String?
    var position: Double = 0
    var searchHistory: [String] = []
    var quality: Quality = .lossless
    var mode: PlaybackMode = .repeatAll
    var volume: Float = 0.75
    var rate: Float = 1
    var cleanLyrics = true
    var appearance = "dark"
    var accent = "rose"
}

enum SearchIntent: Equatable {
    case keyword(String), choose(String), song(String), playlist(String), album(String)

    init(_ input: String) {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.range(of: "^[0-9]+$", options: .regularExpression) != nil {
            self = .choose(value)
            return
        }
        let expression = #"(?:^|/|#/)(song|playlist|album)(?:\?[^#\s]*?\bid=|/)([0-9]+)"#
        if let regex = try? NSRegularExpression(pattern: expression, options: .caseInsensitive),
           let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
           let kind = Range(match.range(at: 1), in: value), let id = Range(match.range(at: 2), in: value) {
            let number = String(value[id])
            switch value[kind].lowercased() {
            case "song": self = .song(number)
            case "playlist": self = .playlist(number)
            default: self = .album(number)
            }
        } else {
            self = .keyword(value)
        }
    }
}
