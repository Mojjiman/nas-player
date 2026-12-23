import SwiftUI

struct FolderView: View {
    let url: URL
    let title: String
    let play: (PlayItem) -> Void
    @EnvironmentObject private var settings: ServerSettings
    @StateObject private var loader = FolderLoader()

    var body: some View {
        List {
            if case .failed(let message) = loader.state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            ForEach(loader.entries) { entry in
                if entry.isFolder {
                    NavigationLink {
                        FolderView(url: entry.url, title: entry.name, play: play)
                    } label: {
                        Label(entry.name, systemImage: "folder")
                    }
                } else {
                    Button {
                        play(PlayItem(
                            title: entry.name, url: entry.url, options: settings.smbOptions,
                            source: .smb(path: entry.url.path)))
                    } label: {
                        Label(entry.name, systemImage: "film")
                    }
                }
            }
        }
        .overlay {
            if loader.state == .loading { ProgressView() }
            if loader.state == .loaded, loader.entries.isEmpty {
                ContentUnavailableView("빈 폴더", systemImage: "folder")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { loader.load(url, options: settings.smbOptions) }
        .onAppear {
            if loader.state == .idle { loader.load(url, options: settings.smbOptions) }
        }
    }
}
