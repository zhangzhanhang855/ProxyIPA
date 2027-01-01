import Foundation
import Combine

@MainActor
final class LibraryController: ObservableObject {
    @Published var state: LibraryState
    @Published private(set) var results: [String] = []
    @Published private(set) var resultTitle = "搜索音乐"
    @Published private(set) var searching = false
    @Published private(set) var loading = false
    @Published private(set) var lyrics = ""
    @Published private(set) var actualQuality: String?
    @Published private(set) var muted = false
    @Published private(set) var sleepDeadline: Date?
    @Published var message: String?
    let playback: PlaybackEngine
    private let api: MusicAPI
    private let audioStore: IndexedAudioStore
    private let defaults: UserDefaults
    private let key = "jr.ipad.library.v1"
    private var searchTask: Task<Void, Never>?
    private var playTask: Task<Void, Never>?
    private var sleepTask: Task<Void, Never>?
    private var searchGeneration = UUID()
    private var playGeneration = UUID()
    private var loadedID: String?
    private var temporaryPlayback: URL?
    private var checkpoint: AnyCancellable?

    init(api: MusicAPI = MusicAPI(), defaults: UserDefaults = .standard) {
        self.api = api
        self.defaults = defaults
        audioStore = IndexedAudioStore()
        playback = PlaybackEngine()
        let stored = defaults.data(forKey: "jr.ipad.library.v1")
        state = stored.flatMap { try? JSONDecoder().decode(LibraryState.self, from: $0) } ?? LibraryState()
        lyrics = current?.lyric ?? ""
        playback.onStarted = { [weak self] in self?.recordStart() }
        playback.onEnd = { [weak self] in self?.changeTrack(1, automatic: true) }
        playback.onNext = { [weak self] in self?.changeTrack(1) }
        playback.onPrevious = { [weak self] in self?.changeTrack(-1) }
        playback.onError = { [weak self] text in
            guard let self else { return }
            self.resetSource()
            self.message = "音频加载或播放失败：\(text)"
        }
        checkpoint = Timer.publish(every: 5, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            Task { @MainActor in if self?.playback.isPlaying == true { self?.saveCheckpoint() } }
        }
    }

    var current: Track? { state.current.flatMap { state.tracks[$0] } }
    var local: [Track] {
        state.tracks.values.filter(\.isLocal).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func tracks(_ ids: [String]) -> [Track] { ids.compactMap { state.tracks[$0] } }
    func save() { if let data = try? JSONEncoder().encode(state) { defaults.set(data, forKey: key) } }
    func saveCheckpoint() {
        if let loadedID, loadedID == state.current { state.position = playback.position }
        save()
    }

    func search(_ intent: SearchIntent) {
        let id: String
        switch intent {
        case .keyword(let value), .song(let value), .playlist(let value), .album(let value): id = value
        case .choose: return
        }
        guard !id.isEmpty else { return }
        searchTask?.cancel()
        let generation = UUID()
        searchGeneration = generation
        let localMatches = local.filter { "\($0.name) \($0.artist) \($0.album)".localizedCaseInsensitiveContains(id) }.map(\.id)
        results = localMatches
        searching = true
        resultTitle = "搜索：\(id)"
        if case .keyword = intent {
            state.searchHistory = Array(([id] + state.searchHistory.filter { $0 != id }).prefix(15))
            save()
        }
        searchTask = Task { [weak self] in
            guard let self else { return }
            defer { if searchGeneration == generation { searching = false } }
            do {
                var found: [Track] = []
                var resolved: MusicAPI.Stream?
                var title = "搜索：\(id)"
                switch intent {
                case .keyword: found = try await api.search(id)
                case .song:
                    let (track, stream) = try await api.song(id, quality: state.quality)
                    found = [track]; resolved = stream; title = "单曲：\(track.name)"
                case .album, .playlist:
                    let isAlbum: Bool
                    if case .album = intent { isAlbum = true } else { isAlbum = false }
                    let collection = try await api.collection(id, isAlbum: isAlbum)
                    found = collection.tracks; title = (isAlbum ? "专辑：" : "歌单：") + collection.title
                case .choose: return
                }
                guard !Task.isCancelled, searchGeneration == generation else { return }
                for var track in found {
                    if let previous = state.tracks[track.id] {
                        track.lyric = previous.lyric
                        track.cover = track.cover ?? previous.cover
                    }
                    state.tracks[track.id] = track
                }
                results = unique(localMatches + found.map(\.id))
                resultTitle = title
                save()
                if let resolved, let first = found.first { play(first.id, queue: [first.id], stream: resolved) }
            } catch {
                guard !Task.isCancelled, searchGeneration == generation else { return }
                resultTitle = "本地搜索：\(id)"
                message = localMatches.isEmpty ? error.localizedDescription : "在线服务暂不可用，已显示本地结果"
            }
        }
    }

    func play(_ id: String, queue: [String]? = nil, resume: Double = 0, stream: MusicAPI.Stream? = nil) {
        guard let track = state.tracks[id] else { return }
        playTask?.cancel()
        let generation = UUID()
        playGeneration = generation
        resetSource()
        if let queue { state.queue = unique(queue.filter { state.tracks[$0] != nil }) }
        if !state.queue.contains(id) { state.queue.append(id) }
        state.current = id
        state.position = resume
        lyrics = track.lyric
        actualQuality = nil
        loading = true
        save()
        playTask = Task { [weak self] in
            guard let self else { return }
            var materialized: URL?
            defer {
                if let materialized { try? FileManager.default.removeItem(at: materialized) }
                if generation == playGeneration { loading = false }
            }
            do {
                let url: URL
                if track.isLocal {
                    url = try await audioStore.materialize(id: id, extension: track.fileExtension ?? "audio")
                    materialized = url
                    try Task.checkCancellation()
                    actualQuality = track.fileExtension?.uppercased() ?? "本地"
                } else if let remote = track.remoteID {
                    let response: MusicAPI.Stream
                    if let stream { response = stream }
                    else { response = try await api.playback(remote, quality: state.quality) }
                    try Task.checkCancellation()
                    url = response.url
                    if let cover = response.cover { state.tracks[id]?.cover = cover }
                    lyrics = (state.tracks[id]?.lyric.isEmpty == false ? state.tracks[id]?.lyric : nil) ?? response.lyric
                    actualQuality = response.quality ?? state.quality.title
                } else { throw MusicAPI.Failure.invalidMedia }
                guard generation == playGeneration else { return }
                try await playback.load(url: url, title: track.name, artist: track.artist, album: track.album, position: resume, rate: state.rate, volume: state.volume)
                guard generation == playGeneration else { return }
                loadedID = id
                temporaryPlayback = materialized
                materialized = nil
                playback.setMuted(muted)
            } catch {
                if !Task.isCancelled, generation == playGeneration { message = error.localizedDescription }
            }
        }
    }

    func togglePlayback() {
        if loading { pause(); return }
        if let id = state.current {
            if id == loadedID { playback.toggle(); saveCheckpoint() }
            else { play(id, resume: state.position) }
        } else if let id = state.queue.first ?? local.first?.id { play(id) }
    }

    func pause() {
        if loading { playTask?.cancel(); playGeneration = UUID(); loading = false }
        playback.pause()
        saveCheckpoint()
    }

    func changeTrack(_ direction: Int, automatic: Bool = false) {
        let queue = state.queue.filter { state.tracks[$0] != nil }
        guard !queue.isEmpty else { return }
        let index = queue.firstIndex { $0 == state.current }
        if automatic, state.mode == .repeatOne, let id = state.current { play(id); return }
        if state.mode == .shuffle, queue.count > 1, let next = queue.filter({ $0 != state.current }).randomElement() {
            play(next); return
        }
        let next = (index ?? (direction > 0 ? -1 : 0)) + direction
        if automatic, state.mode == .sequential, next >= queue.count {
            resetSource()
            state.position = 0
            save()
            return
        }
        play(queue[(next + queue.count) % queue.count])
    }

    func favorite(_ id: String) {
        guard state.tracks[id] != nil else { return }
        if state.favorites.contains(id) { state.favorites.removeAll { $0 == id } }
        else { state.favorites.insert(id, at: 0) }
        save()
    }

    func enqueue(_ id: String, next: Bool = false) {
        guard state.tracks[id] != nil else { return }
        if next {
            guard id != state.current else { return }
            state.queue.removeAll { $0 == id }
            state.queue.insert(id, at: state.queue.firstIndex(where: { $0 == state.current }).map { $0 + 1 } ?? 0)
        } else if !state.queue.contains(id) { state.queue.append(id) }
        save()
    }

    func setQuality(_ quality: Quality) {
        guard state.quality != quality else { return }
        state.quality = quality
        save()
        if let current, !current.isLocal, playback.isPlaying || loading { play(current.id, resume: loading ? state.position : playback.position) }
    }
    func setVolume(_ value: Float) { state.volume = min(max(value, 0), 1); playback.setVolume(state.volume); muted = false; playback.setMuted(false); save() }
    func toggleMute() { muted.toggle(); playback.setMuted(muted) }
    func setRate(_ value: Float) { state.rate = value; playback.setRate(value); save() }
    func seek(_ position: Double) { playback.seek(position); saveCheckpoint() }
    func sleep(in minutes: Int?) {
        sleepTask?.cancel()
        sleepDeadline = minutes.map { Date().addingTimeInterval(Double($0) * 60) }
        guard let sleepDeadline else { return }
        sleepTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, sleepDeadline.timeIntervalSinceNow))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.sleepDeadline = nil
            pause()
        }
    }

    func importAudio(_ urls: [URL]) async {
        var failures = 0
        for url in urls {
            let id = "local:" + UUID().uuidString
            let base = url.deletingPathExtension().lastPathComponent
            let pieces = base.components(separatedBy: " - ")
            do {
                try await audioStore.put(id: id, from: url)
                state.tracks[id] = Track(id: id, name: pieces.count > 1 ? pieces.dropFirst().joined(separator: " - ") : base, artist: pieces.count > 1 ? pieces[0] : "未知歌手", album: "", fileExtension: url.pathExtension.lowercased())
                save()
            } catch { failures += 1; message = error.localizedDescription }
        }
        if failures == 0, !urls.isEmpty { message = "已导入 \(urls.count) 首音乐" }
    }

    func importLyrics(_ url: URL, for id: String) throws {
        guard state.tracks[id] != nil else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 2_000_001) ?? Data()
        guard data.count <= 2_000_000, let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        state.tracks[id]?.lyric = text
        if state.current == id { lyrics = text }
        save()
    }

    func deleteLocal(_ id: String) async throws {
        guard state.tracks[id]?.isLocal == true else { return }
        if state.current == id, loading { pause() }
        try await audioStore.delete(id: id)
        if state.current == id { resetSource(); state.current = nil; state.position = 0; lyrics = "" }
        state.tracks.removeValue(forKey: id)
        state.counts.removeValue(forKey: id)
        state.queue.removeAll { $0 == id }
        state.history.removeAll { $0 == id }
        state.favorites.removeAll { $0 == id }
        results.removeAll { $0 == id }
        for index in state.lists.indices { state.lists[index].tracks.removeAll { $0 == id } }
        save()
    }

    func exportAudio(_ track: Track) async throws -> (URL, String) {
        if track.isLocal {
            let ext = track.fileExtension ?? "audio"
            return (try await audioStore.materialize(id: track.id, extension: ext), ext)
        }
        guard let id = track.remoteID else { throw MusicAPI.Failure.invalidMedia }
        return try await api.download(id, quality: state.quality)
    }

    func applyRestoredState(_ restored: LibraryState) {
        searchGeneration = UUID()
        searchTask?.cancel()
        searchTask = nil
        searching = false
        results = []
        resultTitle = "搜索音乐"

        playGeneration = UUID()
        playTask?.cancel()
        playTask = nil
        loading = false
        sleepTask?.cancel()
        sleepTask = nil
        sleepDeadline = nil
        resetSource()

        state = restored
        lyrics = current?.lyric ?? ""
        actualQuality = nil
        muted = false
        message = nil
        playback.setMuted(false)
        playback.setVolume(restored.volume)
        playback.setRate(restored.rate)
        save()
    }

    private func recordStart() {
        guard let id = state.current else { return }
        state.history = Array(([id] + state.history.filter { $0 != id }).prefix(200))
        state.counts[id, default: 0] += 1
        saveCheckpoint()
    }

    private func resetSource() {
        loadedID = nil
        playback.stop()
        if let temporaryPlayback { try? FileManager.default.removeItem(at: temporaryPlayback) }
        temporaryPlayback = nil
    }

    private func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }
}
