import SwiftUI

struct HomeView: View {
    let play: (PlayItem) -> Void
    let openSettings: () -> Void
    @EnvironmentObject private var settings: ServerSettings
    @EnvironmentObject private var tags: TagStore
    @EnvironmentObject private var watched: HistoryStore

    private var unfinished: [WatchedVideo] {
        Array(watched.history.unfinished.prefix(AppConfig.homeRowLimit))
    }

    /// The rest of what was opened: a video shown under "이어보기" is not repeated.
    private var recent: [WatchedVideo] {
        Array(watched.history.videos.filter { $0.resumeMs == nil }.prefix(AppConfig.homeRowLimit))
    }

    private var tagged: [TagMoment] {
        Array(tags.library.moments(.newest).prefix(AppConfig.homeRowLimit))
    }

    @State private var editing = TagEditing()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 28) {
                if !unfinished.isEmpty { shelf("이어보기", unfinished, width: 280) }
                if !tagged.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("최근 태그").font(.title2.bold()).padding(.horizontal)
                        MomentShelf(moments: tagged, showsVideo: true, play: play, editing: $editing)
                    }
                }
                if !recent.isEmpty { shelf("최근에 연 영상", recent, width: 200) }
            }
            .padding(.vertical)
        }
        .overlay { if unfinished.isEmpty, tagged.isEmpty, recent.isEmpty { emptyNote } }
        .navigationTitle("홈")
        .tagEditing($editing)
    }

    private var hasNAS: Bool { !settings.nas.connected.isEmpty }

    @ViewBuilder private var emptyNote: some View {
        if settings.hasNoSource {
            ContentUnavailableView {
                Label(hasNAS ? "고른 폴더가 없습니다" : "연결된 서버가 없습니다", systemImage: "externaldrive.badge.questionmark")
            } description: {
                Text(hasNAS ? "설정에서 NAS를 눌러 볼 폴더를 추가하세요." : "설정에서 NAS나 Stash에 접속하세요.")
            } actions: {
                Button("설정 열기", action: openSettings).buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView(
                "아직 본 영상이 없습니다", systemImage: "play.rectangle",
                description: Text("폴더에서 영상을 열면 여기에 나옵니다."))
        }
    }

    private func shelf(_ title: String, _ videos: [WatchedVideo], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(videos) { video in card(video).frame(width: width) }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder private func card(_ video: WatchedVideo) -> some View {
        if let item = settings.playItem(source: video.source, title: video.title, lengthMs: video.lengthMs) {
            Button { play(item) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    VideoThumbnail(item: item)
                    Text(VideoName(video.title).title)
                        .font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                    if let resumeMs = video.resumeMs {
                        Text("\(Clock.text(resumeMs))부터").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { WatchedVideoMenu(item: item, play: play) }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                MissingVideo()
                missingText(video.title, video.source)
            }
            .contextMenu {
                Button("시청 기록에서 지우기", systemImage: "trash", role: .destructive) {
                    watched.change { $0.remove(video.source) }
                }
            }
        }
    }

    private func missingText(_ title: String, _ source: VideoSource) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(VideoName(title).title).font(.subheadline.weight(.medium)).lineLimit(2)
            Text(settings.missingConnection(of: source)).font(.caption).foregroundStyle(.orange)
        }
    }
}
