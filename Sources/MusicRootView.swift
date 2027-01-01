import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct MusicRootView: View {
    @ObservedObject var library: LibraryController
    @State private var route: NativeRoute? = .home
    @State private var query = ""
    @FocusState private var searchFieldFocused: Bool
    @State private var numericID: String?
    @State private var panel = false
    @State private var lyricsTarget: String?
    @State private var importer: ImportKind?
    @State private var showImporter = false
    @State private var creating = false
    @State private var playlistName = ""
    @State private var deleteTrack: Track?
    @State private var deleteList: UUID?
    @State private var pendingListTrack: Track?
    @State private var inspected: Track?
    @State private var showShortcuts = false
    @State private var clearHistory = false
    @State private var restoreData: Data?
    @StateObject private var exports = MusicExports()

    private enum ImportKind { case audio, lyrics, backup }

    private var navigation: some View {
        let playlists: [(id: UUID, name: String)] = library.state.lists.map { ($0.id, $0.name) }
        return NativeNavigation(selection: $route, playlists: playlists) { selection in
            page(selection ?? .home)
        } playerBar: {
            MiniMusicPlayer(library: library, engine: library.playback, open: { panel = true })
        }
    }

    private var presentedNavigation: some View {
        navigation
        .sheet(isPresented: $panel) {
            NowPlayingPanel(library: library, engine: library.playback) { selectFile(.lyrics) }
        }
        .sheet(item: $inspected) { track in
            NavigationStack {
                List {
                    LabeledContent("歌曲", value: track.name)
                    LabeledContent("歌手", value: track.artist)
                    LabeledContent("专辑", value: track.album.isEmpty ? "—" : track.album)
                    LabeledContent("来源", value: track.isLocal ? "本地" : "在线")
                    LabeledContent("时长", value: musicTime(track.duration))
                    LabeledContent("播放次数", value: String(library.state.counts[track.id, default: 0]))
                }
                .navigationTitle("歌曲信息")
                .toolbar { Button("完成") { inspected = nil } }
            }
        }
        .sheet(item: $exports.share, onDismiss: { exports.clearShare() }) { payload in
            MusicShareView(urls: payload.urls) { exports.dismissShare(id: payload.id) }
        }
        .sheet(isPresented: $showShortcuts) {
            NavigationStack {
                List {
                    LabeledContent("播放或暂停", value: "空格")
                    LabeledContent("快退或快进 5 秒", value: "← / →")
                    LabeledContent("上一首或下一首", value: "⌃ ← / ⌃ →")
                    LabeledContent("调节音量", value: "↑ / ↓")
                    LabeledContent("静音 / 收藏 / 展开播放器", value: "M / L / F")
                    LabeledContent("打开搜索", value: "⌘ F")
                }
                .navigationTitle("键盘快捷键")
                .toolbar { Button("完成") { showShortcuts = false } }
            }
        }
    }

    private var navigationWithDialogs: some View {
        presentedNavigation
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importTypes, allowsMultipleSelection: importer == .audio, onCompletion: receiveFiles)
        .confirmationDialog("请选择 ID 类型", isPresented: present($numericID), titleVisibility: .visible, presenting: numericID) { id in
            Button("单曲") { library.search(.song(id)) }
            Button("歌单") { library.search(.playlist(id)) }
            Button("专辑") { library.search(.album(id)) }
        }
        .confirmationDialog("加入歌单", isPresented: present($pendingListTrack), titleVisibility: .visible, presenting: pendingListTrack) { track in
            ForEach(library.state.lists) { list in Button(list.name) { add(track, to: list.id) } }
            Button("新建歌单") { playlistName = ""; creating = true }
        }
        .alert("新建歌单", isPresented: $creating) {
            TextField("歌单名称", text: $playlistName)
            Button("取消", role: .cancel) {}
            Button("创建") { createPlaylist() }
        }
        .alert("删除本地音乐？", isPresented: present($deleteTrack), presenting: deleteTrack) { track in
            Button("删除", role: .destructive) { Task { do { try await library.deleteLocal(track.id) } catch { library.message = error.localizedDescription } } }
            Button("取消", role: .cancel) {}
        } message: { Text("将从此 App 的资料库中删除《\($0.name)》。") }
        .alert("删除歌单？", isPresented: present($deleteList), presenting: deleteList) { id in
            Button("删除", role: .destructive) { library.state.lists.removeAll { $0.id == id }; library.save(); route = .playlists }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("此操作不会删除歌曲文件。") }
        .alert("清除最近播放？", isPresented: $clearHistory) {
            Button("清除", role: .destructive) { library.state.history = []; library.save() }
            Button("取消", role: .cancel) {}
        }
        .alert("用备份覆盖资料库？", isPresented: present($restoreData), presenting: restoreData) { data in
            Button("恢复", role: .destructive) { restore(data) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("备份不包含音频文件。") }
        .alert("云境音乐", isPresented: present($library.message), presenting: library.message) { _ in
            Button("好", role: .cancel) {}
        } message: { Text($0) }
    }

    private var navigationWithProgress: some View {
        navigationWithDialogs
        .overlay(alignment: .top) {
            if let progress = exports.progress {
                HStack { ProgressView(value: progress); Button("停止导出") { exports.cancel() } }
                    .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).padding()
            }
        }
    }

    var body: some View {
        navigationWithProgress
            .onKeyPress(keys: [.space, .leftArrow, .rightArrow, .upArrow, .downArrow, "m", "l", "f"], phases: .down) { key in
                guard !searchFieldFocused else { return .ignored }
                switch key.key {
                case .leftArrow: return jump(key, direction: -1)
                case .rightArrow: return jump(key, direction: 1)
                case .space: library.togglePlayback()
                case .upArrow: library.setVolume(library.state.volume + 0.05)
                case .downArrow: library.setVolume(library.state.volume - 0.05)
                case "m": library.toggleMute()
                case "l": if let id = library.current?.id { library.favorite(id) }
                case "f":
                    if key.modifiers.contains(.command) { route = .search } else { panel.toggle() }
                default: return .ignored
                }
                return .handled
            }
    }

    @ViewBuilder private func page(_ selection: NativeRoute) -> some View {
        switch selection {
        case .home: home
        case .search: search
        case .favorites: collection("喜欢的音乐", library.tracks(library.state.favorites))
        case .history: collection("最近播放", library.tracks(library.state.history)).toolbar { Button("清除") { clearHistory = true } }
        case .local: collection("本地音乐", library.local).toolbar { Button("导入音乐", systemImage: "plus") { selectFile(.audio) } }
        case .queue:
            collection("播放队列", library.tracks(library.state.queue), keepQueue: true)
                .toolbar { Button("清空") { library.state.queue = []; library.save() }.disabled(library.state.queue.isEmpty) }
        case .playlists: playlists
        case .playlist(let id):
            if let list = library.state.lists.first(where: { $0.id == id }) {
                collection(list.name, library.tracks(list.tracks), playlistID: id)
                    .toolbar { Button("删除歌单", systemImage: "trash", role: .destructive) { deleteList = id } }
            } else { ContentUnavailableView("找不到歌单", systemImage: "music.note.list") }
        case .settings: settings
        }
    }

    private var home: some View {
        let recent = Array(library.tracks(library.state.history).prefix(12))
        return List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text(greeting).font(.headline)
                    Text("日落之前").font(.largeTitle.bold())
                    Text("从资料库随机选一首，开始今天的聆听。").foregroundStyle(.secondary)
                    HStack {
                        Button("随机播放", systemImage: "shuffle") { start(Array(library.state.tracks.values), shuffle: true) }
                            .buttonStyle(.borderedProminent).disabled(library.state.tracks.isEmpty)
                        Button("导入音乐", systemImage: "plus") { selectFile(.audio) }.buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
            }
            Section("我的音乐") {
                Button("喜欢的音乐 · \(library.state.favorites.count)", systemImage: "heart") { route = .favorites }
                Button("最近播放 · \(library.state.history.count)", systemImage: "clock") { route = .history }
                Button("本地音乐 · \(library.local.count)", systemImage: "music.note.house") { route = .local }
            }
            if !recent.isEmpty { Section("继续聆听") { trackRows(recent) } }
        }.navigationTitle("发现音乐")
    }

    private var search: some View {
        let tracks = library.tracks(library.results)
        return List {
            if library.searching { ProgressView("正在查找音乐…") }
            if !tracks.isEmpty {
                Section(library.resultTitle) { collectionActions(tracks); trackRows(tracks) }
            } else if !library.searching {
                ContentUnavailableView("搜索音乐", systemImage: "magnifyingglass", description: Text("输入关键词、数字 ID，或粘贴单曲、歌单、专辑链接。"))
            }
            if !library.state.searchHistory.isEmpty {
                Section {
                    ForEach(library.state.searchHistory, id: \.self) { term in
                        Button(term, systemImage: "clock.arrow.circlepath") { query = term; submitSearch() }
                    }
                } header: {
                    HStack { Text("搜索历史"); Spacer(); Button("清空") { library.state.searchHistory = []; library.save() } }
                }
            }
        }
        .navigationTitle("搜索音乐")
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("歌曲、歌手、链接或 ID", text: $query)
                    .focused($searchFieldFocused)
                    .submitLabel(.search)
                    .onSubmit {
                        searchFieldFocused = false
                        submitSearch()
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        searchFieldFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("清空搜索词")
                }
            }
            .padding(10)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private func collection(_ title: String, _ tracks: [Track], playlistID: UUID? = nil, keepQueue: Bool = false) -> some View {
        List {
            if tracks.isEmpty {
                ContentUnavailableView(title, systemImage: "music.note", description: Text("这里还没有歌曲。"))
            } else {
                collectionActions(tracks)
                trackRows(tracks, playlistID: playlistID, keepQueue: keepQueue)
            }
        }.navigationTitle(title)
    }

    private func collectionActions(_ tracks: [Track]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { playActions(tracks) }
            VStack(alignment: .leading) { playActions(tracks) }
        }.buttonStyle(.bordered)
    }

    private func playActions(_ tracks: [Track]) -> some View {
        Group {
            Button("播放全部", systemImage: "play.fill") { start(tracks) }
            Button("随机播放", systemImage: "shuffle") { start(tracks, shuffle: true) }
            Button("批量导出", systemImage: "square.and.arrow.up") { exports.start(tracks, library: library) }
        }
    }

    private func trackRows(_ tracks: [Track], playlistID: UUID? = nil, keepQueue: Bool = false) -> some View {
        ForEach(tracks) { track in
            HStack(spacing: 12) {
                Button {
                    library.play(track.id, queue: keepQueue ? nil : tracks.map(\.id))
                } label: {
                    HStack(spacing: 12) {
                        MusicCover(url: track.cover, size: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(track.name).foregroundStyle(library.current?.id == track.id ? Color.accentColor : Color.primary).lineLimit(1)
                            Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if track.duration > 0 { Text(musicTime(track.duration)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                Button { library.favorite(track.id) } label: {
                    Label("喜欢", systemImage: library.state.favorites.contains(track.id) ? "heart.fill" : "heart").labelStyle(.iconOnly)
                }.buttonStyle(.borderless)
                Menu { trackActions(track, playlistID: playlistID, keepQueue: keepQueue) } label: {
                    Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }.menuStyle(.borderlessButton)
            }
            .contextMenu { trackActions(track, playlistID: playlistID, keepQueue: keepQueue) }
        }
    }

    private func trackActions(_ track: Track, playlistID: UUID?, keepQueue: Bool) -> some View {
        Group {
            Button("下一首播放", systemImage: "text.insert") { library.enqueue(track.id, next: true) }
            Button("加入播放队列", systemImage: "text.append") { library.enqueue(track.id) }
            Button("加入歌单", systemImage: "music.note.list") { pendingListTrack = track }
            Button("导入歌词", systemImage: "doc.text") { selectFile(.lyrics, trackID: track.id) }
            Button("导出音频", systemImage: "square.and.arrow.up") { exports.start([track], library: library) }
            Button("歌曲信息", systemImage: "info.circle") { inspected = track }
            if let playlistID {
                Button("从歌单移除", systemImage: "minus.circle", role: .destructive) { remove(track, from: playlistID) }
            }
            if keepQueue {
                Button("从队列移除", systemImage: "minus.circle", role: .destructive) { library.state.queue.removeAll { $0 == track.id }; library.save() }
            }
            if track.isLocal { Button("删除本地音乐", systemImage: "trash", role: .destructive) { deleteTrack = track } }
        }
    }

    private var playlists: some View {
        List {
            if library.state.lists.isEmpty { ContentUnavailableView("还没有歌单", systemImage: "music.note.list") }
            ForEach(library.state.lists) { list in
                Button { route = .playlist(list.id) } label: {
                    LabeledContent(list.name, value: "\(list.tracks.count) 首")
                }
                .swipeActions { Button("删除", systemImage: "trash", role: .destructive) { deleteList = list.id } }
            }
        }
        .navigationTitle("我的歌单")
        .toolbar { Button("新建歌单", systemImage: "plus") { playlistName = ""; creating = true } }
    }

    private var settings: some View {
        Form {
            Section("外观") {
                Picker("外观模式", selection: preference(\.appearance)) { Text("深色").tag("dark"); Text("浅色").tag("light") }
                Picker("主题颜色", selection: preference(\.accent)) {
                    Text("玫红").tag("rose"); Text("紫色").tag("purple"); Text("蓝色").tag("blue")
                    Text("青绿").tag("green"); Text("橙色").tag("orange"); Text("粉紫").tag("magenta")
                }
            }
            Section("播放") {
                Picker("在线音质", selection: Binding(get: { library.state.quality }, set: library.setQuality)) { ForEach(Quality.allCases) { Text($0.title).tag($0) } }
                Picker("播放倍速", selection: Binding(get: { library.state.rate }, set: library.setRate)) {
                    ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 1.75, 2], id: \.self) { Text("\($0, specifier: "%g")×").tag($0) }
                }
                Picker("播放模式", selection: preference(\.mode)) { ForEach(PlaybackMode.allCases) { Text($0.title).tag($0) } }
                Toggle("纯净歌词", isOn: preference(\.cleanLyrics))
                Menu {
                    ForEach([15, 30, 45, 60, 90], id: \.self) { minutes in Button("\(minutes) 分钟") { library.sleep(in: minutes) } }
                    Button("取消定时", role: .destructive) { library.sleep(in: nil) }
                } label: {
                    if let deadline = library.sleepDeadline { HStack { Text("睡眠定时"); Spacer(); Text(deadline, style: .timer).monospacedDigit() } }
                    else { Label("设置睡眠定时", systemImage: "timer") }
                }
            }
            Section("数据与存储") {
                LabeledContent("累计播放", value: "\(library.state.counts.values.reduce(0, +)) 次")
                Button("导入本地音乐", systemImage: "plus") { selectFile(.audio) }
                Button("导出 JSON 备份", systemImage: "square.and.arrow.up") { exports.backup(library) }
                Button("恢复 JSON 备份", systemImage: "arrow.counterclockwise") { selectFile(.backup) }
                Button("清除播放历史", role: .destructive) { clearHistory = true }
            }
            Section { Button("键盘快捷键", systemImage: "keyboard") { showShortcuts = true } }
        }.navigationTitle("偏好设置")
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "早上好，音乐旅人"
        case 12..<18: "下午好，音乐旅人"
        default: "晚上好，音乐旅人"
        }
    }

    private var importTypes: [UTType] {
        switch importer {
        case .audio: [.audio, .mp3, .wav, .mpeg4Audio] + ["flac", "ogg", "opus", "aac"].compactMap { UTType(filenameExtension: $0) }
        case .lyrics: [.plainText, UTType(filenameExtension: "lrc") ?? .data]
        case .backup: [.json]
        case nil: [.data]
        }
    }

    private func selectFile(_ kind: ImportKind, trackID: String? = nil) {
        importer = kind
        if kind == .lyrics {
            lyricsTarget = trackID ?? library.current?.id
            guard lyricsTarget != nil else { library.message = "请先选择歌曲"; return }
        }
        showImporter = true
    }

    private func receiveFiles(_ result: Result<[URL], Error>) {
        let kind = importer
        importer = nil
        do {
            let urls = try result.get()
            guard let first = urls.first else { return }
            switch kind {
            case .audio: Task { await library.importAudio(urls) }
            case .lyrics: if let lyricsTarget { try library.importLyrics(first, for: lyricsTarget) }
            case .backup:
                let scoped = first.startAccessingSecurityScopedResource()
                defer { if scoped { first.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom: first)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 10_000_001) ?? Data()
                guard data.count <= 10_000_000, (try? JSONDecoder().decode(LibraryState.self, from: data).version) == 1 else {
                    library.message = "备份过大或格式不兼容"; return
                }
                restoreData = data
            case nil: break
            }
        } catch { library.message = error.localizedDescription }
    }

    private func restore(_ data: Data) {
        do {
            var next = try JSONDecoder().decode(LibraryState.self, from: data)
            let presentLocal = Set(library.local.map(\.id))
            next.tracks = next.tracks.filter { !$0.value.isLocal || presentLocal.contains($0.key) }
            let valid = Set(next.tracks.keys)
            next.history = next.history.filter(valid.contains)
            next.queue = next.queue.filter(valid.contains)
            next.favorites = next.favorites.filter(valid.contains)
            next.counts = next.counts.filter { valid.contains($0.key) && $0.value >= 0 && $0.value <= 1_000_000_000 }
            for i in next.lists.indices { next.lists[i].tracks = next.lists[i].tracks.filter(valid.contains) }
            if let current = next.current, !valid.contains(current) { next.current = nil; next.position = 0 }
            next.volume = min(max(next.volume, 0), 1)
            next.rate = min(max(next.rate, 0.5), 2)
            library.applyRestoredState(next)
            route = .home
        } catch { library.message = error.localizedDescription }
    }

    private func add(_ track: Track, to id: UUID) {
        guard let i = library.state.lists.firstIndex(where: { $0.id == id }), !library.state.lists[i].tracks.contains(track.id) else { return }
        library.state.lists[i].tracks.append(track.id); library.save()
    }

    private func remove(_ track: Track, from id: UUID) {
        guard let i = library.state.lists.firstIndex(where: { $0.id == id }) else { return }
        library.state.lists[i].tracks.removeAll { $0 == track.id }; library.save()
    }

    private func createPlaylist() {
        let name = playlistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let list = MusicList(name: name)
        library.state.lists.append(list); library.save(); route = .playlist(list.id)
    }

    private func submitSearch() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let intent = SearchIntent(query)
        if case .choose(let id) = intent { numericID = id } else { library.search(intent) }
    }

    private func start(_ tracks: [Track], shuffle: Bool = false) {
        guard let track = shuffle ? tracks.randomElement() : tracks.first else { return }
        if shuffle { library.state.mode = .shuffle }
        library.play(track.id, queue: tracks.map(\.id))
    }

    private func jump(_ key: KeyPress, direction: Int) -> KeyPress.Result {
        if key.modifiers.contains(.control) { library.changeTrack(direction) }
        else { library.seek(library.playback.position + Double(direction * 5)) }
        return .handled
    }

    private func present<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func preference<T>(_ keyPath: WritableKeyPath<LibraryState, T>) -> Binding<T> {
        Binding(get: { library.state[keyPath: keyPath] }, set: { library.state[keyPath: keyPath] = $0; library.save() })
    }
}
