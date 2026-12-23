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
                Button {
                    guard let url = client.streamURL(sceneID: scene.id) else {
                        state = .failed("재생 주소를 만들지 못했습니다.")
                        return
                    }
                    play(PlayItem(title: scene.name, url: url, options: [:], source: .stash(id: scene.id)))
                } label: {
                    VStack(alignment: .leading) {
                        Text(scene.name)
                        Text(scene.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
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
