import SwiftUI

public enum NativeRoute: Hashable {
    case home, search, favorites, history, local, queue, playlists, playlist(UUID), settings
}

public struct NativeNavigation<Detail: View, PlayerBar: View>: View {
    @Binding private var selection: NativeRoute?
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    private let playlists: [(id: UUID, name: String)]
    private let detail: (NativeRoute?) -> Detail
    private let playerBar: () -> PlayerBar

    public init(selection: Binding<NativeRoute?>, playlists: [(id: UUID, name: String)] = [], @ViewBuilder detail: @escaping (NativeRoute?) -> Detail, @ViewBuilder playerBar: @escaping () -> PlayerBar) {
        _selection = selection
        self.playlists = playlists
        self.detail = detail
        self.playerBar = playerBar
    }

    public var body: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            List(selection: $selection) {
                Section("浏览") {
                    link("发现音乐", "sparkles", .home)
                    link("搜索音乐", "magnifyingglass", .search)
                }
                Section("资料库") {
                    link("喜欢的音乐", "heart", .favorites)
                    link("最近播放", "clock", .history)
                    link("本地音乐", "music.note.house", .local)
                    link("播放队列", "text.line.first.and.arrowtriangle.forward", .queue)
                }
                Section("歌单") {
                    link("我的歌单", "music.note.list", .playlists)
                    ForEach(playlists, id: \.id) { playlist in
                        link(playlist.name, "music.note.list", .playlist(playlist.id))
                    }
                }
                Section {
                    link("偏好设置", "gearshape", .settings)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("JR Music")
        } detail: {
            detail(selection)
                .safeAreaInset(edge: .bottom, spacing: 0, content: playerBar)
        }
        .onChange(of: selection) { _, route in
            if route != nil { compactColumn = .detail }
        }
    }

    private func link(_ title: String, _ icon: String, _ route: NativeRoute) -> some View {
        NavigationLink(value: route) { Label(title, systemImage: icon) }
    }
}
