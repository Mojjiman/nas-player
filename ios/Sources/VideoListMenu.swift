import SwiftUI

/// Order and filter of the videos in a folder, the same for all folders.
struct VideoListMenu: View {
    @EnvironmentObject private var playback: PlaybackSettings

    var body: some View {
        Menu {
            Picker("정렬", selection: $playback.videoOrder) {
                ForEach(VideoOrder.allCases) { Text($0.title).tag($0) }
            }
            Toggle("다 본 영상 숨기기", systemImage: "eye.slash", isOn: $playback.hidesWatched)
        } label: {
            Image(systemName: playback.hidesWatched
                ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("정렬과 거르기")
    }
}

extension VideoListRules {
    func arranged(_ entries: [FolderEntry], history: WatchHistory, current: VideoSource? = nil) -> [FolderEntry] {
        let watched = Set(history.videos.filter(\.isFinished).map(\.source))
        return arranged(
            entries.filter { !$0.isFolder }, name: \.name, isWatched: { watched.contains($0.source) },
            isCurrent: { $0.source == current })
    }
}
