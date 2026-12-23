import SwiftUI

/// The servers that are set up.
struct SourcesView: View {
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings

    var body: some View {
        List {
            if let root = settings.smbRoot {
                NavigationLink {
                    FolderView(url: root, title: "NAS 폴더", play: play)
                } label: {
                    Label("NAS 폴더", systemImage: "externaldrive.connected.to.line.below")
                }
            }
            if let client = settings.stashClient {
                NavigationLink {
                    StashView(client: client, play: play)
                } label: {
                    Label("Stash", systemImage: "film.stack")
                }
            }
        }
        .overlay {
            if settings.smbRoot == nil, settings.stashRoot == nil {
                ContentUnavailableView(
                    "연결된 서버가 없습니다", systemImage: "externaldrive.badge.questionmark",
                    description: Text("설정에서 NAS나 Stash 주소를 넣으세요."))
            }
        }
        .navigationTitle("폴더")
    }
}

struct FolderView: View {
    let url: URL
    let title: String
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @StateObject private var loader = FolderLoader()
    @State private var search = ""
    @State private var opened: FolderEntry?
    @State private var choosing: FolderEntry?
    @State private var width: CGFloat = 0

    private var entries: [FolderEntry] {
        search.isEmpty ? loader.entries : loader.entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        let folders = entries.filter(\.isFolder)
        let videos = entries.filter { !$0.isFolder }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if case .failed(let message) = loader.state {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !folders.isEmpty { grid(folders) }
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(videos.enumerated()), id: \.element.id) { order, video in
                        VideoRow(
                            item: video.playItem(options: settings.smbOptions), order: folders.count + order, play: play)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay {
            if loader.state == .loading { ProgressView() }
            if loader.state == .loaded, loader.entries.isEmpty {
                ContentUnavailableView("빈 폴더", systemImage: "folder")
            } else if loader.state == .loaded, entries.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationDestination(item: $opened) { FolderView(url: $0.url, title: $0.name, play: play) }
        .sheet(item: $choosing) { FolderPictureSheet(folder: $0) }
        .onChange(of: loader.state) { _, state in
            if state == .loaded { thumbnails.wasListed(url, entries: loader.entries) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "이 폴더에서 찾기")
        .refreshable {
            thumbnails.refresh(loader.entries)
            loader.load(url, options: settings.smbOptions)
        }
        .onAppear {
            // The address can change in the settings tab while this folder stays open.
            if loader.url != url { loader.load(url, options: settings.smbOptions) }
        }
    }

    private func grid(_ folders: [FolderEntry]) -> some View {
        let count = max(AppConfig.folderColumns, Int(width / AppConfig.folderCardWidth))
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count),
            alignment: .leading, spacing: 18
        ) {
            ForEach(Array(folders.enumerated()), id: \.element.id) { order, folder in
                FolderCard(folder: folder, order: order) { opened = folder } choosePicture: { choosing = folder }
            }
        }
    }
}
