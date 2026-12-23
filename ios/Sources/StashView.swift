import SwiftUI

struct StashView: View {
    let client: StashClient
    let play: (PlayItem) -> Void
    @State private var scenes: [StashScene] = []
    @State private var search = ""
    @State private var state: LoadState = .idle

    var body: some View {
        List {
            if case .failed(let message) = state {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            ForEach(scenes) { scene in
                if let url = client.streamURL(sceneID: scene.id) {
                    VideoRow(
                        item: PlayItem(
                            title: scene.name, url: url, options: [:], source: .stash(id: scene.id),
                            pictureURL: client.screenshotURL(sceneID: scene.id), knownLengthMs: scene.lengthMs),
                        detail: scene.detail, play: play)
                }
            }
        }
        .listStyle(.plain)
        .overlay { if state == .loading { ProgressView() } }
        .navigationTitle("Stash")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $search)
        .onSubmit(of: .search) { Task { await load() } }
        .refreshable { await load() }
        .task { if state == .idle { await load() } }
    }

    private func load() async {
        state = .loading
        do {
            scenes = try await client.scenes(search: search)
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
            AppLog.shared.add("Stash 오류: \(error.localizedDescription)")
        }
    }
}
