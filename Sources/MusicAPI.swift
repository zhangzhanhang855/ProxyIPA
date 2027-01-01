import Foundation

struct MusicAPI: Sendable {
    static let defaultBase = URL(string: "https://neteasemusicdl1.onrender.com")!
    var baseURL: URL = Self.defaultBase
    var session: URLSession = .shared

    enum Failure: LocalizedError {
        case response(Int), service(String), invalidData, invalidMedia
        var errorDescription: String? {
            switch self {
            case .response(let code): return "服务响应异常（HTTP \(code)）"
            case .service(let text): return text
            case .invalidData: return "服务返回的数据格式不受支持"
            case .invalidMedia: return "没有可用的 HTTPS 音频地址或音频文件"
            }
        }
    }

    struct CollectionResult {
        var title: String
        var tracks: [Track]
    }
    struct Stream {
        var url: URL
        var lyric: String
        var quality: String?
        var cover: URL?
    }

    func search(_ keyword: String) async throws -> [Track] {
        let body = try await json("Search", form: [("keyword", keyword), ("limit", "50")])
        if let list = body as? [[String: Any]] { return tracks(list) }
        guard let list = (body as? [String: Any])?["songs"] as? [[String: Any]] else { throw Failure.invalidData }
        return tracks(list)
    }

    func song(_ id: String, quality: Quality) async throws -> (Track, Stream) {
        let object = try await songObject(id, quality: quality)
        guard let track = track(object, fallbackID: id) else { throw Failure.invalidData }
        return (track, try stream(object))
    }

    func playback(_ id: String, quality: Quality) async throws -> Stream {
        try stream(try await songObject(id, quality: quality))
    }

    func collection(_ id: String, isAlbum: Bool) async throws -> CollectionResult {
        let key = isAlbum ? "album" : "playlist"
        let raw = try await json(isAlbum ? "Album" : "Playlist", query: [URLQueryItem(name: "id", value: id)])
        guard let data = raw as? [String: Any] else { throw Failure.invalidData }
        let info = data[key] as? [String: Any]
        let list = isAlbum ? (info?["songs"] ?? data["songs"]) : info?["tracks"]
        return CollectionResult(title: info?["name"] as? String ?? id, tracks: tracks(list as? [[String: Any]] ?? []))
    }

    func download(_ id: String, quality: Quality) async throws -> (URL, String) {
        let (temporary, raw) = try await session.download(for: makeRequest("Download", form: [("id", id), ("quality", quality.rawValue)]))
        defer { try? FileManager.default.removeItem(at: temporary) }
        let response = try checked(raw)
        let mime = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, !mime.contains("json"), !mime.contains("text/") else { throw Failure.invalidMedia }
        let filename = response.value(forHTTPHeaderField: "X-Download-Filename") ?? ""
        let suffix = ((filename.removingPercentEncoding ?? filename) as NSString).pathExtension.lowercased()
        let known = ["mp3", "flac", "wav", "m4a", "aac", "ogg", "opus", "aiff", "caf"]
        let ext = known.contains(suffix) ? suffix : (mime.contains("flac") ? "flac" : mime.contains("mpeg") ? "mp3" : "audio")
        let saved = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: temporary, to: saved)
        return (saved, ext)
    }

    private func songObject(_ id: String, quality: Quality) async throws -> [String: Any] {
        do {
            let raw = try await json("Song_V1", form: [("url", id), ("level", quality.rawValue), ("type", "json")])
            guard let data = raw as? [String: Any] else { throw Failure.invalidData }
            return data
        } catch let error as URLError where error.code == .timedOut {
            throw Failure.service("获取播放地址超时，请稍后重试。")
        }
    }

    private func stream(_ object: [String: Any]) throws -> Stream {
        guard let url = mediaURL(object["url"]) else { throw Failure.invalidMedia }
        return Stream(url: url, lyric: object["lyric"] as? String ?? "", quality: object["level"] as? String, cover: mediaURL(object["pic"]))
    }

    private func json(_ route: String, query: [URLQueryItem] = [], form: [(String, String)]? = nil) async throws -> Any {
        let (data, response) = try await session.data(for: makeRequest(route, query: query, form: form))
        _ = try checked(response)
        let raw = try JSONSerialization.jsonObject(with: data)
        guard let object = raw as? [String: Any] else { return raw }
        if let status = object["status"], String(describing: status) != "200" {
            throw Failure.service(object["message"] as? String ?? (object["data"] as? [String: Any])?["msg"] as? String ?? "服务端未返回有效数据")
        }
        if let wrapped = object["data"], !(wrapped is NSNull) { return wrapped }
        return object
    }

    private func checked(_ response: URLResponse) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidData }
        guard (200..<300).contains(http.statusCode) else { throw Failure.response(http.statusCode) }
        return http
    }

    private func makeRequest(_ route: String, query: [URLQueryItem], form: [(String, String)]?) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(route), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.httpMethod = form == nil ? "GET" : "POST"
        if let form {
            request.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(form.map { Self.formEncode($0.0) + "=" + Self.formEncode($0.1) }.joined(separator: "&").utf8)
        }
        return request
    }

    private func makeRequest(_ route: String, form: [(String, String)]) -> URLRequest {
        makeRequest(route, query: [], form: form)
    }

    static func formEncode(_ string: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789*-._")
        return (string.addingPercentEncoding(withAllowedCharacters: allowed) ?? "").replacingOccurrences(of: "%20", with: "+")
    }

    private func tracks(_ list: [[String: Any]]) -> [Track] { list.compactMap { track($0) } }

    private func mediaURL(_ value: Any?) -> URL? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              let url = URL(string: text, relativeTo: baseURL)?.absoluteURL,
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        if url.scheme?.lowercased() == "https" { return url }
        guard url.scheme?.lowercased() == "http", url.port == nil || url.port == 80,
              host.range(of: #"^[pm][0-9]+\.music\.126\.net$"#, options: .regularExpression) != nil,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.port = nil
        return components.url
    }

    private func track(_ raw: [String: Any], fallbackID: String? = nil) -> Track? {
        let id = raw["id"].map { String(describing: $0) } ?? fallbackID ?? ""
        guard id.range(of: "^[0-9]+$", options: .regularExpression) != nil else { return nil }
        let artist = raw["ar_name"] ?? raw["artists"] ?? raw["ar"]
        let artists = (artist as? [Any])?.compactMap { ($0 as? [String: Any])?["name"] as? String ?? ($0 as? String) }.joined(separator: " / ")
        let album = raw["al_name"] ?? raw["album"] ?? raw["al"]
        let shortAlbum = raw["al"] as? [String: Any]
        let fullAlbum = raw["album"] as? [String: Any]
        let coverCandidates: [Any?] = [raw["pic"], raw["picUrl"], shortAlbum?["picUrl"], fullAlbum?["picUrl"]]
        let cover = coverCandidates.lazy.compactMap { candidate -> URL? in
            guard let text = candidate as? String else { return nil }
            return self.mediaURL(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }.first
        let value = raw["dt"] ?? raw["duration"] ?? 0
        let duration = Double(String(describing: value)) ?? 0
        return Track(id: "net:" + id, name: raw["name"] as? String ?? "未知歌曲", artist: artist as? String ?? artists ?? "未知歌手", album: album as? String ?? (album as? [String: Any])?["name"] as? String ?? "", cover: cover, duration: duration > 10_000 ? duration / 1000 : duration)
    }
}
