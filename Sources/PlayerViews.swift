import SwiftUI

func musicTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "0:00" }
    let value = Int(seconds)
    let remainder = value % 60
    return "\(value / 60):\(remainder < 10 ? "0" : "")\(remainder)"
}

struct MusicCover: View {
    let url: URL?
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "music.note").font(.system(size: size * 0.36))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: min(24, size * 0.19)))
        .accessibilityHidden(true)
    }
}

@MainActor
struct MiniMusicPlayer: View {
    @ObservedObject var library: LibraryController
    @ObservedObject var engine: PlaybackEngine
    let open: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 14) {
                Button(action: open) {
                    HStack(spacing: 10) {
                        MusicCover(url: library.current?.cover, size: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(library.current?.name ?? "尚未播放").font(.headline).lineLimit(1)
                            Text(library.current?.artist ?? "打开播放器").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("打开正在播放面板")
                PlayerTransport(library: library, engine: engine)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(.regularMaterial)
    }
}

@MainActor
private struct PlayerTransport: View {
    @ObservedObject var library: LibraryController
    @ObservedObject var engine: PlaybackEngine

    var body: some View {
        HStack(spacing: 0) {
            Button { library.changeTrack(-1) } label: {
                Image(systemName: "backward.fill").frame(width: 44, height: 44)
            }.accessibilityLabel("上一首")
            Button { library.togglePlayback() } label: {
                Group {
                    if library.loading { ProgressView() }
                    else { Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                }.frame(width: 48, height: 44)
            }.accessibilityLabel(library.loading ? "取消加载" : (engine.isPlaying ? "暂停" : "播放"))
            Button { library.changeTrack(1) } label: {
                Image(systemName: "forward.fill").frame(width: 44, height: 44)
            }.accessibilityLabel("下一首")
        }
        .buttonStyle(.borderless)
    }
}

@MainActor
struct NowPlayingPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: LibraryController
    @ObservedObject var engine: PlaybackEngine
    let importLyrics: () -> Void
    @State private var showQueue = false
    @State private var draftPosition: Double?

    private var duration: Double {
        let value = engine.duration > 0 ? engine.duration : (library.current?.duration ?? 0)
        return value.isFinite ? max(value, 0) : 0
    }

    private var position: Double {
        min(max(draftPosition ?? (engine.duration > 0 ? engine.position : library.state.position), 0), duration)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                header
                progress
                controls
                Picker("面板", selection: $showQueue) {
                    Text("歌词").tag(false)
                    Text("队列").tag(true)
                }.pickerStyle(.segmented)
                if showQueue { queue } else { lyricPane }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .navigationTitle("正在播放")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("导入歌词", systemImage: "doc.badge.plus") {
                        dismiss()
                        importLyrics()
                    }.disabled(library.current == nil)
                }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 16) {
            MusicCover(url: library.current?.cover, size: 88)
            VStack(alignment: .leading, spacing: 4) {
                Text(library.current?.name ?? "尚未播放").font(.title2.bold()).lineLimit(2)
                Text(library.current?.artist ?? "").foregroundStyle(.secondary).lineLimit(1)
                if let quality = library.actualQuality {
                    Text(quality).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let id = library.current?.id {
                let liked = library.state.favorites.contains(id)
                Button { library.favorite(id) } label: {
                    Image(systemName: liked ? "heart.fill" : "heart").frame(width: 44, height: 44)
                }.accessibilityLabel(liked ? "取消喜欢" : "喜欢")
            }
        }
    }

    private var progress: some View {
        VStack(spacing: 0) {
            Slider(value: Binding(get: { position }, set: { draftPosition = $0 }), in: 0...max(duration, 1), onEditingChanged: { editing in
                if !editing, let value = draftPosition {
                    draftPosition = nil
                    library.seek(value)
                }
            })
            .disabled(engine.duration <= 0)
            .accessibilityLabel("播放进度")
            HStack {
                Text(musicTime(position))
                Spacer()
                Text(musicTime(duration))
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        .onChange(of: library.state.current) { _, _ in draftPosition = nil }
    }

    private var controls: some View {
        HStack {
            Menu {
                ForEach(PlaybackMode.allCases) { mode in
                    Button(mode.title, systemImage: mode.symbol) { library.state.mode = mode; library.save() }
                }
            } label: {
                Image(systemName: library.state.mode.symbol).frame(width: 44, height: 44)
            }.accessibilityLabel(library.state.mode.title)
            Spacer(minLength: 0)
            PlayerTransport(library: library, engine: engine)
            Spacer(minLength: 0)
            Button { library.toggleMute() } label: {
                Image(systemName: library.muted ? "speaker.slash" : "speaker.wave.2").frame(width: 44, height: 44)
            }.accessibilityLabel(library.muted ? "取消静音" : "静音")
        }
        .buttonStyle(.borderless)
        .frame(maxWidth: 450)
    }

    private var queue: some View {
        List(library.tracks(library.state.queue)) { track in
            Button {
                library.play(track.id)
            } label: {
                HStack(spacing: 10) {
                    MusicCover(url: track.cover, size: 36)
                    VStack(alignment: .leading) {
                        Text(track.name)
                        Text(track.artist).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if track.id == library.current?.id { Image(systemName: "waveform") }
                }
            }
        }.listStyle(.plain)
        .overlay {
            if library.state.queue.isEmpty { ContentUnavailableView("播放队列为空", systemImage: "music.note.list") }
        }
    }

    private var lyricPane: some View {
        SyncedLyrics(lines: Lyrics.parse(library.lyrics, clean: library.state.cleanLyrics), position: engine.position, seek: { library.seek($0) })
    }
}

private struct SyncedLyrics: View {
    let lines: [LyricLine]
    let position: Double
    let seek: (Double) -> Void

    var body: some View {
        if lines.isEmpty {
            ContentUnavailableView("暂无歌词", systemImage: "text.alignleft", description: Text("可导入 LRC 歌词文件。"))
        } else {
            let active = Lyrics.activeIndex(in: lines, at: position).map { lines[$0].id }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(lines) { line in
                            Group {
                                if let time = line.time {
                                    Button { seek(time) } label: { words(line, active: active) }.buttonStyle(.plain)
                                } else { words(line, active: active) }
                            }.id(line.id)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .onChange(of: active, initial: true) { _, current in
                    if let current { proxy.scrollTo(current, anchor: .center) }
                }
            }
        }
    }

    private func words(_ line: LyricLine, active: Int?) -> some View {
        Text(line.text)
            .font(.title3.weight(line.id == active ? .bold : .regular))
            .foregroundStyle(line.id == active ? Color.accentColor : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
