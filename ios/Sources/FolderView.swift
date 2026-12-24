import SwiftUI

/// The user's NAS folders and Stash.
struct SourcesView: View {
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @State private var opened: FolderEntry?
    @State private var choosing: FolderEntry?
    @State private var isAdding = false
    @State private var editing: NASFolder?
    @State private var removing: NASFolder?
    @State private var width: CGFloat = 0

    private var hasNAS: Bool { !settings.nas.connected.isEmpty }

    /// A page with a single card would only be in the way.
    private var onlyFolder: FolderEntry? {
        guard settings.nas.folders.count == 1, settings.stashRoot == nil else { return nil }
        return settings.entry(settings.nas.folders[0])
    }

    var body: some View {
        Group {
            if let onlyFolder {
                FolderView(folder: onlyFolder, play: play).id(onlyFolder)
            } else {
                cards
            }
        }
        .toolbar {
            Button("NAS 폴더 추가", systemImage: "plus") { isAdding = true }
        }
        .sheet(isPresented: $isAdding) { NASFolderSheet() }
    }

    private var cards: some View {
        ScrollView {
            LazyVGrid(columns: FolderGrid.columns(width: width), alignment: .leading, spacing: FolderGrid.rowSpacing) {
                ForEach(Array(settings.nas.folders.enumerated()), id: \.element.id) { order, folder in
                    if let entry = settings.entry(folder) {
                        FolderCard(
                            folder: entry, order: order, open: { opened = entry }, choosePicture: { choosing = entry },
                            edit: { editing = folder }, remove: { removing = folder })
                    }
                }
                if let client = settings.stashClient {
                    NavigationLink { StashView(client: client, play: play) } label: { stashCard }.buttonStyle(.plain)
                }
            }
            .padding()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay {
            if settings.hasNoSource {
                ContentUnavailableView {
                    Label(hasNAS ? "고른 폴더가 없습니다" : "연결된 서버가 없습니다", systemImage: "externaldrive.badge.questionmark")
                } description: {
                    Text(hasNAS ? "NAS에서 볼 폴더를 고르세요." : "NAS에 접속하거나 설정에서 Stash 주소를 넣으세요.")
                } actions: {
                    Button(hasNAS ? "폴더 고르기" : "NAS 접속") { isAdding = true }.buttonStyle(.glassProminent)
                }
            }
        }
        .navigationDestination(item: $opened) { FolderView(folder: $0, play: play) }
        .sheet(item: $choosing) { FolderPictureSheet(folder: $0) }
        .sheet(item: $editing) { NASFolderForm(folder: $0) }
        .removeFolderDialog($removing)
        .refreshable { thumbnails.refresh(settings.nas.folders.compactMap(settings.entry)) }
        .navigationTitle("폴더")
    }

    private var stashCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color(.secondarySystemFill)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { Image(systemName: "film.stack").font(.largeTitle).foregroundStyle(.tertiary) }
                .clipShape(.rect(cornerRadius: 12))
            Label("Stash", systemImage: "film.stack").font(.subheadline.weight(.medium))
        }
        .contentShape(Rectangle())
    }
}

enum FolderGrid {
    static let rowSpacing: CGFloat = 18

    static func columns(width: CGFloat) -> [GridItem] {
        let count = max(AppConfig.folderColumns, Int(width / AppConfig.folderCardWidth))
        return Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: count)
    }
}

struct FolderView: View {
    let folder: FolderEntry
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var thumbnails: ThumbnailStore
    @EnvironmentObject private var playback: PlaybackSettings
    @EnvironmentObject private var watched: HistoryStore
    @StateObject private var loader = FolderLoader()
    /// In the chosen order. Kept, because reading the dates out of many names takes a while.
    @State private var videos: [FolderEntry] = []
    @State private var search = ""
    @State private var opened: FolderEntry?
    @State private var choosing: FolderEntry?
    @State private var width: CGFloat = 0

    private var options: [String: Any] { settings.smbOptions(serverID: folder.serverID) }

    private func found(in entries: [FolderEntry]) -> [FolderEntry] {
        search.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    private func arrange() { videos = playback.listRules.arranged(loader.entries, history: watched.history) }

    var body: some View {
        let folders = found(in: loader.entries.filter(\.isFolder))
        let videos = found(in: self.videos)
        let hidden = loader.entries.count { !$0.isFolder } - self.videos.count
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if case .failed(let message) = loader.state {
                    Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if !folders.isEmpty { grid(folders) }
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(videos.enumerated()), id: \.element.id) { order, video in
                        VideoRow(
                            item: video.playItem(options: options), order: folders.count + order, play: play)
                    }
                }
                if playback.hidesWatched, hidden > 0, search.isEmpty {
                    Button("다 본 영상 \(hidden)개 보이기") { playback.hidesWatched = false }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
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
            } else if loader.state == .loaded, !search.isEmpty, folders.isEmpty, videos.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationDestination(item: $opened) { FolderView(folder: $0, play: play) }
        .sheet(item: $choosing) { FolderPictureSheet(folder: $0) }
        .onChange(of: loader.state) { _, state in
            if state == .loaded { thumbnails.wasListed(folder, entries: loader.entries) }
        }
        .onChange(of: loader.entries) { arrange() }
        .onChange(of: playback.listRules) { arrange() }
        .onChange(of: watched.history) { arrange() }
        .toolbar { VideoListMenu() }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "이 폴더에서 찾기")
        .refreshable {
            thumbnails.refresh(loader.entries)
            load()
        }
        .onAppear {
            // The address or the account can change in the settings tab while this folder stays open.
            var needsLoading = loader.url != folder.url
            if case .failed = loader.state { needsLoading = true }
            if needsLoading { load() }
        }
    }

    private func load() { loader.load(folder.url, serverID: folder.serverID, options: options) }

    private func grid(_ folders: [FolderEntry]) -> some View {
        LazyVGrid(columns: FolderGrid.columns(width: width), alignment: .leading, spacing: FolderGrid.rowSpacing) {
            ForEach(Array(folders.enumerated()), id: \.element.id) { order, folder in
                FolderCard(
                    folder: folder, order: order, open: { opened = folder }, choosePicture: { choosing = folder })
            }
        }
    }
}
