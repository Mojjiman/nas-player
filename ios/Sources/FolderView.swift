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

    private var entries: [FolderEntry] {
        search.isEmpty ? loader.entries : loader.entries.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        List {
            if case .failed(let message) = loader.state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            ForEach(entries) { entry in
                if entry.isFolder {
                    NavigationLink {
                        FolderView(url: entry.url, title: entry.name, play: play)
                    } label: {
                        Label(entry.name, systemImage: "folder.fill")
                    }
                } else {
                    VideoRow(
                        item: PlayItem(
                            title: entry.name, url: entry.url, options: settings.smbOptions,
                            source: .smb(path: entry.url.path)),
                        play: play)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if loader.state == .loading { ProgressView() }
            if loader.state == .loaded, loader.entries.isEmpty {
                ContentUnavailableView("빈 폴더", systemImage: "folder")
            } else if loader.state == .loaded, entries.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search, prompt: "이 폴더에서 찾기")
        .refreshable {
            thumbnails.refresh(loader.entries.filter { !$0.isFolder }.map { .smb(path: $0.url.path) })
            loader.load(url, options: settings.smbOptions)
        }
        .onAppear {
            // The address can change in the settings tab while this folder stays open.
            if loader.url != url { loader.load(url, options: settings.smbOptions) }
        }
    }
}
